"""FastAPI router for the knowledge-health admin endpoint.

PocketHands Phase G — T-AP-G7.

Exposes one endpoint:

  GET /api/v1/admin/knowledge-health
    → 200 OK {"obsidian": {...}, "mempalace": {...}, "checked_iso": "..."}

Goal: a single endpoint that answers "am I in sync?" — the user (and future
Ralph runs) need an obvious way to notice when Obsidian or MemPalace go
stale (no recent session, so the background auto-mine hasn't run lately).

Both checks are READ-ONLY:
  - Obsidian: stat the vault dir tree for size + newest mtime, count backup
    dir entries, probe the Obsidian.app local-REST plugin for reachability.
  - MemPalace: open the sqlite3 DB in `mode=ro` URI mode and run two SELECTs.

Deploy-time paths default to the WSL-host layout but are env-overridable so
tests (and non-standard installs) don't need to mock at the filesystem
boundary.

Endpoint requires a valid UserAuth identity (same convention as the
mcp-catalog admin endpoints). Uses `get_user_auth(request)` not
`UserAuth.get_instance(...)` per guardrail [2026-05-20 06:58].
"""
from __future__ import annotations

import asyncio
import logging
import os
import re
import signal
import socket
import sqlite3
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from functools import lru_cache
from pathlib import Path
from typing import Any

from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import JSONResponse

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.mcp_catalog.per_user_mining import mine_user_now
from openhands.server.mcp_catalog import settings_paths
from openhands.app_server.agent_settings_part2 import normalize_agent_settings, opt_ins_as_strings

logger = logging.getLogger(__name__)

knowledge_health_router = APIRouter(
    prefix='/api/v1/admin/knowledge-health',
    tags=['knowledge-health'],
)

# Deploy-time path defaults (overridable via env so tests and non-default
# layouts work without monkeypatching the module).
DEFAULT_VAULT_PATH = '/mnt/c/Users/MVRAdmin/Documents/Obsidian/JoeDefault'
DEFAULT_BACKUP_DIR = '/mnt/c/Users/MVRAdmin/Documents/Obsidian_Backups'
DEFAULT_OBSIDIAN_HEALTH_URL = 'https://host.docker.internal:27124/health'
# (The legacy DEFAULT_MEMPALACE_DB_PATH absolute-path constant was removed in
# T-KH-S6.5; `_resolve_mempalace_db()` now derives the DB path from the palace
# dir + candidate filenames, falling back to `<palace>/knowledge_graph.sqlite3`.)
DEFAULT_MEMPALACE_PALACE_PATH = '/home/claude/openhands-mcp/mempalace-data'

# Per-user palace path template (T-7v follow-up). When set, the knowledge-health
# endpoint resolves the AUTHENTICATED caller's OWN per-user MemPalace store
# instead of the single process-level OH_MEMPALACE_PALACE_PATH — closing the
# diagnostic-reporting gap where every caller saw whatever path the deploy
# configured rather than their own per-user named volume. The template MUST
# contain the `{user_safe_id}` placeholder, substituted with the caller's
# sanitized id (mirroring the per-user docker named volume
# `oh-mcp-mempalace-${user_safe_id}-data`, see
# per_user_category_c_actions._named_volume). Unset ⇒ single-tenant behavior
# (today, with OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis only) is preserved
# byte-for-byte.
PER_USER_PALACE_TEMPLATE_ENV = 'OH_MEMPALACE_PER_USER_PALACE_TEMPLATE'
USER_SAFE_ID_PLACEHOLDER = '{user_safe_id}'
# Mirrors per_user_category_c_actions.SAFE_ID_RE charset ([A-Za-z0-9-]); any
# other char in the JWT user id (notably the `:` in `github:42229769`) collapses
# to a single dash so the derived segment is path-traversal-safe and matches the
# named-volume id convention.
_UNSAFE_ID_CHARS_RE = re.compile(r'[^A-Za-z0-9-]+')

# Obsidian probe mode (PRD §1.3, Fix #2). `local_only` (the new default) means
# the server treats the vault as the user's private, account-isolated store and
# skips the HTTP probe entirely (no external/host vault is inspected);
# `server_mounted` preserves today's stat-the-vault + reachability-probe behavior
# for operators who bind-mounted their vault into the container;
# `mac_tailscale_probe` is reserved for a future PRD and raises
# NotImplementedError if explicitly selected (guards the contract). NOTE: we keep
# DEFAULT_OBSIDIAN_HEALTH_URL above — the `server_mounted` arm is "exactly as
# today" (PRD §1.3) and still probes, so the constant remains live.
DEFAULT_OBSIDIAN_MODE = 'local_only'
OBSIDIAN_MODES = ('local_only', 'server_mounted', 'mac_tailscale_probe')
DEFAULT_OBSIDIAN_LOCAL_ONLY_SUMMARY = (
    'Your private knowledge vault, isolated to your account. The agent can '
    'search it and add notes any time. It refreshes automatically in the '
    'background — nothing for you to do.'
)

