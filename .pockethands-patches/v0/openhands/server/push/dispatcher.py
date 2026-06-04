"""PushDispatcher — topic + per-device FCM fan-out with retry/backoff.

PRD: ``.ralph/prd.md`` §1 (payload contract), §2.2 (one new session hook),
§2.4 (FCM credentials — unconfigured ⇒ warn-once no-op), §5.6 (partial
failures must NOT abort the broadcast), §5.7 (async-safe — never block
the session loop).

This module owns the *message shaping* and *fan-out policy*. It calls
into :class:`fcm_client.FCMClient` for transport. It does NOT mint OAuth
tokens or know about HTTP — that all belongs to ``fcm_client``.

Send strategy per PRD §1:

- One **topic-targeted** send to ``conversations.<conversation_id>`` —
  covers every device that subscribed to the conversation's topic.
- Then one **direct device-token** send per token in the user's row in
  ``device_tokens`` — covers the cold-start case where the device has
  never subscribed (e.g. a server-initiated agent run with no prior
  phone interaction). FCM dedups across the topic + direct surface
  client-side via its message-collapse window, so duplicate delivery
  to the same device is benign.

Wire-up sketch::

    config = get_push_config()
    engine = make_engine(str(config.db_path))
    init_db(engine)
    session_factory = make_session_factory(engine)
    fcm = FCMClient(service_account=config.service_account) if config.fcm_enabled else None
    dispatcher = PushDispatcher(
        config=config,
        fcm_client=fcm,
        session_factory=session_factory,
    )
    n = await dispatcher.send_for_event(
        user_id="u-123",
        conversation_id="550e8400-e29b-41d4-a716-446655440000",
        kind="finished",
        title="Agent finished",
        body="5 files changed",
    )
"""

from __future__ import annotations

import asyncio
import logging
import os
import threading
from typing import Any, Awaitable, Callable, Iterable, Mapping, Optional

from sqlalchemy import select
from sqlalchemy.orm import Session, sessionmaker

from .config import PushConfig
from .fcm_client import FCMClient, FCMSendError
from .models import DeviceToken


logger = logging.getLogger(__name__)


# Canonical kinds the wire payload must carry. The Flutter decoder accepts
# aliases defensively (PRD §1) but the SERVER is required to emit exactly
# these strings — aliases on the wire are a contract violation.
CANONICAL_KINDS: frozenset[str] = frozenset({"finished", "error", "awaiting_input"})

# Ralph loop-level kinds (Phase 7). The ``ralph_events`` adapter emits these
# for loop-lifecycle pushes (question / halt / completion / queue advance) and
# rides the SAME dispatcher + per-user token set as the chat kinds (Gate 7 —
# one unified push path). They are deliberately kept OUT of ``CANONICAL_KINDS``
# (that set stays pinned to the §1 chat-state wire contract — see
# ``test_dispatcher_kind_mapping.py``), but ``send_for_event`` relays them via
# ``ACCEPTED_KINDS`` so the unified path is single-sourced rather than forking a
# second sender. The Flutter decoder derives the ``oh://conversations/<id>``
# deep-link from ``(kind, conversation_id)`` client-side.
RALPH_KINDS: frozenset[str] = frozenset(
    {"ralph_question", "ralph_halted", "ralph_completed", "ralph_advanced"}
)

# gocode-notify loop-lifecycle kinds (GOCODE_NOTIFY PRD §3.2). The headless
# ``/api/v1/notify/send`` endpoint (and the optional ralph/homer shell snippet,
# PRD §5.6) emit these when a loop the user controls reaches completion or halts
# awaiting human input. Like ``RALPH_KINDS`` they are deliberately kept OUT of
# ``CANONICAL_KINDS`` — that set stays pinned to the §1 chat-state wire contract
# (``finished`` / ``error`` / ``awaiting_input``); see
# ``test_dispatcher_kind_mapping.py``. They ride the SAME dispatcher + per-user
# token set as every other kind via ``ACCEPTED_KINDS`` so the unified push path
# is single-sourced. ``notify_routes`` resolves the per-kind notification copy
# from ``LOOP_KIND_COPY`` below (its default-title map sources the loop entries
# from here, so there is no second copy table to drift).
LOOP_KINDS: frozenset[str] = frozenset({"loop_completed", "loop_halted"})

