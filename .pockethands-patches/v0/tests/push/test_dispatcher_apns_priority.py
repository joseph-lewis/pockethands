"""APNs high-priority delivery + push-type + content fields (T-P2).

PRD: ``.ralph/prd.md`` (High-Priority Push Delivery) §1 root cause + T-P2.
The server's ``build_payload`` must stamp ``apns.headers["apns-priority"] = "10"``
and ``apns.headers["apns-push-type"] = "alert"`` plus
``apns.payload.aps["mutable-content"] = 1`` so APNs does NOT throttle/delay a
user-visible alert while the iPhone is LOCKED (the iOS analogue of the
Android-Doze deferral fixed by T-P1).

Acceptance gate (PRD T-P2 "Verify"):

1. ``build_payload(..., title/body)`` returns
   ``message["apns"]["headers"]["apns-priority"] == "10"``,
   ``message["apns"]["headers"]["apns-push-type"] == "alert"``,
   ``message["apns"]["payload"]["aps"]["mutable-content"] == 1``, and the
   existing ``aps.sound`` is PRESERVED (no regression to T-S4).
2. A ``title=None, body=None`` (data-only) call emits NO ``apns`` block — no
   notification to render ⇒ no headers/content (no regression to the data-only
   contract).

``apns-priority`` / ``apns-push-type`` are HTTP/2 request headers (NOT inside
``aps``) per the APNs HTTP v1 envelope, so they ride ``apns.headers`` — pinned
here because the placement is easy to get wrong (PRD §6.4).
"""
from __future__ import annotations

import pytest

pytest.importorskip('sqlalchemy')

from openhands.server.push.dispatcher import build_payload  # noqa: E402


_IOS_SOUND = "gocode_notify.caf"


def test_apns_headers_and_content_present_with_title_and_body() -> None:
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title="Agent finished",
        body="Your task is done.",
        target={"topic": "gocode_c1"},
    )

    assert message["apns"]["headers"]["apns-priority"] == "10"
    assert message["apns"]["headers"]["apns-push-type"] == "alert"
    assert message["apns"]["payload"]["aps"]["mutable-content"] == 1
    # The existing branded sound is preserved alongside the new fields (T-S4).
    assert message["apns"]["payload"]["aps"]["sound"] == _IOS_SOUND


def test_apns_headers_present_with_only_title() -> None:
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title="Just a title",
        body=None,
        target={"token": "tok123"},
    )

    assert message["apns"]["headers"]["apns-priority"] == "10"
    assert message["apns"]["headers"]["apns-push-type"] == "alert"
    assert message["apns"]["payload"]["aps"]["mutable-content"] == 1
    assert message["apns"]["payload"]["aps"]["sound"] == _IOS_SOUND


def test_apns_headers_present_with_only_body() -> None:
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title=None,
        body="Just a body",
        target={"token": "tok123"},
    )

    assert message["apns"]["headers"]["apns-priority"] == "10"
    assert message["apns"]["headers"]["apns-push-type"] == "alert"
    assert message["apns"]["payload"]["aps"]["mutable-content"] == 1
    assert message["apns"]["payload"]["aps"]["sound"] == _IOS_SOUND


def test_data_only_push_has_no_apns_block() -> None:
    """A data-only push (no title, no body) renders no OS notification, so
    NEITHER the apns headers nor the content fields must appear — no ``apns``
    block at all (no regression to the data-only contract)."""
    message = build_payload(
        conversation_id="c1",
        kind="finished",
        title=None,
        body=None,
        target={"topic": "gocode_c1"},
    )

    assert "notification" not in message
    assert "apns" not in message