# MemPalace DB filename auto-detect (PRD §1.1, Fix #1). Ordered tuple — order is
# significant: the current upstream Chroma schema is preferred over the legacy
# single-file schema, which is preferred over the Phase F-era name. NOT a set.
MEMPALACE_DB_CANDIDATES = (
    'chroma.sqlite3',  # current upstream schema (Chroma-backed)
    'knowledge_graph.sqlite3',  # legacy single-file schema with a `drawers` table
    'mempalace.db',  # Phase F-era name (two known historical deployments)
)
# Tables that, if present, identify which schema a candidate DB is. A DB is
# classified `chroma` if it has any chroma marker table (or a `chroma_`-prefixed
# table); `legacy` if it has the `drawers` table; otherwise `unknown`.
MEMPALACE_SCHEMA_MARKERS_CHROMA = ('embeddings', 'collections')
MEMPALACE_SCHEMA_MARKERS_LEGACY = ('drawers',)

# Response contract version (PRD §1.4, §3.A.5). The endpoint stamps this on
# every response (success AND the 503 degradation path) so Flutter can branch
# on the shape. v2 adds the Obsidian `mode`/`reachable`/`summary` fields and the
# candidate-list warning; older clients ignore unknown keys (PRD §8.1).
KNOWLEDGE_HEALTH_RESPONSE_SCHEMA_VERSION = 2

# Freshness thresholds — see PRD §10 T-AP-G7 implementation outline.
STALE_HOURS = 36.0
VERY_STALE_HOURS = 168.0

OBSIDIAN_PROBE_TIMEOUT_SECONDS = 2.0


# --------------------------------------------------------------------------- #
# Auth helper                                                                 #
# --------------------------------------------------------------------------- #


async def _require_user_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    return user_id


# --------------------------------------------------------------------------- #
# Path resolution                                                             #
# --------------------------------------------------------------------------- #


def _vault_path() -> Path:
    return Path(os.environ.get('OH_OBSIDIAN_VAULT_PATH', DEFAULT_VAULT_PATH))


def _backup_dir() -> Path:
    return Path(os.environ.get('OH_OBSIDIAN_BACKUP_DIR', DEFAULT_BACKUP_DIR))


def _obsidian_health_url() -> str:
    return os.environ.get('OH_OBSIDIAN_HEALTH_URL', DEFAULT_OBSIDIAN_HEALTH_URL)


# NOTE: the legacy `_mempalace_db_path()` getter was removed in T-KH-S6.5 — the
# DB path is now resolved (with schema auto-detect + operator override) by
# `_resolve_mempalace_db()`. `OH_MEMPALACE_DB_PATH` is still honored there as the
# explicit operator override (PRD §1.1 step 1).


def _mempalace_palace_path() -> Path:
    return Path(
        os.environ.get('OH_MEMPALACE_PALACE_PATH', DEFAULT_MEMPALACE_PALACE_PATH)
    )


def _mempalace_user_safe_id(user_id: str) -> str | None:
    """Derive a filesystem/volume-safe segment from a JWT user id (T-7v).

    `github:42229769` → `github-42229769`. Collapses every run of characters
    outside `[A-Za-z0-9-]` to a single dash, strips leading/trailing dashes, and
    caps length at 64. Returns None for an empty/degenerate id (e.g. `'::'`) so
    the caller falls back to the single-path probe rather than statting a
    bare-dash directory.
    """
    safe = _UNSAFE_ID_CHARS_RE.sub('-', user_id).strip('-')[:64]
    return safe or None


def _per_user_palace_path(user_id: str | None) -> Path | None:
    """Resolve the caller's OWN per-user MemPalace palace dir (T-7v follow-up).

    Returns a Path ONLY when (a) `PER_USER_PALACE_TEMPLATE_ENV` is set to a
    template containing the `{user_safe_id}` placeholder AND (b) the caller has a
    non-empty, sanitizable id. Otherwise returns None — the signal to use the
    legacy single-path probe. This keeps single-tenant deploys (no template set,
    the default today) on exactly the prior code path. The substitution is the
    only place the caller's identity enters the path, and the sanitized segment
    can never contain `/` or `..`, so a hostile id cannot escape the template
    root."""
    template = os.environ.get(PER_USER_PALACE_TEMPLATE_ENV)
    if not template or USER_SAFE_ID_PLACEHOLDER not in template:
        return None
    if not user_id:
        return None
    safe = _mempalace_user_safe_id(user_id)
    if not safe:
        return None
    return Path(template.replace(USER_SAFE_ID_PLACEHOLDER, safe))


