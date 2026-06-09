"""Stall state machine edge-triggered debounce (T-S4 / PRD §6.1).

Per-(user_id, project_id) state machine that pushes `ralph_waiting` once on the
first stall edge, drops subsequent `ralph_waiting` while stalled, and re-arms on
`ralph_resumed`/`ralph_completed`/`ralph_halted`. TTL safety valve (default 6h)
auto-re-arms if loop crashes mid-stall.

Acceptance matrix:
  (a) 5×ralph_waiting → exactly 1 push (first one fires, rest dropped);
  (b) waiting, resumed, waiting → 2 pushes (re-armed after resumed);
  (c) waiting, completed, waiting → 2 pushes (completed re-arms);
  (d) waiting, halted, waiting → 2 pushes (halted re-arms);
  (e) TTL expiry re-arms (stalled entry auto-re-arms after 6h);
  (f) per-user isolation — user A's stall never affects user B;
  (g) per-project isolation — project A's stall never affects project B.
"""
from __future__ import annotations

import asyncio
from pathlib import Path
from typing import Any, Optional

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push.config import PushConfig  # noqa: E402
from openhands.server.push.dispatcher import (  # noqa: E402
    DEFAULT_STALL_TTL_S,
    PushDispatcher,
    _DEDUP_REPO_KEY,
)


# --------------------------------------------------------------------------
# Helpers / fakes
# --------------------------------------------------------------------------


