"""Ralph loop-event → unified dispatcher fan-out tests (Phase 7).

These tests pin the contract for ``openhands.server.push.ralph_events`` so a
loop hitting a question / halt / completion / queue-advance fires exactly one
push through the SAME unified :class:`PushDispatcher` + SAME per-user
``device_tokens`` set as the chat-state pushes (Gate 7 — one push path, no
second sender, no separate ``devices.json`` registry).

What each test covers:

1. ``test_each_ralph_kind_sends_once_with_kind_and_deeplink`` — parametrised
   over the four canonical ralph kinds. With ONE registered device token for
   the owning user, ``send_ralph_event`` fans out exactly 2 FCM messages
   (one topic-targeted + one direct token-targeted), BOTH carrying the
   canonical ``data.kind`` + ``data.conversation_id``, and the result reports
   the ``oh://conversations/<id>`` deep-link, ``send_attempted`` True,
   ``degraded_reason`` None, and ``successes == 2``.

2. ``test_isolation_loop_A_notify_never_sends_to_user_B_tokens`` — the
   per-user isolation invariant: a ralph event for user A (loop A's notify)
   must NEVER reach user B's device tokens. This is the adapter-level mirror
   of the dispatcher's own ``test_only_calling_users_tokens_get_direct_sends``
   and the route-level ``test_routes_isolation`` — every layer needs its own
   assertion because any one regressing alone breaches the invariant.

3. ``test_deeplink_shape_via_deep_link_for`` — cheap contract guard on the
   canonical ``oh://conversations/<id>`` link shape.

4. ``test_fcm_disabled_degrades_to_noop`` — when the dispatcher is not
   FCM-enabled the adapter degrades to a logged no-op
   (``degraded_reason == 'fcm_disabled'``, ``send_attempted`` False) and the
   FCM client receives zero messages — a push must never break the loop.

FCM is mocked end-to-end via a recording stand-in (mirrors
``test_dispatcher_direct_send.py``); the dispatcher itself is REAL and backed
by a real on-disk SQLite session factory so the token-isolation query is
genuinely exercised. No real FCM, no network.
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
from openhands.server.push.ralph_events import (  # noqa: E402
    RALPH_ADVANCED,
    RALPH_COMPLETED,
    RALPH_HALTED,
    RALPH_QUESTION,
    deep_link_for,
    send_ralph_event,
)


# --------------------------------------------------------------------------
# Helpers / fakes (mirrors test_dispatcher_direct_send.py)
# --------------------------------------------------------------------------


class _RecordingFCMClient:
    """Minimal async stand-in for `fcm_client.FCMClient`.

    Records every `send()` call as a one-level-deep snapshot of the outbound
    message so tests can assert on the payload shape without exposing
    themselves to later in-place mutation by the dispatcher. Mirrors the
    stand-in in the sibling dispatcher tests to keep payload-shape assertions
    consistent across legs.
    """

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
        snapshot: dict[str, Any] = {}
        for key, value in message.items():
            snapshot[key] = dict(value) if isinstance(value, dict) else value
        self.calls.append(snapshot)
        return {'name': f'projects/test/messages/{len(self.calls)}'}


def _make_config(*, fcm_enabled: bool = True) -> PushConfig:
    """Build a `PushConfig` whose `fcm_enabled` is `fcm_enabled`.

    The dispatcher's `fcm_enabled` gate is `config.fcm_enabled AND
    fcm_client is not None`. `PushConfig.fcm_enabled` returns True iff
    `service_account is not None`, so we hand it a trivially-valid mapping
    (enabled) or None (disabled). No file IO, no real service-account JSON.
    """
    service_account = (
        {
            'project_id': 'test-project',
            'private_key': 'PEM',
            'client_email': 'svc@test.iam.gserviceaccount.com',
        }
        if fcm_enabled
        else None
    )
    return PushConfig(
        db_path=Path('/tmp/test-push.db'),  # noqa: S108 — never touched in this test
        service_account_path=None,
        service_account=service_account,
    )


def _make_session_factory(tmp_path: Path):
    """Build a SQLite-backed session factory rooted in `tmp_path`.

    Real file (not `:memory:`) so the schema is visible across the
    `asyncio.to_thread` hop the dispatcher uses to query tokens.
    """
    engine = make_engine(str(tmp_path / 'push-ralph-events.db'))
    init_db(engine)
    return make_session_factory(engine)


def _seed_tokens(session_factory, user_id: str, tokens: list[tuple[str, str]]) -> None:
    """Insert `(fcm_token, platform)` rows for `user_id` directly via the ORM.

    Bypasses the HTTP route so this test stays focused on the ralph adapter's
    fan-out behaviour rather than re-litigating registration.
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


async def _noop_sleep(_seconds: float) -> None:
    """No-op async sleep so retry backoff never waits wall-clock seconds."""
    return None


def _make_dispatcher(session_factory, fcm, *, fcm_enabled: bool = True) -> PushDispatcher:
    return PushDispatcher(
        config=_make_config(fcm_enabled=fcm_enabled),
        fcm_client=fcm,
        session_factory=session_factory,
        sleep=_noop_sleep,
    )


# --------------------------------------------------------------------------
# 1. Each ralph kind → one send per leg, right kind + deep-link
# --------------------------------------------------------------------------


@pytest.mark.parametrize(
    'kind',
    [RALPH_QUESTION, RALPH_HALTED, RALPH_COMPLETED, RALPH_ADVANCED],
)
def test_each_ralph_kind_sends_once_with_kind_and_deeplink(tmp_path, kind):
    """Every ralph kind fans out exactly one topic + one direct send.

    With ONE registered device token for the owning user, the adapter rides
    the unified dispatcher to emit:
      * one topic-targeted send to `conversations.<id>`, and
      * one direct token-targeted send to the seeded token,
    BOTH carrying `data.kind == <kind>` + `data.conversation_id == <id>`. The
    `RalphEventResult` reports the canonical `oh://conversations/<id>`
    deep-link, an attempted send, no degrade, and `successes == 2`.
    """
    session_factory = _make_session_factory(tmp_path)
    _seed_tokens(
        session_factory,
        user_id='alice',
        tokens=[('tok-alice-aaaaaaaa', 'android')],
    )

    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)

    result = asyncio.run(
        send_ralph_event(
            dispatcher,
            kind=kind,
            user_id='alice',
            project_id='conv-1',
        )
    )

    # --- aggregate result contract ---
    assert result.kind == kind
    assert result.user_id == 'alice'
    assert result.conversation_id == 'conv-1'
    assert result.deep_link == 'oh://conversations/conv-1'
    assert result.send_attempted is True
    assert result.degraded_reason is None
    # 1 topic + 1 seeded token == 2 successful sends.
    assert result.successes == 2

    # --- wire-level fan-out: exactly two messages ---
    assert len(fcm.calls) == 2
    for message in fcm.calls:
        assert message['data']['kind'] == kind
        assert message['data']['conversation_id'] == 'conv-1'

    # Exactly one topic leg + one direct token leg, each targeting correctly.
    topic_messages = [m for m in fcm.calls if 'topic' in m]
    direct_messages = [m for m in fcm.calls if 'token' in m]
    assert len(topic_messages) == 1
    assert len(direct_messages) == 1
    assert topic_messages[0]['topic'] == f'{TOPIC_PREFIX}conv-1'
    assert 'token' not in topic_messages[0]
    assert direct_messages[0]['token'] == 'tok-alice-aaaaaaaa'
    assert 'topic' not in direct_messages[0]


# --------------------------------------------------------------------------
# 2. Per-user isolation — loop A's notify never reaches user B's tokens
# --------------------------------------------------------------------------


def test_isolation_loop_A_notify_never_sends_to_user_B_tokens(tmp_path):
    """Loop A's notify MUST NOT send to user B's device tokens.

    Seed `tok-A` for alice and `tok-B` for bob. Fire a `ralph_halted` event
    for alice; assert NONE of the emitted FCM messages target `tok-B`. The
    only legs that go out are the topic leg + alice's own `tok-A` direct leg.
    This is the per-user isolation guarantee at the ralph-adapter boundary.
    """
    session_factory = _make_session_factory(tmp_path)
    _seed_tokens(session_factory, user_id='alice', tokens=[('tok-A', 'android')])
    _seed_tokens(session_factory, user_id='bob', tokens=[('tok-B', 'ios')])

    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)

    result = asyncio.run(
        send_ralph_event(
            dispatcher,
            kind=RALPH_HALTED,
            user_id='alice',
            project_id='alice-conv',
        )
    )

    # 1 topic + 1 alice token == 2; bob's token contributes nothing.
    assert result.successes == 2
    assert result.degraded_reason is None

    direct_tokens = {m['token'] for m in fcm.calls if 'token' in m}
    assert direct_tokens == {'tok-A'}
    # The headline invariant: bob's token never appears in any sent message.
    assert 'tok-B' not in direct_tokens
    for message in fcm.calls:
        assert message.get('token') != 'tok-B'


# --------------------------------------------------------------------------
# 3. Deep-link shape contract guard
# --------------------------------------------------------------------------


def test_deeplink_shape_via_deep_link_for():
    """`deep_link_for` returns the canonical `oh://conversations/<id>` shape."""
    assert deep_link_for('xyz') == 'oh://conversations/xyz'
    # Conversation == project per PRD §3.1, so an arbitrary id round-trips.
    assert deep_link_for('alice-conv') == 'oh://conversations/alice-conv'


# --------------------------------------------------------------------------
# 4. FCM disabled → degraded no-op (a push must never break the loop)
# --------------------------------------------------------------------------


def test_fcm_disabled_degrades_to_noop(tmp_path):
    """An FCM-disabled dispatcher degrades to a logged no-op, sending nothing.

    No service-account JSON ⇒ `dispatcher.fcm_enabled` is False. The adapter
    must mark the no-op explicitly (`degraded_reason == 'fcm_disabled'`,
    `send_attempted` False, `successes == 0`) and the FCM client must receive
    ZERO messages — the loop is never broken by a dark FCM deploy.
    """
    session_factory = _make_session_factory(tmp_path)
    _seed_tokens(session_factory, user_id='alice', tokens=[('tok-A', 'android')])

    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm, fcm_enabled=False)

    result = asyncio.run(
        send_ralph_event(
            dispatcher,
            kind=RALPH_COMPLETED,
            user_id='alice',
            project_id='conv-1',
        )
    )

    assert result.degraded_reason == 'fcm_disabled'
    assert result.send_attempted is False
    assert result.successes == 0
    # Still reports the canonical deep-link even on the degraded path.
    assert result.deep_link == 'oh://conversations/conv-1'
    assert fcm.calls == []


# --------------------------------------------------------------------------
# 5. last_block_reason (capability-probe PRD §4.3 / T2) — carried to the halt
#    body + surfaced on the result/log dict for the dashboard.
# --------------------------------------------------------------------------


def test_last_block_reason_becomes_halt_body_and_is_surfaced(tmp_path):
    """A halt's `last_block_reason` becomes the push body and rides the result.

    When no explicit `detail` override is given, a `ralph_halted` event uses the
    `RALPH_BLOCKED:` marker as the tray body (so the user sees the SPECIFIC
    reason, not the generic "Your loop stopped"). The marker is also surfaced on
    the `RalphEventResult` / `as_log_dict()` so the `/notify` response + the
    dashboard show it.
    """
    session_factory = _make_session_factory(tmp_path)
    _seed_tokens(session_factory, user_id='alice', tokens=[('tok-A', 'android')])

    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)

    reason = (
        'RALPH_BLOCKED: context too long for cp/claude-sonnet-4-7 — the system '
        'prompt + rules + history exceeded its context window'
    )
    result = asyncio.run(
        send_ralph_event(
            dispatcher,
            kind=RALPH_HALTED,
            user_id='alice',
            project_id='conv-1',
            last_block_reason=reason,
        )
    )

    assert result.last_block_reason == reason
    assert result.as_log_dict()['last_block_reason'] == reason
    # The specific reason rode through as the FCM notification body.
    bodies = {m['notification']['body'] for m in fcm.calls if 'notification' in m}
    assert reason in bodies


def test_explicit_detail_overrides_last_block_reason_for_halt_body(tmp_path):
    """An explicit `detail` still wins over `last_block_reason` for the body.

    `last_block_reason` is only a fallback body source for a halt; a caller that
    passes an explicit `detail` keeps full control of the tray copy, while the
    marker is still surfaced on the result for the dashboard.
    """
    session_factory = _make_session_factory(tmp_path)
    _seed_tokens(session_factory, user_id='alice', tokens=[('tok-A', 'android')])

    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)

    result = asyncio.run(
        send_ralph_event(
            dispatcher,
            kind=RALPH_HALTED,
            user_id='alice',
            project_id='conv-1',
            detail='Custom halt copy',
            last_block_reason='RALPH_BLOCKED: model emitted no tool call',
        )
    )

    # detail wins for the body; the block reason is still surfaced on the result.
    assert result.last_block_reason == 'RALPH_BLOCKED: model emitted no tool call'
    bodies = {m['notification']['body'] for m in fcm.calls if 'notification' in m}
    assert bodies == {'Custom halt copy'}


def test_last_block_reason_does_not_override_non_halt_body(tmp_path):
    """`last_block_reason` only drives the body for a halt, not other kinds.

    A `ralph_completed`/`ralph_question` event keeps its own default body even if
    a stale `last_block_reason` is threaded through; the marker is still recorded
    on the result for observability.
    """
    session_factory = _make_session_factory(tmp_path)
    _seed_tokens(session_factory, user_id='alice', tokens=[('tok-A', 'android')])

    fcm = _RecordingFCMClient()
    dispatcher = _make_dispatcher(session_factory, fcm)

    result = asyncio.run(
        send_ralph_event(
            dispatcher,
            kind=RALPH_COMPLETED,
            user_id='alice',
            project_id='conv-1',
            last_block_reason='RALPH_BLOCKED: stale',
        )
    )

    assert result.last_block_reason == 'RALPH_BLOCKED: stale'
    bodies = {m['notification']['body'] for m in fcm.calls if 'notification' in m}
    # The completed default body, NOT the block reason.
    assert bodies == {'All tasks finished — tap to review.'}
