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
import json
import logging
import os
import threading
import time
from datetime import datetime, time as dt_time, timezone
from typing import Any, Awaitable, Callable, Iterable, Mapping, Optional

try:
    from zoneinfo import ZoneInfo
except ImportError:  # pragma: no cover - Python <3.9 has no stdlib zoneinfo
    ZoneInfo = None  # type: ignore[assignment,misc]

from sqlalchemy import select
from sqlalchemy.orm import Session, sessionmaker

from .config import PushConfig
from .fcm_client import FCMClient, FCMSendError
from .models import DeviceToken, NotifySettings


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
#
# ``ralph_synth_question`` (Autopilot shared-spine PRD §5.3 / T6c) is the
# synthesis-time clarifying question raised *before* the loop spawns — fired only
# on a detached/server-side synthesis path so the user knows a "setup question
# before starting" is waiting. It rides the SAME ``send_ralph_event`` →
# dispatcher path (INV-3) and carries its own ❓ status emoji, distinct from the
# in-loop ``ralph_question`` by its title copy.
RALPH_KINDS: frozenset[str] = frozenset(
    {
        "ralph_question",
        "ralph_halted",
        "ralph_completed",
        "ralph_advanced",
        "ralph_synth_question",
        "ralph_resumed",
        "ralph_waiting",  # edge-only via stall state machine (T-S4)
    }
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
# "Autopilot" wording (not "Loop") keeps these consistent with the app's
# Ralph→Autopilot rename (``ralph_events._DEFAULT_TITLES`` say "Autopilot
# finished") so a loop-completion tray entry reads the same regardless of which
# runner produced it. ``notify_send`` also stamps ``autopilot:"true"`` for these
# kinds, so the decorated title becomes "✅ <source> · Autopilot — Autopilot
# completed" — clearly distinct from a normal chat's "✅ <source> — Agent
# finished".
LOOP_KIND_COPY: dict[str, tuple[str, str]] = {
    "loop_completed": (
        "Autopilot completed",
        "Your Autopilot loop finished — tap to review.",
    ),
    "loop_halted": (
        "Autopilot halted — needs you",
        "Your Autopilot loop stopped and needs your input — tap to resolve.",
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

# Push-worthy kinds — the gate that decides which kinds actually reach FCM.
# Non-push-worthy kinds are logged server-side for observability but never
# sent to the device. Per PRD §4 (Kind taxonomy) / T-S1:
#   • Chat kinds (finished, error, awaiting_input) → push-worthy
#   • Ralph loop completion/halt → push-worthy (ralph_completed, ralph_halted)
#   • Generic loop completion/halt → push-worthy (loop_completed, loop_halted)
#   • Setup question before loop starts → push-worthy (ralph_synth_question)
#   • Offline/quota stall → push-worthy BUT edge-only (ralph_waiting, T-S4)
#   • Stall recovery → silent, never pushed (ralph_resumed, T-S5)
#   • In-loop Oracle-answerable question → silent, NOT pushed (ralph_question)
#   • Queue advance → silent, NOT pushed (ralph_advanced)
#   • Git conflict → push-worthy (git_conflict)
PUSH_WORTHY_KINDS: frozenset[str] = frozenset(
    {
        # Chat kinds (always push-worthy)
        "finished",
        "error",
        "awaiting_input",
        # Ralph loop lifecycle (only the genuinely human-facing ones)
        "ralph_completed",
        "ralph_halted",
        "ralph_synth_question",
        "ralph_waiting",  # edge-only via stall state machine (T-S4)
        # Generic loop lifecycle
        "loop_completed",
        "loop_halted",
        # Conflict (always push-worthy)
        "git_conflict",
    }
)

def _is_push_worthy(kind: str) -> bool:
    """Return True iff ``kind`` is allowed to reach FCM (PRD §4 / T-S1).

    Non-push-worthy kinds are logged server-side but never sent to the device.
    This is the authoritative gate — all callers funnel through
    :meth:`PushDispatcher.send_for_event`, which checks this before any fan-out.
    """
    return kind in PUSH_WORTHY_KINDS

# Critical / error-class kinds that BYPASS quiet hours (BUGB-1). A blocked push,
# a crashed loop, a halted loop, or an explicit awaiting-input prompt is always
# worth surfacing even inside the user's quiet window — silencing these would
# hide the exact moments the user needs to act. Every OTHER push-worthy kind
# (routine completions, waiting-stall) is "non-critical" and IS suppressed
# during quiet hours. Kept next to ``PUSH_WORTHY_KINDS`` so the taxonomy stays
# single-sourced.
CRITICAL_KINDS: frozenset[str] = frozenset(
    {
        "error",
        "awaiting_input",
        "ralph_halted",
        "loop_halted",
        "git_conflict",
    }
)

def _is_critical(kind: str) -> bool:
    """Return True iff ``kind`` must bypass quiet hours (BUGB-1)."""
    return kind in CRITICAL_KINDS

def _in_quiet_window(now_local: dt_time, start: dt_time, end: dt_time) -> bool:
    """Return True iff wall-clock ``now_local`` falls inside [start, end).

    Handles windows that cross midnight (e.g. 22:00→07:00): when ``start`` is
    later than ``end`` the window wraps, so "inside" means ``>= start`` OR
    ``< end``. A degenerate ``start == end`` window is treated as empty (never
    inside) — quiet hours must span a real interval to suppress anything.
    """
    if start == end:
        return False
    if start < end:
        return start <= now_local < end
    # Crosses midnight.
    return now_local >= start or now_local < end

def _parse_hhmm(raw: Any) -> Optional[dt_time]:
    """Parse an ``"HH:MM"`` 24-hour string into a ``time`` (None if malformed)."""
    if not isinstance(raw, str):
        return None
    parts = raw.split(":")
    if len(parts) != 2:
        return None
    try:
        hh, mm = int(parts[0]), int(parts[1])
    except ValueError:
        return None
    if not (0 <= hh <= 23 and 0 <= mm <= 59):
        return None
    return dt_time(hour=hh, minute=mm)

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

# MUST match the Android channel id the Flutter client creates at startup
# (foreground_push_presenter.dart: kBackgroundPushChannelId). A high-importance
# channel is what lets a backgrounded/locked phone draw a heads-up banner — the
# server names it in ``android.notification.channel_id`` so the OS renders the
# background/cold-start push on it instead of the low-importance default channel
# (root cause: NORMAL-priority pushes on the default channel were deferred under
# Doze until the screen unlocked). Single source of truth for the channel id.
ANDROID_PUSH_CHANNEL_ID = "gocode_push_high_v1"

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
    # synthesis-time "setup question before starting" (§5.3) — same ❓ glyph as
    # the in-loop question; the title copy is what distinguishes the two.
    "ralph_synth_question": "❓",
    # stopped / halted → warning
    "loop_halted": "⚠️",
    "ralph_halted": "⚠️",
    # git conflict → branch glyph
    "git_conflict": "🔀",
}


# Human-readable IDE / funnel-source label, prefixed onto the OS-rendered
# ``notification.title`` so a BACKGROUNDED phone shows "✅ Cursor — Agent
# finished" (not the bare "✅ Agent finished"). Mirrors the Flutter client's
# ``sourceLabelFor`` (``push_notification_service.dart``) so the foreground
# (client-decorated) and background (OS-rendered) titles match exactly. The
# raw ``data.source`` stays untouched so the client's own decoration is a
# no-op-equivalent when foregrounded. ``manual`` has no label (matches client).
_SOURCE_LABEL: dict[str, str] = {
    "gocode": "GoCode",
    "cursor": "Cursor",
    "claude_code": "Claude",
    "claude": "Claude",
    "opencode": "OpenCode",
    "ralph": "Ralph",
    "homer": "Homer",
    # Default label for the generic inbound-webhook path (PRD §4) when a webhook
    # has no friendlier ``source_label``. Free-text builder labels (Lovable,
    # Base44, …) are NOT enumerated here — they fall through to the sanitized
    # title-cased fallback in ``_source_label`` below.
    "webhook": "Webhook",
}

# Max length of a sanitized free-text inbound source label (mirrors
# notify_routes._SOURCE_LABEL_MAX — PRD §2/§4).
_SOURCE_LABEL_MAX = 32

# Sources we deliberately render WITHOUT an IDE label (in-app / auth-stamped
# origins, not an external IDE). A ``source`` outside both this set and
# ``_SOURCE_LABEL`` is an open-ended inbound-webhook ``source_label`` (PRD §4),
# rendered via the sanitized title-cased fallback rather than dropped.
_UNLABELLED_SOURCES: frozenset[str] = frozenset({"manual", "app", "cli"})

def _fallback_source_label(source: str) -> str:
    """Sanitize + title-case an open-ended inbound ``source_label`` (PRD §4).

    Inbound webhooks carry a FREE-TEXT source label (Lovable, Base44, "bolt
    prod", …) that is deliberately NOT part of the strict IDE ``_SOURCE_LABEL``
    map (PRD §D2). Strip non-printable chars, cap at :data:`_SOURCE_LABEL_MAX`,
    and title-case so the tray reads "Lovable" rather than a raw token or a
    blank prefix. An empty result falls back to the generic "Webhook".
    """
    cleaned = "".join(ch for ch in source if ch.isprintable()).strip()
    cleaned = cleaned[:_SOURCE_LABEL_MAX].strip()
    return cleaned.title() if cleaned else "Webhook"


def _source_label(source: Optional[str]) -> Optional[str]:
    """Return the display label for ``source`` (None for ``manual``/in-app).

    Single source of truth mirrors the client's ``sourceLabelFor``:

    * A known IDE/funnel source (``cursor``, ``claude_code``, ``webhook`` …)
      returns its exact mapped label — no regression to the CLI path.
    * An expected in-app origin (``manual``/``app``/``cli``) returns ``None`` so
      the title omits the prefix rather than leaking a raw internal token.
    * ANY other value is treated as a generic inbound-webhook free-text
      ``source_label`` (PRD §4) and rendered via :func:`_fallback_source_label`
      (sanitized, title-cased) instead of being dropped — this is the Lovable /
      Base44 / Bolt path whose labels are open-ended by design (PRD §D2).
    """
    if not source:
        return None
    label = _SOURCE_LABEL.get(source)
    if label is not None:
        return label
    if source in _UNLABELLED_SOURCES:
        return None
    return _fallback_source_label(source)

# Max display length for a project / chat name folded into the title or body.
# Mirrors the Flutter client's ``kNotificationNameMaxLen`` so the background
# (OS-drawn) and foreground (client-drawn) truncation are byte-identical.
_NOTIFICATION_NAME_MAX_LEN = 40


def _truncate_notification_name(name: Optional[str]) -> Optional[str]:
    """Trim + cap a project / chat name, appending ``…`` when truncated.

    Mirrors the Flutter client's ``truncateNotificationName``. Returns ``None``
    for a blank/whitespace name so an empty segment never folds into the
    title/body.
    """
    if not name:
        return None
    n = name.strip()
    if not n:
        return None
    if len(n) <= _NOTIFICATION_NAME_MAX_LEN:
        return n
    # Reserve one char for the ellipsis so the result length equals the cap.
    return n[: _NOTIFICATION_NAME_MAX_LEN - 1] + "\u2026"


def _decorated_title(
    kind: str,
    title: str,
    *,
    source: Optional[str] = None,
    autopilot: bool = False,
    project: Optional[str] = None,
) -> str:
    """Build the OS-rendered tray title: ``<emoji> <label> · <project> · Autopilot — <title>``.

    Mirrors the Flutter client's ``decorateNotificationTitle`` so the
    background (OS-drawn) and foreground (client-drawn) titles are identical.
    Order: status emoji → source label → project → Autopilot flag → em-dash →
    raw title. Any empty segment is omitted. The project segment is suppressed
    for autopilot pushes (which already carry a loop-tool label in the title),
    exactly like the client. Idempotent on the emoji (won't double it if a
    caller pre-decorated). Unknown ``kind`` falls through without an emoji.
    """
    emoji = _STATUS_EMOJI.get(kind)
    label = _source_label(source)
    # Mirror the client: project is folded into the title for IDE/funnel pushes
    # (Cursor/Claude/GoCode), but NOT for autopilot pushes (Ralph/Homer), whose
    # title already reads "<tool> · Autopilot — …".
    project_label = None if autopilot else _truncate_notification_name(project)
    prefix_parts: list[str] = []
    if label:
        prefix_parts.append(label)
    if project_label:
        prefix_parts.append(project_label)
    if autopilot:
        prefix_parts.append("Autopilot")
    prefix = " · ".join(prefix_parts)

    # Defend against a caller that already prepended the emoji to the raw title.
    base = title.lstrip()
    if emoji and base.startswith(emoji):
        base = base[len(emoji):].lstrip()

    # Mirror the client's decorateNotificationTitle assembly exactly:
    #   * left  = "<emoji> <prefix>"  when a prefix exists, else just "<emoji>"
    #   * with a prefix:    "<left> — <base>"   (em-dash separator)
    #   * emoji-only:        "<emoji> <base>"    (space, NO dash)
    #   * neither:           "<base>"
    emoji_s = emoji or ""
    if prefix:
        left = f"{emoji_s} {prefix}".strip()
        if not base:
            return left
        return f"{left} — {base}"
    # No source/autopilot prefix.
    if not base:
        return emoji_s
    return f"{emoji_s} {base}".strip() if emoji_s else base

def _decorated_body(
    raw_body: Optional[str],
    *,
    project: Optional[str] = None,
    chat: Optional[str] = None,
) -> Optional[str]:
    """Fold project (+ optional chat/PRD-title) into the OS-rendered body.

    Mirrors the Flutter client's ``decorateNotificationBody`` so a BACKGROUNDED
    phone shows ``<project> · <body>`` or ``<project> › <chat> · <body>``,
    matching the foreground client render. When both project and chat are
    absent the raw body is returned unchanged (legacy pushes unaffected).
    """
    base = raw_body.strip() if raw_body and raw_body.strip() else None
    proj = _truncate_notification_name(project)
    conv = _truncate_notification_name(chat)
    context_parts = [p for p in (proj, conv) if p]
    if not context_parts:
        return base
    context = " \u203a ".join(context_parts)
    if base is None:
        return context
    return f"{context} \u00b7 {base}"


def _emoji_prefixed_title(kind: str, title: str) -> str:
    """Back-compat shim: emoji-only decoration (no source label).

    Retained so any caller/test that imports this name keeps working. New code
    should call :func:`_decorated_title`, which also threads the source label
    and Autopilot flag. Equivalent to ``_decorated_title`` with no ``source``.
    """
    return _decorated_title(kind, title)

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


# ── Cross-source notification dedup (T-N1 / PRD §2) ────────────────────────
# When ONE agent run trips TWO stop hooks (e.g. Claude Code running *inside*
# Cursor → Cursor `stop` + Claude `Stop`), each fires its own `/notify/send` and
# the user gets a duplicate push. The dispatcher is the AUTHORITATIVE place to
# coalesce (PRD §2.2 "server primary"): it sees BOTH notifications regardless of
# which client process produced them, so correctness lives here (the client
# fast-path is only an optimization — guardrail §4.3 "server wins").
#
# Identity, not time (PRD §2.1 / guardrail §4.1): two notifications are "the same
# run" ONLY when repo + kind + user ALL match within a short window. ``source``
# is the ONLY field allowed to differ — so two genuinely different chats
# (different repo OR different kind OR different user) finishing together BOTH
# fire (non-goal N1). The window defaults to 8s, env-tunable via
# ``GOCODE_NOTIFY_DEDUP_WINDOW_S``; a window of <=0 disables dedup entirely.
#
# Behaviour on a matching duplicate within the window: DROP it (PRD §2.2 "or just
# drop the duplicate"). The FIRST notification to arrive is delivered and wins;
# later matches are suppressed until the window expires. The T-N1 verify matrix
# fires cursor THEN claude, so the front IDE (cursor) is the surviving delivery
# (source=cursor). Keys are TTL-evicted on each check so the map never grows.
DEFAULT_DEDUP_WINDOW_S = 8.0
_DEDUP_WINDOW_ENV = "GOCODE_NOTIFY_DEDUP_WINDOW_S"

# Front-IDE source preference (PRD §2.3): the user drives the front IDE; the
# Claude/9Router engine runs inside it. Documented here for the source-preference
# contract; with drop-the-duplicate semantics the surviving source is simply the
# first arrival (the verify matrix orders cursor first to match).
DEFAULT_SOURCE_PREFERENCE: tuple[str, ...] = ("cursor", "opencode", "claude_code")

# ``data_extra`` key carrying the repo identity on the ``/notify/send`` path
# (``notify_routes`` stamps it from the CLI's derived repo label). The
# cross-source double-fire ONLY happens on that path, so dedup is scoped to
# notifications that carry it — chat/conflict/ralph pushes (single-source, no
# ``project`` key) are NEVER coalesced (regression guard: single-source flows
# behave exactly as before — guardrail §5).
_DEDUP_REPO_KEY = "project"


def _env_dedup_window_s() -> float:
    """Resolve the dedup window (seconds) from the env (default 8s)."""
    raw = os.environ.get(_DEDUP_WINDOW_ENV)
    if raw is None:
        return DEFAULT_DEDUP_WINDOW_S
    try:
        return float(raw)
    except (TypeError, ValueError):
        logger.warning(
            "%s=%r is not a number; using default %ss",
            _DEDUP_WINDOW_ENV,
            raw,
            DEFAULT_DEDUP_WINDOW_S,
        )
        return DEFAULT_DEDUP_WINDOW_S

# ── Stall state machine (T-S4 / PRD §6.1) ──────────────────────────────────
# Per-(user_id, project_id) edge-triggered offline/quota-stall debounce.
# States: ARMED → STALLED (on first ralph_waiting) → ARMED (on ralph_resumed/
# completed/halted or TTL expiry). Repeated ralph_waiting while STALLED are
# dropped (no push spam). TTL safety valve (default 6h) re-arms if loop crashes
# mid-stall and never sends ralph_resumed.
DEFAULT_STALL_TTL_S = 21600.0  # 6 hours in seconds
_STALL_TTL_ENV = "POCKETHANDS_STALL_TTL_S"

# ── Foreground presence (T-S2 / PRD §5.1) ──────────────────────────────────
# Per-user presence map with TTL. The app heartbeats "I'm foregrounded on this chat"
# so the dispatcher can suppress pushes for that same chat (the user sees it live).
DEFAULT_PRESENCE_TTL_S = 45.0  # 45 seconds in seconds
_PRESENCE_TTL_ENV = "POCKETHANDS_PRESENCE_TTL_S"


def _env_stall_ttl_s() -> float:
    """Resolve the stall TTL (seconds) from the env (default 6h)."""
    raw = os.environ.get(_STALL_TTL_ENV)
    if raw is None:
        return DEFAULT_STALL_TTL_S
    try:
        return float(raw)
    except (TypeError, ValueError):
        logger.warning(
            "%s=%r is not a number; using default %ss",
            _STALL_TTL_ENV,
            raw,
            DEFAULT_STALL_TTL_S,
        )
        return DEFAULT_STALL_TTL_S


def _env_presence_ttl_s() -> float:
    """Resolve the presence TTL (seconds) from the env (default 45s)."""
    raw = os.environ.get(_PRESENCE_TTL_ENV)
    if raw is None:
        return DEFAULT_PRESENCE_TTL_S
    try:
        return float(raw)
    except (TypeError, ValueError):
        logger.warning(
            "%s=%r is not a number; using default %ss",
            _PRESENCE_TTL_ENV,
            raw,
            DEFAULT_PRESENCE_TTL_S,
        )
        return DEFAULT_PRESENCE_TTL_S


# Stall entry carries state + expiry for GC.
class _StallEntry:
    """Per-(user, project) stall state entry.

    ``state`` is "armed" | "stalled". ``expiry`` is the monotonic timestamp at
    which a stalled entry auto-re-arms (TTL safety valve).
    """

    __slots__ = ("state", "expiry")

    def __init__(self, state: str, expiry: float) -> None:
        self.state = state  # "armed" | "stalled"
        self.expiry = expiry  # monotonic timestamp


# Foreground presence entry (T-S2 / PRD §5.1). Per-user, per-conversation
# presence with TTL. The app heartbeats "I'm foregrounded on this chat" so
# the dispatcher can suppress pushes for that same chat (the user sees it live).
class _ForegroundPresence:
    """Per-user foreground presence entry.

    ``conversation_id`` is the chat the user is actively watching (or None if
    backgrounded). ``expiry`` is the monotonic timestamp after which the entry
    is considered expired (TTL safety valve).
    """

    __slots__ = ("conversation_id", "expiry")

    def __init__(self, conversation_id: Optional[str], expiry: float) -> None:
        self.conversation_id = conversation_id
        self.expiry = expiry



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
            # Decorate the OS-rendered tray title with status emoji + IDE/source
            # label (+ Autopilot flag) so a BACKGROUNDED phone shows the full
            # "✅ Cursor — Agent finished" — matching what the Flutter client
            # draws when foregrounded (decorateNotificationTitle). The source /
            # autopilot inputs ride in on data_extra (set by notify_routes); the
            # raw data.title above stays undecorated for the client's own path.
            src = (data_extra or {}).get("source")
            autopilot = (data_extra or {}).get("autopilot") == "true"
            project = (data_extra or {}).get("project")
            notification["title"] = _decorated_title(
                kind, title, source=src, autopilot=autopilot, project=project
            )
        if body is not None:
            # Decorate the OS-rendered body the same way the Flutter client does
            # on the foreground path (decorateNotificationBody): fold the project
            # (and chat/PRD-title when present) in front of the copy so a
            # backgrounded phone push names WHICH project/chat finished.
            chat = (data_extra or {}).get("chat")
            project = (data_extra or {}).get("project")
            notification["body"] = _decorated_body(
                body, project=project, chat=chat
            ) or body
        message["notification"] = notification

        # Branded "rising bubble" sound (Custom Global Notification Sound PRD
        # §2.2 / T-S4). The OS renders the tray notification on the
        # background / cold-start path, so the bundled sound must be named in
        # the platform-specific blocks — the client's foreground presenter
        # wires its own copy (T-S1/T-S2). Only meaningful alongside a
        # `notification` block, so it rides INSIDE this branch: a data-only
        # push (title is None and body is None) renders nothing and therefore
        # gets neither block. Android resolves `sound` against
        # `res/raw/<name>` (NO extension); iOS resolves against the app bundle
        # (WITH extension).
        android = message.setdefault("android", {})
        # HIGH delivery priority so Android does NOT defer the push under Doze /
        # App Standby (root cause: NORMAL-priority pushes were queued until the
        # screen unlocked). Valid HTTP-v1 values are "NORMAL" | "HIGH".
        android["priority"] = "HIGH"
        android_notif = android.setdefault("notification", {})
        android_notif["sound"] = "gocode_notify"
        # Route to a high-importance channel the Flutter client creates at
        # startup (foreground_push_presenter). Without this, Android 8+ renders
        # the push on the low-importance default channel and it never breaks
        # through on lock.
        android_notif["channel_id"] = ANDROID_PUSH_CHANNEL_ID
        # APNs delivery hardening (T-P2). A missing/low apns-priority lets APNs
        # throttle or delay an alert while the device is LOCKED (the iOS analogue
        # of the Android-Doze deferral above); a missing apns-push-type is
        # increasingly rejected/penalised by APNs for user-visible alerts. Both
        # ride apns.headers (HTTP/2 headers, NOT inside aps). Only meaningful
        # alongside a notification block, so — like the android block — this
        # stays INSIDE the title/body branch: a data-only push gets no apns block.
        apns = message.setdefault("apns", {})
        # apns-priority 10 = deliver immediately (5 = throttle-eligible).
        # apns-push-type "alert" is REQUIRED by APNs for user-visible alerts.
        apns_headers = apns.setdefault("headers", {})
        apns_headers["apns-priority"] = "10"
        apns_headers["apns-push-type"] = "alert"
        aps = apns.setdefault("payload", {}).setdefault("aps", {})
        aps["sound"] = "gocode_notify.caf"  # preserve the existing branded sound
        # mutable-content is harmless and lets a future Notification Service
        # Extension enrich the alert; it also helps wake a locked screen.
        aps["mutable-content"] = 1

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
        dedup_window_s: Optional[float] = None,
        source_preference: Iterable[str] = DEFAULT_SOURCE_PREFERENCE,
        monotonic: Optional[Callable[[], float]] = None,
        now: Optional[Callable[[], datetime]] = None,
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
        # Cross-source dedup state (PRD §2 / T-N1). Per-instance ⇒ per-process on
        # the app singleton; tests build a fresh dispatcher so state never leaks.
        self._dedup_window_s = (
            dedup_window_s if dedup_window_s is not None else _env_dedup_window_s()
        )
        self._source_preference = tuple(source_preference)
        self._monotonic = monotonic or time.monotonic
        # (user_id, repo_key, kind) → (expiry_monotonic, source-of-first-arrival)
        self._dedup_state: dict[
            tuple[str, str, str], tuple[float, Optional[str]]
        ] = {}
        # Stall state machine (T-S4 / PRD §6.1): per-(user_id, project_id)
        # edge-triggered debounce for ralph_waiting. TTL safety valve (6h default)
        # re-arms if loop crashes mid-stall. Keys are GC'd on expiry.
        self._stall_state: dict[
            tuple[str, str], _StallEntry
        ] = {}
        self._stall_ttl_s = _env_stall_ttl_s()
        # Foreground presence store (T-S2 / PRD §5.1): per-user presence map with TTL.
        # The app heartbeats "I'm foregrounded on this chat" so pushes to that chat
        # are suppressed (the user sees it live). Keys are GC'd on expiry.
        self._presence: dict[str, _ForegroundPresence] = {}
        self._presence_ttl_s = _env_presence_ttl_s()
        # Quiet-hours clock (BUGB-1). Tests inject a fixed callable; production
        # uses real wall-clock UTC (converted to the user's tz at check time).
        self._now = now or (lambda: datetime.now(timezone.utc))

    @property
    def fcm_enabled(self) -> bool:
        """True iff a real send will actually go out for this dispatcher."""
        return self._config.fcm_enabled and self._fcm_client is not None

    async def _gate_and_dispatch(
        self,
        user_id: str,
        conversation_id: str,
        kind: str,
        title: Optional[str] = None,
        body: Optional[str] = None,
        data_extra: Optional[Mapping[str, str]] = None,
        turn_duration_seconds: Optional[float] = None,
    ) -> int:
        """Single shared gate for BOTH /notify/send and /ralph/notify (T-S6 / INV-4).

        Runs the IDENTICAL gate logic (presence + stall + push-worthiness) for
        every push entry point so there is no second classifier to drift. Returns
        the count of successful FCM sends (topic + per-token) or 0 when suppressed.

        Gate order (authoritative):
        1. Push-worthiness check (T-S1): non-push-worthy kinds → logged, never FCM'd
        2. FCM enabled check: unconfigured → warn-once, return 0
        3. Cross-source dedup (T-N1): /notify/send path only (has repo key)
        4. Stall state machine (T-S4): ralph_waiting edge-gate + resumed/completed re-arm
        5. Foreground suppression (T-S3): same-chat foreground → suppress, fail-open
        6. Fan-out: topic send + per-token direct sends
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

        # PRD §4 / T-S1: gate non-push-worthy kinds here (authoritative gate).
        # These are logged for observability but never reach FCM.
        if not _is_push_worthy(kind):
            logger.info(
                "push: kind=%s is not push-worthy (logged only, no FCM send) "
                "user=%s conversation=%s",
                kind,
                user_id,
                conversation_id,
            )
            return 0

        if not self.fcm_enabled:
            _warn_unconfigured_once()
            return 0

        # Cross-source dedup (PRD §2 / T-N1): collapse the Cursor+Claude
        # double-fire to ONE. Scoped to the /notify/send path (carries a repo
        # identity in data_extra["project"]); single-source flows are untouched.
        extra = data_extra or {}
        if self._dedup_should_suppress(
            user_id=user_id,
            repo_key=extra.get(_DEDUP_REPO_KEY),
            kind=kind,
            source=extra.get("source"),
        ):
            logger.info(
                "push: cross-source dedup suppressed duplicate "
                "kind=%s user=%s repo=%s source=%s",
                kind,
                user_id,
                extra.get(_DEDUP_REPO_KEY),
                extra.get("source"),
            )
            return 0

        # Stall state machine (T-S4 / PRD §6.1): edge-triggered debounce for
        # ralph_waiting. First waiting pushes (stalls), subsequent waiting while
        # stalled are dropped. ralph_resumed/completed/halted re-arm.
        # Only applies to requests carrying a project identity.
        project_id = extra.get(_DEDUP_REPO_KEY)
        if kind == "ralph_waiting" and project_id:
            self._stall_gc()
            if self._stall_should_suppress(user_id=user_id, project_id=project_id):
                logger.info(
                    "push: stall state machine dropped ralph_waiting "
                    "(already stalled) user=%s project=%s",
                    user_id,
                    project_id,
                )
                return 0
        elif project_id:
            # Re-arm on any non-waiting Ralph event (resumed/completed/halted).
            # This clears the stalled state so the next waiting edge will fire again.
            if kind in ("ralph_resumed", "ralph_completed", "ralph_halted"):
                self._stall_rearm(user_id=user_id, project_id=project_id)
                logger.debug(
                    "push: stall state re-armed on kind=%s user=%s project=%s",
                    kind,
                    user_id,
                    project_id,
                )

        # Foreground suppression (T-S3 / PRD §5.3): if the user is foregrounded
        # on the same chat, suppress the push (they see it live). App backgrounded
        # or on a different chat → push goes out. Fail-open on lookup error (INV-2).
        try:
            should_suppress = self._foreground_should_suppress(
                user_id=user_id, conversation_id=conversation_id
            )
        except Exception:
            logger.exception(
                "push: foreground suppression lookup failed (fail-open: allowing push) "
                "kind=%s user=%s conversation=%s",
                kind,
                user_id,
                conversation_id,
            )
            should_suppress = False
        
        if should_suppress:
            logger.info(
                "push: foreground-suppressed kind=%s user=%s conversation=%s "
                "(user is actively viewing this chat)",
                kind,
                user_id,
                conversation_id,
            )
            return 0

        # Quiet hours (BUGB-1 / PRD §7): non-critical kinds are suppressed while
        # the user's configured quiet window is active. Critical/error-class
        # kinds (CRITICAL_KINDS) always bypass this — see its docstring. A
        # missing/malformed settings row fails OPEN (dispatch normally); the
        # helper below never raises.
        if not _is_critical(kind):
            try:
                should_suppress_quiet = await self._quiet_hours_should_suppress(
                    user_id=user_id
                )
            except Exception:
                logger.exception(
                    "push: quiet-hours lookup failed (fail-open: allowing push) "
                    "kind=%s user=%s",
                    kind,
                    user_id,
                )
                should_suppress_quiet = False
            if should_suppress_quiet:
                logger.info(
                    "push suppressed: quiet hours (kind=%s user=%s)",
                    kind,
                    user_id,
                )
                return 0

        # Minimum-duration gate (T8 / PRD §7): non-critical kinds whose turn ran
        # for LESS than the user's configured ``min_duration_seconds`` are
        # suppressed — this is the "don't buzz me for a 2-second turn" toggle.
        # Critical/error-class kinds (CRITICAL_KINDS) always bypass it (same
        # bypass contract as quiet hours). The check only fires when the caller
        # actually supplied a measured ``turn_duration_seconds`` — callers that
        # don't measure elapsed time (topic-only / legacy paths) pass ``None``
        # and behave exactly as before (no regression). A missing/malformed
        # settings row or a ``min_duration_seconds`` of 0 (the default) fails
        # OPEN (dispatch normally); the helper below never raises.
        if not _is_critical(kind) and turn_duration_seconds is not None:
            try:
                should_suppress_dur = await self._min_duration_should_suppress(
                    user_id=user_id,
                    turn_duration_seconds=turn_duration_seconds,
                )
            except Exception:
                logger.exception(
                    "push: min-duration lookup failed (fail-open: allowing push) "
                    "kind=%s user=%s",
                    kind,
                    user_id,
                )
                should_suppress_dur = False
            if should_suppress_dur:
                logger.info(
                    "push suppressed: below min_duration_seconds "
                    "(kind=%s user=%s turn_duration=%.3fs)",
                    kind,
                    user_id,
                    turn_duration_seconds,
                )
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

    async def send_for_event(
        self,
        user_id: str,
        conversation_id: str,
        kind: str,
        title: Optional[str] = None,
        body: Optional[str] = None,
        data_extra: Optional[Mapping[str, str]] = None,
        turn_duration_seconds: Optional[float] = None,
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

        Non-push-worthy kinds (e.g. ``ralph_question``, ``ralph_advanced``) are
        logged server-side for observability but never sent to FCM (PRD §4 / T-S1).

        This is now a thin wrapper over :meth:`_gate_and_dispatch` (T-S6 / INV-4)
        so /notify/send and /ralph/notify run the IDENTICAL gate.
        """
        return await self._gate_and_dispatch(
            user_id=user_id,
            conversation_id=conversation_id,
            kind=kind,
            title=title,
            body=body,
            data_extra=data_extra,
            turn_duration_seconds=turn_duration_seconds,
        )

    def _dedup_should_suppress(
        self,
        *,
        user_id: str,
        repo_key: Optional[str],
        kind: str,
        source: Optional[str],
    ) -> bool:
        """Return True if this notification duplicates a recent one (PRD §2).

        Identity is ``(user_id, repo_key, kind)`` — source is deliberately NOT
        part of the key so the Cursor+Claude pair collapses (§2.1). Only
        notifications carrying a repo identity (the ``/notify/send`` path) are
        eligible; without it we cannot identity-scope, so we never suppress
        (fail-open — never eat a real push, non-goal N1). A window of <=0
        disables dedup. Keys are TTL-evicted on every check so the map can't grow
        (§2.2 / risk row "Dedup map grows unbounded").
        """
        if not repo_key or self._dedup_window_s <= 0:
            return False
        now = self._monotonic()
        if self._dedup_state:
            expired = [
                k for k, (exp, _src) in self._dedup_state.items() if exp <= now
            ]
            for k in expired:
                del self._dedup_state[k]
        key = (user_id, repo_key, kind)
        entry = self._dedup_state.get(key)
        if entry is not None and entry[0] > now:
            # A matching notification fired within the window → drop this one.
            return True
        # First arrival (or the window has expired): record it and allow the send.
        self._dedup_state[key] = (now + self._dedup_window_s, source)
        return False

    # ── Foreground presence helpers (T-S2 / T-S3) ──────────────────────────

    def set_presence(self, *, user_id: str, conversation_id: Optional[str]) -> None:
        """Set/clear the user's foreground presence (T-S2 / PRD §5.1).

        ``conversation_id`` is the chat the user is actively viewing, or ``None``
        if the app is backgrounded / on the list screen. Presence has a TTL so
        a missed heartbeat doesn't wedge suppression forever.
        """
        now = self._monotonic()
        if conversation_id is None:
            # Clear presence: remove the entry entirely
            if user_id in self._presence:
                del self._presence[user_id]
        else:
            # Set presence: refresh TTL
            self._presence[user_id] = _ForegroundPresence(
                conversation_id=conversation_id,
                expiry=now + self._presence_ttl_s,
            )

    def _foreground_should_suppress(
        self, *, user_id: str, conversation_id: str
    ) -> bool:
        """Return True if the push should be suppressed (T-S3 / PRD §5.3).

        Suppression happens when:
        - The user has a live foreground presence entry, AND
        - That entry's ``conversation_id`` matches this push's ``conversation_id``, AND
        - The entry hasn't expired (TTL check).

        App open on a different chat or backgrounded → no suppression.
        """
        now = self._monotonic()
        entry = self._presence.get(user_id)
        if entry is None:
            return False  # No presence → not foregrounded
        if entry.expiry <= now:
            # Expired → treat as no presence (lazy GC)
            del self._presence[user_id]
            return False
        # Check conversation match
        return entry.conversation_id == conversation_id

    def _stall_gc(self) -> None:
        """Garbage-collect expired stall entries (T-S4 / PRD §6.1 TTL safety valve)."""
        now = self._monotonic()
        if self._stall_state:
            expired = [
                k for k, entry in self._stall_state.items()
                if entry.expiry <= now
            ]
            for k in expired:
                del self._stall_state[k]

    def _stall_should_suppress(self, *, user_id: str, project_id: str) -> bool:
        """Return True if ralph_waiting should be dropped (already stalled, T-S4).

        Per-(user, project) edge-triggered debounce:
        - First ralph_waiting while armed → push and transition to stalled
        - Subsequent ralph_waiting while stalled → drop (spam suppression)
        - Returns True (suppress) when already stalled, False (allow) when armed
        """
        self._stall_gc()
        key = (user_id, project_id)
        entry = self._stall_state.get(key)
        now = self._monotonic()

        # No entry or expired → armed, allow push and transition to stalled
        if entry is None or entry.expiry <= now:
            self._stall_state[key] = _StallEntry(
                state="stalled",
                expiry=now + self._stall_ttl_s,
            )
            return False

        # Entry exists and not expired → check state
        if entry.state == "stalled":
            return True  # Already stalled, drop this waiting

        # Armed state (should not happen, but fail-safe)
        self._stall_state[key] = _StallEntry(
            state="stalled",
            expiry=now + self._stall_ttl_s,
        )
        return False

    def _stall_rearm(self, *, user_id: str, project_id: str) -> None:
        """Reset stall state to armed on ralph_resumed/completed/halted (T-S4).

        Clears the stalled state so the next ralph_waiting edge will fire again.
        """
        key = (user_id, project_id)
        # Remove the entry entirely → armed (no state means armed)
        if key in self._stall_state:
            del self._stall_state[key]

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

    async def _quiet_hours_should_suppress(self, *, user_id: str) -> bool:
        """Return True iff ``user_id``'s quiet-hours window is active right now (BUGB-1).

        Reads the GLOBAL ``notify_settings`` row (repo overrides don't carry
        quiet_hours in the §3.4 schema — it's a global-only field) and checks
        the ``quiet_hours`` block: ``{enabled, start "HH:MM", end "HH:MM", tz}``.
        Fails OPEN (returns False ⇒ dispatch proceeds) whenever:
        - no session_factory is wired (tests / topic-only dispatchers),
        - no row exists for the user,
        - the block is disabled, missing, or malformed (bad HH:MM, unknown tz),
        so a corrupt/absent settings row can never silently swallow real pushes.
        """
        if self._session_factory is None:
            return False
        session_factory = self._session_factory

        def _query() -> Optional[str]:
            with session_factory() as session:
                row = session.get(NotifySettings, user_id)
                return row.settings_json if row is not None else None

        raw = await asyncio.to_thread(_query)
        if not raw:
            return False
        try:
            blob = json.loads(raw)
        except (TypeError, ValueError):
            return False
        if not isinstance(blob, dict):
            return False
        quiet = blob.get("quiet_hours")
        if not isinstance(quiet, dict):
            return False
        if quiet.get("enabled") is not True:
            return False
        start = _parse_hhmm(quiet.get("start"))
        end = _parse_hhmm(quiet.get("end"))
        if start is None or end is None:
            return False
        tz_name = quiet.get("tz")
        tzinfo = None
        if isinstance(tz_name, str) and tz_name and ZoneInfo is not None:
            try:
                tzinfo = ZoneInfo(tz_name)
            except Exception:
                tzinfo = None
        now_utc = self._now()
        now_local = now_utc.astimezone(tzinfo) if tzinfo is not None else now_utc
        return _in_quiet_window(now_local.time(), start, end)

    async def _min_duration_should_suppress(
        self, *, user_id: str, turn_duration_seconds: float
    ) -> bool:
        """Return True iff this turn ran SHORTER than the user's minimum (T8).

        Reads the GLOBAL ``notify_settings`` row and its ``min_duration_seconds``
        field (int seconds, default 0). Suppression fires only when the setting
        is a positive number AND the measured ``turn_duration_seconds`` is
        strictly below it — a turn that meets or exceeds the threshold is
        delivered. Fails OPEN (returns False ⇒ dispatch proceeds) whenever:
        - no session_factory is wired (tests / topic-only dispatchers),
        - no row exists for the user,
        - the field is missing, 0/negative, or malformed (non-numeric),
        so a corrupt/absent settings row can never silently swallow real pushes.
        """
        if self._session_factory is None:
            return False
        session_factory = self._session_factory

        def _query() -> Optional[str]:
            with session_factory() as session:
                row = session.get(NotifySettings, user_id)
                return row.settings_json if row is not None else None

        raw = await asyncio.to_thread(_query)
        if not raw:
            return False
        try:
            blob = json.loads(raw)
        except (TypeError, ValueError):
            return False
        if not isinstance(blob, dict):
            return False
        raw_min = blob.get("min_duration_seconds")
        if isinstance(raw_min, bool) or not isinstance(raw_min, (int, float)):
            return False
        min_duration = float(raw_min)
        if min_duration <= 0:
            return False
        return turn_duration_seconds < min_duration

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
    "DEFAULT_DEDUP_WINDOW_S",
    "DEFAULT_MAX_ATTEMPTS",
    "DEFAULT_SOURCE_PREFERENCE",
    "LOOP_KINDS",
    "LOOP_KIND_COPY",
    "PushDispatcher",
    "RALPH_KINDS",
    "TOPIC_PREFIX",
    "build_payload",
]
