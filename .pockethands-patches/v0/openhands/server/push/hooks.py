"""Session-lifecycle hook glue for the PocketHands FCM push module.

PRD: ``.ralph/prd.md`` §1 (canonical wire kinds — server MUST emit
``finished``/``error``/``awaiting_input`` even though the client accepts
aliases), §2.2 (one new session hook — fires on the three watched
state transitions and calls :meth:`PushDispatcher.send_for_event`),
§5.7 (async-safe — never block the agent session loop).

The hook exposes a single coroutine entry point:

.. code-block:: python

    await on_agent_state_change(session, old_state, new_state)

The patch in T-FCM-S21 (``app.py.patch``) wires it up by calling
:func:`configure_hooks` with the process-wide :class:`PushDispatcher`
during ``app.on_event("startup")`` and then :func:`register` to attach
the coroutine to OpenHands' state-change surface. The surface itself is
discovered lazily at runtime by walking a small priority list of known
entry points — the OpenHands codebase has migrated this surface several
times across releases, so we shop for the first one that imports cleanly
and log which one we landed on (see :func:`registered_via`).

State-name normalisation: incoming states arrive in a few different
shapes depending on the OpenHands surface — bare strings (``"running"``,
``"awaiting_user_input"``), enum members
(``AgentState.AWAITING_USER_INPUT``), or
``ConversationExecutionStatus`` values. :func:`_canonical_kind` collapses
all known aliases to the §1 canonical wire form. Anything not in the
watched set falls through as a no-op — passing ``running``/``idle``/
``paused`` through here is normal and must NOT trigger a push.

Failure containment: per PRD §5.6 / §5.7 a single hook failure must not
abort the session loop, so the top-level :func:`on_agent_state_change`
swallows every exception with a logged warning. The dispatcher itself is
already partial-failure tolerant (one stale FCM token doesn't poison the
rest of the broadcast).
"""

from __future__ import annotations

import asyncio
import logging
import time
from typing import Any, Optional

from .dispatcher import PushDispatcher


logger = logging.getLogger(__name__)

# Debounce for session-end mining: maps (user_id, conversation_id) → time of last
# debounced mine. Prevents churn if a conversation rapidly retransmits terminal
# state (e.g. finished → finished). A new terminal state older than
# _DEBOUNCE_MINE_WINDOW_SEC is eligible for another mine.
_DEBOUNCE_MINE_WINDOW_SEC = 5.0
_debounce_session_end_mines: dict[tuple[str, str], float] = {}


# Per-conversation turn-start timestamps (monotonic seconds). We stamp this
# when the agent enters a ``running`` state and read+clear it when the agent
# reaches a watched terminal/awaiting state, so we can pass a measured
# ``turn_duration_seconds`` into ``send_for_event`` (FOLLOW-UP T8). This lets
# the dispatcher's min-duration gate actually suppress genuinely-short turns.
# Keyed by conversation_id; monotonic clock so it's immune to wall-clock jumps.
_turn_start_monotonic: dict[str, float] = {}

# States that mark the START of a measurable turn (agent actively working).
_RUNNING_STATE_ALIASES: frozenset[str] = frozenset(
    {"running", "in_progress", "executing", "working"}
)


def _is_running_state(state: Any) -> bool:
    """Return True iff ``state`` denotes the agent actively working a turn.

    Used to stamp the turn-start monotonic clock so a later terminal state can
    compute an elapsed ``turn_duration_seconds``. Defensive: never raises.
    """
    text = _state_to_string(state)
    if text is None:
        return False
    if "." in text:
        text = text.rsplit(".", 1)[-1]
    text = text.replace("-", "_")
    return text in _RUNNING_STATE_ALIASES


def _stamp_turn_start(conversation_id: Optional[str]) -> None:
    """Record the monotonic turn-start time for ``conversation_id``."""
    if not conversation_id:
        return
    _turn_start_monotonic[conversation_id] = time.monotonic()


