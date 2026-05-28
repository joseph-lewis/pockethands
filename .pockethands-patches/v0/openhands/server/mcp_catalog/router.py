"""FastAPI router for the MCP catalog admin endpoints.

PocketHands Phase G — T-AP-G4.

Exposes four endpoints under `/api/v1/admin/mcp-catalog`:

  - POST /reload                  — Run reconcile() against the repo's
                                    catalog dir, return the ReconcileReport
                                    JSON.
  - GET  /                        — Return current_status() (catalog ∪
                                    `docker ps`).
  - GET  /{name}/logs?tail=N      — Combine the most recent build log + the
                                    container's runtime `docker logs --tail N`.
  - GET  /{name}/build-status     — Last known build hash + log filename
                                    for one entry.

All four endpoints require a valid JWT; the catalog itself is GLOBAL to the
server (one set of MCPs serves every user — per-user isolation is enforced
at the MCP-call layer via each user's OpenHands settings).

Security note on DI: this module uses `get_user_auth(request)` from
`openhands.app_server.user_auth.user_auth`. The abstract `UserAuth` class
exposes `get_instance(...)` for typing only; the working factory is
`get_user_auth`. (See iter-003 guardrail entry.)
"""
from __future__ import annotations

import asyncio
import logging
import os
import re
import subprocess
from pathlib import Path
from typing import Any

from fastapi import APIRouter, HTTPException, Request

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

from .reconciler import (
    BUILD_LOGS_DIR,
    HASH_STATE_DIR,
    REPO_CATALOG_DEFAULT,
    current_status,
    reconcile,
)

logger = logging.getLogger(__name__)

NAME_RE = re.compile(r'^[a-z][a-z0-9_-]{0,30}$')

# Fields a non-admin catalog row is allowed to see. Everything else
# (image ref, host port, raw docker `{{.Status}}` string, internal error
# list, last-health timestamp) leaks infra internals and is admin-only.
# Whitelist (not blacklist) so any field added to the entry dict in future
# is private by default. (T-MP-4 / AC-CAT-3 / AC-CAT-4.)
_PUBLIC_ENTRY_FIELDS = ('name', 'description', 'disabled')

# Admin detection mirrors `mcp_opt_ins/router.py`'s admin allowlist so the
# catalog endpoint and the opt-in admin view agree on who is an admin: the
# caller's sanitised `user_safe_id` must be in `OH_ADMIN_USER_SAFE_IDS`
# (comma-separated, default `joseph-lewis`). The constants + sanitiser are
# REPLICATED here rather than imported because `mcp_opt_ins.router` pulls in
# `openhands.app_server.agent_settings_part2`, which is absent in catalog
# unit-test isolation (conftest only stubs `user_auth`). Keep these values in
# sync with mcp_opt_ins/router.py by name. (T-MP-5 / AC-CAT-3.)
_ADMIN_IDS_ENV = 'OH_ADMIN_USER_SAFE_IDS'
_DEFAULT_ADMIN_IDS = 'joseph-lewis'
_USER_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')


def _admin_user_safe_ids() -> set[str]:
    """Set of `user_safe_id`s allowed to see the full (admin) catalog payload.

    Parsed from `OH_ADMIN_USER_SAFE_IDS` (comma-separated, default
    `joseph-lewis`); blank fields are dropped so a trailing comma is harmless.
    Mirrors `mcp_opt_ins.router._admin_user_safe_ids`.
    """
    raw = os.environ.get(_ADMIN_IDS_ENV, _DEFAULT_ADMIN_IDS)
    return {part.strip() for part in raw.split(',') if part.strip()}


def _sanitize_user_safe_id(user_id: str) -> str | None:
    """Sanitise a raw identity (e.g. `github:12345`) to a `user_safe_id`.

    `[^A-Za-z0-9-]` → `-`, truncated to 32 chars; returns None if the result
    is not a valid `user_safe_id`. Mirrors `mcp_opt_ins.router`.
    """
    if not isinstance(user_id, str) or not user_id:
        return None
    safe = re.sub(r'[^A-Za-z0-9-]', '-', user_id)[:32]
    if not _USER_SAFE_ID_RE.fullmatch(safe):
        return None
    return safe


def _is_admin(user_id: str) -> bool:
    """True iff the caller's sanitised id is in the admin allowlist."""
    safe = _sanitize_user_safe_id(user_id)
    return safe is not None and safe in _admin_user_safe_ids()


