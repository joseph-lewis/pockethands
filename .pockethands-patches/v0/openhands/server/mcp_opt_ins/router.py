"""FastAPI router for per-user MCP opt-ins (T-AP2-API1 / API2 / API3 / API4 /
API5 / API6, PRD §6.3 / §6.4 / §6.5 / §6.6).

Six endpoints, on two routers:

    POST   /api/users/me/mcp_opt_ins/{name}                   — toggle ON   (API1)
    DELETE /api/users/me/mcp_opt_ins/{name}                   — toggle OFF  (API2)
    POST   /api/users/me/mcp_opt_ins/dbmcp/projects           — add a DB    (API3)
    DELETE /api/users/me/mcp_opt_ins/dbmcp/projects/{name}    — remove a DB (API4)
    POST   /api/users/me/mcp_opt_ins/{name}/restore           — restore     (API5)
    GET    /api/admin/mcp_state.json                          — admin view  (API6)

The first five are mounted on `opt_ins_router` (`/api/users/me/mcp_opt_ins`);
the admin read-only state view is mounted on `admin_state_router`
(`/api/admin`) — both routers are exported and wired in `app.py`.

The DBMCP add-project flow mirrors PRD §6.4 + §4.4. DBMCP is the only category-B
MCP: its secret IS the connection string, so a DB project is one container per
user per project. `add_dbmcp_project` derives a `project_safe_id` from the
caller's friendly name, **test-connects to the database from a transient
`docker run --rm` container BEFORE any credential is written to disk** (PRD §6.4
"Test connection … server connects from container BEFORE saving creds"; §4.4
"if it can't connect … opt-in fails … creds are NOT stored"), and only on a
green probe writes the per-user `.env` secrets file (mode 0600), records the
project under `mcp_resources.dbmcp.projects`, and enqueues a
`provision_per_user_resource` job for the reconciler (T-AP2-RC3b spawns the
per-user-per-project container from that `.env`).

The DBMCP remove-project flow (`remove_dbmcp_project`, T-AP2-API4) is the
inverse and is **immediate — no 7-day archive** (PRD §4.4 "Cleanup on opt-out
(single project): Container stopped and removed. Secrets file deleted (NO 7-day
archive — credentials shouldn't linger)"). It drops the project from
`mcp_resources.dbmcp.projects` (settings is the reconciler's source of truth),
then stops + removes the per-project container (`docker rm -f`) and deletes the
per-project `.env` credential file, and finally enqueues a
`provision_per_user_resource` job so the reconciler runs a dbmcp convergence
pass (reclaims the freed port, sweeps any leftover). Removing a project that is
already gone is an idempotent no-op (`already_removed: true`).

The opt-IN flow mirrors PRD §6.3 steps 1–4:

  1. Validate the caller has < 10 concurrent opt-ins (rate limit).
  2. Append `{"name": name, "status": "provisioning"}` to
     `agent_settings.mcp_opt_ins`, save to the per-user settings JSON.
  3. Append the MCP's server entry to `agent_settings.mcp_config.servers`
     (`url` + per-user `X-User-Id` header), and an audit entry to
     `agent_settings.mcp_opt_in_history`.
  4. Enqueue a `provision_per_user_resource` job for the catalog reconciler
     (`opt_in_queue.enqueue_job`).

The opt-OUT flow mirrors PRD §6.5 step 2:

  1. Drop the MCP from `agent_settings.mcp_opt_ins` AND from
     `agent_settings.mcp_config.servers` (the agent stops being able to call
     it the moment its settings file is re-read).
  2. Stamp `opted_out_at` on the open `mcp_opt_in_history` entry — this anchors
     the 7-day restore window (T-AP2-API5).
  3. Enqueue an `archive_per_user_resource` job for the catalog reconciler. The
     handler reports the catalog's `isolation.cleanup_on_optout.strategy`
     (`archive_then_delete` / `hard_delete_immediate` / `sentinel_soft_delete`)
     so the caller knows which cleanup the reconciler will run; the reconciler
     itself re-reads the catalog and acts on that strategy (PRD §6.5 step 3).

The restore flow (`restore_opt_in`, T-AP2-API5) is the inverse of opt-out and
mirrors PRD §6.5 step 4 ("UI shows toggle OFF + a separate 'Restore' button
visible for 7 days"). It is allowed only while the most recent opt-out for the
MCP is younger than `RESTORE_WINDOW_DAYS` (the soft-delete grace period before
the reaper cron hard-deletes the archive). On a valid restore it re-adds the
MCP to `mcp_opt_ins` AND `mcp_config.servers`, **re-opens the
`mcp_opt_in_history` entry the opt-out closed** (it does NOT append a new row —
restoring an opt-out returns the journal to its pre-opt-out shape), and enqueues
a `provision_per_user_resource` job so the reconciler un-archives the per-user
resource. Restoring an MCP that is already opted in is an idempotent no-op
(`already_restored: true`); restoring one with no opt-out on record is a 409;
restoring past the window is a 410.

The admin state view (`admin_mcp_state`, T-AP2-API6) is the read-only HTTP
surface PRD §8 point 6 commissions for the Flutter admin section (PRD §6.6).
It is gated on an admin allowlist (`OH_ADMIN_USER_SAFE_IDS`, default
`joseph-lewis` — PRD §3.5 "you are the server admin"): a non-admin authenticated
caller gets a 403, an anonymous caller a 401. It scans every per-user settings
file once and reports, per catalog MCP, how many users have opted in (and which
`user_safe_id`s — counts/identity only, never a user's vault/palace contents,
PRD §6.6 "counts only, NOT his data"), plus the DBMCP project total and a
roll-up of per-user MCP disk usage summed from the `size_bytes` fields the
migration records under each user's `mcp_resources`.

Steps 5–7 of §6.3 / steps 3–5 of §6.5 (reconciler provisioning / archival,
websocket status event) belong to the reconciler / websocket layers, not this
handler.

Concurrency (PRD §8.4): the whole read-modify-write-enqueue runs under a
per-user `fcntl.flock` on `/data/openhands/.locks/<user_safe_id>.lock`, taken
BEFORE the settings file is read and released after the reconciler enqueue —
so a user double-tapping the toggle cannot race their own settings file.

Idempotency: opting into an MCP the caller has already opted into is a no-op
that returns `already_opted_in: true` — no settings mutation, no second
reconciler job. Symmetrically, opting OUT of an MCP the caller is not opted
into returns `already_opted_out: true` — no settings mutation, no archive job.

Security: `{name}` is validated against `NAME_RE` AND must resolve to a real
catalog entry (404 otherwise). The caller's identity is sanitised to a
`user_safe_id` (T-AP-E5 lesson — reject `.`, `..`, path separators; max 32
chars; leading char alphanumeric) before it is ever used as a filename, a
lock-file name, or an `X-User-Id` header value.
"""
from __future__ import annotations

import asyncio
import fcntl
import json
import logging
import os
import random
import re
import subprocess
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Iterator, Literal

import yaml
from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, ConfigDict

from openhands.app_server.agent_settings_part2 import (
    normalize_agent_settings,
    opt_ins_as_strings,
    upgrade_opt_ins_in_place,
)
from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.mcp_catalog.opt_in_queue import (
    JOB_ARCHIVE,
    JOB_PROVISION,
    enqueue_job,
)
from openhands.server.mcp_catalog import settings_paths

logger = logging.getLogger(__name__)

# ─── Constants ────────────────────────────────────────────────────────────────

# Catalog entry / MCP name: lowercase, matches mcp_catalog/router.py NAME_RE.
NAME_RE = re.compile(r'^[a-z][a-z0-9_-]{0,30}$')

# user_safe_id: leading char alphanumeric so the value can never collide with a
# CLI option; max 32 chars; no path separators. Mirrors windows_bridge/main.py
# `_USER_SAFE_ID_RE` (T-AP-E5 lesson).
_USER_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

# PRD §6.3 step 1 — concurrent-opt-in rate limit. Env-overridable via
# OH_MAX_OPT_INS so the cap can grow with the catalog without a code change:
# default-ON seeding now derives from the catalog (default_seed.py), so a
# catalog larger than this cap would otherwise make late default-seeds 429.
# Keep the default at 10; raise the env var if the catalog grows past ~8 globals
# (open question §11.3). A malformed/<=0 value falls back to the 10 default.
def _max_opt_ins_default() -> int:
    raw = os.environ.get('OH_MAX_OPT_INS')
    if raw is None:
        return 10
    try:
        val = int(raw.strip())
    except (ValueError, AttributeError):
        return 10
    return val if val > 0 else 10


MAX_OPT_INS = _max_opt_ins_default()

# Status a freshly-toggled MCP carries until the reconciler provisions it
# (T-AP2-RC2 `OptInStatus`). The reconciler flips it to `active` on success.
PROVISIONING_STATUS = 'provisioning'

# Default on-disk locations (env-overridable for tests + deploy tuning).
# The per-user settings-dir precedence (the 4-rung WRITE/READ resolver) now lives
# in `mcp_catalog.settings_paths` — the SINGLE source of truth shared with
# `background_reconciler._resolve_settings_dir`, so the WRITE path and the
# reconciler READ path can never drift apart again (PRD §3.2(b), AC-3 / the
# DEFECT-A class that 404'd every opt-in on prod). These names are thin aliases
# kept for back-compat with existing references + tests.
SETTINGS_DIR_ENV = settings_paths.SETTINGS_DIR_ENV
USERS_DIR_ENV = settings_paths.USERS_DIR_ENV
FILE_STORE_PATH_ENV = settings_paths.FILE_STORE_PATH_ENV
DEFAULT_SETTINGS_DIR = settings_paths.DEFAULT_SETTINGS_DIR
LOCKS_DIR_ENV = 'OH_USER_LOCKS_DIR'
DEFAULT_LOCKS_DIR = Path('/data/openhands/.locks')
CATALOG_DIR_ENV = 'OH_MCP_CATALOG_REPO_PATH'
# Mirrors openhands.server.mcp_catalog.reconciler.REPO_CATALOG_DEFAULT; kept as a
# literal to avoid importing the reconciler (and its docker-shelling deps) here.
DEFAULT_CATALOG_DIR = Path('/workspace/pockethands/mcp-catalog')

