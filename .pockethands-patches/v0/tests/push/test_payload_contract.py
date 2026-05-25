"""Payload contract round-trip test (T-FCM-S20).

PRD: ``.ralph/prd.md`` §1 (payload contract — `data.conversation_id` +
canonical `data.kind`, optional `data.title` / `data.body`, optional
`notification` block) and §0 ("payload that the existing Flutter
`FirebasePushNotificationService.decodeRemoteMessage()` decoder accepts
unchanged").

Acceptance gate per tracker T-FCM-S20 verbatim: "produce a sample payload
via `dispatcher.send_for_event()`, then assert it matches the structure
documented in `pockethands/lib/services/firebase_push_notification_service.dart`
`decodeRemoteMessage()`. (Read the Dart file as a fixture, parse out the
expected keys, assert.)"

The other dispatcher test files (T-FCM-S11/S12/S15) pin the wire shape
*from the server side*. This file is the only one that closes the loop
against the *client side* — by reading the Dart decoder source as a
fixture and asserting the dispatcher emits a payload the decoder would
not drop. The Dart file is treated as the canonical contract; any future
divergence in the decoder is caught here.

Two complementary strategies are used:

1. **Static fixture parse.** Regex the Dart source for every
   `data['<key>']` read inside `decodeRemoteMessage`, and every `case
   '<alias>':` arm inside `_parseKind`. Those parsed sets are the
   ground-truth contract for what keys the wire must carry and what
   `kind` strings are decodable. The dispatcher payload must satisfy
   them.

2. **Python port of the decoder.** A small `_py_decode_remote_message`
   that mirrors the Dart `decodeRemoteMessage` logic — required-field
   gating, notification-block fallback for title/body, alias-tolerant
   kind parsing. Each canonical kind is sent through the dispatcher,
   then through the Python port, and asserted to round-trip to a
   non-None decoded value. Catches the failure mode "dispatcher emits
   something the decoder silently drops".
"""
from __future__ import annotations

import asyncio
import re
from pathlib import Path
from typing import Any, Optional

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push.config import PushConfig  # noqa: E402
from openhands.server.push.dispatcher import (  # noqa: E402
    CANONICAL_KINDS,
    TOPIC_PREFIX,
    PushDispatcher,
)


# --------------------------------------------------------------------------
# Dart-decoder fixture wiring
# --------------------------------------------------------------------------

# This test file lives at
#   .pockethands-patches/v0/tests/push/test_payload_contract.py
# so the repo root (the parent of `pockethands/`) is parents[4].
DART_DECODER_PATH = (
    Path(__file__).resolve().parents[4]
    / 'pockethands' / 'lib' / 'services' / 'firebase_push_notification_service.dart'
)

# `data['<key>']` reads in the Dart decoder. The decoder uses single-quoted
# string literals exclusively for these accesses; pinning the regex to that
# convention catches any future addition to the decoder's `data` keyset.
_DATA_READ_PATTERN = re.compile(r"data\['([a-z_]+)'\]")

# `case '<alias>':` arms inside the `_parseKind` switch. Captures both
# canonical and alias kind strings the decoder will recognise.
_KIND_CASE_PATTERN = re.compile(r"case '([a-z_]+)':")

# Topic-naming string the Dart client subscribes with. Pinned literally so
# any rename on the client side breaks the contract test instead of silently
# misrouting pushes in production.
_DART_SUBSCRIBE_TOPIC_LITERAL = "'conversations.$conversationId'"


def _read_dart_decoder_source() -> str:
    """Load the Dart decoder source as the contract fixture.

    A missing file is treated as a hard failure rather than a skip — this
    test exists *because* the Dart file is the source of truth, so its
    absence is a real regression, not an environment quirk.
    """
    assert DART_DECODER_PATH.exists(), (
        f'Dart decoder fixture missing — expected at {DART_DECODER_PATH}. '
        'The contract test must be regenerated if the Flutter file moved.'
    )
    return DART_DECODER_PATH.read_text(encoding='utf-8')


def _extract_required_data_keys(src: str) -> set[str]:
    """Every `data['X']` key the Dart decoder reads from the FCM `data` block."""
    return set(_DATA_READ_PATTERN.findall(src))


def _extract_accepted_kind_aliases(src: str) -> set[str]:
    """Every case-string in `_parseKind` — both canonical and aliases."""
    return set(_KIND_CASE_PATTERN.findall(src))


# --------------------------------------------------------------------------
# Python port of the Dart `decodeRemoteMessage()` for round-trip checks
# --------------------------------------------------------------------------


