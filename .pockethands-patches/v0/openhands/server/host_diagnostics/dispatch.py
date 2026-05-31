"""Host diagnostics — bounded set of commands the agent can run.

Commands are NOT parameterized by the caller (except `docker_logs_oh_mcp_<name>`
where <name> is sanitized via regex). All commands run with shell=False,
strict timeout, captured stdout+stderr.

If you want to add a command, edit this file and ship a new image. The
agent CANNOT add commands.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import time
from dataclasses import dataclass
from typing import Optional, Sequence

MCP_NAME_RE = re.compile(r'^[a-z][a-z0-9_-]{1,30}$')
TIMEOUT_SECONDS = 30
MAX_OUTPUT_BYTES = 16 * 1024


@dataclass
class DiagnosticResult:
    command_id: str
    exit_code: int
    stdout: str
    stderr: str
    duration_seconds: float
    truncated: bool


_STATIC: dict[str, Sequence[str]] = {
    'df_h': ('df', '-h'),
    'docker_ps': (
        'docker', 'ps', '--format',
        'table {{.Names}}\t{{.Status}}\t{{.Image}}',
    ),
    'oh_mcp_status': (
        'docker', 'compose', '-f',
        '/home/claude/openhands-mcp/generated/docker-compose.yml', 'ps',
    ),
    'uptime': ('uptime',),
    'memory': ('free', '-h'),
    'disk_usage': (
        'du', '-sh',
        '/home/claude/.openhands',
        '/home/claude/openhands-mcp',
    ),
    'journalctl_tail': (
        'journalctl', '--user', '-u', 'openhands-app',
        '-n', '200', '--no-pager',
    ),
}


def _run(cmd: Sequence[str], command_id: str) -> DiagnosticResult:
    start = time.time()
    try:
        p = subprocess.run(
            list(cmd),
            shell=False,
            capture_output=True,
            timeout=TIMEOUT_SECONDS,
            check=False,
            text=True,
        )
    except subprocess.TimeoutExpired:
        return DiagnosticResult(
            command_id=command_id,
            exit_code=124,
            stdout='',
            stderr='timeout',
            duration_seconds=TIMEOUT_SECONDS,
            truncated=False,
        )
    except FileNotFoundError as e:
        return DiagnosticResult(
            command_id=command_id,
            exit_code=127,
            stdout='',
            stderr=str(e),
            duration_seconds=time.time() - start,
            truncated=False,
        )
    stdout = p.stdout
    truncated = len(stdout.encode()) > MAX_OUTPUT_BYTES
    if truncated:
        stdout = stdout.encode()[:MAX_OUTPUT_BYTES].decode(
            errors='replace',
        ) + '\n[TRUNCATED]'
    return DiagnosticResult(
        command_id=command_id,
        exit_code=p.returncode,
        stdout=stdout,
        stderr=p.stderr,
        duration_seconds=time.time() - start,
        truncated=truncated,
    )


def _fcm_status(user_id: Optional[str] = None) -> DiagnosticResult:
    """In-process FCM wiring snapshot (Phase 8).

    Unlike the other diagnostics this one does NOT shell out — it introspects
    the live push subsystem in-process and reports:
      - ``fcm_enabled_env``: is ``POCKETHANDS_FCM_ENABLED`` truthy (default on)?
      - ``service_account_present`` / ``service_account_path``: did the
        configured Firebase service-account JSON load + validate?
      - ``fcm_enabled``: are real sends possible (service account loaded)?
      - ``is_registered`` / ``registered_via``: did the agent-state-change hook
        bind to a live OpenHands surface?
      - ``device_token_count``: device tokens registered for ``user_id`` (the
        JWT ``sub`` of the calling operator; ``None`` if not supplied).

    VISIBLE MISCONFIG (Sentinel f_58acd9): the boot path degrades a missing /
    invalid service-account JSON to a silent no-op so the server never crashes
    — but that is NOT a healthy state when FCM is *enabled*. When
    ``POCKETHANDS_FCM_ENABLED`` is on yet the service account did not load, this
    command reports ``status: MISCONFIGURED`` and a non-zero exit code so an
    enabled-but-dark deploy is obvious instead of looking "ok".

    Every push import is guarded so the host-diagnostics module loads (and this
    command never raises) even on a host where the push deps are absent.
    """
    start = time.time()
    report: dict[str, object] = {'command': 'fcm_status', 'user_id': user_id}

    enabled_raw = os.environ.get('POCKETHANDS_FCM_ENABLED', '1')
    fcm_enabled_env = enabled_raw.strip().lower() in ('1', 'true', 'yes', 'on')
    report['fcm_enabled_env'] = fcm_enabled_env

    service_account_present = False
    service_account_path: Optional[str] = None
    fcm_enabled = False
    sa_error: Optional[str] = None
    try:
        from openhands.server.push.config import (  # noqa: PLC0415
            ServiceAccountConfigError,
            get_push_config,
        )

        try:
            cfg = get_push_config()
            service_account_path = (
                str(cfg.service_account_path)
                if cfg.service_account_path
                else None
            )
            service_account_present = cfg.service_account is not None
            fcm_enabled = cfg.fcm_enabled
        except ServiceAccountConfigError as exc:
            # Env var IS set but points at a missing/invalid file.
            sa_error = str(exc)
            service_account_path = os.environ.get(
                'FIREBASE_SERVICE_ACCOUNT_JSON_PATH',
            )
    except Exception as exc:  # noqa: BLE001 — push deps may be absent on host
        sa_error = f'push config unavailable: {exc}'
    report['service_account_path'] = service_account_path
    report['service_account_present'] = service_account_present
    report['fcm_enabled'] = fcm_enabled
    if sa_error:
        report['service_account_error'] = sa_error

    try:
        from openhands.server.push import hooks  # noqa: PLC0415

        report['is_registered'] = hooks.is_registered()
        report['registered_via'] = hooks.registered_via()
    except Exception as exc:  # noqa: BLE001
        report['is_registered'] = None
        report['registered_via'] = None
        report['hooks_error'] = str(exc)

    token_count: Optional[int] = None
    if user_id:
        try:
            from sqlalchemy import func, select  # noqa: PLC0415

            from openhands.server.push.models import (  # noqa: PLC0415
                DeviceToken,
                init_db,
                make_engine,
                make_session_factory,
            )

            engine = make_engine()
            init_db(engine)
            factory = make_session_factory(engine)
            with factory() as session:
                token_count = session.scalar(
                    select(func.count())
                    .select_from(DeviceToken)
                    .where(DeviceToken.user_id == user_id)
                )
            engine.dispose()
        except Exception as exc:  # noqa: BLE001
            report['device_token_error'] = str(exc)
    report['device_token_count'] = token_count

    misconfigured = fcm_enabled_env and not service_account_present
    report['misconfigured'] = misconfigured
    if misconfigured:
        report['status'] = 'MISCONFIGURED'
        report['detail'] = (
            'POCKETHANDS_FCM_ENABLED is on but the Firebase service-account '
            'JSON is missing/invalid — pushes will silently no-op '
            '(enabled-but-dark). Set FIREBASE_SERVICE_ACCOUNT_JSON_PATH to a '
            'valid service-account file and rebuild.'
        )
    elif not fcm_enabled_env:
        report['status'] = 'disabled'
    else:
        report['status'] = 'ok'

    stdout = json.dumps(report, indent=2, sort_keys=True)
    stderr = str(report['detail']) if misconfigured else ''
    truncated = len(stdout.encode()) > MAX_OUTPUT_BYTES
    if truncated:
        stdout = stdout.encode()[:MAX_OUTPUT_BYTES].decode(
            errors='replace',
        ) + '\n[TRUNCATED]'
    return DiagnosticResult(
        command_id='fcm_status',
        exit_code=1 if misconfigured else 0,
        stdout=stdout,
        stderr=stderr,
        duration_seconds=time.time() - start,
        truncated=truncated,
    )


def run_diagnostic(
    command_id: str,
    *,
    user_id: Optional[str] = None,
) -> DiagnosticResult:
    """Top-level dispatch. command_id forms:
      - one of the keys in _STATIC
      - 'fcm_status' (in-process FCM wiring snapshot; uses ``user_id`` for the
        per-user device-token count)
      - 'docker_logs_oh_mcp_<name>' where <name> matches MCP_NAME_RE
    """
    if command_id in _STATIC:
        return _run(_STATIC[command_id], command_id)

    if command_id == 'fcm_status':
        return _fcm_status(user_id)

    prefix = 'docker_logs_oh_mcp_'
    if command_id.startswith(prefix):
        name = command_id[len(prefix):]
        if not MCP_NAME_RE.match(name):
            return DiagnosticResult(
                command_id=command_id,
                exit_code=2,
                stdout='',
                stderr=f'invalid MCP name: {name!r}',
                duration_seconds=0.0,
                truncated=False,
            )
        return _run(
            ('docker', 'logs', '--tail', '200', f'oh-mcp-{name}'),
            command_id,
        )

    allowed = list(_STATIC.keys()) + ['fcm_status', 'docker_logs_oh_mcp_<name>']
    return DiagnosticResult(
        command_id=command_id,
        exit_code=2,
        stdout='',
        stderr=f'unknown command: {command_id!r}. Allowed: {allowed}',
        duration_seconds=0.0,
        truncated=False,
    )


ALLOWED_COMMAND_IDS: tuple[str, ...] = tuple(_STATIC.keys()) + (
    'fcm_status',
    'docker_logs_oh_mcp_<name>',
)
