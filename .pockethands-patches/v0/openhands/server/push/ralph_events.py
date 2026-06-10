"""Ralph loop-event → FCM push adapter (Phase 7).

This module maps **Ralph loop-lifecycle events** onto the single unified
:class:`~openhands.server.push.dispatcher.PushDispatcher` so a loop hitting a
question / halt / completion / queue-advance fires exactly one push through the
SAME dispatcher + SAME per-user ``device_tokens`` set as the chat-state pushes
(Gate 7). There is intentionally NO second sender and NO separate
``devices.json`` registry — the legacy ``server/services/ralph_push.py`` CLI is
superseded by this path.

Canonical kinds (defined in ``dispatcher.RALPH_KINDS``):

* ``ralph_question``  — the loop escalated an in-loop clarification and is
  paused awaiting a human answer (Phase 5 ``async`` branch).
* ``ralph_halted``    — the loop ended on a non-clean terminal status
  (``RALPH_BLOCKED`` / repeated ``RALPH_ITER_FAIL``) and needs attention.
* ``ralph_completed`` — the loop finished cleanly (all tasks done).
* ``ralph_advanced``  — the queue auto-advanced to the next PRD (reused from
  the legacy ``queue_advanced`` concept).

Identity & isolation
---------------------
The owning ``user_id`` MUST be derived from the loop's ``RALPH_OH_JWT`` ``sub``
by the *caller* (the ``POST /api/v1/ralph/notify`` endpoint) — never from a
request body. This adapter takes the already-resolved ``user_id`` and the ralph
``project_id``; per PRD §3.1 a chat-launched loop's ``project_id`` IS its
originating ``conversation_id``, so ``conversation_id == project_id`` here.
``PushDispatcher`` only ever looks up tokens for that one ``user_id`` row, so a
loop can never push to another user's devices.

Deep-link
---------
The push deep-links via ``oh://conversations/<id>`` (the OpenHands scheme — NOT
the legacy ``pockethands://`` scheme). The wire payload carries
``conversation_id`` + ``kind``; the Flutter decoder (a separate Phase 7 task)
builds the ``oh://conversations/<id>`` link from those two fields. :func:`deep_link_for`
is exported so the endpoint + tests can assert the canonical link shape.

Best-effort
-----------
A push must NEVER break the loop. The dispatcher already swallows FCM-level
failures (partial-failure tolerant, 3-attempt backoff on 5xx) and returns a
success count; this adapter additionally contains any unexpected exception and
reports it as a degraded result instead of raising.

Delivery observability (Sentinel f_0f94d0 / f_126881)
-----------------------------------------------------
These are user-blocking paths, so every send emits ONE structured log line
carrying: event kind, resolved user/conversation, whether a send was attempted,
the delivered success count, and a degraded/no-op reason when nothing went out.
The per-token status codes + final per-token outcome are logged by the
dispatcher itself (its ``_send_with_retry`` ``leg`` lines) — this adapter
surfaces the aggregate outcome rather than swallowing it.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass
from typing import Any, Optional

from .dispatcher import RALPH_KINDS, PushDispatcher

logger = logging.getLogger(__name__)


# Canonical ralph loop-event kinds (re-exported from the dispatcher so callers
# import the single source of truth from here without reaching into dispatcher).
RALPH_QUESTION = "ralph_question"
RALPH_HALTED = "ralph_halted"
RALPH_COMPLETED = "ralph_completed"
RALPH_ADVANCED = "ralph_advanced"
# Synthesis-time clarifying question raised BEFORE the loop spawns (shared-spine
# PRD §5.3 / T6c). Distinct from the in-loop ``RALPH_QUESTION`` (which fires once
# the loop is running and the Oracle escalates): this one tells the user a "setup
# question before starting" is waiting, and is emitted only on a detached /
# server-side synthesis path (an interactive app already shows the card inline,
# so it does NOT push — see the ``/synthesize`` route's detached gate).
RALPH_SYNTH_QUESTION = "ralph_synth_question"
# Stall recovery — silent, never pushed (T-S5). Only effect is to reset the stall
# state machine to "armed" so the next ``ralph_waiting`` edge will push again.
RALPH_RESUMED = "ralph_resumed"

# The OpenHands deep-link scheme. Deliberately NOT ``pockethands://`` — the
# legacy ``ralph_push.py`` emitted ``pockethands://ralph/<id>``; this unified
# path uses ``oh://conversations/<id>`` so the decoder opens the conversation.
DEEP_LINK_PREFIX = "oh://conversations/"


def deep_link_for(conversation_id: str) -> str:
    """Return the canonical ``oh://conversations/<id>`` deep-link for a loop."""
    return f"{DEEP_LINK_PREFIX}{conversation_id}"