# --------------------------------------------------------------------------- #
# MemPalace DB auto-detect (PRD §1.1, Fix #1)                                  #
# --------------------------------------------------------------------------- #


def _detect_mempalace_schema(db_path: Path) -> tuple[str, set[str]]:
    """Classify a candidate MemPalace SQLite file by its table set.

    Opens read-only (`mode=ro`, `timeout=2`) so a concurrent `mempalace mine`
    writer never blocks us and we never mutate the DB. Returns
    ``(schema_kind, table_names)`` where ``schema_kind`` is one of
    ``'chroma'`` / ``'legacy'`` / ``'unknown'``. Any open/read error (missing
    file, corruption, lock) is swallowed and yields ``('unknown', set())`` so
    the caller can fall through to the next candidate (PRD §8.2, §8.3, §8.5).
    """
    try:
        conn = sqlite3.connect(f'file:{db_path}?mode=ro', uri=True, timeout=2.0)
        try:
            cur = conn.cursor()
            cur.execute("SELECT name FROM sqlite_master WHERE type='table'")
            tables = {row[0] for row in cur.fetchall()}
        finally:
            conn.close()
    except (sqlite3.Error, OSError):
        return 'unknown', set()

    is_chroma = any(t in tables for t in MEMPALACE_SCHEMA_MARKERS_CHROMA) or any(
        t.startswith('chroma_') for t in tables
    )
    if is_chroma:
        return 'chroma', tables
    if any(t in tables for t in MEMPALACE_SCHEMA_MARKERS_LEGACY):
        return 'legacy', tables
    return 'unknown', tables


@lru_cache(maxsize=16)
def _resolve_mempalace_db(palace: Path | None = None) -> tuple[Path, str]:
    """Resolve which on-disk file is the live MemPalace DB and its schema.

    Resolution order (PRD §1.1):
      1. ``OH_MEMPALACE_DB_PATH`` (operator override) — used verbatim ONLY if
         the file exists AND passes a schema-marker check. If it is set but
         missing or unrecognized, log a WARNING and fall through to auto-detect
         (never silently trust a broken explicit setting — that was the
         original bug).
      2. Each name in ``MEMPALACE_DB_CANDIDATES`` under the palace dir, in
         order; the first that exists and classifies as a known schema wins.
      3. If nothing matches, return the legacy default filename inside the
         palace dir paired with ``'unknown'`` (keeps the response shape stable;
         the caller builds a `warning` listing the tried candidates).

    Cached for the process lifetime (`@lru_cache`); invalidated on SIGHUP via
    ``_invalidate_resolution_cache()``.
    """
    if palace is None:
        # Legacy single-path mode: honor the operator's explicit DB override and
        # read the palace dir from the environment. Per-user mode (T-7v) passes
        # an explicit `palace` and SKIPS the global override so one user's DB can
        # never shadow another's — resolution stays inside that user's own dir.
        explicit = os.environ.get('OH_MEMPALACE_DB_PATH')
        if explicit:
            explicit_path = Path(explicit)
            if explicit_path.is_file():
                schema, _ = _detect_mempalace_schema(explicit_path)
                if schema != 'unknown':
                    return explicit_path, schema
                logger.warning(
                    'knowledge_health: OH_MEMPALACE_DB_PATH=%s exists but its '
                    'schema is unrecognized; falling back to auto-detect.',
                    explicit_path,
                )
            else:
                logger.warning(
                    'knowledge_health: OH_MEMPALACE_DB_PATH=%s does not exist; '
                    'falling back to auto-detect.',
                    explicit_path,
                )
        palace = _mempalace_palace_path()

    for name in MEMPALACE_DB_CANDIDATES:
        candidate = palace / name
        if not candidate.is_file():
            continue
        schema, _ = _detect_mempalace_schema(candidate)
        if schema != 'unknown':
            return candidate, schema

    # Nothing matched — return the legacy default filename within the palace dir
    # so the response shape stays stable; schema is 'unknown'.
    return palace / 'knowledge_graph.sqlite3', 'unknown'


def _invalidate_resolution_cache() -> None:
    """Clear the cached `_resolve_mempalace_db()` result (SIGHUP hot-reload)."""
    _resolve_mempalace_db.cache_clear()


_sighup_handler_registered = False