def _pop_turn_duration(conversation_id: Optional[str]) -> Optional[float]:
    """Pop and return the elapsed turn duration (seconds), or ``None``.

    ``None`` when no start was stamped (e.g. the process only saw the terminal
    transition) — in that case the dispatcher's min-duration gate is a no-op,
    matching the pre-wiring behaviour. Clears the entry so the next turn on the
    same conversation starts fresh.
    """
    if not conversation_id:
        return None
    start = _turn_start_monotonic.pop(conversation_id, None)
    if start is None:
        return None
    elapsed = time.monotonic() - start
    # Guard against a negative/absurd value from a monotonic-clock edge case.
    if elapsed < 0:
        return None
    return elapsed


# --------------------------------------------------------------------------
# State-name normalisation
# --------------------------------------------------------------------------


# Watched states keyed by their CANONICAL wire kind (PRD §1). The server
# MUST emit exactly these strings on the wire; aliases here are only used
# for INPUT recognition. The Flutter decoder accepts aliases defensively
# but that is not a contract — server-side aliases on the wire are a bug.
_WATCHED_STATE_ALIASES: dict[str, frozenset[str]] = {
    "finished": frozenset({"finished", "done", "stopped", "completed"}),
    "error": frozenset({"error", "errored", "failed"}),
    "awaiting_input": frozenset(
        {"awaiting_input", "awaiting_user_input", "needs_input", "awaitinginput"}
    ),
}


def _state_to_string(state: Any) -> Optional[str]:
    """Best-effort coerce a state value to a lowercase string.

    Accepts bare strings, enum members (``.value`` / ``.name``), and any
    object whose ``str()`` representation collapses to something useful.
    Returns ``None`` if the value is ``None`` or empty.
    """
    if state is None:
        return None
    raw = getattr(state, "value", None)
    if raw is None:
        raw = getattr(state, "name", None)
    if raw is None:
        raw = state
    text = str(raw).strip()
    if not text:
        return None
    return text.lower()


def _canonical_kind(state: Any) -> Optional[str]:
    """Map a (possibly enum / aliased) state value to its canonical wire kind.

    Returns one of ``"finished"`` / ``"error"`` / ``"awaiting_input"`` for
    watched states, or ``None`` for everything else (``running``/``idle``/
    ``paused`` etc. — these MUST NOT trigger a push).
    """
    text = _state_to_string(state)
    if text is None:
        return None
    # Some enum reprs surface as e.g. "AgentState.AWAITING_USER_INPUT" — strip
    # the dotted prefix before alias-matching so the comparison is uniform.
    if "." in text:
        text = text.rsplit(".", 1)[-1]
    text = text.replace("-", "_")
    for canonical, aliases in _WATCHED_STATE_ALIASES.items():
        if text in aliases:
            return canonical
    return None


# --------------------------------------------------------------------------
# Module-level wiring (mirrors openhands.server.push.routes)
# --------------------------------------------------------------------------


_dispatcher: Optional[PushDispatcher] = None
_registered_via: Optional[str] = None


def configure_hooks(dispatcher: PushDispatcher) -> None:
    """Install the process-wide :class:`PushDispatcher`.

    Called once from the patched ``app.py`` (T-FCM-S21) on app startup,
    after the FCM client + SQLAlchemy session factory have been built.
    Tests bypass this and call :func:`set_dispatcher_for_test` with a
    mock so they can record calls without spinning up the real client.
    """
    global _dispatcher
    _dispatcher = dispatcher


def set_dispatcher_for_test(dispatcher: Optional[PushDispatcher]) -> None:
    """Test seam — installs (or clears) the module-level dispatcher.

    Identical to :func:`configure_hooks` but tolerates ``None`` for the
    "unconfigured" test case (T-FCM-S14 / T-FCM-S16 negative paths).
    Production code MUST use :func:`configure_hooks` instead.
    """
    global _dispatcher
    _dispatcher = dispatcher


def is_registered() -> bool:
    """Return True iff :func:`register` succeeded against a real surface.

    Exposed for the operator-facing verification command documented in
    the README (``docker exec ... python -c "from openhands.server.push
    import hooks; print(hooks.is_registered())"`` per T-FCM-S24).
    """
    return _registered_via is not None


def registered_via() -> Optional[str]:
    """Return the name of the OpenHands surface :func:`register` bound to.

    ``None`` if registration has not run yet or every surface attempt
    failed. The operator-facing README documents the candidate surfaces
    in priority order; the returned string identifies which one is live.
    """
    return _registered_via