# Sensible per-kind default notification copy for the loop kinds (title, body),
# reusing the tray-friendly Ralph-push titles convention (``ralph_events`` /
# ``ralph_push.py``). The ``/notify/send`` endpoint applies the title when the
# caller omits one (PRD §3.2: "server provides a default per-kind"); the body is
# available for callers that want a default body too. Kept here, next to
# ``LOOP_KINDS``, so the kind set and its copy share one source of truth.
LOOP_KIND_COPY: dict[str, tuple[str, str]] = {
    "loop_completed": (
        "Loop completed",
        "Your coding-agent loop finished — tap to review.",
    ),
    "loop_halted": (
        "Loop halted — needs you",
        "Your loop stopped and needs your input — tap to resolve.",
    ),
}

# gocode-notify conflict kind (Pull-Before-Push + AI-Solve PRD §4). Emitted
# server-side (NOT by the CLI ``/notify/send`` — it is enqueued by the sandbox
# auto-push conflict seam) when a remote conflict aborts the push. It is an
# ERROR-CLASS event: it should bypass the user's ``min_duration_seconds`` (a
# blocked push is always worth surfacing) while still honouring quiet hours.
# Kept OUT of ``CANONICAL_KINDS`` (that set stays pinned to the §1 chat-state
# wire contract) but inside ``ACCEPTED_KINDS`` so the unified push path relays
# it. The Flutter decoder derives the chat deep-link from ``(kind, payload)``.
CONFLICT_KINDS: frozenset[str] = frozenset({"git_conflict"})

# Default notification copy for the conflict kind (PRD §4). Title is fixed; the
# body is templated per-conflict by the enqueuer (``<repo> · <branch> — remote
# changed. Tap to resolve.``) so this is the fallback when no body is supplied.
CONFLICT_KIND_COPY: dict[str, tuple[str, str]] = {
    "git_conflict": (
        "Push needs a merge",
        "Remote changed — tap to resolve the conflict.",
    ),
}

# Every kind ``send_for_event`` will relay to the FCM wire. Aliases (``done``,
# ``errored``, …) are in NONE of these sets and so still raise — the
# no-aliases-on-the-wire contract is preserved.
ACCEPTED_KINDS: frozenset[str] = (
    CANONICAL_KINDS | RALPH_KINDS | LOOP_KINDS | CONFLICT_KINDS
)

# Topic naming convention shared with the client subscription code
# (``FirebasePushNotificationService.subscribeToConversation``).
TOPIC_PREFIX = "conversations."

# Canonical ``data`` keys the wire contract owns. ``build_payload``'s
# ``data_extra`` (used by the ``git_conflict`` deep-link push to carry
# ``repo_key`` / ``branch`` / ``remote`` / ``conflicting_files``) is never
# allowed to overwrite these — a structured extra cannot clobber the routing
# fields the Flutter decoder treats as required.
_RESERVED_DATA_KEYS: frozenset[str] = frozenset(
    {"conversation_id", "kind", "title", "body"}
)

# Per-kind status emoji prefixed onto the OS-rendered ``notification.title`` so
# the FIRST glyph the user sees in the tray signals pass / fail / needs-you at a
# glance (✅ green-success / ❌ red-error / ❓ question / ⚠️ halted / 🔀 conflict).
# Applied ONLY to ``notification.title`` (what the OS draws when the app is
# backgrounded) — the raw ``data.title`` stays emoji-free so the Flutter client's
# own ``decorateNotificationTitle`` can build the richer in-app title without a
# double emoji. Single source of truth: mirrors the client's ``_statusEmojiFor``.
_STATUS_EMOJI: dict[str, str] = {
    # success / completion → green check
    "finished": "✅",
    "loop_completed": "✅",
    "ralph_completed": "✅",
    "ralph_advanced": "✅",
    # hard error → red cross
    "error": "❌",
    # waiting on the human → question mark
    "awaiting_input": "❓",
    "ralph_question": "❓",
    # stopped / halted → warning
    "loop_halted": "⚠️",
    "ralph_halted": "⚠️",
    # git conflict → branch glyph
    "git_conflict": "🔀",
}


