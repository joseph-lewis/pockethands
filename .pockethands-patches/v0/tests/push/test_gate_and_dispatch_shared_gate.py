"""T-S6 — Single shared _gate_and_dispatch (INV-4).

Both /api/v1/notify/send (via PushDispatcher.send_for_event) and
/api/v1/ralph/notify (via send_ralph_event → dispatcher.send_for_event)
must run the IDENTICAL gate: push-worthiness + foreground-suppression +
stall state machine. No second classifier.

Acceptance matrix:
  (a) non-push-worthy kind → 0 FCM sends from both entry routes
  (b) push-worthy kind + foreground same-chat → 0 FCM sends from both routes
  (c) push-worthy kind + foreground different-chat → fan-out from both routes
  (d) ralph_waiting stall edge: first → 1 push; second → 0 (both routes)
  (e) send_for_event is a thin wrapper over _gate_and_dispatch (no logic diff)
"""
from __future__ import annotations

import asyncio
from pathlib import Path
from typing import Any, Optional
from unittest.mock import AsyncMock, MagicMock, patch

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push.config import PushConfig  # noqa: E402
from openhands.server.push.dispatcher import (  # noqa: E402
    PushDispatcher,
    _DEDUP_REPO_KEY,
)

# ---------------------------------------------------------------------------
# Helpers / fakes
# ---------------------------------------------------------------------------