# Tiny tray-friendly default titles/bodies per kind. ``detail`` (free text from
# the notify endpoint) overrides the body when provided.
#
# User-facing vocabulary is "Autopilot", not "Ralph" (PRD §5.1 / AGENTS.md:
# user-facing = "Autopilot", internal = "Ralph"). These are the BASE title
# strings; the dispatcher's ``_decorated_title`` further prepends the status
# emoji + "Autopilot" badge, so e.g. ``ralph_completed`` renders as
# "✅ Autopilot — Autopilot finished". The internal ``RALPH_KINDS`` wire keys +
# ``source:"gocode"`` payload tag are deliberately left UNCHANGED — only the
# human-visible copy moved to the Autopilot vocabulary.
_DEFAULT_TITLES: dict[str, str] = {
    RALPH_QUESTION: "Autopilot needs your input",
    RALPH_HALTED: "Autopilot paused",
    RALPH_COMPLETED: "Autopilot finished",
    RALPH_ADVANCED: "Autopilot queue advanced",
    # §5.3: a SETUP question raised before the loop starts. Keeps "Autopilot" in
    # the base copy (§5.1 vocabulary) while reading distinctly from the in-loop
    # "Autopilot needs your input" — so the four tray states (setup-question /
    # in-loop-question / paused / finished) are tellable apart at a glance.
    RALPH_SYNTH_QUESTION: "Autopilot setup question",
    # T-S5: stall recovery — silent, never pushed. Title/body defined for API
    # consistency but will not be used in normal operation (the kind is not
    # push-worthy).
    RALPH_RESUMED: "Autopilot resumed",
}

_DEFAULT_BODIES: dict[str, str] = {
    RALPH_QUESTION: "A question is waiting — tap to answer.",
    RALPH_HALTED: "Your loop stopped and needs attention.",
    RALPH_COMPLETED: "All tasks finished — tap to review.",
    RALPH_ADVANCED: "Moved on to the next task in the queue.",
    RALPH_SYNTH_QUESTION: "A question before your loop starts — tap to answer.",
    # T-S5: stall recovery — silent, never pushed. Body defined for API
    # consistency but will not be used in normal operation (the kind is not
    # push-worthy).
    RALPH_RESUMED: "Loop resumed after stall.",
}


@dataclass(frozen=True)
class RalphEventResult:
    """Aggregate outcome of one :func:`send_ralph_event` call (observability)."""

    kind: str
    user_id: str
    conversation_id: str
    deep_link: str
    send_attempted: bool
    successes: int
    degraded_reason: Optional[str] = None
    last_block_reason: Optional[str] = None
    # Remote Autopilot Launch PRD §3.3 origin labelling. ``origin`` is
    # ``"ide-launch"`` for a loop fired from a desktop IDE (None for an
    # app/JWT-launched loop); ``ide`` is the sanitized free-text IDE label (or
    # None → the banner omits the "(from X)" suffix). Surfaced on the result so
    # the ``/notify`` response + observability log carry it.
    origin: Optional[str] = None
    ide: Optional[str] = None

    def as_log_dict(self) -> dict[str, Any]:
        return {
            "event": self.kind,
            "user_id": self.user_id,
            "conversation_id": self.conversation_id,
            "deep_link": self.deep_link,
            "send_attempted": self.send_attempted,
            "successes": self.successes,
            "degraded_reason": self.degraded_reason,
            "last_block_reason": self.last_block_reason,
            "origin": self.origin,
            "ide": self.ide,
        }


def _title_and_body(
    kind: str,
    detail: Optional[str],
    last_block_reason: Optional[str] = None,
) -> tuple[str, str]:
    title = _DEFAULT_TITLES[kind]
    # Body precedence: an explicit free-text ``detail`` always wins; otherwise a
    # halt carries its specific ``last_block_reason`` (capability-probe PRD §4.3
    # — so the tray shows "context too long for cp/claude-…" instead of the
    # generic "Your loop stopped"); otherwise the per-kind default.
    if detail and detail.strip():
        body = detail.strip()
    elif kind == RALPH_HALTED and last_block_reason and last_block_reason.strip():
        body = last_block_reason.strip()
    else:
        body = _DEFAULT_BODIES[kind]
    return title, body