class _PyRemoteMessage:
    """Minimal stand-in for Flutter's `RemoteMessage` — just enough surface
    for `_py_decode_remote_message`."""

    def __init__(
        self,
        data: dict[str, str],
        notification: Optional[dict[str, str]] = None,
    ) -> None:
        self.data = data
        self.notification = notification


def _py_parse_kind(raw: str) -> Optional[str]:
    """Port of Dart `_parseKind` — alias-tolerant, returns canonical or None."""
    r = raw.lower()
    if r in ('finished', 'done', 'stopped'):
        return 'finished'
    if r in ('error', 'errored', 'failed'):
        return 'error'
    if r in ('awaiting_input', 'awaitinginput', 'needs_input'):
        return 'awaiting_input'
    return None


def _py_decode_remote_message(msg: _PyRemoteMessage) -> Optional[dict[str, Any]]:
    """Port of Dart `decodeRemoteMessage` — drops on missing required fields,
    falls back to the `notification` block for title/body."""
    data = msg.data
    conversation_id = data.get('conversation_id')
    kind_str = data.get('kind')
    if not conversation_id:
        return None
    if not kind_str:
        return None
    kind = _py_parse_kind(kind_str)
    if kind is None:
        return None
    notif = msg.notification or {}
    title = data.get('title') or notif.get('title')
    body = data.get('body') or notif.get('body')
    return {
        'conversation_id': conversation_id,
        'kind': kind,
        'title': title,
        'body': body,
    }


# --------------------------------------------------------------------------
# Dispatcher harness (shape-matched to the other dispatcher tests)
# --------------------------------------------------------------------------