class _RecordingFCMClient:
    """Async stand-in for FCMClient that records every send."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
        snapshot: dict[str, Any] = {}
        for key, value in message.items():
            snapshot[key] = dict(value) if isinstance(value, dict) else value
        self.calls.append(snapshot)
        return {"name": f"projects/test/messages/{len(self.calls)}"}


def _make_config() -> PushConfig:
    return PushConfig(
        db_path=Path("/tmp/test-gate-dispatch.db"),  # noqa: S108
        service_account_path=None,
        service_account={
            "project_id": "test-project",
            "private_key": "PEM",
            "client_email": "svc@test.iam.gserviceaccount.com",
        },
    )


def _make_dispatcher(fcm_client: Optional[_RecordingFCMClient] = None) -> PushDispatcher:
    return PushDispatcher(
        config=_make_config(),
        fcm_client=fcm_client or _RecordingFCMClient(),
        session_factory=None,
        max_attempts=1,
        backoff_schedule_s=(0,),
        sleep=asyncio.sleep,
        dedup_window_s=0,  # disable cross-source dedup for clarity
    )


# ---------------------------------------------------------------------------
# (a) Non-push-worthy kinds → 0 FCM sends via send_for_event
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_non_push_worthy_via_send_for_event_returns_zero() -> None:
    """ralph_question is not push-worthy; send_for_event → 0 FCM sends."""
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)
    sent = await d.send_for_event(
        user_id="u1",
        conversation_id="conv1",
        kind="ralph_question",
        title="Oracle question",
    )
    assert sent == 0, "non-push-worthy kind must produce 0 FCM sends"
    assert len(fcm.calls) == 0


@pytest.mark.asyncio
async def test_non_push_worthy_via_gate_and_dispatch_returns_zero() -> None:
    """_gate_and_dispatch directly also returns 0 for non-push-worthy kind."""
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)
    sent = await d._gate_and_dispatch(
        user_id="u1",
        conversation_id="conv1",
        kind="ralph_advanced",
        title="Queue advanced",
    )
    assert sent == 0
    assert len(fcm.calls) == 0


# ---------------------------------------------------------------------------
# (b) Foreground same-chat suppression runs on BOTH paths
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_foreground_suppression_via_send_for_event() -> None:
    """send_for_event suppresses when user is foregrounded on same chat."""
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)
    d.set_presence(user_id="u1", conversation_id="conv1")
    sent = await d.send_for_event(
        user_id="u1",
        conversation_id="conv1",
        kind="ralph_halted",
        title="Loop halted",
    )
    assert sent == 0, "foreground same-chat must suppress push via send_for_event"
    assert len(fcm.calls) == 0


@pytest.mark.asyncio
async def test_foreground_suppression_via_gate_and_dispatch() -> None:
    """_gate_and_dispatch also suppresses when foregrounded on same chat."""
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)
    d.set_presence(user_id="u2", conversation_id="conv2")
    sent = await d._gate_and_dispatch(
        user_id="u2",
        conversation_id="conv2",
        kind="ralph_completed",
        title="Loop done",
    )
    assert sent == 0
    assert len(fcm.calls) == 0


# ---------------------------------------------------------------------------
# (c) Different-chat foreground → fan-out (both paths)
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_different_chat_foreground_allows_push_send_for_event() -> None:
    """A push for chat B goes out even when user is foregrounded on chat A."""
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)
    d.set_presence(user_id="u1", conversation_id="chat-A")
    sent = await d.send_for_event(
        user_id="u1",
        conversation_id="chat-B",
        kind="ralph_halted",
        title="Halted",
    )
    # topic send → 1 (no tokens registered, so only the topic leg)
    assert sent >= 1, "different-chat foreground must allow push via send_for_event"
    assert len(fcm.calls) >= 1


@pytest.mark.asyncio
async def test_different_chat_foreground_allows_push_gate_and_dispatch() -> None:
    """_gate_and_dispatch: different-chat → push goes out."""
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)
    d.set_presence(user_id="u2", conversation_id="chat-A")
    sent = await d._gate_and_dispatch(
        user_id="u2",
        conversation_id="chat-B",
        kind="ralph_completed",
        title="Done",
    )
    assert sent >= 1
    assert len(fcm.calls) >= 1


# ---------------------------------------------------------------------------
# (d) Stall state machine runs via both paths
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_stall_machine_via_send_for_event() -> None:
    """First ralph_waiting via send_for_event fires; second is dropped."""
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)
    project = "proj1"
    data_extra = {_DEDUP_REPO_KEY: project}

    sent1 = await d.send_for_event(
        user_id="u1",
        conversation_id="conv1",
        kind="ralph_waiting",
        title="Stalling",
        data_extra=data_extra,
    )
    sent2 = await d.send_for_event(
        user_id="u1",
        conversation_id="conv1",
        kind="ralph_waiting",
        title="Stalling again",
        data_extra=data_extra,
    )
    assert sent1 >= 1, "first ralph_waiting must fire via send_for_event"
    assert sent2 == 0, "second ralph_waiting while stalled must be dropped"


@pytest.mark.asyncio
async def test_stall_machine_via_gate_and_dispatch() -> None:
    """First ralph_waiting via _gate_and_dispatch fires; second is dropped."""
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)
    project = "proj2"
    data_extra = {_DEDUP_REPO_KEY: project}

    sent1 = await d._gate_and_dispatch(
        user_id="u2",
        conversation_id="conv2",
        kind="ralph_waiting",
        title="Stalling",
        data_extra=data_extra,
    )
    sent2 = await d._gate_and_dispatch(
        user_id="u2",
        conversation_id="conv2",
        kind="ralph_waiting",
        title="Stalling again",
        data_extra=data_extra,
    )
    assert sent1 >= 1, "first ralph_waiting must fire via _gate_and_dispatch"
    assert sent2 == 0, "second ralph_waiting while stalled must be dropped"


# ---------------------------------------------------------------------------
# (e) send_for_event is a thin wrapper over _gate_and_dispatch
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_send_for_event_delegates_to_gate_and_dispatch() -> None:
    """send_for_event must call _gate_and_dispatch with identical args."""
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)

    gate_calls: list[dict] = []
    original = d._gate_and_dispatch

    async def _recording_gate(**kwargs):  # type: ignore[override]
        gate_calls.append(kwargs)
        return await original(**kwargs)

    d._gate_and_dispatch = _recording_gate  # type: ignore[method-assign]

    await d.send_for_event(
        user_id="u3",
        conversation_id="conv3",
        kind="ralph_completed",
        title="Done",
        body="Finished",
        data_extra={"source": "gocode"},
    )

    assert len(gate_calls) == 1
    call = gate_calls[0]
    assert call["user_id"] == "u3"
    assert call["conversation_id"] == "conv3"
    assert call["kind"] == "ralph_completed"
    assert call["title"] == "Done"
    assert call["body"] == "Finished"
    assert call["data_extra"] == {"source": "gocode"}


# ---------------------------------------------------------------------------
# (f) send_ralph_event uses the same gate (via send_for_event → _gate_and_dispatch)
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_send_ralph_event_non_push_worthy_returns_zero() -> None:
    """send_ralph_event with ralph_question routes through the shared gate → 0 sends."""
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)

    from openhands.server.push.ralph_events import send_ralph_event

    result = await send_ralph_event(
        d,
        kind="ralph_question",
        user_id="u4",
        project_id="proj4",
        detail="An oracle question",
    )
    assert result.successes == 0, "ralph_question must not reach FCM via send_ralph_event"
    assert len(fcm.calls) == 0


@pytest.mark.asyncio
async def test_send_ralph_event_foreground_suppression() -> None:
    """send_ralph_event respects foreground suppression from the shared gate."""
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)
    # Set presence: user is viewing project4 (same as the push's conversation_id)
    d.set_presence(user_id="u5", conversation_id="proj5")

    from openhands.server.push.ralph_events import send_ralph_event

    result = await send_ralph_event(
        d,
        kind="ralph_halted",
        user_id="u5",
        project_id="proj5",
        detail="Loop halted",
    )
    assert result.successes == 0, "foreground same-chat must suppress via send_ralph_event"
    assert len(fcm.calls) == 0