def _register_sighup_handler() -> None:
    """Register a SIGHUP handler that invalidates the resolution cache.

    Idempotent (guarded by a module-level flag so re-import under tests does not
    double-register, per PRD §3.A). Chains to any pre-existing handler (PRD
    §8.4). On platforms without SIGHUP, or when called off the main thread
    (where `signal.signal` raises), it degrades to a no-op.
    """
    global _sighup_handler_registered
    if _sighup_handler_registered:
        return
    if not hasattr(signal, 'SIGHUP'):
        return
    try:
        previous = signal.getsignal(signal.SIGHUP)

        def _handler(signum, frame):  # type: ignore[no-untyped-def]
            _invalidate_resolution_cache()
            if callable(previous) and previous not in (
                signal.SIG_DFL,
                signal.SIG_IGN,
            ):
                previous(signum, frame)

        signal.signal(signal.SIGHUP, _handler)
        _sighup_handler_registered = True
    except (ValueError, OSError) as e:  # pragma: no cover - platform-dependent
        logger.warning(
            'knowledge_health: could not register SIGHUP handler (%s); '
            'cache hot-reload disabled.',
            e,
        )


_register_sighup_handler()


# --------------------------------------------------------------------------- #
# Utilities                                                                   #
# --------------------------------------------------------------------------- #


