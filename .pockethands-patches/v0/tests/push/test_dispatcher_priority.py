"""Android HIGH delivery priority + high-importance channel id (T-P1).

PRD: ``.ralph/prd.md`` (High-Priority Push Delivery — "notifications only
arrive when phone unlocked") §1 root cause + T-P1. The server's
``build_payload`` must stamp ``android.priority = "HIGH"`` and route the
OS-rendered tray notification to a high-importance channel via
``android.notification.channel_id`` so a backgrounded / locked phone is NOT
deferred under Doze / App Standby (the reported "only arrives on unlock" bug).

Acceptance gate (PRD T-P1 "Verify"):

1. ``build_payload(..., title/body)`` returns
   ``message["android"]["priority"] == "HIGH"`` and
   ``message["android"]["notification"]["channel_id"] == "gocode_push_high_v1"``.
2. A ``title=None, body=None`` (data-only) call emits NO ``android`` block —
   no notification to render ⇒ no priority/channel (no regression to the
   data-only contract).

The channel id MUST equal the Flutter client constant
``kBackgroundPushChannelId`` (foreground_push_presenter.dart) — single source
of truth, mirrored as ``ANDROID_PUSH_CHANNEL_ID`` in dispatcher.py.
"""
from __future__ import annotations

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push.dispatcher import (  # noqa: E402
    ANDROID_PUSH_CHANNEL_ID,
    build_payload,
)


def test_channel_id_constant_is_the_agreed_string() -> None:
    """Pin the single-source-of-truth channel id so a drift from the Flutter
    ``kBackgroundPushChannelId`` is caught here (risk #1)."""
    assert ANDROID_PUSH_CHANNEL_ID == "gocode_push_high_v1"


def test_android_priority_and_channel_present_with_title_and_body() -> None:
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title="Agent finished",
        body="Your task is done.",
        target={"topic": "gocode_c1"},
    )

    assert message["android"]["priority"] == "HIGH"
    assert (
        message["android"]["notification"]["channel_id"]
        == "gocode_push_high_v1"
    )
    # The existing branded sound is preserved alongside the new fields.
    assert message["android"]["notification"]["sound"] == "gocode_notify"


def test_android_priority_present_with_only_title() -> None:
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title="Just a title",
        body=None,
        target={"token": "tok123"},
    )

    assert message["android"]["priority"] == "HIGH"
    assert (
        message["android"]["notification"]["channel_id"]
        == ANDROID_PUSH_CHANNEL_ID
    )


def test_android_priority_present_with_only_body() -> None:
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title=None,
        body="Just a body",
        target={"token": "tok123"},
    )

    assert message["android"]["priority"] == "HIGH"
    assert (
        message["android"]["notification"]["channel_id"]
        == ANDROID_PUSH_CHANNEL_ID
    )


def test_data_only_push_has_no_android_block() -> None:
    """A data-only push (no title, no body) renders no OS notification, so
    NEITHER priority nor channel must appear — no ``android`` block at all."""
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title=None,
        body=None,
        target={"topic": "gocode_c1"},
    )

    assert "notification" not in message
    assert "android" not in message
