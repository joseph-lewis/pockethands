"""Call-site adapter wiring the text-fallback question parser into the live
assistant-event path (PRD §2.4, Phase 2 — the FOLLOW-UP of T13).

`server/questions/fallback_parser.py` implements the parsing + re-emit logic
(:func:`~openhands.server.questions.fallback_parser.reemit_question_from_text`).
That module is pure text → model and knows nothing about events. THIS module is
the *call site*: it knows how to

1. recognise an assistant message/text event on a conversation event surface
   (and, crucially, NOT scan a *user* turn — only the model's own text),
2. pull the assistant's text out of that event's many possible shapes
   (bare string, ``message``/``text`` attr, or a ``content`` list of blocks),
3. hand it to the parser with an installed ``emit`` sink that re-publishes the
   resulting ``pockethands.question.v1`` round onto the SAME conversation event
   stream — so a non-tool-calling model's fenced ``pockethands-question`` block
   renders the IDENTICAL card as the `ask_user_question` tool path.

Why a thin adapter (mirrors `openhands.server.push.hooks`)
----------------------------------------------------------
The OpenHands assistant-event surface has migrated across releases and the base
package is not importable in unit-test isolation, so — exactly like the FCM
push hooks — this module:

* keeps the process-wide re-emit sink configurable
  (:func:`configure_question_emit`) and defaults to an unconfigured no-op that
  logs rather than crashing,
* exposes ONE canonical hook (:func:`scan_assistant_event`) the live surface
  invokes per event,
* discovers the surface lazily in :func:`register`, falling back to
  ``"manual"`` when no dynamic surface is importable — in which case the wiring
  patch invokes :func:`scan_assistant_event` directly from the discovered call
  site. The concrete live call site is the per-conversation ``EventCallback``
  processor list in
  ``app_server/app_conversation/live_status_app_conversation_service.py`` — the
  same place ``SetTitleCallbackProcessor`` is appended (an EventCallback
  ``processor`` is invoked as ``await processor(conversation_id, callback,
  event)`` for every conversation event, see
  ``event_callback/sql_event_callback_service.execute_callback``).

Failure containment (PRD §2.4; mirrors the parser's own swallow-on-malformed):
an absent or malformed block is a no-op, and ANY exception while scanning an
event is swallowed with a logged warning — a fallback-question scan must NEVER
break the assistant's turn.

Isolation (PRD §2.3 / §4): ``conversation_id`` (and any ``ralph_project_id``)
are supplied by the caller from the authenticated turn context, NEVER read from
the model text — :func:`scan_assistant_event` forwards them straight to the
parser, which ignores any such keys embedded in the JSON.
"""

from __future__ import annotations

import logging
from typing import Any, Callable, List, Optional

from openhands.server.questions.fallback_parser import reemit_question_from_text
from openhands.server.questions.models import QuestionRound

logger = logging.getLogger(__name__)


# The conversation event-stream sink: given a re-emitted QuestionRound, publish
# it onto the conversation so the app renders the card. The live implementation
# is installed at startup by the wiring patch (it adds a synthetic
# ``pockethands.question.v1`` event to the conversation's event stream); tests
# install a recording fake.
EmitSink = Callable[[QuestionRound], Any]


# --------------------------------------------------------------------------
# Process-wide emit sink (mirrors openhands.server.push.hooks._dispatcher)
# --------------------------------------------------------------------------

_emit: Optional[EmitSink] = None


def configure_question_emit(emit: EmitSink) -> None:
    """Install the process-wide conversation event-stream sink.

    Called once from the wiring patch on app startup, after the conversation
    event-stream surface is available. Production code MUST use this; tests use
    :func:`set_question_emit_for_test` so they can pass ``None`` for the
    unconfigured-path case.
    """
    global _emit
    _emit = emit


def set_question_emit_for_test(emit: Optional[EmitSink]) -> None:
    """Test seam — installs (or clears, with ``None``) the module-level sink."""
    global _emit
    _emit = emit


def get_question_emit() -> Optional[EmitSink]:
    """FastAPI-free accessor for the configured re-emit sink (``None`` if not
    yet configured)."""
    return _emit


