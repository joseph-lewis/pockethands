"""Cross-source notification dedup for the dispatcher (T-N1 / PRD §2).

When Claude Code runs *inside* Cursor, ONE agent run trips TWO stop hooks
(Cursor `stop` + Claude `Stop`); each fires a `/notify/send`, so the user gets a
duplicate push. The dispatcher is the AUTHORITATIVE coalescer (PRD §2.2): it sees
both notifications regardless of which client process produced them.

Acceptance matrix (PRD §T-N1 verify list):
  (a) same repo+kind+user within window, cursor THEN claude → ONE delivered,
      source=cursor (the front IDE wins);
  (b) different repo OR different kind → BOTH delivered (non-goal N1);
  (c) outside the window → BOTH delivered;
  (d) TTL eviction frees keys (map never grows);
  (e) per-user isolation — user A never dedups against user B.

Plus regression guards: notifications WITHOUT a repo identity (the chat path)
are never coalesced, and a window of <=0 disables dedup entirely.

The dispatcher is built with `session_factory=None` so only the topic leg fires
(one FCM send per delivered event). A fake monotonic clock makes the window
deterministic with zero wall-clock waiting.
"""
from __future__ import annotations

import asyncio
from pathlib import Path
from typing import Any, Optional

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push.config import PushConfig  # noqa: E402
from openhands.server.push.dispatcher import (  # noqa: E402
    DEFAULT_DEDUP_WINDOW_S,
    PushDispatcher,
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
    """Manually-advanced monotonic clock for deterministic window tests."""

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
    window_s: float = DEFAULT_DEDUP_WINDOW_S,
) -> PushDispatcher:
    return PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
        dedup_window_s=window_s,
        monotonic=clock or _FakeClock(),
    )


def _send(
    dispatcher: PushDispatcher,
    *,
    user_id: str = 'github:1',
    kind: str = 'finished',
    project: Optional[str] = 'acme/widgets',
    source: str = 'cursor',
) -> int:
    data_extra: dict[str, str] = {'source': source}
    if project is not None:
        data_extra['project'] = project
    return asyncio.run(
        dispatcher.send_for_event(
            user_id=user_id,
            conversation_id='gocode-notify-xyz',
            kind=kind,
            title='Agent finished',
            body='done',
            data_extra=data_extra,
        )
    )


# --------------------------------------------------------------------------
# (a) The Cursor+Claude double-fire collapses to ONE (source=cursor)
# --------------------------------------------------------------------------


def test_same_run_cursor_then_claude_delivers_once_source_cursor():
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    first = _send(d, source='cursor')
    clock.advance(1.0)  # well within the 8s window
    second = _send(d, source='claude_code')

    assert first == 1  # cursor delivered (topic leg)
    assert second == 0  # claude suppressed as a duplicate
    assert len(fcm.calls) == 1  # exactly one push went out
    # The surviving notification is the front IDE's (cursor).
    assert fcm.calls[0]['data']['source'] == 'cursor'


# --------------------------------------------------------------------------
# (b) Different repo OR different kind → BOTH fire (non-goal N1)
# --------------------------------------------------------------------------


def test_different_repo_both_fire():
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    a = _send(d, project='acme/widgets', source='cursor')
    clock.advance(1.0)
    b = _send(d, project='acme/gadgets', source='claude_code')

    assert a == 1 and b == 1
    assert len(fcm.calls) == 2


def test_different_kind_both_fire():
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    a = _send(d, kind='finished', source='cursor')
    clock.advance(1.0)
    b = _send(d, kind='error', source='claude_code')

    assert a == 1 and b == 1
    assert len(fcm.calls) == 2


# --------------------------------------------------------------------------
# (c) Outside the window → BOTH fire
# --------------------------------------------------------------------------


def test_outside_window_both_fire():
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock, window_s=8.0)

    a = _send(d, source='cursor')
    clock.advance(8.0001)  # past the 8s window
    b = _send(d, source='claude_code')

    assert a == 1 and b == 1
    assert len(fcm.calls) == 2


# --------------------------------------------------------------------------
# (d) TTL eviction frees keys — the map never grows unbounded
# --------------------------------------------------------------------------


def test_ttl_eviction_frees_keys():
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock, window_s=8.0)

    _send(d, project='acme/widgets', source='cursor')
    assert len(d._dedup_state) == 1

    # Advance past the window and send for a DIFFERENT key — the stale entry is
    # evicted on the next check, so the map holds only the live key.
    clock.advance(20.0)
    _send(d, project='acme/gadgets', source='cursor')
    assert list(d._dedup_state.keys()) == [('github:1', 'acme/gadgets', 'finished')]


# --------------------------------------------------------------------------
# (e) Per-user isolation — user A never dedups against user B
# --------------------------------------------------------------------------


def test_per_user_isolation():
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    a = _send(d, user_id='github:1', source='cursor')
    clock.advance(1.0)
    b = _send(d, user_id='github:2', source='cursor')  # same repo+kind, other user

    assert a == 1 and b == 1
    assert len(fcm.calls) == 2


# --------------------------------------------------------------------------
# Regression guards
# --------------------------------------------------------------------------


def test_no_repo_identity_is_never_deduped():
    """The in-app chat path (no `project` in data_extra) must be unaffected."""
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    a = _send(d, project=None, source='cursor')
    clock.advance(1.0)
    b = _send(d, project=None, source='claude_code')

    assert a == 1 and b == 1
    assert len(fcm.calls) == 2
    assert d._dedup_state == {}  # nothing recorded for repo-less sends


def test_zero_window_disables_dedup():
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock, window_s=0.0)

    a = _send(d, source='cursor')
    b = _send(d, source='claude_code')

    assert a == 1 and b == 1
    assert len(fcm.calls) == 2