# Per-user microagents (rules) live under the OpenHands state dir, mirroring
# `agent_config_import/router.py::_user_microagents_dir` so a bundled rule lands
# in the SAME directory the agent loads its rules from. Env-overridable for tests
# + deploy tuning (T17 / PRD §5.3.1).
STATE_DIR_ENV = 'OPENHANDS_STATE_DIR'
DEFAULT_STATE_DIR = Path('/.openhands')

_SETTINGS_FILE_MODE = 0o600

# A bundled-rule stem is sanitised to this charset before it becomes part of the
# attached filename `mcp-<name>-<stem>.md`, so a catalog-controlled path can
# never inject path separators or traversal into the user's microagents dir.
_RULE_STEM_RE = re.compile(r'[^a-z0-9_-]+')

opt_ins_router = APIRouter(
    prefix='/api/users/me/mcp_opt_ins',
    tags=['mcp-opt-ins'],
)


# ─── Path resolution ──────────────────────────────────────────────────────────


def _settings_dir() -> Path:
    """Per-user settings dir, resolved by the shared 4-rung precedence.

    Delegates to `settings_paths.resolve_settings_dir` (PRD §3.2(b), AC-3) — the
    SINGLE definition also used by `background_reconciler._resolve_settings_dir`,
    so the opt-in WRITE/DELETE path and the reconciler READ path resolve the SAME
    dir. On prod OH_USER_SETTINGS_DIR is NOT forwarded into the container, so
    resolution falls through to rung 2 (``OPENHANDS_USERS_DIR``).
    """
    return settings_paths.resolve_settings_dir()


def _locks_dir() -> Path:
    return Path(os.environ.get(LOCKS_DIR_ENV, str(DEFAULT_LOCKS_DIR)))


def _catalog_dir() -> Path:
    return Path(os.environ.get(CATALOG_DIR_ENV, str(DEFAULT_CATALOG_DIR)))


def _content_safe_id(settings: dict[str, Any]) -> str | None:
    """Derive a user_safe_id from settings CONTENT, mirroring the reconciler.

    The production nested layout names each per-user dir with the raw colon-form
    identity (e.g. `github:42229769`), which is NOT a valid `user_safe_id` — the
    safe id lives inside the file. Mirrors
    `per_user_desired_state._detect_user_safe_id` (prefer content over the dir
    name) PLUS this module's `_sanitize_user_safe_id`, so a value read from a
    nested dir matches the sanitised id the endpoints compute from auth.
    """
    for key in ('user_id', 'user_safe_id', 'github_id'):
        v = settings.get(key)
        if isinstance(v, str) and v:
            safe = _sanitize_user_safe_id(v)
            if safe is not None:
                return safe
    return None


def _resolve_user_settings_path(
    settings_dir: Path,
    user_safe_id: str,
    *,
    for_write: bool,
    op: str = 'read',
    name: str | None = None,
) -> Path:
    """Resolve the on-disk per-user settings path, nested-layout-aware.

    Production stores per-user settings NESTED as
    `<settings_dir>/<colon-form-dir>/settings.json` (the dir name is the raw
    colon-form identity, NOT a safe id — the safe id is in the file content,
    PRD §1.5 / DEFECT A). Legacy / test fixtures use the FLAT layout
    `<settings_dir>/<user_safe_id>.json`. The reconciler READ path already
    handles both (`per_user_desired_state._load_settings_dir`); this mirrors
    its conventions so the WRITE/DELETE endpoints stop 404-ing on prod.

    Resolution order (return the path that already exists):
      1. NESTED by DIR NAME: a `<dir>/<child>/settings.json` whose child dir name,
         sanitised the same way the endpoints sanitise the caller identity,
         matches `user_safe_id`. This is the REAL prod case (PRD §1.5): the dir
         is named with the raw colon-form identity (`github:42229769`) and the
         file itself carries NO id key. Checked FIRST and WITHOUT reading any
         file — on prod (where settings.json carry no id key) this resolves every
         opt-in with ZERO JSON parses, avoiding an O(#users) read+parse per write
         (FOLLOW-UP AC-8 hardening #1). Mirrors the reconciler's
         `_detect_user_safe_id(..., fallback=dir name)`.
      2. NESTED by CONTENT: only when the cheap dir-name pass MISSED do we read +
         parse the nested files, matching a content-derived safe id
         (`user_id`/`user_safe_id`/`github_id`). This is the override that is
         "actually needed" for the legacy/edge shape where the dir name is NOT
         the colon-form identity but the file declares the id.
      3. FLAT: `<dir>/<user_safe_id>.json` (legacy / test layout).
      4. Neither exists: fall back to the FLAT path — preserving the call
         sites' historical behavior (they always used the flat path), so a
         truly-missing file still surfaces as the same 404 via `_read_settings`
         and no new file-creation semantics are introduced.

    Among matches the first in sorted order is used. Only child dirs that
    actually contain a `settings.json` are considered, so sibling per-user dirs
    that hold other state (e.g. `<id>/microagents/`) never collide.

    A single structured log line is emitted ONLY on a resolution MISS (no
    secrets, no file contents): user_safe_id, op, the mcp name if available, the
    resolution_mode, AND the resolved settings_dir + which env rung chose it (so
    a miss tells "user file absent" apart from "router pointed at the wrong dir").
    """
    # 1./2. Nested layout (prod). Build the candidate list once, then try the
    #       CHEAP dir-name match before reading any file — prod settings.json
    #       carry no id key, so this resolves with zero JSON parses. Only when the
    #       dir-name pass misses do we read+parse (the content-id override).
    if settings_dir.exists():
        nested_files = [
            child / 'settings.json'
            for child in sorted(settings_dir.glob('*'))
            if child.is_dir() and (child / 'settings.json').is_file()
        ]
        # (1) dir-name match — no I/O beyond the stat already done above.
        for nested in nested_files:
            if _sanitize_user_safe_id(nested.parent.name) == user_safe_id:
                return nested
        # (2) content match — parse only now that the cheap pass came up empty.
        for nested in nested_files:
            try:
                data = json.loads(nested.read_text())
            except (OSError, json.JSONDecodeError):
                continue
            if isinstance(data, dict) and _content_safe_id(data) == user_safe_id:
                return nested

    # 3. Flat layout — legacy / test fixtures.
    flat = settings_dir / f'{user_safe_id}.json'
    if flat.exists():
        return flat

    # 4. Miss — preserve the historical flat-path behavior; log it once with the
    #    resolved dir + env rung so a future miss is diagnosable from the log
    #    alone (user file genuinely absent vs. router resolving the wrong dir).
    _, dir_source = settings_paths.resolve_settings_dir_with_source()
    logger.warning(
        'mcp_opt_ins: settings resolution miss user_safe_id=%s mcp=%s op=%s '
        'resolution_mode=none settings_dir=%s settings_dir_source=%s',
        user_safe_id, name, op, settings_dir, dir_source,
    )
    return flat


def _sanitize_user_safe_id(user_id: str) -> str | None:
    """Sanitise a raw identity (e.g. `github:12345`) to a `user_safe_id`.

    `[^A-Za-z0-9-]` → `-`, truncated to 32 chars. Returns None if the result
    does not match `_USER_SAFE_ID_RE` (empty, leading non-alphanumeric, etc.) —
    the caller turns that into an HTTP 400 rather than touching disk.
    """
    if not isinstance(user_id, str) or not user_id:
        return None
    safe = re.sub(r'[^A-Za-z0-9-]', '-', user_id)[:32]
    if not _USER_SAFE_ID_RE.fullmatch(safe):
        return None
    return safe


# ─── flock + atomic settings write ────────────────────────────────────────────


@contextmanager
def _user_lock(user_safe_id: str) -> Iterator[None]:
    """Exclusive `fcntl.flock` on `<locks_dir>/<user_safe_id>.lock` (PRD §8.4).

    Held across the whole read-modify-write-enqueue so two simultaneous
    opt-in actions from the same user cannot race the settings file.
    """
    locks_dir = _locks_dir()
    locks_dir.mkdir(parents=True, exist_ok=True)
    lock_path = locks_dir / f'{user_safe_id}.lock'
    fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


