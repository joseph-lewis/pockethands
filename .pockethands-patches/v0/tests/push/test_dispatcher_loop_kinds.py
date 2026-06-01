"""Loop-kind acceptance test for `openhands.server.push.dispatcher`.

PRD: `.ralph/prd.md` §3.2 — the two gocode-notify loop kinds
(`loop_completed` / `loop_halted`) "MUST be added to the dispatcher's
accepted kinds and mapped to sensible notification copy. Reuse the
Ralph-push titles convention from `ralph_push.py`."

This file pins three invariants for the loop kinds, mirroring the
`RALPH_KINDS` precedent (`test_ralph_events.py`):

1. They are RELAYED — `send_for_event` accepts them and emits the kind
   verbatim on the wire (no aliasing, like the canonical chat kinds).
2. They are kept OUT of `CANONICAL_KINDS` (that set stays pinned to the
   §1 chat-state wire contract) but ARE inside `ACCEPTED_KINDS`.
3. Each loop kind has sensible default notification copy in
   `LOOP_KIND_COPY` (a non-empty title + body), the single source the
   `/notify/send` router reads its loop default titles from.

The dispatcher is built with `session_factory=None` so the only call into
the mocked FCM client is the single topic-targeted send, which keeps the
per-kind wire assertion simple — the same isolation trick used by
`test_dispatcher_kind_mapping.py`.
"""
from __future__ import annotations

import asyncio
from pathlib import Path
from typing import Any

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push.dispatcher import (  # noqa: E402
    ACCEPTED_KINDS,
    CANONICAL_KINDS,
    LOOP_KIND_COPY,
    LOOP_KINDS,
    PushDispatcher,
)
from openhands.server.push.config import PushConfig  # noqa: E402


class _RecordingFCMClient:
    """Minimal async stand-in mirroring `test_dispatcher_kind_mapping.py`."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
        snapshot: dict[str, Any] = {}
        for key, value in message.items():
            snapshot[key] = dict(value) if isinstance(value, dict) else value
        self.calls.append(snapshot)
        return {'name': f'projects/test/messages/{len(self.calls)}'}


def _make_config() -> PushConfig:
    """A `PushConfig` whose `fcm_enabled` is True (no real service account)."""
    return PushConfig(
        db_path=Path('/tmp/test-push.db'),  # noqa: S108 — never touched here
        service_account_path=None,
        service_account={
            'project_id': 'test-project',
            'private_key': 'PEM',
            'client_email': 'svc@test.iam.gserviceaccount.com',
        },
    )


@pytest.mark.parametrize('kind', sorted(LOOP_KINDS))
def test_loop_kind_appears_verbatim_in_data_block(kind: str):
    """Each loop kind reaches FCM as exactly that string (no aliasing)."""
    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
    )

    asyncio.run(
        dispatcher.send_for_event(
            user_id='user-a',
            conversation_id='550e8400-e29b-41d4-a716-446655440000',
            kind=kind,
            title=LOOP_KIND_COPY[kind][0],
            body=LOOP_KIND_COPY[kind][1],
        )
    )

    assert len(fcm.calls) == 1, (
        f'kind={kind!r} should produce exactly one topic-targeted send '
        f'with session_factory=None; got {len(fcm.calls)}'
    )
    (message,) = fcm.calls
    data = message['data']
    assert data['kind'] == kind, (
        f'wire `data.kind` must equal {kind!r}; got {data["kind"]!r}'
    )
    assert type(data['kind']) is str


def test_loop_kinds_are_outside_canonical_but_inside_accepted():
    """Loop kinds ride `ACCEPTED_KINDS`, never `CANONICAL_KINDS` (§1 contract)."""
    assert LOOP_KINDS == frozenset({'loop_completed', 'loop_halted'})
    assert LOOP_KINDS.isdisjoint(CANONICAL_KINDS), (
        'loop kinds must NOT leak into the §1 chat-state CANONICAL_KINDS set'
    )
    assert LOOP_KINDS <= ACCEPTED_KINDS, (
        'loop kinds must be relayable via ACCEPTED_KINDS'
    )


def test_every_loop_kind_has_sensible_default_copy():
    """`LOOP_KIND_COPY` maps every loop kind to a non-empty (title, body)."""
    assert set(LOOP_KIND_COPY) == set(LOOP_KINDS), (
        'LOOP_KIND_COPY must cover exactly the loop kinds'
    )
    for kind, copy in LOOP_KIND_COPY.items():
        title, body = copy
        assert title.strip(), f'{kind!r} default title must be non-empty'
        assert body.strip(), f'{kind!r} default body must be non-empty'
