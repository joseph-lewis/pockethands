"""Periodic per-user MemPalace auto-mine loop — the lifecycle wiring for T-9.

ROOT CAUSE this module fixes (PRD §1): the per-user mine *trigger*
(``per_user_mining.mine_user_now`` / ``mine_on_session_end`` /
``should_mine_on_idle``) was built, unit-tested, and committed in iter-061 — but
its lifecycle wiring was deferred and never landed, so the trigger is imported by
NOTHING except its own test. In production it is orphaned dead code and nothing
ever mines (Joseph's store sat 120h+ stale). This module is the missing periodic
driver: a background loop that, every ``OH_MEMPALACE_MINE_INTERVAL_SECONDS``,
enumerates provisioned users and calls the existing per-user trigger for each one
that is stale + idle. ``app.py`` mounts it as a REAL FastAPI lifespan (sibling of
``_per_user_reconciler_lifespan``), gated on ``OH_MEMPALACE_AUTOMINE_ENABLED``.

ISOLATION INVARIANT (PRD §0 rule 2 / AC-6): this loop NEVER constructs a
container or volume name itself, and NEVER runs a batch/global docker command. It
only ever passes ONE validated ``user_safe_id`` at a time to ``mine_user_now``,
which owns the injective ``oh-mcp-mempalace-<user_safe_id>`` naming + the
``SAFE_ID_RE`` argv-injection guard. Mining for user A can therefore never reach
user B's container or named volume. Enumeration reuses the SAME
``_load_settings_dir`` the reconciler uses, so the mined user-set never diverges
from the provisioned user-set; each enumerated id is re-validated here as
defence-in-depth (the trigger re-validates anyway).

STALENESS SOURCE (AC-3): each user's ``age_hours`` is read from the SAME per-user
palace freshness the Knowledge Health endpoint reports
(``knowledge_health.router._gather_mempalace`` → the per-user palace resolved via
``OH_MEMPALACE_PER_USER_PALACE_TEMPLATE``). We do NOT invent a second source of
truth and we never open the SQLite store for writing — only read freshness.
Unknown freshness (``age_hours is None``) is treated by ``should_mine_on_idle``
as "safe to refresh", which is acceptable per AC-3.

SESSION-ACTIVE HEURISTIC (AC-4 / §3.3): the overlay exposes no cheap, per-user
"session is active" signal at app-server scope, so ``_user_session_active`` uses
the documented FALLBACK (§3.3 option 2): it returns ``False`` (always eligible
when stale) and relies on the in-container lock-safety — ``mempalace mine``
refuses to run while the MCP server is writing the same palace (concurrent SQLite
writers corrupt the store), and the exact in-container invocation is overridable
via ``OH_MEMPALACE_MINE_COMMAND``. So even this fallback cannot corrupt the store:
at worst a tick is a no-op SKIP inside the container. Joseph's box is "barely
used" (idle is the common case), so this is correct for v1; a cheap per-user
session probe can replace this later without touching the loop's isolation
contract.

NO-RAISE (mirrors the reconciler + the trigger): a single user's failure is
caught and never aborts the tick or leaks into another user; the loop swallows
all non-cancellation exceptions so a wedged probe can never kill the background
task. Only ``asyncio.CancelledError`` propagates, for a clean shutdown.

SESSION-END HOOK (AC-5 / T-3) — ``[DEFERRED — upstream hook not in overlay]``.
AC-5 asks, best-effort, to also fire ``per_user_mining.mine_on_session_end`` on
a conversation-lifecycle *terminal/idle* transition. The two overlay-reachable
candidates were both rejected for SUBSTANTIVE reasons (not mere reachability) —
no CLEAN per-conversation session-terminal hook exists that carries a validated
``user_safe_id`` and means "now is a good idle time to mine this palace":
  * ``event_callback.sql_event_callback_service._maybe_fire_push_hook`` (a
    PocketHands overlay file) canonicalises agent execution-status to
    ``finished`` / ``error`` / ``awaiting_input``. Those are PER-AGENT-TURN
    states that fire MANY times per conversation
    (``push.hooks.on_agent_state_change`` documents "fires many times per
    conversation"), WHILE the session is still active — not a session end.
    Three blockers, any one disqualifying: (a) wiring a mine there would fire on
    every turn (heavy churn) and defeat the idle-gate's anti-churn /
    anti-concurrent-writer purpose; (b) the hook is ``await``-ed inside
    ``execute_callbacks`` on the event hot path, so a synchronous ≤900s
    ``docker exec`` mine would block event processing for the whole turn; (c)
    the ``user_id`` available there is the RAW user id (e.g. ``github:42229769``),
    not the validated safe id (``github-42229769``) the trigger requires —
    ``_validated_safe_id`` REJECTS the colon form by design (§0 rule 2 forbids
    re-deriving / normalising the per-user identity at a fresh call site).
  * Sandbox pause / hibernation in ``app_server.sandbox.docker_sandbox_service``
    IS a PocketHands overlay file (it carries ``PocketHands v5-fix2`` banners),
    so reachability is NOT the blocker here. The blocker is semantic + scope:
    its ``pause_sandbox`` / hibernation-reaper transitions govern the user's
    *runtime/agent sandbox* container, NOT the separate MemPalace MCP container,
    and a runtime-sandbox pause (user-initiated RPC or the reaper) is not a
    per-conversation terminal signal that implies "mine this palace now". It is
    also isolation-critical sandbox-lifecycle code (§0 rule 1) that a
    best-effort, explicitly-deferrable AC-5 feature must not perturb.
So per AC-5 the session-end hook is DEFERRED and the periodic idle loop
(``_mining_loop``, AC-1) is sufficient for Joseph's "mine in the off-time" ask.
When the upstream conversation service exposes a real terminal hook at WSL build
time, wire ``mine_on_session_end(user_safe_id)`` there (fire-and-forget so the
≤900s mine never blocks teardown) — that is the documented deploy follow-up in
``per_user_mining`` (module docstring "DEPLOY FOLLOW-UP").
"""
from __future__ import annotations