async def send_ralph_event(
    dispatcher: Optional[PushDispatcher],
    *,
    kind: str,
    user_id: str,
    project_id: str,
    detail: Optional[str] = None,
    last_block_reason: Optional[str] = None,
    origin: Optional[str] = None,
    ide: Optional[str] = None,
) -> RalphEventResult:
    """Fan out one Ralph loop event to the owning user's devices (best-effort).

    Parameters
    ----------
    dispatcher:
        The process-wide :class:`PushDispatcher`. ``None`` (overlay/dispatcher
        not wired) degrades to a logged no-op rather than raising.
    kind:
        One of :data:`RALPH_QUESTION` / :data:`RALPH_HALTED` /
        :data:`RALPH_COMPLETED` / :data:`RALPH_ADVANCED` /
        :data:`RALPH_SYNTH_QUESTION`. Anything else is a programming error and
        raises ``ValueError`` at this boundary (the ``/ralph/notify`` endpoint
        maps that to a 400).
    user_id:
        The owning user, ALREADY resolved from the loop's ``RALPH_OH_JWT`` sub
        by the caller. Never sourced from a request body.
    project_id:
        The ralph project id == originating ``conversation_id`` (PRD §3.1).
    detail:
        Optional free-text body override (e.g. the halt reason / question text).
    last_block_reason:
        Optional ``RALPH_BLOCKED:`` marker string carried from the loop's
        ``state.json`` (capability-probe PRD §4.3). For a ``ralph_halted`` event
        it becomes the push body when no explicit ``detail`` override was given,
        and is always surfaced on the result (and thus the ``/notify`` response)
        so the dashboard shows the SPECIFIC pause reason.
    origin:
        Optional origin label (Remote Autopilot Launch PRD §3.3). For a loop
        fired from a desktop IDE this is ``"ide-launch"``; the caller
        (``/ralph/notify``) reads it from the loop's owner marker. When present
        it rides the FCM ``data`` payload (``data.origin``) so the client banner
        can read "Autopilot (from <IDE>) — done"; absent (an app/JWT-launched
        loop) the payload keeps its existing origin-less shape (back-compat).
    ide:
        Optional sanitized free-text IDE label (``cursor`` / ``claude_code`` /
        …). Already banner-safe (sanitized at the launch request boundary). Rides
        ``data.ide`` when present; blank/None → the client omits the "(from X)"
        suffix (PRD §3.3 "Unknown/blank → omit").

    Returns
    -------
    RalphEventResult
        The aggregate send outcome (also emitted as one structured log line).
        Never raises for FCM/transport failures — those are contained and
        reported via ``degraded_reason``.
    """
    if kind not in RALPH_KINDS:
        raise ValueError(
            f"kind must be one of {sorted(RALPH_KINDS)} (ralph loop kinds); got {kind!r}"
        )
    if not user_id:
        raise ValueError("user_id is required (derive from RALPH_OH_JWT sub)")
    if not project_id:
        raise ValueError("project_id is required (== conversation_id)")

    conversation_id = project_id
    link = deep_link_for(conversation_id)
    title, body = _title_and_body(kind, detail, last_block_reason)

    # Origin labelling (PRD §3.3): forward ``origin``/``ide`` to the client via the
    # string-only FCM ``data`` payload so the banner can read "Autopilot (from
    # <IDE>)". Built once and reused on every leg. Only NON-empty values are added
    # so an app/JWT-launched loop (no origin) keeps the exact pre-T4 payload —
    # existing clients are unaffected. ``ide`` is already banner-sanitized
    # upstream, so no control char can reach the payload here.
    origin_data: dict[str, str] = {}
    if origin:
        origin_data["origin"] = origin
    if ide:
        origin_data["ide"] = ide

    successes = 0
    send_attempted = False
    degraded_reason: Optional[str] = None

    if dispatcher is None:
        degraded_reason = "no_dispatcher"
    elif not dispatcher.fcm_enabled:
        # Boot-safe degrade (no service-account JSON / FCM disabled). The
        # dispatcher would warn-once + return 0; mark the no-op explicitly.
        degraded_reason = "fcm_disabled"
    else:
        send_attempted = True
        try:
            # Ralph loop events are ALWAYS Autopilot + GoCode-sourced. Tag both
            # so the client title reads "GoCode · Autopilot …" and never mistakes
            # a loop event for an external IDE notification. Rides ``data_extra``
            # (string-only FCM data), never clobbers reserved routing keys.
            successes = await dispatcher.send_for_event(
                user_id=user_id,
                conversation_id=conversation_id,
                kind=kind,
                title=title,
                body=body,
                data_extra={"source": "gocode", "autopilot": "true", **origin_data},
            )
        except Exception as exc:  # noqa: BLE001 — best-effort, never break the loop
            degraded_reason = f"send_error: {exc}"
            logger.exception(
                "ralph_events: send_for_event raised for kind=%s conversation=%s; "
                "suppressing so the loop is not broken",
                kind,
                conversation_id,
            )

    result = RalphEventResult(
        kind=kind,
        user_id=user_id,
        conversation_id=conversation_id,
        deep_link=link,
        send_attempted=send_attempted,
        successes=successes,
        degraded_reason=degraded_reason,
        last_block_reason=last_block_reason,
        origin=origin,
        ide=ide,
    )

    # One structured observability line per event (user-blocking path). A
    # degraded result logs at WARNING so an enabled-but-dark deploy or a failed
    # question/halt/completion push is diagnosable; a clean send logs at INFO.
    log = logger.warning if degraded_reason else logger.info
    log("ralph_events delivery %s", result.as_log_dict())

    return result


__all__ = [
    "DEEP_LINK_PREFIX",
    "RALPH_ADVANCED",
    "RALPH_COMPLETED",
    "RALPH_HALTED",
    "RALPH_QUESTION",
    "RALPH_SYNTH_QUESTION",
    "RALPH_RESUMED",
    "RalphEventResult",
    "deep_link_for",
    "send_ralph_event",
]
