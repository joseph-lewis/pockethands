"""Manual FCM push call-site test for the event-callback surface (Phase 6).

PRD: ``.ralph/prd.md`` §Phase 6 / §2.2. When
``openhands.server.push.hooks.register()`` returns ``"manual"`` (no dynamic
state-change surface exposes a registration entry point), the live call site
is ``SQLEventCallbackService.execute_callbacks(conversation_id, event)`` in
``app_server/event_callback/sql_event_callback_service.py``. Every conversation
``Event`` flows through it, and its ``_maybe_fire_push_hook`` helper invokes
``hooks.on_agent_state_change`` for watched execution-status transitions.

This file is narrowly scoped to that manual call site's gating logic:
- ``_event_execution_state`` pulls the state off the event in priority order
  and returns ``None`` when the event carries no execution-status field
  (so a non-state event never fires a push).
- ``_maybe_fire_push_hook`` fires the dispatcher for watched transitions
  (``finished`` / ``error`` / ``awaiting_input``) and no-ops otherwise.
- ``execute_callbacks`` calls ``_maybe_fire_push_hook`` exactly once per event,
  independent of whether any user callbacks are registered.

The dispatcher is mocked via the documented ``set_dispatcher_for_test`` seam.
Heavy OpenHands imports are guarded with ``importorskip`` so the test skips
cleanly on a host without the openhands package (it runs in the container).
"""
from __future__ import annotations

import asyncio
from dataclasses import dataclass, field
from types import SimpleNamespace
from typing import Any
from uuid import uuid4

import pytest

pytest.importorskip('sqlalchemy')
# The call-site module pulls openhands.sdk / openhands.agent_server — skip if
# the package isn't importable on this host (the real run is in the container).
svc = pytest.importorskip(
    'openhands.app_server.event_callback.sql_event_callback_service'
)
from openhands.server.push import hooks as hooks_module  # noqa: E402


# --------------------------------------------------------------------------
# Fakes
# --------------------------------------------------------------------------


@dataclass
class _RecordingDispatcher:
    """Captures send_for_event(...) kwargs without touching FCM."""

    calls: list[dict[str, Any]] = field(default_factory=list)

    async def send_for_event(self, **kwargs: Any) -> None:
        self.calls.append(kwargs)


@pytest.fixture()
def dispatcher():
    d = _RecordingDispatcher()
    hooks_module.set_dispatcher_for_test(d)
    try:
        yield d
    finally:
        hooks_module.set_dispatcher_for_test(None)


def _event(**attrs: Any) -> Any:
    """A duck-typed event — the helpers read state attrs via getattr."""
    return SimpleNamespace(**attrs)


# --------------------------------------------------------------------------
# _event_execution_state
# --------------------------------------------------------------------------


def test_event_state_extracted_in_priority_order():
    # execution_status wins over the lower-priority attrs.
    ev = _event(execution_status='finished', status='running')
    assert svc._event_execution_state(ev) == 'finished'


def test_event_with_no_state_attr_returns_none():
    # A plain message-style event carries no execution-status field.
    ev = _event(kind='message', content='hello')
    assert svc._event_execution_state(ev) is None


# --------------------------------------------------------------------------
# _maybe_fire_push_hook
# --------------------------------------------------------------------------


def test_watched_transition_fires_dispatcher(dispatcher):
    cid = uuid4()
    ev = _event(execution_status='awaiting_user_input')
    asyncio.run(svc._maybe_fire_push_hook('github:42', cid, ev))
    assert len(dispatcher.calls) == 1
    call = dispatcher.calls[0]
    assert call['kind'] == 'awaiting_input'  # alias normalised by the hook
    assert call['user_id'] == 'github:42'
    assert call['conversation_id'] == str(cid)


def test_running_transition_does_not_fire(dispatcher):
    asyncio.run(
        svc._maybe_fire_push_hook('github:42', uuid4(), _event(agent_state='running'))
    )
    assert dispatcher.calls == []


def test_non_state_event_does_not_fire(dispatcher):
    asyncio.run(
        svc._maybe_fire_push_hook('github:42', uuid4(), _event(kind='message'))
    )
    assert dispatcher.calls == []


# --------------------------------------------------------------------------
# Phase 6 — per-iter `finished` suppression for active Ralph loops
# --------------------------------------------------------------------------


def test_active_ralph_loop_suppresses_watched_push(dispatcher, monkeypatch):
    """A watched transition is suppressed while a Ralph loop owns the conv.

    The openhands-conversation runner drives a `finished` transition once PER
    ITER into the loop's conversation; Phase 7 loop-level pushes own that signal,
    so the raw per-iter chat-level push must NOT fire.
    """
    monkeypatch.setattr(
        svc, '_conversation_has_active_ralph_loop', lambda _cid: True
    )
    asyncio.run(
        svc._maybe_fire_push_hook(
            'github:42', uuid4(), _event(execution_status='finished')
        )
    )
    assert dispatcher.calls == []


def test_inactive_ralph_loop_still_fires(dispatcher, monkeypatch):
    """When no active loop owns the conv, watched transitions still push."""
    monkeypatch.setattr(
        svc, '_conversation_has_active_ralph_loop', lambda _cid: False
    )
    cid = uuid4()
    asyncio.run(
        svc._maybe_fire_push_hook(
            'github:42', cid, _event(execution_status='finished')
        )
    )
    assert len(dispatcher.calls) == 1
    assert dispatcher.calls[0]['kind'] == 'finished'


def test_active_ralph_loop_does_not_consult_supervisor_for_running(
    dispatcher, monkeypatch
):
    """A non-watched (running) event must NOT hit the supervisor check.

    The suppression gate only consults the supervisor once an event canonicalises
    to a watched kind, keeping routine running/idle events a cheap no-op.
    """
    consulted: list[Any] = []

    def _spy(cid):
        consulted.append(cid)
        return True

    monkeypatch.setattr(svc, '_conversation_has_active_ralph_loop', _spy)
    asyncio.run(
        svc._maybe_fire_push_hook('github:42', uuid4(), _event(agent_state='running'))
    )
    assert dispatcher.calls == []
    assert consulted == []  # never consulted — running isn't a watched kind


def test_active_ralph_loop_helper_fails_open(monkeypatch):
    """The helper returns False (fail-open) when the supervisor is unavailable."""
    # No supervisor configured in this process → get_supervisor() raises → False.
    assert svc._conversation_has_active_ralph_loop(uuid4()) is False


# --------------------------------------------------------------------------
# execute_callbacks wiring
# --------------------------------------------------------------------------


def test_execute_callbacks_invokes_manual_hook_once(monkeypatch):
    """execute_callbacks must call _maybe_fire_push_hook exactly once/event."""
    seen: list[tuple[Any, Any, Any]] = []

    async def _spy(user_id, conversation_id, event):
        seen.append((user_id, conversation_id, event))

    monkeypatch.setattr(svc, '_maybe_fire_push_hook', _spy)

    # Minimal fake db_session: the post-hook query returns no rows, so the
    # user-callback branch is a no-op and we isolate the hook invocation.
    class _Result:
        def scalars(self):
            return SimpleNamespace(all=lambda: [])

    class _FakeSession:
        async def execute(self, *_a, **_k):
            return _Result()

    service = svc.SQLEventCallbackService(
        db_session=_FakeSession(), user_id='github:7'
    )
    cid = uuid4()
    ev = _event(execution_status='finished', kind='state')
    asyncio.run(service.execute_callbacks(cid, ev))

    assert len(seen) == 1
    assert seen[0][0] == 'github:7'
    assert seen[0][1] == cid
