"""FastAPI router for per-user MCP opt-ins (T-AP2-API1, PRD §6.3).

T-AP2-API1 ships ONE endpoint:

    POST /api/users/me/mcp_opt_ins/{name}   — toggle an MCP ON for the caller

The server-side flow mirrors PRD §6.3 steps 1–4:

  1. Validate the caller has < 10 concurrent opt-ins (rate limit).
  2. Append `{"name": name, "status": "provisioning"}` to
     `agent_settings.mcp_opt_ins`, save to the per-user settings JSON.
  3. Append the MCP's server entry to `agent_settings.mcp_config.servers`
     (`url` + per-user `X-User-Id` header), and an audit entry to
     `agent_settings.mcp_opt_in_history`.
  4. Enqueue a `provision_per_user_resource` job for the catalog reconciler
     (`opt_in_queue.enqueue_job`).

Steps 5–7 (reconciler provisioning, websocket success event) belong to the
reconciler / websocket layers, not this handler.

Concurrency (PRD §8.4): the whole read-modify-write-enqueue runs under a
per-user `fcntl.flock` on `/data/openhands/.locks/<user_safe_id>.lock`, taken
BEFORE the settings file is read and released after the reconciler enqueue —
so a user double-tapping the toggle cannot race their own settings file.

Idempotency: opting into an MCP the caller has already opted into is a no-op
that returns `already_opted_in: true` — no settings mutation, no second
reconciler job.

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
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterator

import yaml
from fastapi import APIRouter, HTTPException, Request

from openhands.app_server.agent_settings_part2 import (
    normalize_agent_settings,
    opt_ins_as_strings,
    upgrade_opt_ins_in_place,
)
from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.mcp_catalog.opt_in_queue import JOB_PROVISION, enqueue_job

logger = logging.getLogger(__name__)

# ─── Constants ────────────────────────────────────────────────────────────────

# Catalog entry / MCP name: lowercase, matches mcp_catalog/router.py NAME_RE.
NAME_RE = re.compile(r'^[a-z][a-z0-9_-]{0,30}$')

# user_safe_id: leading char alphanumeric so the value can never collide with a
# CLI option; max 32 chars; no path separators. Mirrors windows_bridge/main.py
# `_USER_SAFE_ID_RE` (T-AP-E5 lesson).
_USER_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

# PRD §6.3 step 1 — concurrent-opt-in rate limit.
MAX_OPT_INS = 10

# Status a freshly-toggled MCP carries until the reconciler provisions it
# (T-AP2-RC2 `OptInStatus`). The reconciler flips it to `active` on success.
PROVISIONING_STATUS = 'provisioning'

# Default on-disk locations (env-overridable for tests + deploy tuning).
SETTINGS_DIR_ENV = 'OH_USER_SETTINGS_DIR'
DEFAULT_SETTINGS_DIR = Path('/data/openhands/settings')
LOCKS_DIR_ENV = 'OH_USER_LOCKS_DIR'
DEFAULT_LOCKS_DIR = Path('/data/openhands/.locks')
CATALOG_DIR_ENV = 'OH_MCP_CATALOG_REPO_PATH'
# Mirrors openhands.server.mcp_catalog.reconciler.REPO_CATALOG_DEFAULT; kept as a
# literal to avoid importing the reconciler (and its docker-shelling deps) here.
DEFAULT_CATALOG_DIR = Path('/workspace/pockethands/mcp-catalog')

_SETTINGS_FILE_MODE = 0o600

opt_ins_router = APIRouter(
    prefix='/api/users/me/mcp_opt_ins',
    tags=['mcp-opt-ins'],
)


# ─── Path resolution ──────────────────────────────────────────────────────────


def _settings_dir() -> Path:
    return Path(os.environ.get(SETTINGS_DIR_ENV, str(DEFAULT_SETTINGS_DIR)))


def _locks_dir() -> Path:
    return Path(os.environ.get(LOCKS_DIR_ENV, str(DEFAULT_LOCKS_DIR)))


def _catalog_dir() -> Path:
    return Path(os.environ.get(CATALOG_DIR_ENV, str(DEFAULT_CATALOG_DIR)))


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
    settings_path = _settings_dir() / f'{user_safe_id}.json'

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

        # PRD §6.3 step 2 — append to mcp_opt_ins (object form, T-AP2-RC2).
        upgrade_opt_ins_in_place(opt_ins)
        opt_ins.append({'name': name, 'status': PROVISIONING_STATUS})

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


# ─── Endpoint ─────────────────────────────────────────────────────────────────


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