def _emoji_prefixed_title(kind: str, title: str) -> str:
    """Return ``title`` with its per-kind status emoji prepended.

    Idempotent-ish: if ``title`` already starts with the kind's emoji we don't
    double it (defends against a caller that pre-decorated). Unknown kinds fall
    through unchanged so a future kind without a mapping never crashes the send.
    """
    emoji = _STATUS_EMOJI.get(kind)
    if not emoji:
        return title
    stripped = title.lstrip()
    if stripped.startswith(emoji):
        return title
    return f"{emoji} {title}" if title else emoji

# Retry policy — per T-FCM-S6 acceptance criteria. "3 attempts, exponential
# 1s/2s/4s" reads as: do 3 total send attempts, sleeping ``BACKOFF[i]`` before
# attempt ``i+1`` on a retryable failure. With max_attempts=3 only the first
# two entries of the schedule fire (between attempts 1→2 and 2→3); the third
# entry is documented for symmetry / so callers who bump ``max_attempts`` to 4
# inherit the doubling pattern without re-deriving it.
DEFAULT_MAX_ATTEMPTS = 3
DEFAULT_BACKOFF_SCHEDULE_S: tuple[float, ...] = (1.0, 2.0, 4.0)

# 5xx ⇒ retry; 4xx ⇒ permanent failure for this target (typically stale or
# malformed token). Per §5.6 a single 4xx must not poison the rest of the
# broadcast.
_RETRYABLE_STATUS_FLOOR = 500


_unconfigured_warning_lock = threading.Lock()
_unconfigured_warned = False


def _reset_unconfigured_warning() -> None:
    """Test seam for T-FCM-S14 (warn-once-per-process semantics).

    Production code never calls this; only the unconfigured-dispatcher test
    needs to reset the module-level flag between cases so successive calls in
    the same interpreter still warn exactly once *per test run*.
    """
    global _unconfigured_warned
    with _unconfigured_warning_lock:
        _unconfigured_warned = False


def _warn_unconfigured_once() -> None:
    """Emit a single ``WARNING`` per process when sends are attempted with
    no FCM credentials configured. Subsequent attempts are silent."""
    global _unconfigured_warned
    with _unconfigured_warning_lock:
        if _unconfigured_warned:
            return
        _unconfigured_warned = True
    # VISIBLE MISCONFIG (Sentinel f_58acd9): if the operator has FCM *enabled*
    # but a send is being attempted with no credentials loaded, the deploy is
    # "enabled-but-dark" — a misconfiguration, not a healthy disabled state.
    # Say so loudly (the host-diagnostics `fcm_status` command reports the same).
    enabled_raw = os.environ.get("POCKETHANDS_FCM_ENABLED", "1")
    if enabled_raw.strip().lower() in ("1", "true", "yes", "on"):
        logger.warning(
            "FCM not configured but POCKETHANDS_FCM_ENABLED is on — "
            "enabled-but-dark MISCONFIGURATION: pushes silently no-op. "
            "Set FIREBASE_SERVICE_ACCOUNT_JSON_PATH to a valid service-account "
            "file and rebuild (see host-diagnostics `fcm_status`)."
        )
    else:
        logger.warning(
            "FCM not configured — pushes disabled (set "
            "FIREBASE_SERVICE_ACCOUNT_JSON_PATH)"
        )