import asyncio
import logging
import math
import os
from pathlib import Path

from .per_user_category_c_actions import _validated_safe_id
from .per_user_desired_state import _load_settings_dir
from .per_user_mining import (
    _DEFAULT_STALE_AFTER_HOURS,
    MineResult,
    mine_user_now,
    should_mine_on_idle,
)
from .settings_paths import resolve_settings_dir

logger = logging.getLogger(__name__)

# Period between idle-mine passes. Read once at import (the lifespan that imports
# DEFAULT_MINE_INTERVAL_SECONDS runs at app construction, after the container env
# is in place — mirrors how the reconciler resolves its dirs at startup).
_MINE_INTERVAL_ENV = 'OH_MEMPALACE_MINE_INTERVAL_SECONDS'
_DEFAULT_MINE_INTERVAL_FALLBACK = 3600.0


def _default_mine_interval_seconds() -> float:
    """Resolve the mine interval from ``OH_MEMPALACE_MINE_INTERVAL_SECONDS``.

    Falls back to 3600s (1h) when the env is unset, empty, non-numeric, or
    non-positive (a bad value must never wedge the loop into a busy spin).
    """
    raw = os.environ.get(_MINE_INTERVAL_ENV)
    if raw and raw.strip():
        try:
            val = float(raw)
        except ValueError:
            logger.warning(
                'per_user_mining_loop: %s=%r is not a number — using %ss',
                _MINE_INTERVAL_ENV, raw, _DEFAULT_MINE_INTERVAL_FALLBACK,
            )
            return _DEFAULT_MINE_INTERVAL_FALLBACK
        if math.isfinite(val) and val > 0:
            return val
        # Reject non-finite (inf/nan) too: an infinite sleep would silently stop
        # periodic mining after the first tick.
        logger.warning(
            'per_user_mining_loop: %s=%r is non-positive or non-finite — using %ss',
            _MINE_INTERVAL_ENV, raw, _DEFAULT_MINE_INTERVAL_FALLBACK,
        )
    return _DEFAULT_MINE_INTERVAL_FALLBACK


