"""Branded notification sound on the FCM payload (T-S4).

PRD: ``.ralph/prd.md`` (Custom Global Notification Sound — "rising bubble")
§2.2 + T-S4. The server's ``build_payload`` must add the platform-specific
``android`` / ``apns`` blocks naming the bundled sound so the OS plays the
branded tone on the BACKGROUND / cold-start path (where the OS — not the
Flutter client — renders the tray notification).

Acceptance gate (PRD T-S4 "Verify"):

1. ``build_payload(..., title="x")`` returns
   ``message["android"]["notification"]["sound"] == "gocode_notify"`` and
   ``message["apns"]["payload"]["aps"]["sound"] == "gocode_notify.caf"``.
2. A ``title=None, body=None`` (data-only) call emits NEITHER block — no
   notification to render ⇒ no sound, no empty platform blocks.

Sound-field placement is platform-specific and easy to get wrong (PRD §6.4):
Android resolves ``sound`` against ``res/raw/<name>`` with NO extension; iOS
resolves against the app bundle WITH extension. Both are pinned here.
"""
from __future__ import annotations

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push.dispatcher import build_payload  # noqa: E402


_ANDROID_SOUND = "gocode_notify"
_IOS_SOUND = "gocode_notify.caf"


def test_sound_blocks_present_when_notification_rendered() -> None:
    """A push that carries a title/body (OS renders the tray notification)
    must name the bundled sound in both platform blocks."""
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title="Agent finished",
        body="Your task is done.",
        target={"topic": "gocode_c1"},
    )

    assert message["android"]["notification"]["sound"] == _ANDROID_SOUND
    assert message["apns"]["payload"]["aps"]["sound"] == _IOS_SOUND
    # The notification block itself is still emitted (no regression).
    assert "notification" in message


def test_sound_present_with_only_title() -> None:
    """Either title OR body present is enough to render a notification, so
    the sound blocks must ride along whenever the notification block does."""
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title="Just a title",
        body=None,
        target={"token": "tok123"},
    )

    assert message["android"]["notification"]["sound"] == _ANDROID_SOUND
    assert message["apns"]["payload"]["aps"]["sound"] == _IOS_SOUND


def test_sound_present_with_only_body() -> None:
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title=None,
        body="Just a body",
        target={"token": "tok123"},
    )

    assert message["android"]["notification"]["sound"] == _ANDROID_SOUND
    assert message["apns"]["payload"]["aps"]["sound"] == _IOS_SOUND


def test_data_only_push_emits_neither_block() -> None:
    """A data-only push (no title, no body) renders no OS notification, so
    there is nothing for a sound to attach to — NEITHER platform block must
    appear, matching the no-regression / no-empty-tray-entry requirement."""
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title=None,
        body=None,
        target={"topic": "gocode_c1"},
    )

    assert "notification" not in message
    assert "android" not in message
    assert "apns" not in message


def test_sound_does_not_disturb_data_or_target() -> None:
    """Adding the sound blocks must not touch the string-only ``data`` dict
    or the ``target`` routing (deep-link / dedup contract unchanged)."""
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title="Agent finished",
        body="Done.",
        target={"token": "tok123"},
        data_extra={"source": "Cursor", "autopilot": "true"},
    )

    # Routing target preserved verbatim.
    assert message["token"] == "tok123"
    # data stays string-only and carries the canonical routing keys.
    assert message["data"]["conversation_id"] == "c1"
    assert message["data"]["kind"] == "finished"
    assert all(isinstance(v, str) for v in message["data"].values())
    # Sound lives in the platform blocks, never inside data.
    assert "sound" not in message["data"]