class _RecordingFCMClient:
    """Async stand-in for `fcm_client.FCMClient` that records every send."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
        snapshot: dict[str, Any] = {}
        for key, value in message.items():
            snapshot[key] = dict(value) if isinstance(value, dict) else value
        self.calls.append(snapshot)
        return {'name': f'projects/test/messages/{len(self.calls)}'}


class _FakeClock:
    """Manually-advanced monotonic clock for deterministic TTL tests."""

    def __init__(self, start: float = 1000.0) -> None:
        self.t = start

    def __call__(self) -> float:
        return self.t

    def advance(self, seconds: float) -> None:
        self.t += seconds


def _make_config() -> PushConfig:
    """A trivially-valid, fcm_enabled config (no file IO)."""
    return PushConfig(
        db_path=Path('/tmp/test-push.db'),  # noqa: S108 — never touched
        service_account_path=None,
        service_account={
            'project_id': 'test-project',
            'private_key': 'PEM',
            'client_email': 'svc@test.iam.gserviceaccount.com',
        },
    )


def _make_dispatcher(
    fcm: _RecordingFCMClient,
    *,
    clock: Optional[_FakeClock] = None,
    stall_ttl_s: Optional[float] = None,
) -> PushDispatcher:
    from openhands.server.push import dispatcher as _dispatcher_module

    # Temporarily override the TTL for this dispatcher instance.
    original_ttl = None
    if stall_ttl_s is not None:
        original_ttl = _dispatcher_module.DEFAULT_STALL_TTL_S
        _dispatcher_module.DEFAULT_STALL_TTL_S = stall_ttl_s

    d = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
        monotonic=clock or _FakeClock(),
    )

    # Restore the original TTL.
    if original_ttl is not None:
        _dispatcher_module.DEFAULT_STALL_TTL_S = original_ttl

    return d


def _send(
    dispatcher: PushDispatcher,
    *,
    user_id: str = 'github:1',
    kind: str = 'ralph_waiting',
    project: str = 'acme/widgets',
) -> int:
    data_extra: dict[str, str] = {_DEDUP_REPO_KEY: project}
    return asyncio.run(
        dispatcher.send_for_event(
            user_id=user_id,
            conversation_id='ralph-conv-xyz',
            kind=kind,
            title='Autopilot waiting',
            body='Offline/quota stall — retrying',
            data_extra=data_extra,
        )
    )


# --------------------------------------------------------------------------
# (a) 5×ralph_waiting → exactly 1 push
# --------------------------------------------------------------------------


def test_five_waiting_fires_once():
    """First ralph_waiting pushes, subsequent 4 are dropped (edge-triggered)."""
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    # First waiting: pushes and transitions to stalled.
    first = _send(d, kind='ralph_waiting')
    # Next 4 waiting: all dropped.
    second = _send(d, kind='ralph_waiting')
    third = _send(d, kind='ralph_waiting')
    fourth = _send(d, kind='ralph_waiting')
    fifth = _send(d, kind='ralph_waiting')

    assert first == 1  # first fired
    assert second == third == fourth == fifth == 0  # rest dropped
    assert len(fcm.calls) == 1  # exactly one push
    # The single push is ralph_waiting.
    assert fcm.calls[0]['data']['kind'] == 'ralph_waiting'


# --------------------------------------------------------------------------
# (b) waiting, resumed, waiting → 2 pushes (re-armed after resumed)
# --------------------------------------------------------------------------


def test_waiting_resumed_waiting_fires_twice():
    """ralph_resumed re-arms, so the next ralph_waiting fires again."""
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    a = _send(d, kind='ralph_waiting')  # fires
    b = _send(d, kind='ralph_resumed')  # silent, but re-arms
    c = _send(d, kind='ralph_waiting')  # fires again

    assert a == 1 and b == 0 and c == 1
    assert len(fcm.calls) == 2
    assert fcm.calls[0]['data']['kind'] == 'ralph_waiting'
    assert fcm.calls[1]['data']['kind'] == 'ralph_waiting'


# --------------------------------------------------------------------------
# (c) waiting, completed, waiting → 2 pushes
# --------------------------------------------------------------------------


def test_waiting_completed_waiting_fires_twice():
    """ralph_completed re-arms, so the next ralph_waiting fires again."""
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    a = _send(d, kind='ralph_waiting')  # fires
    b = _send(d, kind='ralph_completed')  # silent, but re-arms
    c = _send(d, kind='ralph_waiting')  # fires again

    assert a == 1 and b == 0 and c == 1
    assert len(fcm.calls) == 2
    assert fcm.calls[0]['data']['kind'] == 'ralph_waiting'
    assert fcm.calls[1]['data']['kind'] == 'ralph_waiting'


# --------------------------------------------------------------------------
# (d) waiting, halted, waiting → 2 pushes
# --------------------------------------------------------------------------


def test_waiting_halted_waiting_fires_twice():
    """ralph_halted re-arms, so the next ralph_waiting fires again."""
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    a = _send(d, kind='ralph_waiting')  # fires
    b = _send(d, kind='ralph_halted')  # silent (different kind), but re-arms stall
    c = _send(d, kind='ralph_waiting')  # fires again

    assert a == 1 and b == 0 and c == 1
    assert len(fcm.calls) == 2
    # Both waiting pushes go out; halted may or may not push (depends on push-worthiness).
    assert fcm.calls[0]['data']['kind'] == 'ralph_waiting'
    assert fcm.calls[1]['data']['kind'] == 'ralph_waiting'


# --------------------------------------------------------------------------
# (e) TTL expiry re-arms (stalled entry auto-re-arms after 6h)
# --------------------------------------------------------------------------


def test_ttl_expiry_re_arms():
    """After TTL expires, the stalled entry auto-re-arms and next waiting fires."""
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    # Short TTL for test (1 second).
    d = _make_dispatcher(fcm, clock=clock, stall_ttl_s=1.0)

    a = _send(d, kind='ralph_waiting')  # fires, enters stalled
    b = _send(d, kind='ralph_waiting')  # dropped (still stalled)
    clock.advance(1.0001)  # past TTL
    c = _send(d, kind='ralph_waiting')  # fires again (auto-re-armed)

    assert a == 1 and b == 0 and c == 1
    assert len(fcm.calls) == 2
    assert fcm.calls[0]['data']['kind'] == 'ralph_waiting'
    assert fcm.calls[1]['data']['kind'] == 'ralph_waiting'


# --------------------------------------------------------------------------
# (f) Per-user isolation — user A's stall never affects user B
# --------------------------------------------------------------------------


def test_per_user_isolation():
    """Stall state is per-(user, project), not just project."""
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    # User A stalls.
    a = _send(d, user_id='github:1', kind='ralph_waiting', project='acme/widgets')
    # User B waiting on the SAME project should still fire (different user).
    b = _send(d, user_id='github:2', kind='ralph_waiting', project='acme/widgets')

    assert a == 1 and b == 1  # both fire (different stall keys)
    assert len(fcm.calls) == 2


# --------------------------------------------------------------------------
# (g) Per-project isolation — project A's stall never affects project B
# --------------------------------------------------------------------------


def test_per_project_isolation():
    """Stall state is per-(user, project), not just user."""
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    # User A stalls on project X.
    a = _send(d, user_id='github:1', kind='ralph_waiting', project='acme/widgets')
    # Same user waiting on a DIFFERENT project should still fire.
    b = _send(d, user_id='github:1', kind='ralph_waiting', project='acme/gadgets')

    assert a == 1 and b == 1  # both fire (different stall keys)
    assert len(fcm.calls) == 2


# --------------------------------------------------------------------------
# Regression: no project identity → stall state never applies
# --------------------------------------------------------------------------


def test_no_project_identity_bypasses_stall():
    """Requests without data_extra["project"] bypass the stall state machine."""
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    # ralph_waiting WITHOUT a project: stall state never kicks in.
    # This is expected — stall state is keyed by (user_id, project_id).
    a = asyncio.run(
        d.send_for_event(
            user_id='github:1',
            conversation_id='chat-xyz',
            kind='ralph_waiting',
            title='Waiting',
            body='Stalled',
            data_extra=None,  # no project identity
        )
    )
    b = asyncio.run(
        d.send_for_event(
            user_id='github:1',
            conversation_id='chat-xyz',
            kind='ralph_waiting',
            title='Waiting',
            body='Stalled',
            data_extra=None,
        )
    )

    # Both fire because stall state never applies (no key).
    assert a == 1 and b == 1
    assert len(fcm.calls) == 2