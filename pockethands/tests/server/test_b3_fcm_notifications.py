"""B3 pytest: FCM deploy_done/deploy_failed/build_done/build_failed terminal notifications.

Tests that:
  - The correct kind is emitted on each terminal state.
  - A failing firebase_admin.messaging.send NEVER propagates (non-fatal).
  - Per-user token isolation: token A only fires for its job, not another user's.
  - Missing token → no send call (no-op).

Important: ``firebase_admin`` is imported LAZILY inside functions. Tests must
monkeypatch ``deploy_mod._firebase_initialized`` and ``deploy_mod._ensure_firebase``
(not top-level firebase_admin) to control behaviour without needing the package installed.
"""

from __future__ import annotations

import sys
import types
from dataclasses import dataclass
from typing import Optional
from unittest.mock import MagicMock, patch

import pytest

# ---------------------------------------------------------------------------
# Stub out firebase_admin so the module loads without the real package.
# ---------------------------------------------------------------------------

def _make_firebase_stub():
    """Return a minimal firebase_admin stub that satisfies lazy imports."""
    stub = types.ModuleType('firebase_admin')
    messaging_stub = types.ModuleType('firebase_admin.messaging')
    credentials_stub = types.ModuleType('firebase_admin.credentials')

    messaging_stub.Message = MagicMock
    messaging_stub.Notification = MagicMock
    messaging_stub.send = MagicMock(return_value='projects/x/messages/1')
    credentials_stub.Certificate = MagicMock

    stub.messaging = messaging_stub
    stub.credentials = credentials_stub
    stub.get_app = MagicMock(return_value=MagicMock())
    stub.initialize_app = MagicMock()

    sys.modules.setdefault('firebase_admin', stub)
    sys.modules.setdefault('firebase_admin.messaging', messaging_stub)
    sys.modules.setdefault('firebase_admin.credentials', credentials_stub)
    return stub, messaging_stub


_firebase_stub, _messaging_stub = _make_firebase_stub()


# ---------------------------------------------------------------------------
# Import the module under test (after stub is in sys.modules).
# ---------------------------------------------------------------------------

import importlib
import openhands.server.routes.deploy as deploy_mod  # noqa: E402


@pytest.fixture(autouse=True)
def reset_firebase_state():
    """Reset deploy_mod state between tests so lazy-init is clean."""
    deploy_mod._firebase_initialized = False
    _messaging_stub.send.reset_mock()
    _messaging_stub.send.side_effect = None
    yield
    deploy_mod._firebase_initialized = False


# ---------------------------------------------------------------------------
# Minimal fake job objects (no FastAPI / Drift needed).
# ---------------------------------------------------------------------------

@dataclass
class _FakeWebJob:
    deploy_id: str = 'dep-001'
    user_id: str = 'user-a'
    fcm_token: Optional[str] = 'token-a'
    repo_id: Optional[str] = 'repo-1'


@dataclass
class _FakeBuildJob:
    build_id: str = 'bld-001'
    user_id: str = 'user-b'
    fcm_token: Optional[str] = 'token-b'
    repo_id: Optional[str] = 'repo-2'


# ---------------------------------------------------------------------------
# Helper: call _fcm_notify from the right module.
# ---------------------------------------------------------------------------

def _web_fcm_notify(job, kind):
    import openhands.server.routes.web_build_flow as wbf
    wbf._fcm_notify(job, kind)


def _apk_fcm_notify(job, kind):
    import openhands.server.routes.apk_build_flow as abf
    abf._fcm_notify(job, kind)


# ---------------------------------------------------------------------------
# Tests — direct _send_fcm_notification (deploy_mod)
# ---------------------------------------------------------------------------

