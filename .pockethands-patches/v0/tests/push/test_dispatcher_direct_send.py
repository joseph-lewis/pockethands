"""Direct-fan-out test for `openhands.server.push.dispatcher` (T-FCM-S12).

PRD: `.ralph/prd.md` §1 (payload contract — `data.conversation_id` + canonical
`data.kind`; one send per registered device token), §2.2 (the dispatcher
ALSO sends one direct send per token in the user's list, on top of the
topic-targeted send — covers cold-start devices that have not subscribed
to the per-conversation topic yet), and §5.6 (per-user isolation — only the
calling user's tokens get a direct send; other users' tokens are silent).

Acceptance gate per tracker T-FCM-S12: register two device tokens for the
same user, call `send_for_event`, assert one topic send + two direct sends.
The topic-leg-only contract lives in `test_dispatcher_topic_send.py`
(T-FCM-S11); the retry policy lives in `test_dispatcher_retry.py`
(T-FCM-S13); the unconfigured no-op lives in `test_dispatcher_unconfigured.py`
(T-FCM-S14). This file stays narrowly scoped to the *fan-out arithmetic* of
the direct leg.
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
from openhands.server.push.models import (  # noqa: E402
    DeviceToken,
    init_db,
    make_engine,
    make_session_factory,
)


# --------------------------------------------------------------------------
# Helpers / fakes
# --------------------------------------------------------------------------


class _RecordingFCMClient:
    """Minimal async stand-in for `fcm_client.FCMClient`.

    Records every `send()` call as a one-level-deep snapshot of the outbound
    message so tests can assert on the payload shape without exposing
    themselves to later in-place mutation by the dispatcher. Mirrors the
    stand-in in `test_dispatcher_topic_send.py` to keep payload-shape
    assertions consistent across legs.
    """

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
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


def _make_session_factory(tmp_path: Path):
    """Build a SQLite-backed session factory rooted in `tmp_path`.

    Real file (not `:memory:`) so the schema is visible across the
    `asyncio.to_thread` hop the dispatcher uses to query tokens.
    """
    engine = make_engine(str(tmp_path / 'push-direct-send.db'))
    init_db(engine)
    return make_session_factory(engine)


def _seed_tokens(session_factory, user_id: str, tokens: list[tuple[str, str]]) -> None:
    """Insert `(fcm_token, platform)` rows for `user_id` directly via the ORM.

    Bypasses the HTTP route so this test stays focused on the dispatcher's
    direct-fan-out behaviour rather than re-litigating registration (which
    `test_routes_device_tokens.py` already covers).
    """
    with session_factory() as session:
        for fcm_token, platform in tokens:
            session.add(
                DeviceToken(
                    user_id=user_id,
                    fcm_token=fcm_token,
                    platform=platform,
                )
            )
        session.commit()


# --------------------------------------------------------------------------
# Direct-fan-out acceptance gate
# --------------------------------------------------------------------------


def test_two_tokens_for_same_user_produce_one_topic_plus_two_direct_sends(tmp_path):
    """Two registered tokens for the calling user → 1 topic send + 2 direct sends.

    This is the T-FCM-S12 acceptance assertion verbatim. The dispatcher's
    fan-out arithmetic is: one topic-targeted send (regardless of token count)
    plus exactly one direct send per row in `device_tokens` for `user_id`.
    Total successful send count returned by `send_for_event` must be 3
    (1 topic + 2 direct), and `fcm.calls` must hold exactly those three
    messages.
    """
    session_factory = _make_session_factory(tmp_path)
    _seed_tokens(
        session_factory,
        user_id='user-a',
        tokens=[
            ('token-android-aaaaaaaa', 'android'),
            ('token-ios-bbbbbbbb', 'ios'),
        ],
    )

    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=session_factory,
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

    assert sends == 3
    assert len(fcm.calls) == 3


def test_topic_send_fires_before_direct_sends_with_correct_target(tmp_path):
    """Topic leg fires first; direct legs follow with `{token: ...}` targets.

    Order matters operationally: the topic delivery is the primary path
    (PRD §1) and the direct sends are the cold-start fallback (PRD §2.2).
    Asserting the call sequence pins the fan-out policy so a future refactor
    can't quietly invert it — e.g. by emitting direct sends first and
    leaving the topic as an afterthought.
    """
    session_factory = _make_session_factory(tmp_path)
    _seed_tokens(
        session_factory,
        user_id='user-a',
        tokens=[
            ('token-android-aaaaaaaa', 'android'),
            ('token-ios-bbbbbbbb', 'ios'),
        ],
    )

    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=session_factory,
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

    first, second, third = fcm.calls
    # Topic leg first.
    assert first.get('topic') == f'{TOPIC_PREFIX}{cid}'
    assert 'token' not in first
    # Direct legs follow — each names exactly one device token, never a topic.
    direct_tokens = {second['token'], third['token']}
    assert direct_tokens == {'token-android-aaaaaaaa', 'token-ios-bbbbbbbb'}
    for message in (second, third):
        assert 'topic' not in message


def test_direct_send_payloads_carry_canonical_data_block(tmp_path):
    """Every direct-leg payload carries the same canonical `data` block as the topic.

    The only diff between the topic message and a direct message is the
    `target` (`{topic: ...}` vs `{token: ...}`). The `data` block — which is
    what the Flutter decoder reads (`decodeRemoteMessage` per §1) — must be
    identical across legs so the same client logic handles both delivery
    paths. The `notification` block must also be present when title/body
    are set, so the OS-rendered tray notification works for both paths.
    """
    session_factory = _make_session_factory(tmp_path)
    _seed_tokens(
        session_factory,
        user_id='user-a',
        tokens=[
            ('token-android-aaaaaaaa', 'android'),
            ('token-ios-bbbbbbbb', 'ios'),
        ],
    )

    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=session_factory,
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

    expected_data = {
        'conversation_id': cid,
        'kind': 'finished',
        'title': 'Agent finished',
        'body': '5 files changed',
    }
    # `data.title` stays raw (above) for the client's own decoration; the
    # OS-rendered `notification.title` is decorated server-side with the
    # per-kind status emoji (`finished` → ✅). No source label here (no
    # `data_extra`), so it's "<emoji> <title>".
    expected_notification = {
        'title': '✅ Agent finished',
        'body': '5 files changed',
    }
    direct_messages = [m for m in fcm.calls if 'token' in m]
    assert len(direct_messages) == 2
    for message in direct_messages:
        assert message['data'] == expected_data
        assert message['notification'] == expected_notification
        # FCM `data` is string-only — re-pin the contract on the direct leg too.
        for key, value in message['data'].items():
            assert isinstance(key, str)
            assert isinstance(value, str)


def test_only_calling_users_tokens_get_direct_sends(tmp_path):
    """User B's tokens MUST NOT receive a direct send when A's event fires.

    PRD §2.3 is the single highest-priority correctness invariant for this
    subsystem: the dispatcher must scope its token lookup by `user_id`.
    Seed two users, fire an event for user A, assert user B's tokens never
    show up in the FCM client's recorded calls. This is a dispatcher-level
    mirror of the route-level isolation gate in
    `test_routes_isolation.py` — both layers need their own assertion
    because either one regressing alone would breach the invariant.
    """
    session_factory = _make_session_factory(tmp_path)
    _seed_tokens(
        session_factory,
        user_id='user-a',
        tokens=[
            ('token-A-1-aaaaaaaa', 'android'),
            ('token-A-2-bbbbbbbb', 'ios'),
        ],
    )
    _seed_tokens(
        session_factory,
        user_id='user-b',
        tokens=[
            ('token-B-1-cccccccc', 'android'),
        ],
    )

    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=session_factory,
    )

    sends = asyncio.run(
        dispatcher.send_for_event(
            user_id='user-a',
            conversation_id='550e8400-e29b-41d4-a716-446655440000',
            kind='finished',
        )
    )

    # 1 topic + 2 direct for user A, none for user B.
    assert sends == 3
    direct_tokens = {m['token'] for m in fcm.calls if 'token' in m}
    assert direct_tokens == {'token-A-1-aaaaaaaa', 'token-A-2-bbbbbbbb'}
    assert 'token-B-1-cccccccc' not in direct_tokens