# --------------------------------------------------------------------------
# Assistant-event recognition + text extraction (pure; no pydantic needed)
# --------------------------------------------------------------------------

# Source/role tokens that mark an event as coming FROM the model. We only scan
# these — a fenced block in a *user* turn must not be re-emitted as if the
# assistant asked it (PRD §2.4: the microagent instructs the MODEL to emit).
_ASSISTANT_SOURCES = frozenset({"agent", "assistant", "ai"})
# Sources we explicitly must never scan.
_NON_ASSISTANT_SOURCES = frozenset({"user", "human", "environment", "system"})


def _source_token(event: Any) -> Optional[str]:
    """Best-effort lowercase source/role token for ``event`` (or ``None``)."""
    for attr in ("source", "role"):
        raw = getattr(event, attr, None)
        if raw is None:
            continue
        token = getattr(raw, "value", None) or getattr(raw, "name", None) or raw
        text = str(token).strip().lower()
        if "." in text:  # e.g. "EventSource.AGENT" → "agent"
            text = text.rsplit(".", 1)[-1]
        if text:
            return text
    # Some events nest the role on an inner message object.
    inner = getattr(event, "llm_message", None) or getattr(event, "message", None)
    if inner is not None and not isinstance(inner, str):
        role = getattr(inner, "role", None)
        if role:
            return str(role).strip().lower()
    return None


def is_assistant_event(event: Any) -> bool:
    """Return True iff ``event`` is (recognisably) assistant-authored text.

    Conservative on purpose: a bare string is treated as assistant text (the
    caller already scoped it), an affirmative ``agent``/``assistant`` source is
    accepted, and an explicit ``user``/``environment``/``system`` source is
    rejected. An UNRECOGNISED source returns ``False`` — better to miss a
    fallback question than to re-emit a question card from a user/tool turn.
    """
    if isinstance(event, str):
        return True
    token = _source_token(event)
    if token is None:
        return False
    if token in _NON_ASSISTANT_SOURCES:
        return False
    return token in _ASSISTANT_SOURCES


def _content_to_text(content: Any) -> Optional[str]:
    """Flatten a ``content`` value (str | list of text blocks) to plain text."""
    if content is None:
        return None
    if isinstance(content, str):
        return content
    if isinstance(content, (list, tuple)):
        parts: List[str] = []
        for block in content:
            if isinstance(block, str):
                parts.append(block)
                continue
            # Pydantic TextContent-style block or a {"text": ...} dict.
            text = getattr(block, "text", None)
            if text is None and isinstance(block, dict):
                text = block.get("text")
            if isinstance(text, str) and text:
                parts.append(text)
        return "\n".join(parts) if parts else None
    return None


def extract_assistant_text(event: Any) -> Optional[str]:
    """Pull the assistant's text out of ``event``'s many possible shapes.

    Handles a bare string, a ``message``/``text``/``content`` attribute (string
    OR a list of text blocks), and a nested ``llm_message``/``message`` object.
    Returns ``None`` when no text can be recovered (the scan then no-ops).
    """
    if event is None:
        return None
    if isinstance(event, str):
        return event or None

    # Direct string-bearing attributes, in priority order.
    for attr in ("message", "text", "content"):
        value = getattr(event, attr, None)
        text = _content_to_text(value)
        if text:
            return text

    # Nested message object (e.g. event.llm_message.content).
    inner = getattr(event, "llm_message", None) or getattr(event, "message", None)
    if inner is not None and not isinstance(inner, str):
        for attr in ("content", "text"):
            text = _content_to_text(getattr(inner, attr, None))
            if text:
                return text
    return None


# --------------------------------------------------------------------------
# The canonical hook
# --------------------------------------------------------------------------