class TestSendFcmNotification:
    def test_deploy_done_calls_send(self):
        with patch.object(deploy_mod, '_ensure_firebase', return_value=True):
            result = deploy_mod._send_fcm_notification('tok1', 'deploy_done', 'job1', 'repo1')
        assert result is True
        _messaging_stub.send.assert_called_once()
        call_args = _messaging_stub.send.call_args[0][0]
        assert call_args.data['kind'] == 'deploy_done'
        assert call_args.data['job_id'] == 'job1'

    def test_deploy_failed_calls_send(self):
        with patch.object(deploy_mod, '_ensure_firebase', return_value=True):
            result = deploy_mod._send_fcm_notification('tok1', 'deploy_failed', 'job2', 'repo1')
        assert result is True
        call_args = _messaging_stub.send.call_args[0][0]
        assert call_args.data['kind'] == 'deploy_failed'

    def test_build_done_calls_send(self):
        with patch.object(deploy_mod, '_ensure_firebase', return_value=True):
            result = deploy_mod._send_fcm_notification('tok1', 'build_done', 'bld1', 'repo1')
        assert result is True
        call_args = _messaging_stub.send.call_args[0][0]
        assert call_args.data['kind'] == 'build_done'

    def test_build_failed_calls_send(self):
        with patch.object(deploy_mod, '_ensure_firebase', return_value=True):
            result = deploy_mod._send_fcm_notification('tok1', 'build_failed', 'bld2', 'repo1')
        assert result is True
        call_args = _messaging_stub.send.call_args[0][0]
        assert call_args.data['kind'] == 'build_failed'

    def test_missing_token_returns_false_no_send(self):
        with patch.object(deploy_mod, '_ensure_firebase', return_value=True):
            result = deploy_mod._send_fcm_notification(None, 'deploy_done', 'job1', 'repo1')
        assert result is False
        _messaging_stub.send.assert_not_called()

    def test_unknown_kind_returns_false_no_send(self):
        with patch.object(deploy_mod, '_ensure_firebase', return_value=True):
            result = deploy_mod._send_fcm_notification('tok1', 'some_unknown_kind', 'job1', 'repo1')
        assert result is False
        _messaging_stub.send.assert_not_called()

    def test_failing_post_does_not_raise(self):
        """A POST failure (or any exception) must NEVER propagate."""
        _messaging_stub.send.side_effect = RuntimeError('network error')
        with patch.object(deploy_mod, '_ensure_firebase', return_value=True):
            result = deploy_mod._send_fcm_notification('tok1', 'deploy_done', 'job1', 'repo1')
        assert result is False  # swallowed, not raised

    def test_firebase_unavailable_returns_false(self):
        with patch.object(deploy_mod, '_ensure_firebase', return_value=False):
            result = deploy_mod._send_fcm_notification('tok1', 'deploy_done', 'job1', 'repo1')
        assert result is False
        _messaging_stub.send.assert_not_called()


# ---------------------------------------------------------------------------
# Tests — token isolation (user A's token must not fire for user B's job)
# ---------------------------------------------------------------------------

class TestTokenIsolation:
    def test_each_job_fires_its_own_token(self):
        """User A's deploy and user B's build must use their own tokens."""
        sent_tokens = []

        def _capture(message):
            sent_tokens.append(message.token)
            return 'ok'

        _messaging_stub.send.side_effect = _capture

        with patch.object(deploy_mod, '_ensure_firebase', return_value=True):
            deploy_mod._send_fcm_notification('token-a', 'deploy_done', 'dep-001', 'repo-1')
            deploy_mod._send_fcm_notification('token-b', 'build_done', 'bld-001', 'repo-2')

        assert sent_tokens == ['token-a', 'token-b']

    def test_no_token_job_sends_nothing(self):
        with patch.object(deploy_mod, '_ensure_firebase', return_value=True):
            result = deploy_mod._send_fcm_notification('', 'deploy_done', 'dep-002', 'repo-1')
        assert result is False
        _messaging_stub.send.assert_not_called()


# ---------------------------------------------------------------------------
# Tests — _fcm_notify helpers in web_build_flow / apk_build_flow
# ---------------------------------------------------------------------------

class TestFlowFcmNotifyHelpers:
    def test_web_flow_deploy_done(self):
        job = _FakeWebJob(fcm_token='tok-web', deploy_id='dep-x', repo_id='r1')
        with patch('openhands.server.routes.deploy._ensure_firebase', return_value=True):
            _web_fcm_notify(job, 'deploy_done')
        _messaging_stub.send.assert_called_once()
        assert _messaging_stub.send.call_args[0][0].data['kind'] == 'deploy_done'

    def test_web_flow_deploy_failed(self):
        job = _FakeWebJob(fcm_token='tok-web', deploy_id='dep-y', repo_id='r1')
        with patch('openhands.server.routes.deploy._ensure_firebase', return_value=True):
            _web_fcm_notify(job, 'deploy_failed')
        assert _messaging_stub.send.call_args[0][0].data['kind'] == 'deploy_failed'

    def test_apk_flow_build_done(self):
        job = _FakeBuildJob(fcm_token='tok-apk', build_id='bld-x', repo_id='r2')
        with patch('openhands.server.routes.deploy._ensure_firebase', return_value=True):
            _apk_fcm_notify(job, 'build_done')
        _messaging_stub.send.assert_called_once()
        assert _messaging_stub.send.call_args[0][0].data['kind'] == 'build_done'

    def test_apk_flow_build_failed(self):
        job = _FakeBuildJob(fcm_token='tok-apk', build_id='bld-y', repo_id='r2')
        with patch('openhands.server.routes.deploy._ensure_firebase', return_value=True):
            _apk_fcm_notify(job, 'build_failed')
        assert _messaging_stub.send.call_args[0][0].data['kind'] == 'build_failed'

    def test_no_token_job_no_send(self):
        job = _FakeWebJob(fcm_token=None)
        with patch('openhands.server.routes.deploy._ensure_firebase', return_value=True):
            _web_fcm_notify(job, 'deploy_done')
        _messaging_stub.send.assert_not_called()

    def test_failing_post_does_not_propagate_through_flow_helper(self):
        """Even if messaging.send raises, _fcm_notify must not propagate."""
        _messaging_stub.send.side_effect = RuntimeError('bang')
        job = _FakeWebJob(fcm_token='tok-web')
        with patch('openhands.server.routes.deploy._ensure_firebase', return_value=True):
            _web_fcm_notify(job, 'deploy_done')  # must not raise
