"""Unit tests for host_diagnostics.dispatch (PRD §11 T-AP-H1).

Covers:
- Each of the 7 static commands resolves and returns a DiagnosticResult
  (exit code >=0 / >=2 depending on host capability; non-empty stdout
  not asserted because CI hosts may lack the underlying tool — but
  the dispatcher must not raise).
- Unknown command_id → exit_code=2 with helpful stderr.
- Path-traversal MCP name rejected (`../etc/passwd`).
- Valid `docker_logs_oh_mcp_sentinel` returns a result.
- Timeout → exit_code=124 (uses sleep via custom static patch).
- Output > 16KB → truncated=True (covered via a custom command via patch).
- `_run` handles FileNotFoundError when the underlying binary is missing.
- Regex MCP_NAME_RE accepts standard names and rejects malformed ones.
"""
from __future__ import annotations

import json
from unittest.mock import patch

import pytest

from openhands.server.host_diagnostics import dispatch
from openhands.server.host_diagnostics.dispatch import (
    DiagnosticResult,
    MAX_OUTPUT_BYTES,
    MCP_NAME_RE,
    _STATIC,
    run_diagnostic,
)


STATIC_IDS = (
    'df_h', 'docker_ps', 'oh_mcp_status', 'uptime',
    'memory', 'disk_usage', 'journalctl_tail',
)


# ---- 1. happy-path: each static command dispatches without raising. ----

@pytest.mark.parametrize('command_id', STATIC_IDS)
def test_static_command_dispatch(command_id: str) -> None:
    result = run_diagnostic(command_id)
    assert isinstance(result, DiagnosticResult)
    assert result.command_id == command_id
    # exit_code 0 on success; non-zero if tool missing or fails.
    # The dispatcher MUST NOT raise — verify by reaching here.
    assert isinstance(result.exit_code, int)
    assert isinstance(result.stdout, str)
    assert isinstance(result.stderr, str)
    assert isinstance(result.duration_seconds, float)
    assert isinstance(result.truncated, bool)


# ---- 2. unknown command_id ----

def test_unknown_command_id_returns_2() -> None:
    result = run_diagnostic('not_a_real_command')
    assert result.exit_code == 2
    assert result.command_id == 'not_a_real_command'
    assert 'unknown command' in result.stderr
    assert 'df_h' in result.stderr
    assert 'docker_logs_oh_mcp_<name>' in result.stderr
    assert result.stdout == ''
    assert result.truncated is False


# ---- 3. path traversal rejected ----

def test_docker_logs_path_traversal_rejected() -> None:
    result = run_diagnostic('docker_logs_oh_mcp_../etc/passwd')
    assert result.exit_code == 2
    assert 'invalid MCP name' in result.stderr
    assert result.stdout == ''


@pytest.mark.parametrize('bad_name', [
    'docker_logs_oh_mcp_../etc/passwd',
    'docker_logs_oh_mcp_UPPER',
    'docker_logs_oh_mcp_',
    'docker_logs_oh_mcp_$(rm -rf /)',
    'docker_logs_oh_mcp_a;b',
    'docker_logs_oh_mcp_' + 'x' * 50,
])
def test_docker_logs_bad_names_rejected(bad_name: str) -> None:
    result = run_diagnostic(bad_name)
    assert result.exit_code == 2
    assert 'invalid MCP name' in result.stderr


# ---- 4. valid docker_logs_oh_mcp_<name> ----

def test_docker_logs_valid_name_dispatches() -> None:
    result = run_diagnostic('docker_logs_oh_mcp_sentinel')
    assert isinstance(result, DiagnosticResult)
    assert result.command_id == 'docker_logs_oh_mcp_sentinel'
    # Container may not exist on test host — exit_code is whatever
    # docker returns. The dispatcher must not raise.
    assert isinstance(result.exit_code, int)


# ---- 5. timeout ----

def test_timeout_returns_124(monkeypatch: pytest.MonkeyPatch) -> None:
    # Override _STATIC with a fast-timeout command via a sleep-binary.
    monkeypatch.setitem(
        _STATIC, 'df_h', ('sleep', '10'),
    )
    monkeypatch.setattr(dispatch, 'TIMEOUT_SECONDS', 1)

    # Re-invoke; subprocess.run will raise TimeoutExpired and dispatch
    # returns exit_code=124.
    result = run_diagnostic('df_h')
    assert result.exit_code == 124
    assert result.stderr == 'timeout'
    assert result.command_id == 'df_h'


# ---- 6. output truncation ----

def test_output_truncated_above_16kb(monkeypatch: pytest.MonkeyPatch) -> None:
    big_payload = 'x' * (MAX_OUTPUT_BYTES + 1024)
    monkeypatch.setitem(
        _STATIC, 'df_h',
        ('python3', '-c', f'import sys; sys.stdout.write({big_payload!r})'),
    )
    result = run_diagnostic('df_h')
    assert result.truncated is True
    assert result.stdout.endswith('[TRUNCATED]')
    # Body capped — encoded length is <= MAX_OUTPUT_BYTES plus the marker.
    body = result.stdout.rsplit('\n[TRUNCATED]', 1)[0]
    assert len(body.encode()) <= MAX_OUTPUT_BYTES