def build_payload(
    *,
    conversation_id: str,
    kind: str,
    title: Optional[str],
    body: Optional[str],
    target: Mapping[str, str],
    data_extra: Optional[Mapping[str, str]] = None,
) -> dict[str, Any]:
    """Return the FCM HTTP v1 ``message`` dict for one send.

    ``target`` is exactly one of ``{"topic": "..."}`` or ``{"token": "..."}`` —
    callers pick the right one per fan-out leg.

    The ``data`` block is deliberately string-only: FCM rejects non-string
    values inside ``data``. ``notification`` is included only when at least
    one of ``title`` / ``body`` is set — without it the OS-rendered tray
    notification is suppressed, which matches the PRD §1 "optional
    notification block" clause.

    ``data_extra`` carries structured deep-link fields beyond the §1 chat
    contract — used by the ``git_conflict`` push (Pull-Before-Push PRD §4) to
    ship ``repo_key`` / ``branch`` / ``remote`` / ``conflicting_files`` so the
    notification tap can route to the exact chat with the conflict surfaced.
    FCM ``data`` is string-only, so callers MUST pre-serialise non-string
    values (lists → JSON strings). The reserved routing keys
    (``conversation_id`` / ``kind`` / ``title`` / ``body``) can never be
    overridden by an extra — a malformed extra cannot break routing.
    """
    data: dict[str, str] = {
        "conversation_id": conversation_id,
        "kind": kind,
    }
    if title is not None:
        data["title"] = title
    if body is not None:
        data["body"] = body
    if data_extra:
        for extra_key, extra_value in data_extra.items():
            if extra_key in _RESERVED_DATA_KEYS:
                continue
            data[extra_key] = extra_value

    message: dict[str, Any] = dict(target)
    message["data"] = data

    if title is not None or body is not None:
        notification: dict[str, str] = {}
        if title is not None:
            # Prefix the OS-rendered tray title with the per-kind status emoji
            # so the user sees ✅/❌/❓/⚠️/🔀 FIRST (pass/fail/question/halt/
            # conflict) at a glance. data.title above stays emoji-free for the
            # client's own decoration.
            notification["title"] = _emoji_prefixed_title(kind, title)
        if body is not None:
            notification["body"] = body
        message["notification"] = notification

    return message