def _iso(t: float) -> str:
    return datetime.fromtimestamp(t, tz=timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def _dir_size_mb(path: Path) -> float:
    total = 0
    try:
        it = path.rglob('*')
        while True:
            try:
                p = next(it)
            except StopIteration:
                break
            except OSError:
                continue
            try:
                if p.is_file():
                    total += p.stat().st_size
            except OSError:
                continue
    except OSError:
        pass
    return round(total / (1024 * 1024), 1)


def _newest_mtime(path: Path) -> float | None:
    """Walk-time OSErrors are swallowed too (a permission-denied subdir
    can interrupt `rglob` mid-iteration) — the endpoint must never 500."""
    newest: float | None = None
    try:
        it = path.rglob('*')
        while True:
            try:
                p = next(it)
            except StopIteration:
                break
            except OSError:
                continue
            try:
                m = p.stat().st_mtime
            except OSError:
                continue
            if newest is None or m > newest:
                newest = m
    except OSError:
        return newest
    return newest


def _check_obsidian_reachable(
    url: str, timeout: float = OBSIDIAN_PROBE_TIMEOUT_SECONDS
) -> bool:
    """HTTP-probe Obsidian.app's local-REST plugin. Always returns a bool;
    any error → False (graceful degradation per PRD exit-criteria #3)."""
    try:
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        with urllib.request.urlopen(url, timeout=timeout, context=ctx) as resp:
            return 200 <= resp.status < 300
    except (urllib.error.URLError, OSError, ssl.SSLError, socket.timeout):
        return False
    except Exception as e:  # pragma: no cover - defensive
        logger.warning('knowledge_health: obsidian probe unexpected error: %s', e)
        return False


# --------------------------------------------------------------------------- #
# Section gathering                                                           #
# --------------------------------------------------------------------------- #


_legacy_vault_mode_warned = False


def _obsidian_mode() -> str:
    """Resolve the Obsidian probe mode (PRD §1.3, §8.6).

    Reads ``OH_OBSIDIAN_MODE``:
      - unset → ``local_only`` (the new default), UNLESS a legacy
        ``OH_OBSIDIAN_VAULT_PATH`` is set with no explicit mode, in which case we
        preserve today's behavior (``server_mounted``) and log a one-time WARNING
        nudging the operator to set the mode explicitly (PRD §8.6 migration).
      - a known value → returned verbatim.
      - an unknown value → log WARNING, fall back to ``local_only``.
    """
    raw = os.environ.get('OH_OBSIDIAN_MODE')
    if raw is None:
        if os.environ.get('OH_OBSIDIAN_VAULT_PATH'):
            global _legacy_vault_mode_warned
            if not _legacy_vault_mode_warned:
                logger.warning(
                    'knowledge_health: legacy server_mounted config detected '
                    '(OH_OBSIDIAN_VAULT_PATH set, OH_OBSIDIAN_MODE unset) — set '
                    'OH_OBSIDIAN_MODE=server_mounted explicitly to silence this '
                    'warning, or unset OH_OBSIDIAN_VAULT_PATH for the new '
                    'local_only default.'
                )
                _legacy_vault_mode_warned = True
            return 'server_mounted'
        return DEFAULT_OBSIDIAN_MODE
    if raw in OBSIDIAN_MODES:
        return raw
    logger.warning(
        'knowledge_health: unknown OH_OBSIDIAN_MODE=%r; falling back to %r.',
        raw,
        DEFAULT_OBSIDIAN_MODE,
    )
    return DEFAULT_OBSIDIAN_MODE


def _get_user_opt_ins(user_id: str) -> set[str]:
    """Read the caller's mcp_opt_ins from their settings file.

    Returns a set of MCP names the user has opted into. Returns empty set on
    any error (file missing, corrupt, no agent_settings block, etc.) so the
    endpoint never 500s on this read.
    """
    try:
        settings_dir = settings_paths.resolve_settings_dir()
        user_safe_id = _mempalace_user_safe_id(user_id)
        if not user_safe_id:
            return set()
        # Reuse the same resolution logic as mcp_opt_ins router
        settings_path = settings_dir / f'{user_safe_id}.json'
        if not settings_path.exists():
            # Try nested layout
            nested = settings_dir / user_safe_id / 'settings.json'
            if nested.exists():
                settings_path = nested
            else:
                return set()
        raw = settings_path.read_text()
        data = json.loads(raw)
        if not isinstance(data, dict):
            return set()
        normalize_agent_settings(data)
        agent = data.get('agent_settings')
        if not isinstance(agent, dict):
            return set()
        opt_ins = agent.get('mcp_opt_ins')
        if not isinstance(opt_ins, list):
            return set()
        return set(opt_ins_as_strings(opt_ins))
    except (OSError, json.JSONDecodeError, KeyError):
        return set()


def _gather_obsidian() -> dict[str, Any]:
    """Dispatch on the configured Obsidian mode (PRD §1.3, §3.A.3).

    ``local_only`` (default) returns a static, privacy-preserving summary and
    makes NO filesystem or HTTP probe. ``server_mounted`` delegates to the
    legacy stat-the-vault path. ``mac_tailscale_probe`` is reserved for a future
    PRD and raises NotImplementedError (caught by the route-handler wrapper in
    T-KH-S3 and surfaced as a 503)."""
    mode = _obsidian_mode()
    if mode == 'local_only':
        return {
            'mode': 'local_only',
            'reachable': True,
            'summary': DEFAULT_OBSIDIAN_LOCAL_ONLY_SUMMARY,
            'vault_path': None,
            'vault_size_mb': None,
            'last_write_iso': None,
            'obsidian_app_reachable': None,
            'backup_count': None,
            'newest_backup_iso': None,
        }
    if mode == 'mac_tailscale_probe':
        # Explicit "not implemented yet" — guards future-us from regressing the
        # contract before the probe is actually built.
        raise NotImplementedError(
            'OH_OBSIDIAN_MODE=mac_tailscale_probe is reserved for a future PRD'
        )
    # mode == 'server_mounted' — today's existing logic, unchanged.
    return _gather_obsidian_server_mounted()


def _gather_obsidian_server_mounted() -> dict[str, Any]:
    vault = _vault_path()
    backup_dir = _backup_dir()
    url = _obsidian_health_url()

    section: dict[str, Any] = {
        'mode': 'server_mounted',
        'vault_path': str(vault),
        'vault_size_mb': 0.0,
        'obsidian_app_reachable': False,
        'last_write_iso': None,
        'backup_count': 0,
        'newest_backup_iso': None,
    }

    if vault.is_dir():
        try:
            section['vault_size_mb'] = _dir_size_mb(vault)
        except OSError as e:
            logger.warning('knowledge_health: vault size scan failed: %s', e)
        newest = _newest_mtime(vault)
        if newest is not None:
            section['last_write_iso'] = _iso(newest)

    section['obsidian_app_reachable'] = _check_obsidian_reachable(url)

    if backup_dir.is_dir():
        try:
            backups = [p for p in backup_dir.iterdir()]
        except OSError as e:
            logger.warning('knowledge_health: backup dir scan failed: %s', e)
            backups = []
        section['backup_count'] = len(backups)
        if backups:
            mtimes: list[float] = []
            for p in backups:
                try:
                    mtimes.append(p.stat().st_mtime)
                except OSError:
                    continue
            if mtimes:
                section['newest_backup_iso'] = _iso(max(mtimes))

    return section


def _parse_added_at(raw: Any) -> tuple[str | None, float | None]:
    """Parse the `drawers.added_at` column.

    The MemPalace schema may store it as a unix-epoch number OR an ISO-8601
    string (older rows). We tolerate both shapes. Returns
    `(iso_for_response, epoch_seconds_or_None)`.
    """
    if raw is None:
        return None, None
    if isinstance(raw, (int, float)):
        epoch = float(raw)
        return _iso(epoch), epoch
    text = str(raw)
    candidate = text.rstrip('Z')
    try:
        dt = datetime.fromisoformat(candidate)
    except ValueError:
        return text, None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    dt_utc = dt.astimezone(timezone.utc)
    return dt_utc.strftime('%Y-%m-%dT%H:%M:%SZ'), dt_utc.timestamp()


def _classify_mining_warning(age_hours: float) -> str | None:
    if age_hours < STALE_HOURS:
        return None
    if age_hours <= VERY_STALE_HOURS:
        return f'stale: last mine {age_hours:.1f} hours ago'
    return (
        f'very stale: last mine {age_hours:.1f} hours ago — '
        f'check Mac launchd job; it refreshes automatically after your next session'
    )


# Per-wing snapshot dirs created by `mempalace mine` are named as a bare UUID
# (optionally suffixed `.drift-*`). Used by the Chroma drawer-count + last_added
# fallback ladder (PRD §1.1, §1.2).
_WING_DIR_RE = re.compile(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
    r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}(\.drift-.*)?$'
)