DEFAULT_MINE_INTERVAL_SECONDS = _default_mine_interval_seconds()

__all__ = [
    'DEFAULT_MINE_INTERVAL_SECONDS',
    '_default_mine_interval_seconds',
    '_enumerate_user_safe_ids',
    '_user_palace_age_hours',
    '_user_session_active',
    '_mining_tick',
    '_mining_loop',
]


def _enumerate_user_safe_ids(settings_dir: Path | None = None) -> list[str]:
    """Provisioned ``user_safe_id``s, from the SAME source the reconciler reads.

    Reuses ``per_user_desired_state._load_settings_dir`` (handles both the flat
    ``<user>.json`` and nested ``<user>/settings.json`` layouts) so the mined
    user-set can never drift from the provisioned user-set. Each id is
    re-validated with ``_validated_safe_id`` (defence-in-depth — a non-conforming
    id is skipped, never coerced onto a different container) and de-duplicated
    with order preserved.
    """
    resolved = settings_dir if settings_dir is not None else resolve_settings_dir()
    out: list[str] = []
    seen: set[str] = set()
    for raw_id, _settings in _load_settings_dir(resolved):
        # Production nested dirs are named in colon-form (e.g. "github:224364721");
        # _validated_safe_id rejects colons, so normalise first (colon → dash).
        # This matches how mine_user_now derives the container name for these ids.
        normalized = raw_id.replace(':', '-') if ':' in raw_id else raw_id
        safe = _validated_safe_id(normalized)
        if safe is None:
            logger.debug(
                'per_user_mining_loop: skipping non-safe user id %r '
                '(not provisioned as a per-user container)', raw_id,
            )
            continue
        if safe in seen:
            continue
        seen.add(safe)
        out.append(safe)
    return out


def _user_palace_age_hours(user_safe_id: str) -> float | None:
    """This user's MemPalace freshness in hours, from the Knowledge Health source.

    Reuses ``knowledge_health.router._gather_mempalace`` (resolved against THIS
    user's per-user palace via ``OH_MEMPALACE_PER_USER_PALACE_TEMPLATE``) so the
    loop and the health card report the SAME freshness (AC-3). Read-only: never
    opens the store for writing. Returns ``None`` when freshness is unknown or any
    probe error occurs (no-raise) — ``should_mine_on_idle`` treats ``None`` as
    "safe to refresh".
    """
    try:
        # Lazy import keeps this module import-light (and avoids pulling the
        # knowledge_health router — and its FastAPI deps — at app startup just to
        # read an mtime); also makes the probe trivially mockable in tests.
        from openhands.server.knowledge_health.router import _gather_mempalace

        section = _gather_mempalace(user_id=user_safe_id)
    except Exception as exc:  # noqa: BLE001 — no-raise; probe must never abort a tick
        logger.warning(
            'per_user_mining_loop: palace age probe failed for user=%s — %s',
            user_safe_id, exc,
        )
        return None
    age = section.get('age_hours') if isinstance(section, dict) else None
    if age is None:
        return None
    try:
        return float(age)
    except (TypeError, ValueError):
        return None


def _user_session_active(user_safe_id: str) -> bool:
    """Best-effort "is this user mid-session" signal (AC-4 / §3.3).

    Chosen heuristic: the documented FALLBACK (§3.3 option 2). The overlay
    exposes no cheap per-user "session active" signal at app-server scope, so this
    returns ``False`` (always eligible when stale) and relies on the in-container
    lock-safety described in the module docstring — even the fallback cannot
    corrupt the store. Kept as a named seam so a cheap per-user probe can replace
    it later without touching the loop's isolation contract.
    """
    return False


