"""FastAPI router for host-diagnostics admin endpoints.

PocketHands Phase H — T-AP-H2.

Exposes two endpoints under ``/api/v1/admin/host-diagnostics``:

  - GET ""           — list the allowed command set (static command_ids +
                       the parameterized ``docker_logs_oh_mcp_<name>``
                       pattern with its name regex).
  - GET "/run"       — execute a single command via
                       ``host_diagnostics.dispatch.run_diagnostic`` and
                       return the structured ``DiagnosticResult`` as JSON.

Both endpoints require a valid ``UserAuth`` identity. The dispatcher itself
runs each command with ``shell=False``, a 30 s timeout, and a 16 KB stdout
cap (see ``dispatch.py``); the router only mediates auth + serialisation.

Security note on DI: this module uses ``get_user_auth(request)`` from
``openhands.app_server.user_auth.user_auth``. The abstract ``UserAuth``
class exposes ``get_instance(...)`` for typing only; the working factory
that resolves the configured ``user_auth_class`` is ``get_user_auth``.
(See guardrail entry [2026-05-20 06:58].)
"""
from __future__ import annotations

import asyncio
import logging
from typing import Any

from fastapi import APIRouter, HTTPException, Request

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

from .dispatch import MCP_NAME_RE, _STATIC, run_diagnostic

logger = logging.getLogger(__name__)

diagnostics_router = APIRouter(
    prefix='/api/v1/admin/host-diagnostics',
    tags=['diagnostics'],
)


async def _require_user_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    return user_id


@diagnostics_router.get('')
async def list_commands(request: Request) -> dict[str, Any]:
    """Return the static command ids plus the parameterized form spec."""
    await _require_user_id(request)
    return {
        'static_commands': list(_STATIC.keys()) + ['fcm_status'],
        'parameterized': {
            'docker_logs_oh_mcp_<name>': (
                f'name matches {MCP_NAME_RE.pattern}'
            ),
        },
    }


@diagnostics_router.get('/run')
async def run(request: Request, command: str) -> dict[str, Any]:
    """Dispatch ``command`` via ``run_diagnostic`` and return the result.

    The dispatcher shells out (``subprocess.run``) which is blocking; run it
    in a worker thread so the asyncio event loop stays responsive."""
    user_id = await _require_user_id(request)
    result = await asyncio.to_thread(run_diagnostic, command, user_id=user_id)
    logger.info(
        'host_diagnostics run user=%s command=%s exit_code=%d truncated=%s',
        user_id,
        result.command_id,
        result.exit_code,
        result.truncated,
    )
    return {
        'command_id': result.command_id,
        'exit_code': result.exit_code,
        'stdout': result.stdout,
        'stderr': result.stderr,
        'duration_seconds': result.duration_seconds,
        'truncated': result.truncated,
    }