class _RecordingFCMClient:
    """Async stand-in for `fcm_client.FCMClient` that snapshots every send."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    async def send(self, message: dict[str, Any]) -> dict[str, Any]:
        snapshot: dict[str, Any] = {}
        for key, value in message.items():
            snapshot[key] = dict(value) if isinstance(value, dict) else value
        self.calls.append(snapshot)
        return {'name': f'projects/test/messages/{len(self.calls)}'}


def _make_config() -> PushConfig:
    """Build a `PushConfig` whose `fcm_enabled` resolves True without IO."""
    return PushConfig(
        db_path=Path('/tmp/test-push.db'),  # noqa: S108 — never touched
        service_account_path=None,
        service_account={
            'project_id': 'test-project',
            'private_key': 'PEM',
            'client_email': 'svc@test.iam.gserviceaccount.com',
        },
    )


_TEST_CONVERSATION_ID = '550e8400-e29b-41d4-a716-446655440000'
_TEST_USER_ID = 'user-a'
_TEST_TITLE = 'Agent finished'
_TEST_BODY = '5 files changed'


def _sample_topic_payload(
    *,
    kind: str = 'finished',
    title: Optional[str] = _TEST_TITLE,
    body: Optional[str] = _TEST_BODY,
) -> dict[str, Any]:
    """Drive `dispatcher.send_for_event()` end-to-end and return the topic
    message it pushed onto the (mocked) FCM client.

    `session_factory=None` is the standard isolation lever used across the
    other dispatcher tests — it makes the direct-fan-out leg a no-op so the
    one captured call is unambiguously the topic send.
    """
    fcm = _RecordingFCMClient()
    dispatcher = PushDispatcher(
        config=_make_config(),
        fcm_client=fcm,
        session_factory=None,
    )
    asyncio.run(
        dispatcher.send_for_event(
            user_id=_TEST_USER_ID,
            conversation_id=_TEST_CONVERSATION_ID,
            kind=kind,
            title=title,
            body=body,
        )
    )
    assert len(fcm.calls) == 1, (
        f'expected exactly one topic send with session_factory=None; '
        f'got {len(fcm.calls)}'
    )
    return fcm.calls[0]


# --------------------------------------------------------------------------
# Fixture-derived contract assertions
# --------------------------------------------------------------------------


def test_dart_decoder_fixture_is_readable_and_contains_expected_anchors():
    """Guard against the fixture being moved/emptied without us noticing.

    Pinning the two function names anchors the regex extraction below: if
    `decodeRemoteMessage` / `_parseKind` ever rename, the rest of the
    contract test would parse garbage and false-pass.
    """
    src = _read_dart_decoder_source()
    assert 'decodeRemoteMessage' in src, (
        f'Dart fixture {DART_DECODER_PATH} no longer defines decodeRemoteMessage'
    )
    assert '_parseKind' in src, (
        f'Dart fixture {DART_DECODER_PATH} no longer defines _parseKind'
    )


def test_decoder_data_keys_extract_to_the_documented_four():
    """Pin the decoded `data` keyset to {conversation_id, kind, title, body}.

    If the Dart decoder ever starts reading a new `data['X']` key, this
    assertion breaks and forces a deliberate update here — at which point
    the dispatcher's `build_payload` likely needs to grow the same key.
    Catching that drift at test-write time is the whole point of T-FCM-S20.
    """
    src = _read_dart_decoder_source()
    expected_keys = _extract_required_data_keys(src)
    assert expected_keys == {'conversation_id', 'kind', 'title', 'body'}, (
        f'Dart decoder data-key set drifted: {expected_keys}. '
        'Update the contract test (and likely build_payload) to match.'
    )


def test_decoder_accepted_kinds_include_all_canonical_forms():
    """Every canonical kind the dispatcher emits MUST be in the decoder's
    accepted alias set — otherwise the decoder would drop our messages.

    This is the *intersection* assertion; alias rejection on the wire is
    covered by `test_dispatcher_kind_mapping.py` (T-FCM-S15). Together they
    say: server emits canonical only, client accepts canonical (plus
    defensive aliases the server never uses).
    """
    src = _read_dart_decoder_source()
    accepted = _extract_accepted_kind_aliases(src)
    missing = CANONICAL_KINDS - accepted
    assert not missing, (
        f'Dart decoder no longer accepts canonical kinds {missing}; '
        'the server-side contract is broken.'
    )


def test_payload_supplies_every_data_key_the_decoder_reads():
    """Round-trip: every `data['X']` the decoder reads is present in the
    dispatcher payload when title/body are set.

    The decoder treats `conversation_id` + `kind` as required and `title` /
    `body` as optional (with notification-block fallback). With both title
    and body passed to `send_for_event`, ALL four keys must appear in the
    dispatcher's `data` block — anything less is a contract violation.
    """
    expected_keys = _extract_required_data_keys(_read_dart_decoder_source())
    message = _sample_topic_payload()
    data = message['data']
    missing = expected_keys - data.keys()
    assert not missing, (
        f'dispatcher payload missing keys the Dart decoder reads: {missing}; '
        f'payload data keys were {sorted(data.keys())}'
    )


def test_payload_kind_is_a_canonical_string_the_decoder_accepts():
    """For each canonical kind, the wire `data.kind` is exactly that
    canonical string AND is one the Dart decoder will resolve."""
    accepted = _extract_accepted_kind_aliases(_read_dart_decoder_source())
    for kind in sorted(CANONICAL_KINDS):
        message = _sample_topic_payload(kind=kind)
        wire_kind = message['data']['kind']
        assert wire_kind == kind, (
            f'expected canonical wire kind {kind!r}, got {wire_kind!r}'
        )
        assert wire_kind in accepted, (
            f'wire kind {wire_kind!r} is not in Dart decoder accepted set'
        )


def test_payload_data_block_is_string_only_per_fcm_http_v1_constraint():
    """FCM HTTP v1 rejects any non-string value inside `data`. The
    dispatcher payload MUST satisfy that constraint — otherwise FCM
    returns 400 and the message never reaches the decoder at all."""
    for kind in sorted(CANONICAL_KINDS):
        message = _sample_topic_payload(kind=kind)
        for key, value in message['data'].items():
            assert isinstance(key, str), f'data key {key!r} is not a str'
            assert type(value) is str, (
                f'data[{key!r}] type is {type(value).__name__}, must be str'
            )


# --------------------------------------------------------------------------
# Round-trip through the Python port of the decoder
# --------------------------------------------------------------------------


def test_dispatcher_payload_round_trips_through_decoder_for_every_canonical_kind():
    """Catch silent drops: feed each canonical-kind dispatcher payload into
    the Python port of the Dart decoder and assert it survives.

    The decoder returns `null` when required fields are missing OR when
    `kind` doesn't resolve. A non-None result here means the live Flutter
    decoder would deliver this exact payload to the listener pipeline.
    """
    for kind in sorted(CANONICAL_KINDS):
        message = _sample_topic_payload(kind=kind)
        msg = _PyRemoteMessage(
            data=message['data'],
            notification=message.get('notification'),
        )
        decoded = _py_decode_remote_message(msg)
        assert decoded is not None, (
            f'dispatcher payload for kind={kind!r} would be DROPPED by the '
            f'Dart decoder; payload was {message!r}'
        )
        assert decoded['conversation_id'] == _TEST_CONVERSATION_ID
        assert decoded['kind'] == kind
        assert decoded['title'] == _TEST_TITLE
        assert decoded['body'] == _TEST_BODY


def test_data_only_dispatcher_payload_still_round_trips_with_title_body_unset():
    """Even without title/body the dispatcher payload must round-trip.

    PRD §1 marks `title` and `body` as optional. The decoder must yield
    a non-None `PushNotification` for a bare conversation_id+kind payload.
    The decoder's returned `title` / `body` are simply None in that case.
    """
    message = _sample_topic_payload(kind='awaiting_input', title=None, body=None)
    msg = _PyRemoteMessage(
        data=message['data'],
        notification=message.get('notification'),
    )
    decoded = _py_decode_remote_message(msg)
    assert decoded is not None, (
        'bare-data-only dispatcher payload was dropped by the Dart decoder port'
    )
    assert decoded['conversation_id'] == _TEST_CONVERSATION_ID
    assert decoded['kind'] == 'awaiting_input'
    assert decoded['title'] is None
    assert decoded['body'] is None
    # And the dispatcher must NOT emit a notification block when both
    # title and body are None — that pins the "data-only push" code path
    # the decoder's notification-fallback branch is built for.
    assert 'notification' not in message, (
        'dispatcher emitted a `notification` block with no title/body; '
        'expected a data-only payload'
    )


def test_decoder_falls_back_to_notification_block_for_title_body():
    """Contract check on the decoder fallback path itself.

    The dispatcher today always mirrors `title` / `body` into the `data`
    block when they're set, so the decoder's `notification`-fallback path
    is exercised only by a hypothetical future emitter (or by an
    upstream service that builds the FCM message directly).
    Still, the *decoder contract* explicitly supports that path — pin it
    so any future dispatcher refactor that drops `data.title` / `data.body`
    in favour of pure `notification` block keeps working end-to-end.
    """
    msg = _PyRemoteMessage(
        data={
            'conversation_id': _TEST_CONVERSATION_ID,
            'kind': 'finished',
        },
        notification={'title': 'Tray title', 'body': 'Tray body'},
    )
    decoded = _py_decode_remote_message(msg)
    assert decoded is not None
    assert decoded['title'] == 'Tray title'
    assert decoded['body'] == 'Tray body'


def test_decoder_port_drops_message_missing_required_conversation_id():
    """Sanity check on the Python port — gives us confidence in the
    round-trip assertions above (a port that returned non-None for invalid
    input would mask a real dispatcher regression)."""
    msg = _PyRemoteMessage(data={'kind': 'finished'})
    assert _py_decode_remote_message(msg) is None
    msg2 = _PyRemoteMessage(data={'conversation_id': '', 'kind': 'finished'})
    assert _py_decode_remote_message(msg2) is None


def test_decoder_port_drops_message_with_unrecognised_kind():
    """Sanity check on the Python port — unrecognised kind must drop."""
    msg = _PyRemoteMessage(
        data={'conversation_id': _TEST_CONVERSATION_ID, 'kind': 'cancelled'},
    )
    assert _py_decode_remote_message(msg) is None


def test_decoder_port_accepts_each_documented_alias():
    """Sanity check on the Python port: each non-canonical alias the Dart
    decoder accepts must also be accepted by our port. Otherwise the
    round-trip test could silently false-pass by under-accepting.

    The aliases are scraped from the Dart source so a future addition to
    `_parseKind` is caught here too.
    """
    accepted = _extract_accepted_kind_aliases(_read_dart_decoder_source())
    for alias in sorted(accepted):
        msg = _PyRemoteMessage(
            data={
                'conversation_id': _TEST_CONVERSATION_ID,
                'kind': alias,
            },
        )
        decoded = _py_decode_remote_message(msg)
        assert decoded is not None, (
            f'Python decoder port rejected alias {alias!r} that the Dart '
            'decoder accepts; the port has drifted from the fixture.'
        )
        assert decoded['kind'] in CANONICAL_KINDS


# --------------------------------------------------------------------------
# Topic-naming contract (client-subscribed topic ↔ server-published topic)
# --------------------------------------------------------------------------


def test_topic_target_matches_client_subscription_topic_format():
    """Server publishes to `conversations.<conversation_id>` (TOPIC_PREFIX +
    cid); Flutter subscribes with the same literal in
    `subscribeToConversation`. Asserting both ends use that exact format
    catches the failure mode "server publishes to a topic no one's
    listening on" — a silent zero-delivery regression that no other test
    would catch.
    """
    src = _read_dart_decoder_source()
    assert _DART_SUBSCRIBE_TOPIC_LITERAL in src, (
        f'Dart client topic literal changed; expected '
        f'{_DART_SUBSCRIBE_TOPIC_LITERAL} in {DART_DECODER_PATH}. '
        'Server TOPIC_PREFIX must move in lockstep.'
    )
    assert TOPIC_PREFIX == 'conversations.', (
        f'Server TOPIC_PREFIX changed to {TOPIC_PREFIX!r} — Dart client still '
        'subscribes to `conversations.<id>`; either revert or update both.'
    )

    message = _sample_topic_payload()
    assert message['topic'] == f'{TOPIC_PREFIX}{_TEST_CONVERSATION_ID}'