# --------------------------------------------------------------------------
# The hook entry point
# --------------------------------------------------------------------------


async def on_agent_state_change(
    session: Any,
    old_state: Any,
    new_state: Any,
) -> None:
    """Fire a push when the agent enters one of the three watched states.

    Also fires a best-effort, debounced session-end mine on ``finished`` or
    ``error`` terminal states (PRD D1.3 / AC-1.3). The mine runs async in the
    background (fire-and-forget) so it never blocks the session loop.

    Signature is dictated by T-FCM-S8 — OpenHands' state-change surfaces
    vary across releases (some pass an event object, some pass
    ``(session, old, new)`` positionally); :func:`register` adapts each
    surface into this canonical signature so the dispatcher call site
    has a single shape.

    Parameters
    ----------
    session:
        The OpenHands session/conversation object. Must surface a
        ``user_id`` and a ``conversation_id`` (or ``sid``) — both are
        looked up defensively via :func:`getattr` so a mock can mimic
        the shape without depending on the real class hierarchy.
    old_state, new_state:
        Pre- and post-transition states. Only ``new_state`` drives the
        emit decision; ``old_state`` is forwarded so future logic
        (e.g. suppressing rapid re-fires on the same kind) can hook in
        without changing the public signature.
    """
    # Stamp the turn-start clock the moment the agent begins working so a later
    # terminal transition can compute a measured ``turn_duration_seconds``
    # (FOLLOW-UP T8). This must run BEFORE the ``kind is None`` early return
    # because ``running`` is exactly one of the non-watched states that returns
    # early below.
    if _is_running_state(new_state):
        _stamp_turn_start(_extract_conversation_id(session))

    kind = _canonical_kind(new_state)
    if kind is None:
        # Routine transition like running/idle/paused — no push, no log
        # spam (this fires many times per conversation).
        return

    if _dispatcher is None:
        logger.debug(
            "push.hooks: dispatcher not configured; skipping %s push (call "
            "configure_hooks() on app startup)",
            kind,
        )
        return

    user_id = _extract_user_id(session)
    conversation_id = _extract_conversation_id(session)
    if not user_id or not conversation_id:
        logger.warning(
            "push.hooks: missing identity on state-change event "
            "(user_id=%r conversation_id=%r kind=%s); skipping push",
            user_id,
            conversation_id,
            kind,
        )
        return

    title, body = _title_and_body_for(kind, session)

    # These are REAL in-app GoCode conversations (not external IDE events — the
    # IDE/funnel path is ``notify_routes.notify_send``). Tag the source as
    # ``gocode`` so the client prefixes the title with "GoCode" rather than an
    # IDE name, and flag Autopilot when this conversation is being driven by a
    # Ralph/Homer autonomous loop so the title can read "GoCode · Autopilot
    # finished" at a glance. Both ride ``data_extra`` (string-only FCM data) and
    # never clobber the reserved routing keys.
    data_extra: dict[str, str] = {"source": "gocode"}
    if _is_autopilot_session(session):
        data_extra["autopilot"] = "true"

    # Measure how long the agent's turn actually ran (running → this terminal
    # state) so the dispatcher's min-duration gate can suppress genuinely-short
    # turns (FOLLOW-UP T8). ``None`` when we never saw the running transition
    # (e.g. process restart mid-turn) — the gate then no-ops, preserving the
    # pre-wiring behaviour. Error-class kinds bypass the gate inside the
    # dispatcher regardless, so a fast failure still notifies.
    turn_duration_seconds = _pop_turn_duration(conversation_id)

    try:
        await _dispatcher.send_for_event(
            user_id=user_id,
            conversation_id=conversation_id,
            kind=kind,
            title=title,
            body=body,
            data_extra=data_extra,
            turn_duration_seconds=turn_duration_seconds,
        )
    except Exception:  # noqa: BLE001 — last-line defence per PRD §5.6/§5.7
        # The dispatcher itself swallows FCM-level failures; anything that
        # bubbles to here is unexpected. Log + drop so the session loop
        # continues regardless of an FCM-side regression.
        logger.exception(
            "push.hooks: send_for_event raised for kind=%s; suppressing", kind
        )

    # Fire a debounced session-end mine on terminal states (D1.3 / AC-1.3).
    # This runs async in the background so it never blocks the session loop.
    if kind in ("finished", "error"):
        asyncio.create_task(
            _mine_on_session_end_async(user_id, conversation_id),
            name=f'mine-session-end-{user_id}-{conversation_id}',
        )


