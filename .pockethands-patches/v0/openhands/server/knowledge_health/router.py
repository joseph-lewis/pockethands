"""FastAPI router for the knowledge-health admin endpoint.

PocketHands Phase G — T-AP-G7.

Exposes one endpoint:

  GET /api/v1/admin/knowledge-health
    → 200 OK {"obsidian": {...}, "mempalace": {...}, "checked_iso": "..."}

Goal: a single endpoint that answers "am I in sync?" — the user (and future
Ralph runs) need an obvious way to notice when Obsidian or MemPalace go
stale (Mac was off, launchd job didn't fire, vault wasn't opened).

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
import socket
import sqlite3
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from fastapi import APIRouter, HTTPException, Request

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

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
DEFAULT_MEMPALACE_DB_PATH = (
    '/home/claude/openhands-mcp/mempalace-data/knowledge_graph.sqlite3'
)
DEFAULT_MEMPALACE_PALACE_PATH = '/home/claude/openhands-mcp/mempalace-data'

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


def _mempalace_db_path() -> Path:
    return Path(os.environ.get('OH_MEMPALACE_DB_PATH', DEFAULT_MEMPALACE_DB_PATH))


def _mempalace_palace_path() -> Path:
    return Path(
        os.environ.get('OH_MEMPALACE_PALACE_PATH', DEFAULT_MEMPALACE_PALACE_PATH)
    )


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


def _gather_obsidian() -> dict[str, Any]:
    vault = _vault_path()
    backup_dir = _backup_dir()
    url = _obsidian_health_url()

    section: dict[str, Any] = {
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
        f'check Mac launchd job'
    )


def _gather_mempalace(now: float | None = None) -> dict[str, Any]:
    db = _mempalace_db_path()
    palace = _mempalace_palace_path()
    now = now if now is not None else time.time()

    section: dict[str, Any] = {
        'palace_path': str(palace),
        'db_size_mb': 0.0,
        'total_drawers': 0,
        'last_drawer_added_iso': None,
        'last_mine_age_hours': None,
        'mining_warning': None,
    }

    if not db.is_file():
        section['mining_warning'] = (
            f'very stale: mempalace DB not found at {db} — '
            f'check Mac launchd job'
        )
        return section

    try:
        section['db_size_mb'] = round(db.stat().st_size / (1024 * 1024), 1)
    except OSError as e:
        logger.warning('knowledge_health: db stat failed: %s', e)

    try:
        conn = sqlite3.connect(f'file:{db}?mode=ro', uri=True, timeout=5.0)
        try:
            cur = conn.cursor()
            cur.execute('SELECT COUNT(*) FROM drawers')
            (total,) = cur.fetchone()
            section['total_drawers'] = int(total or 0)
            cur.execute('SELECT MAX(added_at) FROM drawers')
            (max_added,) = cur.fetchone()
        finally:
            conn.close()
    except sqlite3.Error as e:
        logger.warning('knowledge_health: mempalace query failed: %s', e)
        section['mining_warning'] = (
            f'very stale: mempalace DB unreadable ({e}) — '
            f'check Mac launchd job'
        )
        return section

    if max_added is None:
        section['mining_warning'] = (
            'very stale: mempalace has no drawers yet — check Mac launchd job'
        )
        return section

    iso_str, epoch = _parse_added_at(max_added)
    section['last_drawer_added_iso'] = iso_str
    if epoch is None:
        section['mining_warning'] = (
            'very stale: mempalace last_added unparseable — '
            'check Mac launchd job'
        )
        return section

    age_hours = max(0.0, (now - epoch) / 3600.0)
    section['last_mine_age_hours'] = round(age_hours, 1)
    section['mining_warning'] = _classify_mining_warning(age_hours)
    return section


# --------------------------------------------------------------------------- #
# Route                                                                       #
# --------------------------------------------------------------------------- #


@knowledge_health_router.get('')
async def knowledge_health(request: Request) -> dict[str, Any]:
    """Return reachability + freshness for Obsidian and MemPalace.

    Both `_gather_*` helpers do blocking filesystem + network + sqlite I/O;
    they run in a worker thread so the event loop stays responsive (same
    pattern G4's reload uses for its blocking `reconcile()` call)."""
    await _require_user_id(request)
    now = time.time()
    obsidian, mempalace = await asyncio.gather(
        asyncio.to_thread(_gather_obsidian),
        asyncio.to_thread(_gather_mempalace, now=now),
    )
    return {
        'obsidian': obsidian,
        'mempalace': mempalace,
        'checked_iso': _iso(now),
    }