def _scan_wing_dirs(palace: Path) -> list[Path]:
    """Immediate subdirectories of ``palace`` whose name is a MemPalace per-wing
    snapshot dir (a bare UUID or ``<uuid>.drift-*``, PRD §1.1). Errors are
    swallowed — the endpoint must never 500 (PRD §8.5)."""
    wings: list[Path] = []
    try:
        for child in palace.iterdir():
            try:
                if child.is_dir() and _WING_DIR_RE.match(child.name):
                    wings.append(child)
            except OSError:
                continue
    except OSError:
        pass
    return wings


def _probe_legacy(
    db: Path, palace: Path, now: float
) -> tuple[int, str | None, float | None, str | None]:
    """Legacy-schema probe — unchanged from the original `_gather_mempalace()`
    body: ``SELECT COUNT(*) FROM drawers`` + ``_parse_added_at()`` (PRD §1.2,
    §3.A.4). Returns ``(drawer_count, last_added_iso, age_hours, warning)``."""
    try:
        conn = sqlite3.connect(f'file:{db}?mode=ro', uri=True, timeout=5.0)
        try:
            cur = conn.cursor()
            cur.execute('SELECT COUNT(*) FROM drawers')
            (total,) = cur.fetchone()
            drawer_count = int(total or 0)
            cur.execute('SELECT MAX(added_at) FROM drawers')
            (max_added,) = cur.fetchone()
        finally:
            conn.close()
    except sqlite3.Error as e:
        # Schema said `legacy` but the read raced/failed (lock, mid-write).
        # Surface the candidate list (PRD §3.A.5); keep the `very stale:` prefix.
        candidates = ', '.join(MEMPALACE_DB_CANDIDATES)
        logger.warning('knowledge_health: mempalace query failed: %s', e)
        return 0, None, None, (
            f'very stale: mempalace DB unreadable ({e}) — '
            f'tried {candidates} under {palace}; '
            f'it refreshes automatically after your next session'
        )

    if max_added is None:
        return drawer_count, None, None, (
            'very stale: mempalace has no drawers yet — '
            'it refreshes automatically after your next session'
        )
    iso_str, epoch = _parse_added_at(max_added)
    if epoch is None:
        return drawer_count, iso_str, None, (
            'very stale: mempalace last_added unparseable — '
            'it refreshes automatically after your next session'
        )
    age_hours = round(max(0.0, (now - epoch) / 3600.0), 1)
    return drawer_count, iso_str, age_hours, _classify_mining_warning(age_hours)


def _probe_chroma(
    db: Path, wing_dirs: list[Path], now: float
) -> tuple[int, str | None, float | None, str | None]:
    """Chroma-schema probe (PRD §1.1, §1.2). Drawer count is the combined
    ``SELECT COUNT(*) FROM embeddings`` plus the per-wing snapshot-dir count
    (one drawer-equivalent per mined wing). ``last_added_iso`` uses the §1.2
    fallback ladder: the ``embedding_metadata`` ``added_at`` value if present,
    else the newest per-wing snapshot-dir mtime. Returns
    ``(drawer_count, last_added_iso, age_hours, warning)``."""
    embeddings_count = 0
    last_added_iso: str | None = None
    epoch: float | None = None
    try:
        conn = sqlite3.connect(f'file:{db}?mode=ro', uri=True, timeout=5.0)
        try:
            cur = conn.cursor()
            try:
                cur.execute('SELECT COUNT(*) FROM embeddings')
                (cnt,) = cur.fetchone()
                embeddings_count = int(cnt or 0)
            except sqlite3.Error:
                embeddings_count = 0
            # Ladder step 1 (PRD §1.2): embedding_metadata added_at. The real
            # column name varies across Chroma builds, so a column/table miss
            # degrades cleanly to the mtime ladder below rather than erroring.
            try:
                cur.execute(
                    "SELECT MAX(metadata_value) FROM embedding_metadata "
                    "WHERE key='added_at'"
                )
                row = cur.fetchone()
                if row is not None and row[0] is not None:
                    last_added_iso, epoch = _parse_added_at(row[0])
            except sqlite3.Error:
                pass
        finally:
            conn.close()
    except sqlite3.Error as e:
        logger.warning('knowledge_health: chroma query failed: %s', e)

    # Combined drawer count (PRD §1.1): embeddings rows + per-wing snapshot dirs.
    drawer_count = embeddings_count + len(wing_dirs)

    # Ladder step 2 (PRD §1.2): newest per-wing snapshot-dir mtime.
    if epoch is None and wing_dirs:
        mtimes: list[float] = []
        for w in wing_dirs:
            try:
                mtimes.append(w.stat().st_mtime)
            except OSError:
                continue
        if mtimes:
            epoch = max(mtimes)
            last_added_iso = _iso(epoch)

    if epoch is None:
        return drawer_count, None, None, None
    age_hours = round(max(0.0, (now - epoch) / 3600.0), 1)
    return drawer_count, last_added_iso, age_hours, _classify_mining_warning(age_hours)


