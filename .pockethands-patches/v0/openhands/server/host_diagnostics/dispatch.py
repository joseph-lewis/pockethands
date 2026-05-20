"""Host diagnostics — bounded set of commands the agent can run.

Commands are NOT parameterized by the caller (except `docker_logs_oh_mcp_<name>`
where <name> is sanitized via regex). All commands run with shell=False,
strict timeout, captured stdout+stderr.

If you want to add a command, edit this file and ship a new image. The
agent CANNOT add commands.
"""
from __future__ import annotations

import re
import subprocess
import time
from dataclasses import dataclass
from typing import Sequence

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


def run_diagnostic(command_id: str) -> DiagnosticResult:
    """Top-level dispatch. command_id forms:
      - one of the keys in _STATIC
      - 'docker_logs_oh_mcp_<name>' where <name> matches MCP_NAME_RE
    """
    if command_id in _STATIC:
        return _run(_STATIC[command_id], command_id)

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

    allowed = list(_STATIC.keys()) + ['docker_logs_oh_mcp_<name>']
    return DiagnosticResult(
        command_id=command_id,
        exit_code=2,
        stdout='',
        stderr=f'unknown command: {command_id!r}. Allowed: {allowed}',
        duration_seconds=0.0,
        truncated=False,
    )


ALLOWED_COMMAND_IDS: tuple[str, ...] = tuple(_STATIC.keys()) + (
    'docker_logs_oh_mcp_<name>',
)
