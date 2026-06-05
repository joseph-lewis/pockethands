"""Tier enforcement gates (Commercial Launch PRD §4 T-C6/T-C7/T-C8 / G3).

The three "Free tier survivable" protections from the GTM notes, implemented as
actual server-side gates:

  * **T-C6 — concurrent-loop cap.** Before an Autopilot loop starts, block past
    the tier's loop cap (Free 1 / Pro 3 / Power 10) and hand back an upgrade
    prompt.
  * **T-C7 — tier-aware idle→hibernate.** Resolve the per-tier idle TTL
    (Free 10 min / Pro 30 min / Power always-warm) so the EXISTING reaper
    (`sandbox_reaper.reaper_tick`) reaps each sandbox on its owner's window — it
    never reaps an always-warm tier.
  * **T-C8 — storage cap + auto-archive.** Per-tier storage cap (1/10/100 GB)
    with auto-archive of the oldest items beyond the cap, plus the Free
    30-day rolling history window.

Design rules pulled straight from the PRD:
  * **NUMBERS FROM CONFIG** (§5 rule 5): every cap / threshold is read from
    `tiers.get_tier_spec` — nothing is hard-coded here.
  * **SERVER-SIDE TRUTH** (§5 rule 3): these gates decide; the app only reflects
    the decision + prompts an upgrade. The block messages are returned, not the
    raw tier.
  * **PER-USER ISOLATION** (§5 rule 4): every function operates on a single
    user's inputs (their active-loop count / their sandbox / their items); one
    user's accounting is never mixed with another's.
  * **PURE / INJECTABLE**: no Docker, no DB, no wall-clock of its own. The
    identity- and time-dependent inputs (`active_loops`, `now`, `tier_lookup`)
    are all injected, so the whole module is unit-testable with no real Docker,
    DB, or clock.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime, timezone

from openhands.server.billing.tiers import (
    DEFAULT_TIER,
    Tier,
    TierSpec,
    get_tier_spec,
)

# ─── Units ───────────────────────────────────────────────────────────────────

GB_BYTES = 1024**3
SECONDS_PER_MINUTE = 60
SECONDS_PER_DAY = 86_400

# `sandbox_reaper.should_reap` treats any ttl <= 0 as "reaping disabled → never
# reap" (§4.5). An always-warm tier (Power/Team) therefore maps to this sentinel.
NEVER_REAP_TTL = 0.0


def _as_aware_utc(ts: datetime) -> datetime:
    """Normalise a datetime to tz-aware UTC; a naive value is assumed UTC
    (matching the codebase's ``utc_now()`` convention)."""
    if ts.tzinfo is None:
        return ts.replace(tzinfo=timezone.utc)
    return ts.astimezone(timezone.utc)


# ═══════════════════════════════════════════════════════════════════════════
# T-C6 — concurrent-loop cap
# ═══════════════════════════════════════════════════════════════════════════


@dataclass(frozen=True)
class LoopCapDecision:
    """Verdict for one "may this user start another Autopilot loop?" check."""

    allowed: bool
    tier: Tier
    cap: int | None  # None → custom / unlimited (Team self-serve has no cap)
    active: int
    upgrade_prompt: str | None  # set only when blocked (§4 G4 gating prompt)


def loop_cap_for_tier(tier: str | Tier) -> int | None:
    """The concurrent-loop cap for a tier (§0). ``None`` = custom (Team)."""
    return get_tier_spec(tier).concurrent_loops


def _loop_upgrade_prompt(spec: TierSpec, cap: int) -> str:
    """A deterministic gating prompt naming the higher tiers and their caps,
    derived entirely from config (§5 rule 5) — no hard-coded numbers."""
    suffix = '' if cap == 1 else 's'
    suggestions = [
        s
        for s in (get_tier_spec(Tier.PRO), get_tier_spec(Tier.POWER))
        if s.concurrent_loops is not None and s.concurrent_loops > cap
    ]
    base = (
        f"You're on {spec.label} — your plan runs {cap} concurrent loop{suffix}."
    )
    if not suggestions:
        return base
    opts = ' or '.join(f'{s.label} ({s.concurrent_loops})' for s in suggestions)
    return f'{base} Upgrade to {opts} to run more.'


def check_loop_start(
    active_loops: int,
    tier: str | Tier,
) -> LoopCapDecision:
    """Decide whether a user already running ``active_loops`` loops may start one
    more, given their ``tier`` (§4 T-C6).

    Allowed when the user is strictly under their cap, OR the tier has no
    self-serve cap (Team → ``concurrent_loops is None``). A blocked decision
    carries an upgrade prompt; an allowed one never does. ``active_loops`` is
    clamped to ``>= 0`` so a junk negative count can never spoof headroom.
    """
    spec = get_tier_spec(tier)
    cap = spec.concurrent_loops
    active = max(0, int(active_loops))
    if cap is None:
        return LoopCapDecision(
            allowed=True, tier=spec.tier, cap=None, active=active,
            upgrade_prompt=None,
        )
    allowed = active < cap
    return LoopCapDecision(
        allowed=allowed,
        tier=spec.tier,
        cap=cap,
        active=active,
        upgrade_prompt=None if allowed else _loop_upgrade_prompt(spec, cap),
    )


# ═══════════════════════════════════════════════════════════════════════════
# T-C7 — tier-aware idle→hibernate (feeds the existing reaper)
# ═══════════════════════════════════════════════════════════════════════════


def idle_ttl_seconds_for_tier(tier: str | Tier) -> float | None:
    """Per-tier idle→hibernate TTL in seconds (§0). ``None`` = always-warm
    (Power/Team) → the sandbox is never idle-reaped."""
    spec = get_tier_spec(tier)
    if spec.idle_hibernate_minutes is None:
        return None
    return float(spec.idle_hibernate_minutes) * SECONDS_PER_MINUTE


def reaper_ttl_for_tier(tier: str | Tier) -> float:
    """The TTL the reaper should apply to a sandbox owned by ``tier``.

    Always-warm tiers collapse to ``NEVER_REAP_TTL`` (0.0), which
    ``sandbox_reaper.should_reap`` interprets as "never reap" — so a Power
    sandbox is left running no matter how idle.
    """
    ttl = idle_ttl_seconds_for_tier(tier)
    return NEVER_REAP_TTL if ttl is None else ttl


def _sandbox_user_id(sandbox) -> str | None:
    """The owning user's safe id for a sandbox, tolerating both the production
    ``SandboxInfo.created_by_user_id`` field and the ``user_id`` duck-typed
    stand-in the reaper tests use."""
    for attr in ('created_by_user_id', 'user_id'):
        value = getattr(sandbox, attr, None)
        if value:
            return value
    return None


def make_tier_ttl_resolver(tier_lookup, *, default_tier: Tier = DEFAULT_TIER):
    """Build a ``ttl_resolver(sandbox) -> float`` for ``reaper_tick`` (§4 T-C7).

    ``tier_lookup`` maps a ``user_safe_id`` to that user's tier (``str``/``Tier``;
    e.g. a thin wrapper over ``tier_store.current_tier``). The returned resolver:

      * **owner resolves to a tier** → that tier's TTL (Power → never reap).
      * **sandbox has no stamped owner** (legacy / orphan container) → the
        ``default_tier`` window (Free by default — the strictest reap, so orphans
        are cleaned for host-health). Reaping only drops the workspace volume,
        never the conversation/chat history (reaper §4.4), so this is recoverable.
      * **``tier_lookup`` raises** (e.g. a transient DB error) → ``NEVER_REAP_TTL``
        (fail-safe: never reap a possibly-paid user's sandbox over an infra hiccup).
    """
    def _resolve(sandbox) -> float:
        uid = _sandbox_user_id(sandbox)
        if uid is None:
            return reaper_ttl_for_tier(default_tier)
        try:
            tier = tier_lookup(uid)
        except Exception:  # noqa: BLE001 — infra hiccup must not over-reap
            return NEVER_REAP_TTL
        if tier is None:
            return reaper_ttl_for_tier(default_tier)
        return reaper_ttl_for_tier(tier)

    return _resolve


# ═══════════════════════════════════════════════════════════════════════════
# T-C8 — storage cap + auto-archive (+ Free 30-day rolling history)
# ═══════════════════════════════════════════════════════════════════════════


def storage_cap_bytes_for_tier(tier: str | Tier) -> int | None:
    """Per-tier storage cap in bytes (§0). ``None`` = custom (Team)."""
    spec = get_tier_spec(tier)
    if spec.storage_gb is None:
        return None
    return int(spec.storage_gb) * GB_BYTES


def history_window_days_for_tier(tier: str | Tier) -> int | None:
    """Per-tier rolling-history window in days (§0). ``None`` = unlimited
    (Pro/Power/Team keep history forever); Free is a 30-day rolling window."""
    return get_tier_spec(tier).history_days


@dataclass(frozen=True)
class StorageItem:
    """One accountable artifact (a chat, a MemPalace/Obsidian/Sentinel blob).

    ``created_at`` is tz-aware UTC (a naive value is assumed UTC). Size is in
    bytes. The caller passes ONLY one user's items (§5 rule 4 — isolation is
    structural: this function never sees a second user's data)."""

    item_id: str
    size_bytes: int
    created_at: datetime


@dataclass(frozen=True)
class ArchivePlan:
    """What auto-archive would do for one user, BEFORE any side effect.

    The plan is pure data (no archiving is performed here); the caller executes
    it against its own store. ``archived_for_history`` and ``archived_for_cap``
    partition ``archived_ids`` by the reason each item was selected.
    """

    tier: Tier
    cap_bytes: int | None
    history_days: int | None
    total_bytes: int
    retained_bytes: int
    archived_ids: list[str] = field(default_factory=list)
    archived_for_history: list[str] = field(default_factory=list)
    archived_for_cap: list[str] = field(default_factory=list)

    @property
    def over_cap(self) -> bool:
        """True when the cap (if any) drove at least one archive."""
        return bool(self.archived_for_cap)


def over_history_window(
    created_at: datetime,
    tier: str | Tier,
    *,
    now: datetime,
) -> bool:
    """Whether ``created_at`` is older than the tier's rolling-history window.

    Always ``False`` for unlimited-history tiers (Pro/Power/Team). For Free, an
    item is over the window once it is older than ``history_days`` (30) days.
    """
    days = history_window_days_for_tier(tier)
    if days is None:
        return False
    age = (_as_aware_utc(now) - _as_aware_utc(created_at)).total_seconds()
    return age > days * SECONDS_PER_DAY


def storage_usage_exceeds_cap(total_bytes: int, tier: str | Tier) -> bool:
    """Whether ``total_bytes`` is over the tier's storage cap. Always ``False``
    for an uncapped tier (Team)."""
    cap = storage_cap_bytes_for_tier(tier)
    if cap is None:
        return False
    return total_bytes > cap


def plan_storage_archive(
    items,
    tier: str | Tier,
    *,
    now: datetime,
) -> ArchivePlan:
    """Compute the auto-archive plan for one user's ``items`` under ``tier``
    (§4 T-C8).

    Two passes, oldest-first:
      1. **History window** (Free only): every item older than the 30-day rolling
         window is archived regardless of size.
      2. **Storage cap**: of what remains, if the retained total still exceeds
         the tier cap, archive the oldest items until it fits. An uncapped tier
         (Team) skips this pass.

    Returns an ``ArchivePlan`` — pure data; the caller performs the actual
    archive. Deterministic: ties on ``created_at`` break by ``item_id`` so the
    selection is stable.
    """
    spec = get_tier_spec(tier)
    cap = storage_cap_bytes_for_tier(tier)
    days = history_window_days_for_tier(tier)
    now_utc = _as_aware_utc(now)

    ordered = sorted(
        items,
        key=lambda it: (_as_aware_utc(it.created_at), it.item_id),
    )
    total_bytes = sum(int(it.size_bytes) for it in ordered)

    archived_for_history: list[str] = []
    survivors: list[StorageItem] = []
    for it in ordered:
        if days is not None and over_history_window(
            it.created_at, spec.tier, now=now_utc
        ):
            archived_for_history.append(it.item_id)
        else:
            survivors.append(it)

    retained_bytes = sum(int(it.size_bytes) for it in survivors)

    archived_for_cap: list[str] = []
    if cap is not None:
        # Drop the oldest survivors until the retained total fits the cap.
        idx = 0
        while retained_bytes > cap and idx < len(survivors):
            victim = survivors[idx]
            archived_for_cap.append(victim.item_id)
            retained_bytes -= int(victim.size_bytes)
            idx += 1

    archived_ids = archived_for_history + archived_for_cap
    return ArchivePlan(
        tier=spec.tier,
        cap_bytes=cap,
        history_days=days,
        total_bytes=total_bytes,
        retained_bytes=retained_bytes,
        archived_ids=archived_ids,
        archived_for_history=archived_for_history,
        archived_for_cap=archived_for_cap,
    )


__all__ = [
    'GB_BYTES',
    'NEVER_REAP_TTL',
    'SECONDS_PER_DAY',
    'SECONDS_PER_MINUTE',
    'ArchivePlan',
    'LoopCapDecision',
    'StorageItem',
    'check_loop_start',
    'history_window_days_for_tier',
    'idle_ttl_seconds_for_tier',
    'loop_cap_for_tier',
    'make_tier_ttl_resolver',
    'over_history_window',
    'plan_storage_archive',
    'reaper_ttl_for_tier',
    'storage_cap_bytes_for_tier',
    'storage_usage_exceeds_cap',
]