def _atomic_write_settings(path: Path, data: dict[str, Any]) -> None:
    """Persist the settings dict via temp-file + `fsync` + atomic `os.replace`.

    Mode 0600 — the file holds `llm_api_key`. A crash mid-write leaves either
    the prior file or the fully-written new file (PRD §7.3 "atomically").
    """
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.parent / f'.{path.name}.{os.getpid()}.{random.randint(0, 1_000_000)}.tmp'
    try:
        fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY | os.O_EXCL, _SETTINGS_FILE_MODE)
        os.fchmod(fd, _SETTINGS_FILE_MODE)  # umask-proof
        with os.fdopen(fd, 'w') as fh:
            json.dump(data, fh, indent=2)
            fh.write('\n')
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
        dir_fd = os.open(str(path.parent), os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    finally:
        try:
            tmp.unlink()
        except FileNotFoundError:
            pass


# ─── Catalog lookup ───────────────────────────────────────────────────────────


def _load_catalog_entry(catalog_dir: Path, name: str) -> dict[str, Any] | None:
    """Return the raw catalog YAML dict whose `name` matches, else None.

    Files that fail to parse are skipped with a warning — one malformed YAML
    must not make every opt-in 404. Returns the first match (catalog names are
    unique by construction; the validator T-AP2-Y2 enforces that).
    """
    if not catalog_dir.exists():
        logger.warning('mcp_opt_ins: catalog_dir %s does not exist', catalog_dir)
        return None
    for path in sorted(list(catalog_dir.glob('*.yml')) + list(catalog_dir.glob('*.yaml'))):
        try:
            with path.open() as f:
                raw = yaml.safe_load(f)
        except (yaml.YAMLError, OSError) as exc:
            logger.warning(
                'mcp_opt_ins: skipping catalog file %s — %s: %s',
                path.name, type(exc).__name__, exc,
            )
            continue
        if isinstance(raw, dict) and raw.get('name') == name:
            return raw
    return None


def _render_template(value: Any, user_safe_id: str) -> Any:
    """Substitute `${user_safe_id}` in a catalog template string."""
    if isinstance(value, str):
        return value.replace('${user_safe_id}', user_safe_id)
    return value


def _server_entry(
    catalog_entry: dict[str, Any], name: str, user_safe_id: str
) -> dict[str, Any]:
    """Build the `mcp_config.servers[name]` entry the agent runtime consumes.

    URL is the in-cluster service address `http://oh-mcp-<name>:<port>` (PRD
    §6.3 step 3). Headers come from the catalog's
    `isolation.request_headers_template` (rendered), defaulting to a per-user
    `X-User-Id` header so isolation is enforced even for catalog entries that
    omit the template.
    """
    port = catalog_entry.get('port')
    url = f'http://oh-mcp-{name}:{port}' if isinstance(port, int) else f'http://oh-mcp-{name}'

    headers: dict[str, str] = {'X-User-Id': user_safe_id}
    isolation = catalog_entry.get('isolation')
    if isinstance(isolation, dict):
        template = isolation.get('request_headers_template')
        if isinstance(template, dict):
            headers = {
                str(k): str(_render_template(v, user_safe_id))
                for k, v in template.items()
            }
    return {'url': url, 'headers': headers}


def _cleanup_strategy(catalog_entry: dict[str, Any]) -> str | None:
    """Return `isolation.cleanup_on_optout.strategy` from a catalog entry.

    One of `archive_then_delete` / `hard_delete_immediate` /
    `sentinel_soft_delete` (PRD §5). None when the catalog entry declares no
    `cleanup_on_optout` block (e.g. a category-D stateless MCP) — the
    reconciler then treats opt-out as a settings-only change with no per-user
    resource to reclaim. Reported in the opt-out response so the caller (and
    its tests) can confirm which cleanup the reconciler will run.
    """
    isolation = catalog_entry.get('isolation')
    if isinstance(isolation, dict):
        cleanup = isolation.get('cleanup_on_optout')
        if isinstance(cleanup, dict):
            strategy = cleanup.get('strategy')
            if isinstance(strategy, str):
                return strategy
    return None


# ─── Bundled-rule lifecycle (T17, PRD §5.3.1 / §5.3.2) ────────────────────────


def _microagents_dir(user_safe_id: str) -> Path:
    """`${OPENHANDS_STATE_DIR}/users/<user_safe_id>/microagents` (PRD §5.3.2).

    The same per-user microagents directory `agent_config_import` writes imported
    rules into, so a bundled rule is loaded by the agent exactly like a user's
    own hand-written rule. `user_safe_id` is already sanitised by the caller.
    """
    state_dir = Path(os.environ.get(STATE_DIR_ENV, str(DEFAULT_STATE_DIR)))
    return state_dir / 'users' / user_safe_id / 'microagents'


def _bundled_rule_sources(catalog_entry: dict[str, Any]) -> list[Path]:
    """Resolve a catalog entry's `bundled_rules` list to readable source files.

    Each `bundled_rules` value is a path relative to the catalog repo root
    (e.g. `rules/sentinel.md`). Entries that escape the catalog dir (path
    traversal) or don't resolve to a real file are dropped with a warning — a
    bad catalog entry must never write outside the user's microagents dir or
    crash the opt-in. Returns the existing source paths in catalog order.
    """
    rules = catalog_entry.get('bundled_rules')
    if not isinstance(rules, list):
        return []
    catalog_dir = _catalog_dir().resolve()
    sources: list[Path] = []
    for rel in rules:
        if not isinstance(rel, str) or not rel.strip():
            continue
        candidate = (catalog_dir / rel).resolve()
        if not candidate.is_relative_to(catalog_dir):
            logger.warning(
                'mcp_opt_ins: bundled rule %r escapes catalog dir — skipping', rel
            )
            continue
        if not candidate.is_file():
            logger.warning(
                'mcp_opt_ins: bundled rule %r not found at %s — skipping',
                rel, candidate,
            )
            continue
        sources.append(candidate)
    return sources


def _attached_filename(name: str, source: Path) -> str:
    """Namespaced filename a bundled rule is attached as: `mcp-<name>-<stem>.md`.

    The MCP `name` is `NAME_RE`-validated; the source stem is lower-cased and
    stripped to `[a-z0-9_-]` so it can never inject a path separator. The
    `mcp-` prefix keeps a bundled rule from ever clobbering a user's own
    hand-written rule of the same stem (PRD §5.3.2 "namespace to avoid
    clobbering").
    """
    stem = _RULE_STEM_RE.sub('-', source.stem.lower()).strip('-') or 'rule'
    return f'mcp-{name}-{stem}.md'


def _attach_bundled_rules(
    user_safe_id: str, name: str, catalog_entry: dict[str, Any]
) -> list[str]:
    """Copy each bundled rule into the user's microagents dir; return filenames.

    PRD §5.3.1 (Opt-IN / restore) + §5.3.2:
      - Attach as `mcp-<name>-<stem>.md` (namespaced, never clobbers user rules).
      - Never-overwrite: if the target already exists (e.g. a user edited an
        attached rule, or this is a re-attach), keep the existing file — but
        STILL record its filename so a later detach is precise.
      - Best-effort: any per-rule failure is logged and skipped; the function
        NEVER raises, so a rule-attach failure can never fail the opt-in.

    Returns the list of attached filenames (to record on the opt-in entry).
    """
    attached: list[str] = []
    try:
        sources = _bundled_rule_sources(catalog_entry)
        if not sources:
            return attached
        target_dir = _microagents_dir(user_safe_id)
        target_dir.mkdir(parents=True, exist_ok=True)
        for source in sources:
            filename = _attached_filename(name, source)
            target = target_dir / filename
            try:
                if target.exists():
                    # Never-overwrite: preserve a user edit / prior attach.
                    logger.info(
                        'mcp_opt_ins: user=%s bundled rule %s already present '
                        '— keeping existing (no overwrite)',
                        user_safe_id, filename,
                    )
                else:
                    target.write_text(source.read_text(encoding='utf-8'),
                                      encoding='utf-8')
                if filename not in attached:
                    attached.append(filename)
            except OSError as exc:
                logger.warning(
                    'mcp_opt_ins: user=%s could not attach bundled rule %s '
                    '(%s) — skipping, opt-in continues',
                    user_safe_id, filename, exc,
                )
    except Exception as exc:  # noqa: BLE001 — attach is best-effort, never fatal
        logger.warning(
            'mcp_opt_ins: user=%s bundled-rule attach for mcp=%s failed '
            '(%s: %s) — opt-in continues',
            user_safe_id, name, type(exc).__name__, exc,
        )
    return attached


def _detach_bundled_rules(user_safe_id: str, filenames: list[Any]) -> list[str]:
    """Delete ONLY the recorded bundled-rule files from the microagents dir.

    PRD §5.3.2 ("detach is surgical"): removes exactly the files recorded on the
    opt-in entry's `bundled_rules` list — never a user's own microagent, never
    another MCP's bundled rule. A user-edited bundled rule is still removed (it
    was ours to manage) but the removal is logged. Best-effort: a delete failure
    is logged and never blocks the opt-out. Returns the filenames actually
    removed.
    """
    removed: list[str] = []
    if not filenames:
        return removed
    try:
        target_dir = _microagents_dir(user_safe_id)
        for filename in filenames:
            if not isinstance(filename, str) or not filename:
                continue
            # Defence-in-depth: only ever touch a flat filename inside the dir.
            target = target_dir / Path(filename).name
            try:
                target.unlink()
                removed.append(target.name)
            except FileNotFoundError:
                # Already gone (user deleted it, or a prior detach) — fine.
                removed.append(target.name)
            except OSError as exc:
                logger.warning(
                    'mcp_opt_ins: user=%s could not detach bundled rule %s (%s) '
                    '— skipping, opt-out continues',
                    user_safe_id, target.name, exc,
                )
    except Exception as exc:  # noqa: BLE001 — detach is best-effort, never fatal
        logger.warning(
            'mcp_opt_ins: user=%s bundled-rule detach failed (%s: %s) '
            '— opt-out continues',
            user_safe_id, type(exc).__name__, exc,
        )
    return removed


def _entry_bundled_rules(opt_ins: list[Any], name: str) -> list[str]:
    """Return the `bundled_rules` filenames recorded on `name`'s opt-in entry."""
    for entry in opt_ins:
        if isinstance(entry, dict) and entry.get('name') == name:
            rules = entry.get('bundled_rules')
            if isinstance(rules, list):
                return [r for r in rules if isinstance(r, str)]
    return []


# ─── Settings read ────────────────────────────────────────────────────────────


def _read_settings(path: Path) -> dict[str, Any]:
    """Read + JSON-parse a per-user settings file. Raises HTTPException on fault.

    Missing file → 404 (the caller has no settings file yet — Part 1 creates
    one on first sign-in). Corrupt / unreadable → 500.
    """
    if not path.exists():
        raise HTTPException(404, 'no settings file for this user')
    try:
        raw = path.read_text()
    except OSError as exc:
        logger.error('mcp_opt_ins: cannot read settings %s — %s', path, exc)
        raise HTTPException(500, 'settings file unreadable') from exc
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        logger.error('mcp_opt_ins: settings %s is not valid JSON — %s', path, exc)
        raise HTTPException(500, 'settings file corrupt') from exc
    if not isinstance(data, dict):
        raise HTTPException(500, 'settings file has an unexpected shape')
    return data


# ─── Auth ─────────────────────────────────────────────────────────────────────


async def _require_user_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    return user_id


# ─── The blocking opt-in body (runs in a worker thread) ───────────────────────


def _do_opt_in(
    user_safe_id: str, name: str, catalog_entry: dict[str, Any]
) -> dict[str, Any]:
    """Read-modify-write the settings file + enqueue the reconciler job.

    Synchronous + filesystem-heavy + flock-blocking — the endpoint offloads it
    to a thread so the asyncio event loop stays responsive.
    """
    settings_path = _resolve_user_settings_path(
        _settings_dir(), user_safe_id, for_write=True, op='write', name=name
    )

    with _user_lock(user_safe_id):
        settings = _read_settings(settings_path)
        normalize_agent_settings(settings)

        agent = settings.get('agent_settings')
        if not isinstance(agent, dict):
            raise HTTPException(409, 'settings file has no agent_settings block')

        opt_ins: list[Any] = agent['mcp_opt_ins']  # normalize_agent_settings → list
        current = opt_ins_as_strings(opt_ins)

        # Idempotent: already opted in → no mutation, no second job.
        if name in current:
            logger.info(
                'mcp_opt_ins: user=%s already opted into mcp=%s — no-op',
                user_safe_id, name,
            )
            return {
                'name': name,
                'status': _status_of(opt_ins, name),
                'already_opted_in': True,
                'opt_ins': current,
                'job_id': None,
            }

        # PRD §6.3 step 1 — concurrent-opt-in rate limit.
        if len(set(current)) >= MAX_OPT_INS:
            raise HTTPException(
                429,
                f'opt-in limit reached ({MAX_OPT_INS} concurrent MCPs)',
            )

        # PRD §5.3.1 — attach the bundled usage rule(s) in lock-step with the
        # opt-in toggle. Best-effort: a rule-attach failure never fails the
        # opt-in (the MCP still provisions). The attached filenames are recorded
        # on the opt-in entry so a later opt-out detaches exactly these files.
        attached = _attach_bundled_rules(user_safe_id, name, catalog_entry)

        # PRD §6.3 step 2 — append to mcp_opt_ins (object form, T-AP2-RC2).
        # `bundled_rules` is recorded ONLY when this MCP actually attached one
        # (PRD §5.3.2 "track exactly what was attached") — an MCP with no bundled
        # rule keeps the legacy `{name,status}` entry shape, and a missing key is
        # treated as "nothing to detach" by `_entry_bundled_rules`.
        upgrade_opt_ins_in_place(opt_ins)
        entry: dict[str, Any] = {'name': name, 'status': PROVISIONING_STATUS}
        if attached:
            entry['bundled_rules'] = attached
        opt_ins.append(entry)

        # PRD §6.3 step 3 — append the agent-facing server entry + history.
        mcp_config = agent.setdefault('mcp_config', {})
        if not isinstance(mcp_config, dict):
            mcp_config = agent['mcp_config'] = {}
        servers = mcp_config.setdefault('servers', {})
        if not isinstance(servers, dict):
            servers = mcp_config['servers'] = {}
        servers[name] = _server_entry(catalog_entry, name, user_safe_id)

        history = agent['mcp_opt_in_history']  # normalize_agent_settings → list
        history.append({
            'name': name,
            'opted_in_at': _utc_now(),
            'opted_out_at': None,
        })

        _atomic_write_settings(settings_path, settings)

        # PRD §6.3 step 4 — enqueue the reconciler job (still under the lock).
        job = enqueue_job(JOB_PROVISION, user_safe_id, name)

    logger.info(
        'mcp_opt_ins: user=%s opted into mcp=%s job=%s',
        user_safe_id, name, job['id'],
    )
    return {
        'name': name,
        'status': PROVISIONING_STATUS,
        'already_opted_in': False,
        'opt_ins': opt_ins_as_strings(opt_ins),
        'bundled_rules': attached,
        'job_id': job['id'],
    }


def _status_of(opt_ins: list[Any], name: str) -> str:
    """Current status string of the opt-in entry named `name` (for the
    idempotent-response path). Defaults to `active` for bare-string entries."""
    for entry in opt_ins:
        if isinstance(entry, dict) and entry.get('name') == name:
            status = entry.get('status')
            return status if isinstance(status, str) else 'active'
        if isinstance(entry, str) and entry == name:
            return 'active'
    return 'active'


def _utc_now() -> str:
    return datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


# ─── The blocking opt-out body (runs in a worker thread) ──────────────────────


def _close_history_entry(history: list[Any], name: str) -> None:
    """Stamp `opted_out_at` on the open `mcp_opt_in_history` entry for `name`.

    PRD §7.2: each toggle OFF sets `opted_out_at`. Walks newest-first and
    closes the first entry for this MCP that has no `opted_out_at` yet — that
    is the row the matching toggle ON created. If no open entry exists (e.g. a
    legacy opt-in that predates history tracking, or a manually-edited file), a
    synthetic already-closed entry is appended so the 7-day restore window
    (T-AP2-API5) still has an `opted_out_at` to anchor on.
    """
    now = _utc_now()
    for entry in reversed(history):
        if (
            isinstance(entry, dict)
            and entry.get('name') == name
            and entry.get('opted_out_at') is None
        ):
            entry['opted_out_at'] = now
            return
    history.append({'name': name, 'opted_in_at': now, 'opted_out_at': now})


def _do_opt_out(
    user_safe_id: str, name: str, catalog_entry: dict[str, Any]
) -> dict[str, Any]:
    """Read-modify-write the settings file + enqueue the archive job (PRD §6.5).

    Synchronous + filesystem-heavy + flock-blocking — the endpoint offloads it
    to a thread so the asyncio event loop stays responsive. The whole
    read-modify-write-enqueue runs under the same per-user `flock` as opt-in,
    so a user double-tapping ON then OFF cannot race their own settings file.
    """
    settings_path = _resolve_user_settings_path(
        _settings_dir(), user_safe_id, for_write=True, op='delete', name=name
    )
    strategy = _cleanup_strategy(catalog_entry)

    with _user_lock(user_safe_id):
        settings = _read_settings(settings_path)
        normalize_agent_settings(settings)

        agent = settings.get('agent_settings')
        if not isinstance(agent, dict):
            raise HTTPException(409, 'settings file has no agent_settings block')

        opt_ins: list[Any] = agent['mcp_opt_ins']  # normalize_agent_settings → list
        current = opt_ins_as_strings(opt_ins)

        # Idempotent: not opted in → no mutation, no archive job.
        if name not in current:
            logger.info(
                'mcp_opt_ins: user=%s not opted into mcp=%s — opt-out no-op',
                user_safe_id, name,
            )
            return {
                'name': name,
                'status': 'off',
                'already_opted_out': True,
                'opt_ins': current,
                'job_id': None,
                'cleanup_strategy': strategy,
            }

        # PRD §6.5 step 2 — drop the entry from mcp_opt_ins (canonicalize the
        # surviving entries to object form first, mirroring opt-in's upgrade).
        upgrade_opt_ins_in_place(opt_ins)
        # Capture the filenames THIS MCP attached BEFORE the entry is removed,
        # so detach is surgical (PRD §5.3.2 — only this MCP's recorded files).
        attached_to_detach = _entry_bundled_rules(opt_ins, name)
        opt_ins[:] = [
            entry for entry in opt_ins
            if not (isinstance(entry, dict) and entry.get('name') == name)
        ]

        # PRD §5.3.1 — detach the bundled rule(s) in lock-step with opt-out so
        # the agent stops being told to reach for a now-disabled tool. Surgical
        # (only this MCP's recorded files) + best-effort (never blocks opt-out).
        detached = _detach_bundled_rules(user_safe_id, attached_to_detach)

        # PRD §6.5 step 2 — drop the agent-facing server entry.
        mcp_config = agent.get('mcp_config')
        if isinstance(mcp_config, dict):
            servers = mcp_config.get('servers')
            if isinstance(servers, dict):
                servers.pop(name, None)

        # PRD §7.2 — close the open history entry for the restore window.
        _close_history_entry(agent['mcp_opt_in_history'], name)

        _atomic_write_settings(settings_path, settings)

        # PRD §6.5 step 2 — enqueue the archive job (still under the lock).
        job = enqueue_job(JOB_ARCHIVE, user_safe_id, name)

    logger.info(
        'mcp_opt_ins: user=%s opted out of mcp=%s strategy=%s job=%s',
        user_safe_id, name, strategy, job['id'],
    )
    return {
        'name': name,
        'status': 'off',
        'already_opted_out': False,
        'opt_ins': opt_ins_as_strings(opt_ins),
        'detached_rules': detached,
        'job_id': job['id'],
        'cleanup_strategy': strategy,
    }


# ─── Endpoints ────────────────────────────────────────────────────────────────


@opt_ins_router.post('/{name}')
async def opt_in(name: str, request: Request) -> dict[str, Any]:
    """Toggle the MCP `name` ON for the authenticated caller (PRD §6.3)."""
    user_id = await _require_user_id(request)
    user_safe_id = _sanitize_user_safe_id(user_id)
    if user_safe_id is None:
        raise HTTPException(400, 'caller identity cannot be made path-safe')

    if not NAME_RE.match(name):
        raise HTTPException(400, 'bad MCP name')

    catalog_entry = await asyncio.to_thread(
        _load_catalog_entry, _catalog_dir(), name
    )
    if catalog_entry is None:
        raise HTTPException(404, f'unknown MCP {name!r}')

    # _do_opt_in is filesystem-heavy + flock-blocking — keep it off the loop.
    return await asyncio.to_thread(_do_opt_in, user_safe_id, name, catalog_entry)


@opt_ins_router.delete('/{name}')
async def opt_out(name: str, request: Request) -> dict[str, Any]:
    """Toggle the MCP `name` OFF for the authenticated caller (PRD §6.5)."""
    user_id = await _require_user_id(request)
    user_safe_id = _sanitize_user_safe_id(user_id)
    if user_safe_id is None:
        raise HTTPException(400, 'caller identity cannot be made path-safe')

    if not NAME_RE.match(name):
        raise HTTPException(400, 'bad MCP name')

    catalog_entry = await asyncio.to_thread(
        _load_catalog_entry, _catalog_dir(), name
    )
    if catalog_entry is None:
        raise HTTPException(404, f'unknown MCP {name!r}')

    # _do_opt_out is filesystem-heavy + flock-blocking — keep it off the loop.
    return await asyncio.to_thread(_do_opt_out, user_safe_id, name, catalog_entry)


# ══════════════════════════════════════════════════════════════════════════════
# T-AP2-API3 — add a DBMCP database project (PRD §6.4 + §4.4)
# ══════════════════════════════════════════════════════════════════════════════

# DBMCP is the only category-B MCP. Per PRD §4.4 a DB project is a container
# per user per project; per §6.4 the project is added via a multi-step form
# whose creds are validated by a transient test-connect BEFORE they are stored.

# PRD §4.4 — "Concurrent project DBs limited to 10 per user".
MAX_DBMCP_PROJECTS = 10

# Image the transient connection-test container runs. Mirrors
# `per_user_category_b_actions.DEFAULT_DBMCP_IMAGE` (T-AP2-RC3b) — kept as a
# literal so this module need not import the reconciler (and its docker-shelling
# deps), same rationale as DEFAULT_CATALOG_DIR above. Env-overridable.
DBMCP_IMAGE_ENV = 'OH_DBMCP_IMAGE'
DEFAULT_DBMCP_IMAGE = 'pockethands-mcp-dbmcp:from-catalog'

# FileSecretsStore root the API writes per-user `.env` files under and the
# reconciler (T-AP2-RC3b) mounts via `--env-file`. PRD §4.4 path:
# `${secrets_root}/${user_safe_id}/dbmcp/${project_safe_id}.env`.
SECRETS_DIR_ENV = 'OH_USER_SECRETS_DIR'
DEFAULT_SECRETS_DIR = Path('/data/openhands/secrets')

# Overall budget for the transient test-connect container. PRD §4.4 caps the
# in-container DB connect at 30s; the extra margin covers docker run overhead.
_PROBE_TIMEOUT_SEC = 45

# Probe body run inside the transient container: open + immediately close a
# pyodbc connection. Exit 0 → reachable + creds good; non-zero → test failed.
_PROBE_SCRIPT = (
    'import os, sys\n'
    'try:\n'
    '    import pyodbc\n'
    "    pyodbc.connect(os.environ['DBMCP_PROBE_DSN'], timeout=30).close()\n"
    'except Exception as exc:\n'
    '    sys.stderr.write(str(exc))\n'
    '    sys.exit(1)\n'
)


class DbmcpProjectRequest(BaseModel):
    """The §6.4 add-database form body.

    `name` is the user-facing friendly name; the path-safe `project_safe_id`
    is derived from it. `auth_type` is recorded for the reconciler/UI; the DSN
    is built uniformly (UID/PWD) regardless — Windows-auth specifics are the
    container image's concern, not this handler's.
    """

    model_config = ConfigDict(extra='forbid')

    name: str
    host: str
    database: str
    username: str
    password: str
    auth_type: Literal['sql', 'windows'] = 'sql'


@dataclass
class _ProbeResult:
    """Outcome of the transient test-connect container."""

    ok: bool
    detail: str


# ─── DBMCP path / name / DSN helpers ──────────────────────────────────────────


def _secrets_dir() -> Path:
    return Path(os.environ.get(SECRETS_DIR_ENV, str(DEFAULT_SECRETS_DIR)))


def _dbmcp_secrets_path(user_safe_id: str, project_safe_id: str) -> Path:
    """`${secrets_root}/${user_safe_id}/dbmcp/${project_safe_id}.env` (PRD §4.4)."""
    return _secrets_dir() / user_safe_id / 'dbmcp' / f'{project_safe_id}.env'


def _dbmcp_container_name(user_safe_id: str, project_safe_id: str) -> str:
    """`oh-mcp-dbmcp-${user_safe_id}_${project_safe_id}` — INJECTIVE.

    Mirrors `per_user_category_b_actions._container_name` (T-AP2-RC3b): the
    user/project boundary is `_` (a char the safe-id regex can never produce),
    not `-`, so distinct (user, project) pairs always get distinct names even
    though both ids legitimately contain hyphens. Kept as a local literal to
    avoid importing the reconciler — same rationale as DEFAULT_CATALOG_DIR.
    """
    return f'oh-mcp-dbmcp-{user_safe_id}_{project_safe_id}'


def _derive_project_safe_id(friendly_name: str) -> str | None:
    """Derive a path-safe project id from the user's friendly name (PRD §6.4).

    `[^A-Za-z0-9-]` → `-`, truncated to 32 chars. Returns None when the result
    is not a valid safe id (empty, leading non-alphanumeric) — the caller turns
    that into a 400. The accepted shape is exactly `_USER_SAFE_ID_RE`, which is
    what T-AP2-RC3b's `SAFE_ID_RE` validates project ids against, so a derived
    id can never be rejected downstream by the reconciler.
    """
    safe = re.sub(r'[^A-Za-z0-9-]', '-', friendly_name.strip())[:32]
    return safe if _USER_SAFE_ID_RE.fullmatch(safe) else None


def _has_control_chars(value: str) -> bool:
    """True if `value` contains an ASCII control char (incl. newline / NUL).

    A credential field with a newline would break the `--env-file` line format
    (one `KEY=VALUE` per line) or the single-line ODBC DSN — reject up front.
    """
    return any(ord(c) < 0x20 or ord(c) == 0x7f for c in value)


def _odbc_escape(value: str) -> str:
    """Brace-quote an ODBC connection-string value, doubling embedded braces.

    Wrapping in `{}` lets the value safely contain `;`, `=`, spaces, etc.; a
    literal `}` inside is escaped as `}}` per the ODBC grammar.
    """
    return '{' + value.replace('}', '}}') + '}'


def _build_dbmcp_dsn(body: DbmcpProjectRequest) -> str:
    """Build the ODBC connection string the dbmcp container consumes.

    Targets the MS ODBC Driver 18 the dbmcp image ships (see
    `pockethands/mcp-catalog/builds/dbmcp/Dockerfile`). Every value is
    brace-escaped so a password containing `;` / `}` / spaces is safe.
    """
    return ';'.join([
        'DRIVER={ODBC Driver 18 for SQL Server}',
        f'SERVER={_odbc_escape(body.host)}',
        f'DATABASE={_odbc_escape(body.database)}',
        f'UID={_odbc_escape(body.username)}',
        f'PWD={_odbc_escape(body.password)}',
        'TrustServerCertificate=yes',
        'Connect Timeout=30',
    ])


def _dbmcp_env_file(
    body: DbmcpProjectRequest, project_safe_id: str, now: str, dsn: str
) -> str:
    """Render the per-project `.env` file the reconciler mounts via `--env-file`.

    Only `DBMCP_TARGETS` is a real env line (the catalog `dbmcp.yml`
    `env_passthrough`); the `#` lines are docker-`--env-file` comments for
    operators. The DSN is single-line — credential fields are newline-rejected.
    """
    return (
        '# DBMCP per-project credentials — managed by T-AP2-API3, do not hand-edit.\n'
        f'# project: {body.name} (safe id: {project_safe_id}, auth: {body.auth_type})\n'
        f'# added: {now}\n'
        f'DBMCP_TARGETS={dsn}\n'
    )


# ─── Transient test-connect container (DI seam for tests) ─────────────────────


def _probe_connection(dsn: str) -> _ProbeResult:
    """Test-connect to the candidate database from a transient container.

    PRD §6.4 / §4.4: the connection is validated BEFORE any credential is
    written to disk. The DSN is handed to a one-shot `docker run --rm`
    container that opens + closes a pyodbc connection. Exit 0 → creds good;
    any non-zero exit / timeout → the test failed and NOTHING is persisted.

    Tests replace this whole function via monkeypatch on the module attribute,
    so no unit test shells out to docker.
    """
    image = os.environ.get(DBMCP_IMAGE_ENV, DEFAULT_DBMCP_IMAGE)
    argv = [
        'docker', 'run', '--rm',
        '--env', f'DBMCP_PROBE_DSN={dsn}',
        image, 'python', '-c', _PROBE_SCRIPT,
    ]
    try:
        proc = subprocess.run(
            argv, capture_output=True, text=True,
            timeout=_PROBE_TIMEOUT_SEC, check=False,
        )
    except subprocess.TimeoutExpired:
        return _ProbeResult(
            False, f'connection test timed out after {_PROBE_TIMEOUT_SEC}s'
        )
    except (OSError, ValueError) as exc:
        return _ProbeResult(False, f'could not run connection test: {exc}')
    if proc.returncode == 0:
        return _ProbeResult(True, 'ok')
    detail = (proc.stderr or proc.stdout or '').strip()
    return _ProbeResult(False, detail[-300:] or 'connection refused')


# ─── Precondition checks + the blocking add body ─────────────────────────────


def _existing_dbmcp_projects(agent: dict[str, Any]) -> list[Any]:
    """Return `mcp_resources.dbmcp.projects` as a list (empty if absent/garbage)."""
    resources = agent.get('mcp_resources')
    if not isinstance(resources, dict):
        return []
    dbmcp = resources.get('dbmcp')
    if not isinstance(dbmcp, dict):
        return []
    projects = dbmcp.get('projects')
    return projects if isinstance(projects, list) else []


def _check_dbmcp_preconditions(settings: dict[str, Any], project_safe_id: str) -> None:
    """Reject (HTTPException) before persisting: missing dbmcp opt-in, duplicate
    project, or the per-user project ceiling. Called both pre-lock (fail fast,
    before the slow probe) and re-checked under the lock (TOCTOU guard)."""
    agent = settings.get('agent_settings')
    if not isinstance(agent, dict):
        raise HTTPException(409, 'settings file has no agent_settings block')

    opt_ins = agent.get('mcp_opt_ins')
    names = opt_ins_as_strings(opt_ins if isinstance(opt_ins, list) else [])
    if 'dbmcp' not in names:
        raise HTTPException(
            409, 'opt into the dbmcp MCP before adding a database project'
        )

    projects = _existing_dbmcp_projects(agent)
    existing_ids = {
        p.get('name') for p in projects if isinstance(p, dict)
    }
    if project_safe_id in existing_ids:
        raise HTTPException(
            409, f'a dbmcp project with safe id {project_safe_id!r} already exists'
        )
    if len(projects) >= MAX_DBMCP_PROJECTS:
        raise HTTPException(
            429, f'dbmcp project limit reached ({MAX_DBMCP_PROJECTS} per user)'
        )


def _do_add_dbmcp_project(
    user_safe_id: str, body: DbmcpProjectRequest
) -> dict[str, Any]:
    """Validate creds → on success persist secrets + record project + enqueue.

    Synchronous + filesystem-heavy + subprocess-blocking — the endpoint
    offloads it to a worker thread so the asyncio event loop stays responsive.

    Ordering matters for safety:
      1. Derive `project_safe_id`; reject control chars in any credential field.
      2. Pre-check (no lock): settings file exists, dbmcp opted in, no duplicate,
         under the ceiling — cheap rejects BEFORE the slow connection probe.
      3. Test-connect from a transient container. On failure → 400, nothing
         touched disk.
      4. Under the per-user `flock`: re-check (TOCTOU), write the `.env`
         secrets file (mode 0600) FIRST — T-AP2-RC3b refuses to launch a
         container whose `.env` is missing — then record the project in
         settings, then enqueue the reconciler job. If the settings write
         fails the orphaned `.env` is rolled back (credentials must not linger).
    """
    project_safe_id = _derive_project_safe_id(body.name)
    if project_safe_id is None:
        raise HTTPException(
            400, f'project name {body.name!r} cannot be made into a safe id'
        )

    for label, value in (
        ('host', body.host),
        ('database', body.database),
        ('username', body.username),
        ('password', body.password),
    ):
        if _has_control_chars(value):
            raise HTTPException(400, f'{label} contains control characters')

    settings_path = _resolve_user_settings_path(
        _settings_dir(), user_safe_id, for_write=True, op='write', name='dbmcp'
    )

    # Pre-check (no lock) — fail fast before the slow test-connect.
    pre = _read_settings(settings_path)
    normalize_agent_settings(pre)
    _check_dbmcp_preconditions(pre, project_safe_id)

    # PRD §6.4 / §4.4 — test-connect BEFORE any credential touches disk.
    dsn = _build_dbmcp_dsn(body)
    probe = _probe_connection(dsn)
    if not probe.ok:
        raise HTTPException(
            400, f'database connection test failed: {probe.detail}'
        )

    container = _dbmcp_container_name(user_safe_id, project_safe_id)
    secrets_path = _dbmcp_secrets_path(user_safe_id, project_safe_id)
    now = _utc_now()

    with _user_lock(user_safe_id):
        settings = _read_settings(settings_path)
        normalize_agent_settings(settings)
        _check_dbmcp_preconditions(settings, project_safe_id)  # TOCTOU re-check

        agent = settings['agent_settings']  # _check_dbmcp_preconditions → dict

        # Persist the verified credentials FIRST: T-AP2-RC3b lands a
        # SKIP_MISSING_SECRETS_FILE (no container) if the `.env` is absent
        # when the provision job is drained.
        _atomic_write_secret(
            secrets_path, _dbmcp_env_file(body, project_safe_id, now, dsn)
        )

        try:
            resources = agent['mcp_resources']  # normalize_agent_settings → dict
            dbmcp_res = resources.get('dbmcp')
            if not isinstance(dbmcp_res, dict):
                dbmcp_res = resources['dbmcp'] = {}
            projects = dbmcp_res.get('projects')
            if not isinstance(projects, list):
                projects = dbmcp_res['projects'] = []

            # `name` is the path-safe id (T-AP2-RC3b's desired-state builder
            # feeds `proj['name']` straight into its SAFE_ID_RE validator);
            # `friendly_name` carries the user-facing label. `port` is filled
            # by the reconciler once it allocates one.
            projects.append({
                'name': project_safe_id,
                'friendly_name': body.name,
                'host': body.host,
                'database': body.database,
                'auth_type': body.auth_type,
                'container': container,
                'port': None,
                'added_at': now,
            })
            _atomic_write_settings(settings_path, settings)
        except Exception:
            # Settings write failed — roll back the orphaned credential file.
            try:
                secrets_path.unlink()
            except OSError:
                pass
            raise

        # Enqueue the reconciler job (still under the lock). The job is keyed
        # on the `dbmcp` MCP, not the individual project — the reconciler
        # re-reads `mcp_resources.dbmcp.projects` and reconciles every project.
        job = enqueue_job(JOB_PROVISION, user_safe_id, 'dbmcp')

    logger.info(
        'mcp_opt_ins: user=%s added dbmcp project=%s container=%s job=%s',
        user_safe_id, project_safe_id, container, job['id'],
    )
    return {
        'name': body.name,
        'project_safe_id': project_safe_id,
        'container': container,
        'connection_ok': True,
        'secrets_path': str(secrets_path),
        'projects': [p['name'] for p in projects if isinstance(p, dict) and 'name' in p],
        'job_id': job['id'],
    }


def _atomic_write_secret(path: Path, text: str) -> None:
    """Persist a per-project `.env` via temp-file + `fsync` + atomic `os.replace`.

    Mode 0600 — the file holds a live SQL Server password (PRD §4.4 "Secrets
    file mode 0600"). The whole per-user secrets sub-tree is forced to 0700.

    `Path.mkdir(parents=True, mode=0o700)` only applies `mode` to the LEAF (it
    mimics `mkdir -p`, so intermediate parents inherit the default umask —
    typically 0755). Without the explicit chmod below, the per-user directory
    `${secrets_root}/${user_safe_id}` would land at 0755, letting any local
    user traverse it and enumerate which MCPs a user holds secrets for (T-MP-37
    audit). Tighten every component from the leaf up to — but not including —
    `secrets_root`; the `os.chmod` also repairs a component that pre-existed at
    a looser mode (the `exist_ok=True` path). The docker daemon reads the
    `--env-file` as root, so 0700 never breaks the per-user container mount.
    """
    secrets_root = _secrets_dir()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    for parent in (path.parent, *path.parent.parents):
        if secrets_root not in parent.parents:
            break  # reached secrets_root (or path is outside it) — stop
        os.chmod(parent, 0o700)
    tmp = path.parent / f'.{path.name}.{os.getpid()}.{random.randint(0, 1_000_000)}.tmp'
    try:
        fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY | os.O_EXCL, _SETTINGS_FILE_MODE)
        os.fchmod(fd, _SETTINGS_FILE_MODE)  # umask-proof
        with os.fdopen(fd, 'w') as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
        dir_fd = os.open(str(path.parent), os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    finally:
        try:
            tmp.unlink()
        except FileNotFoundError:
            pass


@opt_ins_router.post('/dbmcp/projects')
async def add_dbmcp_project(
    body: DbmcpProjectRequest, request: Request
) -> dict[str, Any]:
    """Add a DBMCP database project for the authenticated caller (PRD §6.4).

    Validates the caller's connection details by test-connecting from a
    transient container BEFORE persisting any credential, then records the
    project and enqueues the reconciler job that spawns its container.
    """
    user_id = await _require_user_id(request)
    user_safe_id = _sanitize_user_safe_id(user_id)
    if user_safe_id is None:
        raise HTTPException(400, 'caller identity cannot be made path-safe')

    # _do_add_dbmcp_project is filesystem-heavy + subprocess-blocking +
    # flock-blocking — keep it off the event loop.
    return await asyncio.to_thread(_do_add_dbmcp_project, user_safe_id, body)


# ══════════════════════════════════════════════════════════════════════════════
# T-AP2-API4 — remove a DBMCP database project (PRD §6.5 + §4.4)
# ══════════════════════════════════════════════════════════════════════════════

# PRD §4.4 — "Cleanup on opt-out (single project): Container stopped and
# removed. Secrets file deleted (NO 7-day archive — credentials shouldn't
# linger)." Removal is immediate; there is no archive grace period (that is
# the whole-MCP opt-out flow, T-AP2-API2). `docker rm -f` is given the same
# 60s budget the reconciler's `_remove_dbmcp_container` (T-AP2-RC3b) uses.
_CONTAINER_STOP_TIMEOUT_SEC = 60


@dataclass
class _ContainerStopResult:
    """Outcome of stopping + removing a per-project dbmcp container."""

    ok: bool
    detail: str


def _stop_dbmcp_container(container: str) -> _ContainerStopResult:
    """Stop and remove a per-user-per-project dbmcp container (`docker rm -f`).

    PRD §4.4 single-project opt-out is immediate: the container is stopped and
    removed, no archive. `docker rm -f` stops a running container and removes
    it in one call — mirroring the reconciler's `_remove_dbmcp_container`
    (T-AP2-RC3b). A non-zero exit / failure is REPORTED, not raised: the
    project has already been dropped from settings (the reconciler's source of
    truth) by the time this runs, so a stale container is reclaimed by the
    reconciler's next dbmcp convergence pass anyway — the caller logs a warning
    rather than failing the whole removal.

    Tests replace this whole function via monkeypatch on the module attribute,
    so no unit test shells out to docker.
    """
    argv = ['docker', 'rm', '-f', container]
    try:
        proc = subprocess.run(
            argv, capture_output=True, text=True,
            timeout=_CONTAINER_STOP_TIMEOUT_SEC, check=False,
        )
    except subprocess.TimeoutExpired:
        return _ContainerStopResult(
            False, f'docker rm -f timed out after {_CONTAINER_STOP_TIMEOUT_SEC}s'
        )
    except (OSError, ValueError) as exc:
        return _ContainerStopResult(False, f'could not run docker rm: {exc}')
    if proc.returncode == 0:
        return _ContainerStopResult(True, 'ok')
    detail = (proc.stderr or proc.stdout or '').strip()
    return _ContainerStopResult(
        False, detail[-300:] or f'docker rm -f exited rc={proc.returncode}'
    )


def _do_remove_dbmcp_project(
    user_safe_id: str, project_safe_id: str
) -> dict[str, Any]:
    """Remove one DBMCP project: drop it from settings, stop its container,
    delete its credential file. Immediate, no archive (PRD §6.5 + §4.4).

    Synchronous + filesystem-heavy + subprocess-blocking — the endpoint
    offloads it to a worker thread so the asyncio event loop stays responsive.

    Ordering for safety, all under the per-user `flock` (so a removal cannot
    race a concurrent add/remove of the same project for this user):
      1. Read settings; locate the project by its path-safe `name`. Absent →
         idempotent no-op (`already_removed: true`) — a double-tapped remove
         must not 404 or pile up reconciler work.
      2. Drop the project from `mcp_resources.dbmcp.projects` and persist the
         settings file FIRST — settings is the reconciler's source of truth,
         so once it is written the project is gone even if a cleanup step
         below fails (the reconciler reclaims any leftover container/port).
      3. Stop + remove the container (`docker rm -f`).
      4. Delete the per-project `.env` secrets file — credentials must not
         linger (PRD §4.4, "no archive").
      5. Enqueue a `provision_per_user_resource` job so the reconciler runs a
         dbmcp convergence pass (reclaims the freed port, sweeps leftovers).
    """
    settings_path = _resolve_user_settings_path(
        _settings_dir(), user_safe_id, for_write=True, op='delete', name='dbmcp'
    )

    with _user_lock(user_safe_id):
        settings = _read_settings(settings_path)
        normalize_agent_settings(settings)

        agent = settings.get('agent_settings')
        if not isinstance(agent, dict):
            raise HTTPException(409, 'settings file has no agent_settings block')

        projects = _existing_dbmcp_projects(agent)
        match = next(
            (
                p for p in projects
                if isinstance(p, dict) and p.get('name') == project_safe_id
            ),
            None,
        )

        # Idempotent: project already gone → no mutation, no docker, no job.
        if match is None:
            logger.info(
                'mcp_opt_ins: user=%s dbmcp project=%s already removed — no-op',
                user_safe_id, project_safe_id,
            )
            return {
                'name': project_safe_id,
                'removed': False,
                'already_removed': True,
                'container': None,
                'container_stopped': False,
                'secrets_deleted': False,
                'projects': [
                    p['name'] for p in projects
                    if isinstance(p, dict) and 'name' in p
                ],
                'job_id': None,
            }

        # The container name was recorded by T-AP2-API3; fall back to the
        # deterministic `_dbmcp_container_name` if the field is missing/garbage.
        container = match.get('container')
        if not isinstance(container, str) or not container:
            container = _dbmcp_container_name(user_safe_id, project_safe_id)
        secrets_path = _dbmcp_secrets_path(user_safe_id, project_safe_id)

        # PRD §6.5 step 2 — drop the project; settings is the source of truth.
        projects[:] = [
            p for p in projects
            if not (isinstance(p, dict) and p.get('name') == project_safe_id)
        ]
        _atomic_write_settings(settings_path, settings)

        # PRD §4.4 — immediate cleanup: stop the container, delete the creds.
        stop = _stop_dbmcp_container(container)
        if not stop.ok:
            logger.warning(
                'mcp_opt_ins: user=%s dbmcp project=%s container=%s — stop '
                'reported a problem: %s — reconciler will reclaim it',
                user_safe_id, project_safe_id, container, stop.detail,
            )

        secrets_deleted = False
        try:
            secrets_path.unlink()
            secrets_deleted = True
        except FileNotFoundError:
            pass
        except OSError as exc:
            logger.error(
                'mcp_opt_ins: user=%s dbmcp project=%s — could not delete '
                'secrets file %s: %s',
                user_safe_id, project_safe_id, secrets_path, exc,
            )

        # Enqueue a dbmcp convergence pass — reclaims the freed port (T-AP2-RC5)
        # and sweeps any container/`.env` a failed step above left behind.
        job = enqueue_job(JOB_PROVISION, user_safe_id, 'dbmcp')

    logger.info(
        'mcp_opt_ins: user=%s removed dbmcp project=%s container=%s '
        'stopped=%s secrets_deleted=%s job=%s',
        user_safe_id, project_safe_id, container, stop.ok,
        secrets_deleted, job['id'],
    )
    return {
        'name': project_safe_id,
        'removed': True,
        'already_removed': False,
        'container': container,
        'container_stopped': stop.ok,
        'secrets_deleted': secrets_deleted,
        'projects': [
            p['name'] for p in projects
            if isinstance(p, dict) and 'name' in p
        ],
        'job_id': job['id'],
    }


@opt_ins_router.delete('/dbmcp/projects/{name}')
async def remove_dbmcp_project(name: str, request: Request) -> dict[str, Any]:
    """Remove one DBMCP database project for the authenticated caller (API4).

    `name` is the project's path-safe id — the `name` field of the entries in
    the add-project response's `projects` list. Removal is immediate (PRD §4.4
    / §6.5): the project is dropped from settings, its container is stopped +
    removed, and its credential file is deleted — no 7-day archive. Removing a
    project that is already gone is an idempotent no-op.
    """
    user_id = await _require_user_id(request)
    user_safe_id = _sanitize_user_safe_id(user_id)
    if user_safe_id is None:
        raise HTTPException(400, 'caller identity cannot be made path-safe')

    # Same path-safe shape T-AP2-API3 derives project ids into — rejects `.`,
    # `..`, leading non-alphanumerics, anything >32 chars (T-AP-E5 lesson).
    if not _USER_SAFE_ID_RE.fullmatch(name):
        raise HTTPException(400, 'bad dbmcp project name')

    # _do_remove_dbmcp_project is filesystem-heavy + subprocess-blocking +
    # flock-blocking — keep it off the event loop.
    return await asyncio.to_thread(_do_remove_dbmcp_project, user_safe_id, name)


# ══════════════════════════════════════════════════════════════════════════════
# T-AP2-API5 — restore an opted-out MCP within the 7-day window (PRD §6.5)
# ══════════════════════════════════════════════════════════════════════════════

# PRD §6.5 step 4 — "UI shows toggle OFF + a separate 'Restore' button visible
# for 7 days." §7.2 — `mcp_opt_in_history` is the data that window reads.
# Restore is allowed only while the most recent opt-out for the MCP is younger
# than RESTORE_WINDOW_DAYS; past that the reaper cron (PRD §6.5 step 5) has
# hard-deleted the archive and there is nothing left to restore.
RESTORE_WINDOW_DAYS = 7


def _parse_utc_timestamp(value: Any) -> datetime | None:
    """Parse an ISO-8601 UTC timestamp string to an aware datetime, else None.

    Tolerates both the `...Z` suffix `_utc_now()` writes and the `+00:00`
    offset form; a naive timestamp is assumed to be UTC. Any unparseable or
    non-string value yields None — the caller turns that into an explicit
    refusal rather than silently treating a corrupt timestamp as in-window.
    """
    if not isinstance(value, str) or not value.strip():
        return None
    candidate = value.strip()
    if candidate.endswith('Z'):
        candidate = candidate[:-1] + '+00:00'
    try:
        parsed = datetime.fromisoformat(candidate)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed


def _latest_closed_history_entry(
    history: list[Any], name: str
) -> dict[str, Any] | None:
    """Return the newest `mcp_opt_in_history` entry for `name` an opt-out closed.

    "Closed" = has a non-null `opted_out_at`. Walks newest-first: a user who
    toggled the same MCP on/off several times has multiple closed rows; the
    most recent one anchors the restore window. Returns None when no closed
    entry for `name` exists (nothing was ever opted out).
    """
    for entry in reversed(history):
        if (
            isinstance(entry, dict)
            and entry.get('name') == name
            and entry.get('opted_out_at') is not None
        ):
            return entry
    return None


def _do_restore(
    user_safe_id: str, name: str, catalog_entry: dict[str, Any]
) -> dict[str, Any]:
    """Re-instate an opted-out MCP within the 7-day window (PRD §6.5, API5).

    Synchronous + filesystem-heavy + flock-blocking — the endpoint offloads it
    to a worker thread so the asyncio event loop stays responsive. The whole
    read-modify-write-enqueue runs under the same per-user `flock` as opt-in /
    opt-out, so a restore cannot race a concurrent toggle of the same MCP.

    Inverse of `_do_opt_out`: re-add the MCP to `mcp_opt_ins` (status
    `provisioning` — the reconciler still has to un-archive the resource before
    it is `active`) and to `mcp_config.servers`, re-open the history entry the
    opt-out closed, and enqueue a `provision_per_user_resource` job. Re-opening
    the existing history row rather than appending a new one returns the
    settings file to its exact pre-opt-out shape ("resulting state identical to
    pre-archive", T-AP2-API5 exit criterion).
    """
    settings_path = _resolve_user_settings_path(
        _settings_dir(), user_safe_id, for_write=True, op='write', name=name
    )

    with _user_lock(user_safe_id):
        settings = _read_settings(settings_path)
        normalize_agent_settings(settings)

        agent = settings.get('agent_settings')
        if not isinstance(agent, dict):
            raise HTTPException(409, 'settings file has no agent_settings block')

        opt_ins: list[Any] = agent['mcp_opt_ins']  # normalize → list
        current = opt_ins_as_strings(opt_ins)

        # Idempotent: already opted in → nothing to restore. A double-tapped
        # Restore button, or a restore racing an opt-in, is a no-op.
        if name in current:
            logger.info(
                'mcp_opt_ins: user=%s mcp=%s already opted in — restore no-op',
                user_safe_id, name,
            )
            return {
                'name': name,
                'status': _status_of(opt_ins, name),
                'restored': False,
                'already_restored': True,
                'opt_ins': current,
                'job_id': None,
            }

        # PRD §7.2 — the restore window is anchored on the history entry the
        # matching opt-out (T-AP2-API2) closed.
        history: list[Any] = agent['mcp_opt_in_history']  # normalize → list
        entry = _latest_closed_history_entry(history, name)
        if entry is None:
            raise HTTPException(
                409, f'no opted-out {name!r} on record to restore'
            )

        opted_out_at = _parse_utc_timestamp(entry.get('opted_out_at'))
        if opted_out_at is None:
            raise HTTPException(
                409,
                f'opt-out record for {name!r} has no valid opted_out_at '
                'timestamp to anchor the restore window',
            )
        age = datetime.now(timezone.utc) - opted_out_at
        if age > timedelta(days=RESTORE_WINDOW_DAYS):
            raise HTTPException(
                410,
                f'restore window expired — {name!r} was opted out more than '
                f'{RESTORE_WINDOW_DAYS} days ago',
            )

        # A restore is an opt-in — honour the same concurrent-opt-in ceiling
        # (PRD §6.3 step 1) so restore cannot bypass the rate limit.
        if len(set(current)) >= MAX_OPT_INS:
            raise HTTPException(
                429, f'opt-in limit reached ({MAX_OPT_INS} concurrent MCPs)'
            )

        # PRD §5.3.1 (restore) — re-attach the bundled rule(s) the matching
        # opt-out detached, in lock-step with the restore. Never-overwrite, so a
        # user edit made before the opt-out is preserved; best-effort.
        attached = _attach_bundled_rules(user_safe_id, name, catalog_entry)

        # Re-add the opt-in entry (object form, T-AP2-RC2). Status is
        # `provisioning`: the reconciler must still un-archive the per-user
        # resource before flipping it to `active`. `bundled_rules` is recorded
        # only when something was re-attached (mirrors `_do_opt_in`).
        upgrade_opt_ins_in_place(opt_ins)
        entry_obj: dict[str, Any] = {'name': name, 'status': PROVISIONING_STATUS}
        if attached:
            entry_obj['bundled_rules'] = attached
        opt_ins.append(entry_obj)

        # Re-add the agent-facing server entry — identical to what opt-in
        # builds, so the agent can call the MCP again the moment its settings
        # file is re-read.
        mcp_config = agent.setdefault('mcp_config', {})
        if not isinstance(mcp_config, dict):
            mcp_config = agent['mcp_config'] = {}
        servers = mcp_config.setdefault('servers', {})
        if not isinstance(servers, dict):
            servers = mcp_config['servers'] = {}
        servers[name] = _server_entry(catalog_entry, name, user_safe_id)

        # Re-open the closed history entry — undo the opt-out's `opted_out_at`
        # stamp rather than append a new row, so the restored state matches the
        # pre-opt-out state exactly (PRD §6.5 "Restores archived resources").
        entry['opted_out_at'] = None

        _atomic_write_settings(settings_path, settings)

        # Enqueue the reconciler job (still under the lock) — the reconciler
        # un-archives the per-user vault/palace/project on its next pass.
        job = enqueue_job(JOB_PROVISION, user_safe_id, name)

    logger.info(
        'mcp_opt_ins: user=%s restored mcp=%s job=%s',
        user_safe_id, name, job['id'],
    )
    return {
        'name': name,
        'status': PROVISIONING_STATUS,
        'restored': True,
        'already_restored': False,
        'opt_ins': opt_ins_as_strings(opt_ins),
        'bundled_rules': attached,
        'job_id': job['id'],
    }


@opt_ins_router.post('/{name}/restore')
async def restore_opt_in(name: str, request: Request) -> dict[str, Any]:
    """Restore an opted-out MCP for the authenticated caller (PRD §6.5, API5).

    Undoes a `DELETE /api/users/me/mcp_opt_ins/{name}` (T-AP2-API2) while the
    opt-out is younger than the 7-day soft-delete window: the MCP is re-added
    to the caller's settings, the history entry the opt-out closed is re-opened,
    and a reconciler job is enqueued to un-archive the per-user resource.
    Restoring an MCP that is already opted in is an idempotent no-op; restoring
    one with no opt-out on record is a 409; restoring past the window is a 410.
    """
    user_id = await _require_user_id(request)
    user_safe_id = _sanitize_user_safe_id(user_id)
    if user_safe_id is None:
        raise HTTPException(400, 'caller identity cannot be made path-safe')

    if not NAME_RE.match(name):
        raise HTTPException(400, 'bad MCP name')

    catalog_entry = await asyncio.to_thread(
        _load_catalog_entry, _catalog_dir(), name
    )
    if catalog_entry is None:
        raise HTTPException(404, f'unknown MCP {name!r}')

    # _do_restore is filesystem-heavy + flock-blocking — keep it off the loop.
    return await asyncio.to_thread(_do_restore, user_safe_id, name, catalog_entry)


# ══════════════════════════════════════════════════════════════════════════════
# T-AP2-API6 — admin read-only per-MCP state view (PRD §6.6 + §8 point 6)
# ══════════════════════════════════════════════════════════════════════════════

# PRD §8 point 6 — "Surface state via a read-only HTTP endpoint
# /admin/mcp_state.json for the Flutter admin view (§6.6)." PRD §6.6 shows the
# admin section: one row per MCP with the opted-in user count, the DBMCP
# project total, and a "Disk used by per-user MCP data" roll-up.
#
# Admin gating (PRD §3.5 — "You (joseph-lewis) are the server admin"): the
# allowlist is an env var so the deploy can widen it later without a code
# change; it defaults to joseph-lewis alone ("joseph-lewis only initially",
# T-AP2-API6 exit criterion). Values are matched against the caller's
# sanitised `user_safe_id`.
ADMIN_IDS_ENV = 'OH_ADMIN_USER_SAFE_IDS'
DEFAULT_ADMIN_IDS = 'joseph-lewis'

admin_state_router = APIRouter(
    prefix='/api/admin',
    tags=['mcp-admin'],
)


def _admin_user_safe_ids() -> set[str]:
    """Return the set of `user_safe_id`s allowed to read the admin state view.

    Parsed from `OH_ADMIN_USER_SAFE_IDS` (comma-separated), defaulting to
    `joseph-lewis`. Blank fields are dropped so a trailing comma is harmless.
    """
    raw = os.environ.get(ADMIN_IDS_ENV, DEFAULT_ADMIN_IDS)
    return {part.strip() for part in raw.split(',') if part.strip()}


def _load_catalog_entries(catalog_dir: Path) -> list[dict[str, Any]]:
    """Return every parseable catalog YAML dict that carries a string `name`.

    Mirrors `_load_catalog_entry`'s lenient parsing — a single malformed YAML
    is skipped with a warning rather than failing the whole admin view. A
    missing catalog dir yields an empty list (the view then reports only the
    MCPs users have actually opted into).
    """
    entries: list[dict[str, Any]] = []
    if not catalog_dir.exists():
        logger.warning('admin mcp_state: catalog_dir %s does not exist', catalog_dir)
        return entries
    for path in sorted(list(catalog_dir.glob('*.yml')) + list(catalog_dir.glob('*.yaml'))):
        try:
            with path.open() as f:
                raw = yaml.safe_load(f)
        except (yaml.YAMLError, OSError) as exc:
            logger.warning(
                'admin mcp_state: skipping catalog file %s — %s: %s',
                path.name, type(exc).__name__, exc,
            )
            continue
        if isinstance(raw, dict) and isinstance(raw.get('name'), str):
            entries.append(raw)
    return entries


def _sum_size_bytes(obj: Any) -> int:
    """Recursively sum every integer `size_bytes` value found under `obj`.

    PRD §7's `mcp_resources` schema records a `size_bytes` for the obsidian
    vault and the mempalace palace; PRD §6.6's admin meter is the roll-up of
    those. Walking recursively (rather than reading two fixed paths) keeps the
    meter correct if a future catalog entry adds its own `size_bytes`. Booleans
    are excluded (`bool` is an `int` subclass) and negatives are floored at 0
    so a corrupt field cannot push the total below zero.
    """
    total = 0
    if isinstance(obj, dict):
        for key, value in obj.items():
            if key == 'size_bytes' and isinstance(value, int) and not isinstance(value, bool):
                total += max(value, 0)
            else:
                total += _sum_size_bytes(value)
    elif isinstance(obj, list):
        for item in obj:
            total += _sum_size_bytes(item)
    return total


def _human_bytes(num: int) -> str:
    """Render a byte count as a human-readable string (PRD §6.6 "1.62 GB").

    Uses 1024-based units; bytes are shown whole, larger units to 2 decimals.
    """
    size = float(num)
    for unit in ('B', 'KB', 'MB', 'GB', 'TB'):
        if size < 1024 or unit == 'TB':
            return f'{int(size)} {unit}' if unit == 'B' else f'{size:.2f} {unit}'
        size /= 1024
    return f'{num} B'  # unreachable — the loop always returns


def _collect_mcp_state() -> dict[str, Any]:
    """Scan every per-user settings file and roll up the §6.6 admin state.

    Synchronous + filesystem-heavy — the endpoint offloads it to a worker
    thread so the asyncio event loop stays responsive. No per-user `flock` is
    taken: this is a read-only snapshot, and a settings file changing mid-scan
    only ever shifts a single user's row by one — an admin dashboard tolerates
    that, and taking 100 locks for a read would be far worse.

    For each catalog MCP it reports the opted-in `user_safe_id`s (counts +
    identity only — never a user's vault/palace data, PRD §6.6); the DBMCP row
    additionally carries the project total across all users. A settings file
    that is unreadable / not JSON / not a dict is skipped with a warning so one
    corrupt file cannot blank the whole dashboard.
    """
    catalog = _load_catalog_entries(_catalog_dir())
    # Seed the tally with every catalog MCP so an MCP nobody opted into still
    # shows a row at count 0 (PRD §6.6 mockup — "Marionette 0 users opted in").
    counts: dict[str, set[str]] = {
        entry['name']: set() for entry in catalog if isinstance(entry.get('name'), str)
    }

    total_users = 0
    dbmcp_projects = 0
    disk_usage_bytes = 0

    settings_dir = _settings_dir()
    if settings_dir.exists():
        for path in sorted(settings_dir.glob('*.json')):
            try:
                data = json.loads(path.read_text())
            except (OSError, json.JSONDecodeError) as exc:
                logger.warning(
                    'admin mcp_state: skipping settings file %s — %s: %s',
                    path.name, type(exc).__name__, exc,
                )
                continue
            if not isinstance(data, dict):
                logger.warning(
                    'admin mcp_state: skipping settings file %s — not a JSON object',
                    path.name,
                )
                continue

            total_users += 1
            # The settings filename stem is the user_safe_id (the opt-in
            # handlers above persist `<user_safe_id>.json`).
            user_safe_id = path.stem

            normalize_agent_settings(data)
            agent = data.get('agent_settings')
            if not isinstance(agent, dict):
                continue

            opt_ins = agent.get('mcp_opt_ins')
            for name in opt_ins_as_strings(opt_ins if isinstance(opt_ins, list) else []):
                # setdefault: a user opted into an MCP no longer in the catalog
                # still surfaces — the admin needs to see the orphan.
                counts.setdefault(name, set()).add(user_safe_id)

            dbmcp_projects += sum(
                1 for proj in _existing_dbmcp_projects(agent) if isinstance(proj, dict)
            )
            disk_usage_bytes += _sum_size_bytes(agent.get('mcp_resources'))

    mcps: dict[str, Any] = {}
    for name in sorted(counts):
        user_ids = sorted(counts[name])
        mcps[name] = {
            'users_opted_in': len(user_ids),
            'user_ids': user_ids,
        }
    # PRD §6.6 — the DBMCP row reads "N user(s), M projects".
    if 'dbmcp' in mcps:
        mcps['dbmcp']['total_projects'] = dbmcp_projects

    return {
        'generated_at': _utc_now(),
        'total_users': total_users,
        'mcps': mcps,
        'disk_usage_bytes': disk_usage_bytes,
        'disk_usage_human': _human_bytes(disk_usage_bytes),
    }


@admin_state_router.get('/mcp_state.json')
async def admin_mcp_state(request: Request) -> dict[str, Any]:
    """Admin read-only per-MCP state view (T-AP2-API6, PRD §6.6 + §8 point 6).

    Gated on the admin allowlist (`OH_ADMIN_USER_SAFE_IDS`, default
    `joseph-lewis`): an anonymous caller gets a 401, an authenticated
    non-admin caller a 403. The body reports `total_users`, a per-MCP
    `users_opted_in` count (with the opted-in `user_safe_id`s and, for DBMCP,
    the project total), and a per-user MCP disk-usage roll-up.
    """
    user_id = await _require_user_id(request)
    user_safe_id = _sanitize_user_safe_id(user_id)
    if user_safe_id is None:
        raise HTTPException(400, 'caller identity cannot be made path-safe')

    if user_safe_id not in _admin_user_safe_ids():
        raise HTTPException(403, 'admin access required')

    # _collect_mcp_state is filesystem-heavy — keep it off the event loop.
    return await asyncio.to_thread(_collect_mcp_state)