def _extract_user_id(session: Any) -> Optional[str]:
    """Best-effort pull a user id out of the session object."""
    for attr in ("user_id", "sub", "owner_id"):
        value = getattr(session, attr, None)
        if value:
            return str(value)
    user_context = getattr(session, "user_context", None)
    if user_context is not None:
        for attr in ("user_id", "sub"):
            value = getattr(user_context, attr, None)
            if value:
                return str(value)
    return None


def _extract_conversation_id(session: Any) -> Optional[str]:
    """Best-effort pull a conversation id out of the session object."""
    for attr in ("conversation_id", "sid", "session_id", "id"):
        value = getattr(session, attr, None)
        if value:
            return str(value)
    return None


# Human-readable defaults used when the session does not carry its own
# title/body for the transition. Kept tiny so OS notifications render
# cleanly on small phone tray slots.
_DEFAULT_TITLES: dict[str, str] = {
    "finished": "Agent finished",
    "error": "Agent error",
    "awaiting_input": "Agent needs your input",
}


def _is_autopilot_session(session: Any) -> bool:
    """Best-effort: is this conversation being driven by an Autopilot loop?

    Autopilot = a Ralph/Homer autonomous loop runs the chat turn-by-turn (vs a
    human hand-driving it). We look for any of a few forward-compatible markers
    the session/loop wiring may set, defaulting to ``False`` so a plain chat is
    never mis-flagged. Defensive ``getattr`` so a mock/older session shape can't
    raise here (this runs inside the push hot path).
    """
    for attr in ("is_autopilot", "autopilot", "ralph_loop", "is_ralph_loop"):
        try:
            if bool(getattr(session, attr, False)):
                return True
        except Exception:  # noqa: BLE001 — never let a marker probe break a push
            continue
    return False

async def _mine_on_session_end_async(user_id: str, conversation_id: str) -> None:
    """Fire a debounced session-end mine for this user (PRD D1.3 / AC-1.3).

    Normalizes the user_id (colon → dash) and calls mine_on_session_end from
    the per_user_mining module. This runs in the background (fire-and-forget)
    so it never blocks the session loop. Debouncing prevents churn if a
    conversation rapidly retransmits terminal state. No-raise: a failed mine
    must never propagate into the session lifecycle.
    """
    try:
        # Normalize user_id from colon form (e.g. "github:224364721") to dash
        # form (e.g. "github-224364721") to match safe_id format.
        user_safe_id = user_id.replace(':', '-') if ':' in user_id else user_id

        # Check debounce: skip if we mined this (user, conversation) recently.
        key = (user_safe_id, conversation_id)
        now = time.time()
        last_mine = _debounce_session_end_mines.get(key)
        if last_mine is not None and (now - last_mine) < _DEBOUNCE_MINE_WINDOW_SEC:
            logger.debug(
                'push.hooks: skipping debounced session-end mine for user=%s '
                'conversation=%s (mined %0.1f s ago)',
                user_safe_id, conversation_id, now - last_mine,
            )
            return

        # Import here to avoid pulling the mining module on app startup
        # (it depends on openhands' modules and is only used on session end).
        from openhands.server.mcp_catalog.per_user_mining import (
            mine_on_session_end,
        )

        # Fire the mine (best-effort, no-raise contract).
        result = mine_on_session_end(user_safe_id)
        _debounce_session_end_mines[key] = now

        logger.info(
            'push.hooks: session-end mine fired for user=%s conversation=%s '
            'outcome=%s',
            user_safe_id, conversation_id, result.outcome.value,
        )
    except Exception:  # noqa: BLE001 — never let a mine failure block session lifecycle
        logger.warning(
            'push.hooks: session-end mine raised (suppressing) for user=%s '
            'conversation=%s',
            user_id, conversation_id,
            exc_info=True,
        )