def _status_label(raw_status: str, disabled: bool) -> str:
    """Map a raw docker ``{{.Status}}`` string to a curated, user-safe label.

    Returns one of ``active`` / ``inactive`` / ``restarting`` / ``disabled``.
    A disabled catalog entry always reports ``disabled`` regardless of what
    docker says (the admin turned it off). Otherwise the docker status prefix
    decides: ``Up ...`` → ``active`` ("Up 4 days (healthy)", "Up 5 minutes"),
    ``Restarting ...`` → ``restarting`` ("Restarting (1) 30 seconds ago"),
    everything else (Exited/Created/Paused/Dead/our synthetic "stopped"/empty)
    → ``inactive``. Pure function — no I/O, safe to unit-test in isolation.
    """
    if disabled:
        return 'disabled'
    s = (raw_status or '').strip().lower()
    if s.startswith('up'):
        return 'active'
    if s.startswith('restarting'):
        return 'restarting'
    return 'inactive'


def _strip_admin_fields(entry: dict[str, Any], *, is_admin: bool) -> dict[str, Any]:
    """Shape one ``current_status`` entry for the requesting user.

    Admins get the full payload plus a computed ``status_label``. Non-admins
    get only the public fields (name, description, disabled) plus
    ``status_label`` — the raw ``status`` string, ``image``, ``port``,
    ``errors`` and ``last_health`` are dropped (AC-CAT-3 / AC-CAT-4).

    The ``{'_catalog_errors': [...]}`` sentinel that ``current_status`` may
    append has no per-entry shape and leaks validator output, so it is
    admin-only; non-admins receive an empty dict (callers drop empties).
    Never mutates the input. (T-MP-4.)
    """
    if 'name' not in entry:
        # _catalog_errors sentinel or any other non-entry dict.
        return dict(entry) if is_admin else {}

    label = _status_label(
        entry.get('status', ''), bool(entry.get('disabled', False))
    )
    if is_admin:
        out = dict(entry)
        out['status_label'] = label
        return out
    public = {k: entry[k] for k in _PUBLIC_ENTRY_FIELDS if k in entry}
    public['status_label'] = label
    return public


catalog_router = APIRouter(
    prefix='/api/v1/admin/mcp-catalog',
    tags=['mcp-catalog'],
)


def _repo_catalog_dir() -> Path:
    """Resolve the catalog YAML directory from env (deploy-time override)."""
    return Path(
        os.environ.get(
            'OH_MCP_CATALOG_REPO_PATH',
            str(REPO_CATALOG_DEFAULT),
        )
    )


async def _require_user_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    return user_id


@catalog_router.post('/reload')
async def reload_catalog(request: Request) -> dict[str, Any]:
    """Reconcile the catalog with the running fleet. Returns ReconcileReport."""
    user_id = await _require_user_id(request)
    # reconcile() runs docker build + compose up; it can block for minutes.
    # Offload to a thread so the asyncio event loop stays responsive.
    report = await asyncio.to_thread(reconcile, repo_catalog_dir=_repo_catalog_dir())
    logger.info(
        'mcp_catalog reconcile user=%s valid=%d built=%d started=%d '
        'unchanged=%d failed=%d errors=%d',
        user_id,
        report.valid_entries,
        len(report.built),
        len(report.started),
        len(report.unchanged),
        len(report.build_failed),
        len(report.validation_errors) + len(report.runtime_errors),
    )
    return report.to_dict()


@catalog_router.get('')
async def list_catalog(request: Request) -> list[dict[str, Any]]:
    """Snapshot of catalog ∪ docker ps, shaped for the requesting user.

    Admins (caller's id in `OH_ADMIN_USER_SAFE_IDS`) get the full per-entry
    payload plus a curated `status_label`. Non-admins get only
    name/description/disabled + `status_label`; the raw docker status string,
    image, port, errors and last-health timestamp are stripped (AC-CAT-3 /
    AC-CAT-4). The `_catalog_errors` sentinel `current_status` may append
    becomes an empty dict for non-admins and is dropped. (T-MP-5.)
    """
    user_id = await _require_user_id(request)
    is_admin = _is_admin(user_id)
    # current_status() shells out to `docker ps`; offload to a thread so the
    # event loop is not blocked while docker responds.
    entries = await asyncio.to_thread(
        current_status, repo_catalog_dir=_repo_catalog_dir()
    )
    shaped = (_strip_admin_fields(e, is_admin=is_admin) for e in entries)
    return [e for e in shaped if e]