def _mining_tick(settings_dir: Path | None = None) -> list[MineResult]:
    """Run ONE idle-mine pass over all provisioned users. NEVER raises.

    For each enumerated user: compute ``age_hours`` + ``session_active``; if
    ``should_mine_on_idle`` says so, call the per-user trigger ``mine_user_now``
    (one user, one container — see the isolation invariant). Each user is wrapped
    in its own try/except so one user's failure neither aborts the tick nor leaks
    into another user. Enumeration ITSELF is also wrapped (a settings-dir
    resolution/listing failure yields an empty user-set, logged) so this contract
    holds for DIRECT callers too, not just the production ``_mining_loop`` path
    (which has its own outer handler). Returns the ``MineResult``s actually
    attempted this tick (for logging/tests); skipped (fresh / active) users
    contribute nothing.
    """
    results: list[MineResult] = []
    try:
        user_safe_ids = _enumerate_user_safe_ids(settings_dir)
    except Exception as exc:  # noqa: BLE001 — no-raise; enumeration fault yields []
        # exc_info=True + settings_dir: this catch deliberately swallows the
        # fault, so without the type/traceback and the dir being enumerated a
        # settings-dir resolution/listing problem would be hard to diagnose.
        logger.warning(
            'per_user_mining_loop: user enumeration failed (settings_dir=%s) — %s '
            '(treating as no provisioned users this tick)', settings_dir, exc,
            exc_info=True,
        )
        return results
    for user_safe_id in user_safe_ids:
        try:
            age_hours = _user_palace_age_hours(user_safe_id)
            session_active = _user_session_active(user_safe_id)
            if not should_mine_on_idle(
                age_hours=age_hours,
                session_active=session_active,
                stale_after_hours=_DEFAULT_STALE_AFTER_HOURS,
            ):
                logger.debug(
                    'per_user_mining_loop: skip user=%s (age_hours=%s '
                    'session_active=%s — not stale-idle)',
                    user_safe_id, age_hours, session_active,
                )
                continue
            result = mine_user_now(user_safe_id)
            results.append(result)
            # Log the outcome enum only — NOT result.detail, which may carry
            # per-user container stdout/stderr (store content / operational text).
            # The trigger itself already logs failure detail at warning level.
            logger.info(
                'per_user_mining_loop: mine attempted user=%s outcome=%s',
                user_safe_id,
                result.outcome.value,
            )
        except Exception as exc:  # noqa: BLE001 — per-user isolation; never propagate
            logger.warning(
                'per_user_mining_loop: tick failed for user=%s — %s (continuing)',
                user_safe_id, exc,
            )
            continue
    return results


async def _mining_loop(
    *,
    interval_seconds: float = DEFAULT_MINE_INTERVAL_SECONDS,
    settings_dir: Path | None = None,
) -> None:
    """Run ``_mining_tick`` forever, sleeping ``interval_seconds`` between passes.

    ``_mining_tick`` does blocking I/O (docker exec, mtime/sqlite reads) so it is
    run via ``asyncio.to_thread`` to keep the event loop responsive (mirrors the
    reconciler's ``reconciler_tick``). All non-cancellation exceptions are
    caught AND LOGGED (so a fault before per-user isolation begins — e.g. a
    settings-dir enumeration error — is visible, not silently discarded) and the
    task survives them; ``CancelledError`` propagates so the lifespan's
    ``task.cancel()`` unwinds cleanly at shutdown. An info-level summary is
    emitted per tick so operators can tell "running, nothing to do" from "not
    ticking" without enabling debug logging.
    """
    logger.info(
        'per-user mempalace auto-mine loop starting interval=%ss', interval_seconds,
    )
    try:
        while True:
            try:
                results = await asyncio.to_thread(_mining_tick, settings_dir)
                logger.info(
                    'per-user mempalace auto-mine tick complete: %d mine attempt(s)',
                    len(results),
                )
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001 — no-raise; loop survives any tick fault
                logger.warning(
                    'per-user mempalace auto-mine tick raised (loop continues) — %s',
                    exc,
                )
            await asyncio.sleep(interval_seconds)
    except asyncio.CancelledError:
        logger.info('per-user mempalace auto-mine loop cancelled — exiting')
        raise