def test_short_output_not_truncated(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setitem(
        _STATIC, 'df_h',
        ('python3', '-c', "import sys; sys.stdout.write('hi')"),
    )
    result = run_diagnostic('df_h')
    assert result.truncated is False
    assert result.stdout == 'hi'


# ---- 7. FileNotFoundError when binary missing ----

def test_missing_binary_returns_127(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setitem(
        _STATIC, 'df_h', ('this-binary-does-not-exist-xyz',),
    )
    result = run_diagnostic('df_h')
    assert result.exit_code == 127
    assert result.stdout == ''


# ---- 8. MCP_NAME_RE regex shape ----

@pytest.mark.parametrize('good', [
    'sentinel', 'mempalace', 'obsidian', 'playwright', 'dbmcp',
    'foo_bar', 'foo-bar', 'a1', 'abc-123_def',
])
def test_mcp_name_re_accepts_good_names(good: str) -> None:
    assert MCP_NAME_RE.match(good) is not None


@pytest.mark.parametrize('bad', [
    '', '1starts-with-digit', 'UPPER', 'has space', 'has/slash',
    'has;semi', '..', '../etc', 'x' * 50,
])
def test_mcp_name_re_rejects_bad_names(bad: str) -> None:
    assert MCP_NAME_RE.match(bad) is None


# ---- 9. dispatcher uses shell=False (security smoke) ----

def test_dispatch_does_not_use_shell(monkeypatch: pytest.MonkeyPatch) -> None:
    """Regression guard: dispatch must always pass shell=False to subprocess.run.

    A shell=True call with attacker-controlled argv segments would be a
    command-injection surface — and the PRD bans it explicitly. We patch
    subprocess.run to record what dispatch passes.
    """
    captured: dict[str, object] = {}

    def fake_run(*args, **kwargs):  # type: ignore[no-untyped-def]
        captured['args'] = args
        captured['kwargs'] = kwargs

        class _P:
            returncode = 0
            stdout = ''
            stderr = ''
        return _P()

    monkeypatch.setattr(dispatch.subprocess, 'run', fake_run)
    run_diagnostic('df_h')
    assert captured['kwargs'].get('shell') is False  # type: ignore[union-attr]
    assert captured['kwargs'].get('capture_output') is True  # type: ignore[union-attr]
    assert captured['kwargs'].get('text') is True  # type: ignore[union-attr]
    assert captured['kwargs'].get('check') is False  # type: ignore[union-attr]
    assert captured['kwargs'].get('timeout') == dispatch.TIMEOUT_SECONDS  # type: ignore[union-attr]


# ---- 9b. fcm_status command (Phase 8) ----

def test_fcm_status_dispatches_with_json(monkeypatch: pytest.MonkeyPatch) -> None:
    """`fcm_status` returns a DiagnosticResult whose stdout is a JSON report.

    It must NOT raise even when the push subsystem can't be fully introspected
    on the test host (every push import inside `_fcm_status` is guarded)."""
    result = run_diagnostic('fcm_status')
    assert isinstance(result, DiagnosticResult)
    assert result.command_id == 'fcm_status'
    report = json.loads(result.stdout)
    for key in (
        'fcm_enabled_env', 'service_account_present', 'fcm_enabled',
        'is_registered', 'registered_via', 'device_token_count',
        'misconfigured', 'status',
    ):
        assert key in report, f'missing {key} in fcm_status report'


def test_fcm_status_misconfigured_when_enabled_but_no_creds(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Enabled-but-dark → FAILURE state, not 'ok' (Sentinel f_58acd9)."""
    monkeypatch.setenv('POCKETHANDS_FCM_ENABLED', '1')
    monkeypatch.delenv('FIREBASE_SERVICE_ACCOUNT_JSON_PATH', raising=False)
    result = run_diagnostic('fcm_status')
    report = json.loads(result.stdout)
    assert report['fcm_enabled_env'] is True
    assert report['service_account_present'] is False
    assert report['misconfigured'] is True
    assert report['status'] == 'MISCONFIGURED'
    assert result.exit_code == 1
    assert 'enabled-but-dark' in result.stderr


def test_fcm_status_disabled_is_ok(monkeypatch: pytest.MonkeyPatch) -> None:
    """When FCM is explicitly disabled there is no misconfig and exit_code 0."""
    monkeypatch.setenv('POCKETHANDS_FCM_ENABLED', '0')
    monkeypatch.delenv('FIREBASE_SERVICE_ACCOUNT_JSON_PATH', raising=False)
    result = run_diagnostic('fcm_status')
    report = json.loads(result.stdout)
    assert report['fcm_enabled_env'] is False
    assert report['misconfigured'] is False
    assert report['status'] == 'disabled'
    assert result.exit_code == 0


def test_fcm_status_in_allowed_command_ids() -> None:
    from openhands.server.host_diagnostics.dispatch import ALLOWED_COMMAND_IDS
    assert 'fcm_status' in ALLOWED_COMMAND_IDS


def test_unknown_command_lists_fcm_status() -> None:
    result = run_diagnostic('nope')
    assert 'fcm_status' in result.stderr


# ---- 10. _STATIC has exactly the 7 expected commands ----

def test_static_command_set_matches_spec() -> None:
    expected = {
        'df_h', 'docker_ps', 'oh_mcp_status', 'uptime',
        'memory', 'disk_usage', 'journalctl_tail',
    }
    assert set(_STATIC.keys()) == expected
    # Each value is a tuple/list of strings (NEVER a single string —
    # that would be a shell-string footgun).
    for cmd in _STATIC.values():
        assert isinstance(cmd, (tuple, list))
        for arg in cmd:
            assert isinstance(arg, str)