class PushDispatcher:
    """Topic + per-device FCM fan-out with bounded retry-with-backoff.

    Parameters
    ----------
    config:
        Resolved :class:`PushConfig`. ``config.fcm_enabled`` gates whether
        any sends happen at all (PRD §2.4 — missing service-account JSON
        ⇒ warn-once + return 0).
    fcm_client:
        Pre-built :class:`FCMClient` used for transport. Tests pass a mock
        with a recording ``send()`` (T-FCM-S11..S13). May be ``None`` when
        ``config.fcm_enabled`` is also False — the dispatcher then no-ops.
    session_factory:
        SQLAlchemy ``sessionmaker`` bound to the engine ``models`` owns.
        Used by the direct-fan-out leg to look up the user's device tokens.
        May be ``None`` in tests that only exercise the topic leg.
    max_attempts:
        Total send attempts per leg (topic + per-token). Default 3.
    backoff_schedule_s:
        Sleep durations applied *between* attempts on a retryable failure.
        The N-th retryable failure sleeps ``backoff_schedule_s[N-1]`` before
        the next attempt; if the schedule is shorter than needed, the last
        entry is repeated.
    sleep:
        Async sleep callable (``async def f(seconds) -> None``). Tests pass
        a no-op to avoid waiting wall-clock seconds.
    """

    def __init__(
        self,
        *,
        config: PushConfig,
        fcm_client: Optional[FCMClient] = None,
        session_factory: Optional[sessionmaker[Session]] = None,
        max_attempts: int = DEFAULT_MAX_ATTEMPTS,
        backoff_schedule_s: Iterable[float] = DEFAULT_BACKOFF_SCHEDULE_S,
        sleep: Optional[Callable[[float], Awaitable[None]]] = None,
    ) -> None:
        if max_attempts < 1:
            raise ValueError("max_attempts must be >= 1")
        schedule = tuple(backoff_schedule_s)
        if not schedule:
            raise ValueError("backoff_schedule_s must contain at least one delay")
        self._config = config
        self._fcm_client = fcm_client
        self._session_factory = session_factory
        self._max_attempts = max_attempts
        self._backoff_schedule_s = schedule
        self._sleep = sleep or asyncio.sleep

    @property
    def fcm_enabled(self) -> bool:
        """True iff a real send will actually go out for this dispatcher."""
        return self._config.fcm_enabled and self._fcm_client is not None

    async def send_for_event(
        self,
        user_id: str,
        conversation_id: str,
        kind: str,
        title: Optional[str] = None,
        body: Optional[str] = None,
        data_extra: Optional[Mapping[str, str]] = None,
    ) -> int:
        """Fan out one push event to a user's topic + every registered device.

        Returns the count of successful FCM sends (topic counts as one;
        each successful direct send counts as one more). A partial failure
        (e.g. topic ok, one of two tokens 4xx) returns the partial count
        without raising. When FCM is unconfigured returns 0.

        ``data_extra`` (string-only, see :func:`build_payload`) is shipped on
        BOTH fan-out legs so a deep-link push (``git_conflict``) carries its
        payload to every device whether it subscribed to the topic or is reached
        directly.
        """
        if not user_id:
            raise ValueError("user_id is required")
        if not conversation_id:
            raise ValueError("conversation_id is required")
        if kind not in ACCEPTED_KINDS:
            raise ValueError(
                f"kind must be one of {sorted(ACCEPTED_KINDS)} "
                f"(canonical chat or ralph loop kinds, no aliases); got {kind!r}"
            )

        if not self.fcm_enabled:
            _warn_unconfigured_once()
            return 0

        successes = 0

        topic_message = build_payload(
            conversation_id=conversation_id,
            kind=kind,
            title=title,
            body=body,
            target={"topic": f"{TOPIC_PREFIX}{conversation_id}"},
            data_extra=data_extra,
        )
        if await self._send_with_retry(topic_message, leg="topic"):
            successes += 1

        tokens = await self._list_tokens_for_user(user_id)
        for token in tokens:
            direct_message = build_payload(
                conversation_id=conversation_id,
                kind=kind,
                title=title,
                body=body,
                target={"token": token},
                data_extra=data_extra,
            )
            leg = f"token:...{token[-8:]}" if len(token) >= 8 else f"token:{token}"
            if await self._send_with_retry(direct_message, leg=leg):
                successes += 1

        return successes

    async def _list_tokens_for_user(self, user_id: str) -> list[str]:
        """Return every FCM token registered for ``user_id`` (PRD §2.3 isolation)."""
        if self._session_factory is None:
            return []
        session_factory = self._session_factory

        def _query() -> list[str]:
            with session_factory() as session:
                rows = session.scalars(
                    select(DeviceToken.fcm_token).where(DeviceToken.user_id == user_id)
                ).all()
            return list(rows)

        return await asyncio.to_thread(_query)

    def _delay_for(self, retry_index: int) -> float:
        """Look up the sleep duration before the (retry_index+1)-th retry.

        Indices past the end of the schedule repeat the last entry — keeps
        ``max_attempts`` and ``backoff_schedule_s`` independently tunable.
        """
        if retry_index < len(self._backoff_schedule_s):
            return self._backoff_schedule_s[retry_index]
        return self._backoff_schedule_s[-1]

    async def _send_with_retry(
        self,
        message: Mapping[str, Any],
        *,
        leg: str,
    ) -> bool:
        """Send a single message up to ``max_attempts`` times.

        Returns True on the first 2xx, False if every attempt fails. Per
        PRD §5.6 *all* failures are swallowed (logged) — the caller never
        sees an exception from this method so one bad token can't take
        down the rest of the broadcast.
        """
        assert self._fcm_client is not None  # guarded by fcm_enabled
        for attempt in range(self._max_attempts):
            try:
                await self._fcm_client.send(message)
                return True
            except FCMSendError as exc:
                if exc.status_code < _RETRYABLE_STATUS_FLOOR:
                    logger.warning(
                        "FCM send (%s) failed with non-retryable status %s; giving up",
                        leg,
                        exc.status_code,
                    )
                    return False
                if attempt == self._max_attempts - 1:
                    logger.warning(
                        "FCM send (%s) failed with status %s after %s attempts; giving up",
                        leg,
                        exc.status_code,
                        self._max_attempts,
                    )
                    return False
                delay = self._delay_for(attempt)
                logger.info(
                    "FCM send (%s) got %s on attempt %s/%s; retrying in %ss",
                    leg,
                    exc.status_code,
                    attempt + 1,
                    self._max_attempts,
                    delay,
                )
                await self._sleep(delay)
            except Exception:  # noqa: BLE001 — last-line defence per §5.6
                logger.exception(
                    "FCM send (%s) raised unexpectedly; treating as failure", leg
                )
                return False
        return False


__all__ = [
    "ACCEPTED_KINDS",
    "CANONICAL_KINDS",
    "CONFLICT_KINDS",
    "CONFLICT_KIND_COPY",
    "DEFAULT_BACKOFF_SCHEDULE_S",
    "DEFAULT_MAX_ATTEMPTS",
    "LOOP_KINDS",
    "LOOP_KIND_COPY",
    "PushDispatcher",
    "RALPH_KINDS",
    "TOPIC_PREFIX",
    "build_payload",
]