def _title_and_body_for(
    kind: str, session: Any
) -> tuple[Optional[str], Optional[str]]:
    """Resolve ``(title, body)`` for a given canonical kind + session.

    The session can override either via ``push_title`` / ``push_body``
    attributes (a forward-compatible hook for richer payloads); we fall
    back to a generic default title and pass ``body=None`` so the OS
    renders just the title bar.
    """
    title = getattr(session, "push_title", None) or _DEFAULT_TITLES.get(kind)
    body = getattr(session, "push_body", None)
    return (title, body)


# --------------------------------------------------------------------------
# Registration — discovers OpenHands' state-change surface at runtime
# --------------------------------------------------------------------------


# Candidate surfaces, tried top-to-bottom. The patched ``app.py`` (T-FCM-S21)
# calls :func:`register` once on startup; the first surface whose import
# succeeds wins. If every surface fails we fall back to ``"manual"`` — the
# patch is then responsible for invoking :func:`on_agent_state_change`
# directly from whatever state-change call site it can find. The README
# documents the resolution order and surfaces the discovered entry point
# at runtime via :func:`registered_via`.
_SURFACE_EVENT_CALLBACK = "openhands.app_server.event_callback"
_SURFACE_EVENT_STREAM = "openhands.events.stream.EventStream"
_SURFACE_SDK_CONVERSATION = "openhands.sdk.conversation"
_SURFACE_MANUAL = "manual"


def register(app: Any = None) -> str:
    """Attach :func:`on_agent_state_change` to OpenHands' state-change surface.

    Walks a priority list of known entry points and returns the surface
    name that succeeded (also stored for :func:`registered_via` /
    :func:`is_registered`). Always succeeds: if every dynamic surface
    fails the function returns ``"manual"``, indicating the patched
    ``app.py`` is expected to invoke :func:`on_agent_state_change`
    directly from its own state-change call site.

    Parameters
    ----------
    app:
        Optional FastAPI app — accepted for surfaces that need a handle
        to the running app (e.g. to read shared state). Ignored by the
        surfaces we currently know about; reserved for future use.
    """
    global _registered_via

    for surface_name, attempt in (
        (_SURFACE_EVENT_CALLBACK, _try_register_event_callback),
        (_SURFACE_EVENT_STREAM, _try_register_event_stream),
        (_SURFACE_SDK_CONVERSATION, _try_register_sdk_conversation),
    ):
        try:
            ok = attempt(app)
        except Exception:  # noqa: BLE001 — each attempt MUST be isolated
            logger.debug(
                "push.hooks: surface %s raised during registration; trying next",
                surface_name,
                exc_info=True,
            )
            continue
        if ok:
            _registered_via = surface_name
            logger.info(
                "push.hooks: registered on_agent_state_change via %s",
                surface_name,
            )
            return surface_name

    _registered_via = _SURFACE_MANUAL
    logger.warning(
        "push.hooks: no dynamic state-change surface found; falling back to "
        "manual invocation — the app.py patch must call "
        "on_agent_state_change() directly from its state-change call site"
    )
    return _SURFACE_MANUAL


def _try_register_event_callback(app: Any) -> bool:
    """Attach via the modern ``app_server.event_callback`` surface."""
    try:
        from openhands.app_server.event_callback import event_callback_models  # type: ignore
    except Exception:
        return False
    register_fn = getattr(event_callback_models, "register_agent_state_callback", None)
    if not callable(register_fn):
        return False
    register_fn(on_agent_state_change)
    return True


def _try_register_event_stream(app: Any) -> bool:
    """Attach via the lower-level ``openhands.events.stream`` surface."""
    try:
        from openhands.events.stream import EventStream  # type: ignore
    except Exception:
        return False
    subscribe = getattr(EventStream, "subscribe_agent_state_change", None)
    if not callable(subscribe):
        return False
    subscribe(on_agent_state_change)
    return True


def _try_register_sdk_conversation(app: Any) -> bool:
    """Attach via the SDK-level conversation state observer."""
    try:
        from openhands.sdk.conversation import conversation_state  # type: ignore
    except Exception:
        return False
    observer = getattr(conversation_state, "register_state_observer", None)
    if not callable(observer):
        return False
    observer(on_agent_state_change)
    return True


__all__ = [
    "configure_hooks",
    "is_registered",
    "on_agent_state_change",
    "register",
    "registered_via",
    "set_dispatcher_for_test",
]