@catalog_router.get('/{name}/logs')
async def get_logs(
    name: str,
    request: Request,
    tail: int = 200,
) -> dict[str, Any]:
    """Combined build log + runtime docker logs for one catalog entry."""
    await _require_user_id(request)
    if not NAME_RE.match(name):
        raise HTTPException(400, 'bad name')
    if not 1 <= tail <= 10_000:
        raise HTTPException(400, 'tail must be 1..10000')

    build_log = ''
    runtime_returncode: int | None = None
    try:
        candidates = sorted(BUILD_LOGS_DIR.glob(f'{name}-*.log'))
        if candidates:
            body = candidates[-1].read_text(errors='replace')
            build_log = '\n'.join(body.splitlines()[-tail:])
    except OSError as e:
        logger.warning('mcp_catalog read build log %s: %s', name, e)
        build_log = f'<error reading build log: {e}>'

    runtime_log = ''
    try:
        proc = await asyncio.to_thread(
            subprocess.run,
            ['docker', 'logs', '--tail', str(tail), f'oh-mcp-{name}'],
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )
        runtime_log = (proc.stdout or '') + (proc.stderr or '')
        runtime_returncode = proc.returncode
    except (OSError, subprocess.TimeoutExpired) as e:
        logger.warning('mcp_catalog docker logs %s: %s', name, e)
        runtime_log = f'<error fetching runtime log: {e}>'

    return {
        'name': name,
        'build_log': build_log,
        'runtime_log': runtime_log,
        'runtime_returncode': runtime_returncode,
    }


@catalog_router.get('/{name}/build-status')
async def build_status(name: str, request: Request) -> dict[str, Any]:
    """Return last known build hash + most recent build-log filename."""
    await _require_user_id(request)
    if not NAME_RE.match(name):
        raise HTTPException(400, 'bad name')

    hash_file = HASH_STATE_DIR / f'{name}.sha256'
    last_hash: str | None = None
    try:
        if hash_file.exists():
            last_hash = hash_file.read_text().strip() or None
    except OSError as e:
        logger.warning('mcp_catalog read hash %s: %s', name, e)

    last_log: str | None = None
    try:
        candidates = sorted(BUILD_LOGS_DIR.glob(f'{name}-*.log'))
        if candidates:
            last_log = candidates[-1].name
    except OSError as e:
        logger.warning('mcp_catalog list build logs %s: %s', name, e)

    return {
        'name': name,
        'last_build_hash': last_hash,
        'last_build_log': last_log,
        'built_at_least_once': last_hash is not None,
    }


# --------------------------------------------------------------------------- #
# T-MP-38 — admin-only per-user reconciler status                             #
# --------------------------------------------------------------------------- #

reconciler_router = APIRouter(
    prefix='/api/v1/admin/reconciler',
    tags=['mcp-catalog'],
)


@reconciler_router.get('/status')
async def reconciler_status(request: Request) -> dict[str, Any]:
    """Return the last (up to 10) per-user reconciler tick summaries.

    ADMIN-ONLY (PRD §7.4 / T-MP-38): unlike the catalog `GET /` — which serves
    every authenticated user a field-stripped row — the reconciler internals
    (per-tick action counts, errors) are operator detail, so a non-admin caller
    gets 403. Anonymous callers still get 401 (via `_require_user_id`).

    The buffer is an in-memory ring fed by the background loop (dark unless
    `OH_PER_USER_RECONCILER_ENABLED=1`); it starts empty after a restart, so an
    empty `ticks` list means "no ticks recorded since this process started"
    (e.g. the reconciler is disabled), not an error. `ticks` is ordered oldest
    first — `ticks[-1]` is the most recent pass.
    """
    user_id = await _require_user_id(request)
    if not _is_admin(user_id):
        raise HTTPException(403, 'admin only')
    # Lazy import: keep this module's top-level import surface free of the
    # `background_reconciler` → `per_user_desired_state` →
    # `openhands.app_server.agent_settings_part2` chain (see the module
    # docstring note on why `mcp_opt_ins.router` is NOT imported here either).
    from .background_reconciler import reconciler_status_buffer

    ticks = reconciler_status_buffer().snapshot()
    return {'ticks': ticks, 'count': len(ticks)}
