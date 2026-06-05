"""Single-source notifications are UNCHANGED by the cross-source dedup (PRD §2).

DoD item 2 / guardrail §5: the T-N1 coalescer (``test_dispatcher_cross_source_dedup``)
must collapse ONLY the same-run Cursor+Claude double-fire. A user driving exactly
ONE agent (Cursor alone, Claude alone, or OpenCode alone) must see EVERY genuine
notification — the dedup is a no-op for them. This file pins that contract from the
single-source angle so a future tweak to the dedup key can't silently start eating a
lone IDE's pushes.

(The other half of DoD item 2 — "subagents still never notify" — is owned by the CLI
hook installer and verified in ``tools/gocode-notify/test/claude.test.ts``: it asserts
a fresh install registers NO ``SubagentStop`` hook and that a stale "Subagent done"
ping is scrubbed on re-setup. That guard is client-side, so it is tested there, not in
this server-side dispatcher suite.)

The dispatcher is built with ``session_factory=None`` so only the topic leg fires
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
# Helpers / fakes (mirror test_dispatcher_cross_source_dedup so the two
# regression suites read identically).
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
# A lone notification from each single source still delivers (1 push each)
# --------------------------------------------------------------------------


@pytest.mark.parametrize('source', ['cursor', 'claude_code', 'opencode'])
def test_lone_single_source_delivers(source: str):
    """One IDE used alone fires exactly one push, with its own source preserved."""
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)

    delivered = _send(d, source=source)

    assert delivered == 1
    assert len(fcm.calls) == 1
    assert fcm.calls[0]['data']['source'] == source


# --------------------------------------------------------------------------
# Three different single-source users, each in their own repo, ALL deliver —
# the dedup never cross-suppresses genuinely independent single-source flows.
# --------------------------------------------------------------------------


def test_independent_single_source_flows_all_deliver():
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    a = _send(d, user_id='github:1', project='acme/widgets', source='cursor')
    clock.advance(1.0)
    b = _send(d, user_id='github:2', project='acme/gadgets', source='claude_code')
    clock.advance(1.0)
    c = _send(d, user_id='github:3', project='acme/sprockets', source='opencode')

    assert a == 1 and b == 1 and c == 1
    assert len(fcm.calls) == 3


# --------------------------------------------------------------------------
# The SAME single source firing across DISTINCT repos within the window both
# deliver — a user running Cursor in two repos at once loses nothing.
# --------------------------------------------------------------------------


def test_same_source_distinct_repos_both_deliver():
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock)

    a = _send(d, project='acme/widgets', source='opencode')
    clock.advance(1.0)
    b = _send(d, project='acme/gadgets', source='opencode')

    assert a == 1 and b == 1
    assert len(fcm.calls) == 2


# --------------------------------------------------------------------------
# A lone single source firing again AFTER the window (e.g. a second genuine run
# in the same repo minutes later) still delivers — dedup only spans the window.
# --------------------------------------------------------------------------


def test_same_source_same_repo_after_window_delivers_again():
    fcm = _RecordingFCMClient()
    clock = _FakeClock()
    d = _make_dispatcher(fcm, clock=clock, window_s=8.0)

    a = _send(d, source='cursor')
    clock.advance(8.0001)  # past the window — a distinct later run
    b = _send(d, source='cursor')

    assert a == 1 and b == 1
    assert len(fcm.calls) == 2


# --------------------------------------------------------------------------
# Single-source error/awaiting kinds are unaffected too (kind is part of the
# identity key, so a lone non-"finished" push is never suppressed).
# --------------------------------------------------------------------------


@pytest.mark.parametrize('kind', ['finished', 'error', 'awaiting_input'])
def test_lone_single_source_each_kind_delivers(kind: str):
    fcm = _RecordingFCMClient()
    d = _make_dispatcher(fcm)

    delivered = _send(d, kind=kind, source='claude_code')

    assert delivered == 1
    assert len(fcm.calls) == 1
    assert fcm.calls[0]['data']['kind'] == kind