def _mempalace_section(
    *,
    palace: Path,
    db: Path,
    schema: str,
    db_size_mb: float,
    drawer_count: int,
    wing_count: int,
    last_added_iso: str | None,
    age_hours: float | None,
    warning: str | None,
) -> dict[str, Any]:
    """Assemble the mempalace response dict carrying BOTH the v2 keys and the v1
    aliases. PRD §1.4 ("all v1 keys remain present in v2") OUTRANKS the §3.A.4
    rename guidance (contract §1 beats implementation §3 — oracle-approved for
    Q-20260526T224527Z), so the ~50 existing v1 value-assertions and older
    Flutter clients keep working while the v2 contract is satisfied."""
    return {
        # v2 keys (PRD §1.4, §3.A.4).
        'schema_detected': schema,
        'db_path': str(db),
        'db_size_mb': db_size_mb,
        'drawer_count': drawer_count,
        'wing_count': wing_count,
        'last_added_iso': last_added_iso,
        'age_hours': age_hours,
        'warning': warning,
        # v1 keys retained as back-compat aliases (same values).
        'palace_path': str(palace),
        'total_drawers': drawer_count,
        'last_drawer_added_iso': last_added_iso,
        'last_mine_age_hours': age_hours,
        'mining_warning': warning,
    }


def _gather_mempalace(
    now: float | None = None, user_id: str | None = None
) -> dict[str, Any]:
    """Probe the MemPalace DB and report drawer count + freshness (PRD §3.A.4).

    Wires the auto-detect resolver (`_resolve_mempalace_db()`, PRD §1.1) into the
    health response and branches on the detected schema:

      - ``chroma``  → `SELECT COUNT(*) FROM embeddings` + per-wing snapshot-dir
                      scan; `last_added_iso` via the §1.2 fallback ladder.
      - ``legacy``  → the original `SELECT COUNT(*) FROM drawers` +
                      `_parse_added_at()` path.
      - ``unknown`` → drawer_count 0, db_size 0, a candidate-list warning.

    The returned dict carries the v2 keys AND the v1 aliases (see
    `_mempalace_section`).

    T-7v follow-up: when a per-user palace template is configured AND the caller
    is authenticated, the probe resolves THAT user's own per-user MemPalace
    volume (`_per_user_palace_path`) instead of the single process-level
    `OH_MEMPALACE_PALACE_PATH`. With no template set (single-tenant, today)
    `_per_user_palace_path` returns None and behavior is byte-for-byte
    unchanged."""
    now = now if now is not None else time.time()
    per_user_palace = _per_user_palace_path(user_id)
    if per_user_palace is not None:
        palace = per_user_palace
        db, schema = _resolve_mempalace_db(palace)
    else:
        palace = _mempalace_palace_path()
        db, schema = _resolve_mempalace_db()
    wing_dirs = _scan_wing_dirs(palace)
    wing_count = len(wing_dirs)

    if schema == 'unknown':
        # No usable DB on disk. List the candidate filenames the auto-detect
        # looks for (PRD §3.A.5). Keep the `very stale:` prefix for back-compat.
        candidates = ', '.join(MEMPALACE_DB_CANDIDATES)
        warning = (
            f'very stale: mempalace DB not found at {db} — '
            f'tried {candidates} under {palace}; '
            f'it refreshes automatically after your next session'
        )
        return _mempalace_section(
            palace=palace,
            db=db,
            schema=schema,
            db_size_mb=0.0,
            drawer_count=0,
            wing_count=wing_count,
            last_added_iso=None,
            age_hours=None,
            warning=warning,
        )

    db_size_mb = 0.0
    try:
        db_size_mb = round(db.stat().st_size / (1024 * 1024), 1)
    except OSError as e:
        logger.warning('knowledge_health: db stat failed: %s', e)

    if schema == 'chroma':
        drawer_count, last_added_iso, age_hours, warning = _probe_chroma(
            db, wing_dirs, now
        )
    else:  # schema == 'legacy'
        drawer_count, last_added_iso, age_hours, warning = _probe_legacy(
            db, palace, now
        )

    return _mempalace_section(
        palace=palace,
        db=db,
        schema=schema,
        db_size_mb=db_size_mb,
        drawer_count=drawer_count,
        wing_count=wing_count,
        last_added_iso=last_added_iso,
        age_hours=age_hours,
        warning=warning,
    )