def scan_assistant_event(
    conversation_id: str,
    event: Any,
    *,
    ralph_project_id: Optional[str] = None,
) -> Optional[QuestionRound]:
    """Scan one assistant event for a fenced ``pockethands-question`` block and,
    if present + valid, re-emit it as a ``pockethands.question.v1`` round.

    ``conversation_id`` (and ``ralph_project_id``) come from the authenticated
    turn context — NEVER from the model text. Returns the emitted round, or
    ``None`` when the event is not assistant text, carries no block, the block
    is malformed, or no emit sink is configured. Every failure path is a
    swallowed no-op so the assistant's turn is never broken (PRD §2.4).
    """
    try:
        if not is_assistant_event(event):
            return None
        text = extract_assistant_text(event)
        if not text:
            return None
        emit = get_question_emit()
        if emit is None:
            logger.debug(
                "questions.hooks: no emit sink configured; cannot re-emit a "
                "text-fallback question for conversation %s (call "
                "configure_question_emit() on app startup)",
                conversation_id,
            )
            return None
        return reemit_question_from_text(
            text,
            conversation_id,
            emit,
            ralph_project_id=ralph_project_id,
        )
    except Exception:  # noqa: BLE001 — a fallback scan must never break the turn
        logger.warning(
            "questions.hooks: scan_assistant_event raised for conversation %s; "
            "suppressing (turn continues)",
            conversation_id,
            exc_info=True,
        )
        return None


# --------------------------------------------------------------------------
# Registration — discovers the assistant-event surface at runtime
# --------------------------------------------------------------------------

_SURFACE_EVENT_CALLBACK = "openhands.app_server.event_callback"
_SURFACE_MANUAL = "manual"

_registered_via: Optional[str] = None


def is_registered() -> bool:
    """True iff :func:`register` bound the hook to a dynamic surface (not
    ``"manual"``)."""
    return _registered_via is not None and _registered_via != _SURFACE_MANUAL


def registered_via() -> Optional[str]:
    """Name of the surface :func:`register` bound to (``None`` until it runs)."""
    return _registered_via


def register(app: Any = None) -> str:
    """Attach :func:`scan_assistant_event` to OpenHands' assistant-event surface.

    Mirrors ``openhands.server.push.hooks.register``: tries known dynamic
    surfaces top-to-bottom and returns the one that succeeded; if none expose a
    registration hook (the common case today — the base package registers
    EventCallback processors per-conversation rather than via a global hook), it
    returns ``"manual"``, meaning the wiring patch must invoke
    :func:`scan_assistant_event` directly from the conversation EventCallback
    processor list in ``live_status_app_conversation_service`` (alongside
    ``SetTitleCallbackProcessor``). Always succeeds — never raises.
    """
    global _registered_via

    for surface_name, attempt in ((_SURFACE_EVENT_CALLBACK, _try_register_event_callback),):
        try:
            ok = attempt(app)
        except Exception:  # noqa: BLE001 — each attempt MUST be isolated
            logger.debug(
                "questions.hooks: surface %s raised during registration; "
                "trying next",
                surface_name,
                exc_info=True,
            )
            continue
        if ok:
            _registered_via = surface_name
            logger.info(
                "questions.hooks: registered scan_assistant_event via %s",
                surface_name,
            )
            return surface_name

    _registered_via = _SURFACE_MANUAL
    logger.warning(
        "questions.hooks: no dynamic assistant-event surface found; falling "
        "back to manual invocation — the wiring patch must call "
        "scan_assistant_event() from the conversation EventCallback processor "
        "list (live_status_app_conversation_service, next to "
        "SetTitleCallbackProcessor)"
    )
    return _SURFACE_MANUAL


def _try_register_event_callback(app: Any) -> bool:
    """Attach via a global ``app_server.event_callback`` registration hook if
    the running image exposes one (older/newer releases differ)."""
    try:
        from openhands.app_server.event_callback import (  # type: ignore
            event_callback_models,
        )
    except Exception:
        return False
    register_fn = getattr(
        event_callback_models, "register_assistant_text_callback", None
    )
    if not callable(register_fn):
        return False
    register_fn(scan_assistant_event)
    return True


__all__ = [
    "EmitSink",
    "configure_question_emit",
    "set_question_emit_for_test",
    "get_question_emit",
    "is_assistant_event",
    "extract_assistant_text",
    "scan_assistant_event",
    "register",
    "is_registered",
    "registered_via",
]
