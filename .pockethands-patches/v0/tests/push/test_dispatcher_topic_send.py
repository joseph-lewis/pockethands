"""Topic-send fan-out test for `openhands.server.push.dispatcher` (T-FCM-S11).

PRD: `.ralph/prd.md` §1 (payload contract — `data.conversation_id` + canonical
`data.kind`; optional `notification` block when title/body are set) and
§2.2 (primary topic-targeted send to `conversations.<conversation_id>`).

Acceptance gate per tracker T-FCM-S11: with the FCM client mocked, calling
`send_for_event` must emit exactly ONE topic-targeted message with the right
payload structure per §1. This file stays narrowly scoped to the topic leg —
the direct-fan-out leg (T-FCM-S12), retry policy (T-FCM-S13), unconfigured
no-op (T-FCM-S14), and kind canonicalisation (T-FCM-S15) each get their
own file.

To isolate the topic leg, the dispatcher is built with `session_factory=None`
so `_list_tokens_for_user` returns `[]` and no direct sends happen — the only
call into the mocked FCM client is the topic one.
"""
from __future__ import annotations

import asyncio
from pathlib import Path
from typing import Any

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push.config import PushConfig  # noqa: E402
from openhands.server.push.dispatcher import (  # noqa: E402
    TOPIC_PREFIX,
    PushDispatcher,
)


# --------------------------------------------------------------------------
# Helpers / fakes
# --------------------------------------------------------------------------


class _RecordingFCMClient:
    """Minimal async stand-in for `fcm_client.FCMClient`.

    Records every `send()` call as a deep-ish copy of the outbound message
    so tests can assert on the payload shape without exposing themselves to
    later in-place mutation by the dispatcher.
    """

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
        # Copy one level deep so nested `data` / `notification` dicts are
        # captured at their call-time state, not whatever a later send
        # mutates them to.
        snapshot: dict[str, Any] = {}
        for key, value in message.items():
            snapshot[key] = dict(value) if isinstance(value, dict) else value
        self.calls.append(snapshot)
        return {'name': f'projects/test/messages/{len(self.calls)}'}


def _make_config() -> PushConfig:
    """Build a `PushConfig` whose `fcm_enabled` is True.

    The dispatcher's `fcm_enabled` gate is `config.fcm_enabled AND
    fcm_client is not None`. `PushConfig.fcm_enabled` returns True iff
    `service_account is not None`, so we hand it a trivially-valid mapping.
    No file IO, no real service-account JSON.
    """
    return PushConfig(
        db_path=Path('/tmp/test-push.db'),  # noqa: S108 — never touched in this test
        service_account_path=None,
        service_account={
            'project_id': 'test-project',
            'private_key': 'PEM',
            'client_email': 'svc@test.iam.gserviceaccount.com',
        },
    )


# --------------------------------------------------------------------------
# Topic-leg acceptance gate
# --------------------------------------------------------------------------


def test_send_for_event_emits_exactly_one_topic_send():
    """No registered tokens → exactly ONE topic-targeted FCM send.

    With `session_factory=None` the direct-fan-out leg has no work to do,
    so `_send_with_retry` is invoked exactly once — for the topic. This
    pins the §1 / §2.2 contract: the topic send is the primary delivery
    path and it fires on every event.
    """
    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
    )

    sends = asyncio.run(
        dispatcher.send_for_event(
            user_id='user-a',
            conversation_id='550e8400-e29b-41d4-a716-446655440000',
            kind='finished',
            title='Agent finished',
            body='5 files changed',
        )
    )

    assert sends == 1
    assert len(fcm.calls) == 1


def test_topic_send_targets_conversations_dot_conversation_id():
    """The topic key must be `conversations.<conversation_id>` exactly.

    The Flutter client subscribes to that topic name in
    `FirebasePushNotificationService.subscribeToConversation`; the server
    MUST mirror that naming or the push lands in the void.
    """
    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
    )

    cid = '550e8400-e29b-41d4-a716-446655440000'
    asyncio.run(
        dispatcher.send_for_event(
            user_id='user-a',
            conversation_id=cid,
            kind='finished',
            title='Agent finished',
            body='5 files changed',
        )
    )

    assert TOPIC_PREFIX == 'conversations.'
    (message,) = fcm.calls
    assert message.get('topic') == f'conversations.{cid}'
    # Topic-targeted sends MUST NOT also carry a `token` field — FCM HTTP v1
    # rejects messages that name more than one target.
    assert 'token' not in message


def test_topic_payload_carries_canonical_kind_and_required_data_block():
    """`data.conversation_id` + `data.kind` (canonical) MUST be present.

    Per PRD §1, the client-side decoder drops messages whose `data.conversation_id`
    is missing/empty, and the wire format MUST use canonical kind strings
    (`finished` / `error` / `awaiting_input`) — aliases are a defensive
    client-side measure, not a server contract.
    """
    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
    )

    cid = '550e8400-e29b-41d4-a716-446655440000'
    asyncio.run(
        dispatcher.send_for_event(
            user_id='user-a',
            conversation_id=cid,
            kind='finished',
            title='Agent finished',
            body='5 files changed',
        )
    )

    (message,) = fcm.calls
    data = message['data']
    assert data['conversation_id'] == cid
    assert data['kind'] == 'finished'
    assert data['title'] == 'Agent finished'
    assert data['body'] == '5 files changed'
    # FCM `data` block is string-only; no nested objects, no non-string values.
    for key, value in data.items():
        assert isinstance(key, str)
        assert isinstance(value, str)


def test_topic_payload_includes_notification_block_when_title_or_body_set():
    """`notification` block is included whenever `title` or `body` is set.

    Per PRD §1 the OS-rendered tray notification needs the `notification`
    block — without it the device gets a silent data-only push, which is
    fine for live foreground delivery but defeats the cold-start UX.
    `build_payload` emits the block whenever EITHER `title` or `body` is set.
    """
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
            kind='finished',
            title='Agent finished',
            body='5 files changed',
        )
    )

    (message,) = fcm.calls
    assert message['notification'] == {
        'title': 'Agent finished',
        'body': '5 files changed',
    }


def test_topic_payload_omits_notification_block_when_no_title_or_body():
    """No `title` and no `body` → no `notification` block (data-only push).

    PRD §1 marks the `notification` block as OPTIONAL — only present when
    you actually want the OS to render a tray notification. A
    `send_for_event` with both title and body omitted MUST produce a
    data-only payload so the client decoder receives the bare contract.
    """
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
            kind='awaiting_input',
        )
    )

    (message,) = fcm.calls
    assert 'notification' not in message
    data = message['data']
    assert data == {
        'conversation_id': '550e8400-e29b-41d4-a716-446655440000',
        'kind': 'awaiting_input',
    }