# --------------------------------------------------------------------------- #
# Route                                                                       #
# --------------------------------------------------------------------------- #


@knowledge_health_router.get('')
async def knowledge_health(request: Request) -> dict[str, Any]:
    """Return reachability + freshness for Obsidian and MemPalace.

    Both `_gather_*` helpers do blocking filesystem + network + sqlite I/O;
    they run in a worker thread so the event loop stays responsive (same
    pattern G4's reload uses for its blocking `reconcile()` call).

    The response carries `schema_version` (PRD §1.4). Any UNEXPECTED error
    degrades to a 503 with a stable payload rather than a 500 (PRD §3.A.5,
    §8.9) — `HTTPException` (e.g. the 401 from `_require_user_id`) is re-raised
    so auth/validation status codes are preserved."""
    try:
        user_id = await _require_user_id(request)
        now = time.time()
        
        # Get the user's opt-ins to determine installed state
        user_opt_ins = await asyncio.to_thread(_get_user_opt_ins, user_id)
        
        obsidian, mempalace = await asyncio.gather(
            asyncio.to_thread(_gather_obsidian),
            asyncio.to_thread(_gather_mempalace, now=now, user_id=user_id),
        )
        
        # Add installed field to each section based on user's opt-ins
        obsidian['installed'] = 'obsidian' in user_opt_ins
        mempalace['installed'] = 'mempalace' in user_opt_ins
        
        return {
            'schema_version': KNOWLEDGE_HEALTH_RESPONSE_SCHEMA_VERSION,
            'obsidian': obsidian,
            'mempalace': mempalace,
            'checked_iso': _iso(now),
        }
    except HTTPException:
        raise
    except Exception as exc:  # noqa: BLE001 - intentional graceful degradation
        logger.warning('knowledge_health: degraded to 503: %s', exc)
        return JSONResponse(
            status_code=503,
            content={
                'schema_version': KNOWLEDGE_HEALTH_RESPONSE_SCHEMA_VERSION,
                'error': 'knowledge_health_unavailable',
                'detail': str(exc),
            },
        )

@knowledge_health_router.post('/mine-now')
async def mine_mempalace_now(request: Request) -> dict[str, Any]:
    """Trigger an immediate MemPalace mine for the calling user (PRD §1.4).

    User-scoped: the calling user's JWT is validated and their safe_id is
    extracted; only THAT user's MemPalace container is mined. The call always
    succeeds (HTTP 200) and returns a structured result (outcome + detail);
    a failed mine does NOT raise (per `mine_user_now` contract) but returns
    `outcome=mine_failed` with an error detail string.

    Isolation: user A's JWT can never mine user B's container.

    Returns 200 OK with:
      {
        "outcome": "mined" | "invalid_user" | "container_not_running" | "mine_failed" | "docker_unavailable",
        "user_safe_id": str | None,
        "container": str | None,
        "detail": str
      }

    Returns 401 Unauthorized if JWT is missing/invalid.
    """
    try:
        user_id = await _require_user_id(request)
        # Normalize colon-form (github:id) to dash-form (github-id) for safe_id
        user_safe_id = user_id.replace(':', '-') if ':' in user_id else user_id

        result = await asyncio.to_thread(mine_user_now, user_safe_id)

        return {
            'outcome': result.outcome.value,
            'user_safe_id': result.user_safe_id,
            'container': result.container,
            'detail': result.detail,
        }
    except HTTPException:
        raise
    except Exception as exc:  # noqa: BLE001 - intentional graceful degradation
        logger.warning('knowledge_health.mine_mempalace_now: error: %s', exc)
        return JSONResponse(
            status_code=503,
            content={
                'error': 'mine_now_unavailable',
                'detail': str(exc),
            },
        )
