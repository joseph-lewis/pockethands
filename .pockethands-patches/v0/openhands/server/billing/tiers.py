"""Source-of-truth tier definitions (Commercial Launch PRD §0).

This is the ONE place the Free / Pro / Power / Team limits live. Every
enforcement gate (storage cap, idle→hibernate threshold, concurrent-loop
cap) reads its numbers from here — never hard-codes them — so a price or
limit change is a config edit, not a code edit (PRD §5 rule 5).

Numbers are seeded verbatim from the §0 table:

| Tier  | Price          | Storage | Idle→hibernate | History     | Loops | Private MCPs |
|-------|----------------|---------|----------------|-------------|-------|--------------|
| Free  | $0             | 1 GB    | 10 min         | 30-day roll | 1     | no           |
| Pro   | $9/mo · $90/yr | 10 GB   | 30 min         | unlimited   | 3     | yes          |
| Power | $25/mo·$240/yr | 100 GB  | always-warm    | unlimited   | 10    | yes          |
| Team  | contact        | custom  | custom         | custom      | custom| yes          |

Sentinels for "no fixed value":
  * ``None`` price/storage/loops  → custom / contact-us (Team).
  * ``idle_hibernate_minutes is None`` → always-warm (never reaped — Power).
  * ``history_days is None``       → unlimited history (Pro/Power).

Stripe Price IDs are deliberately NOT here — they arrive with the checkout
route (T-C3) and are env-driven so test/live keys never touch code.
"""
from __future__ import annotations

import enum
from dataclasses import dataclass


class Tier(str, enum.Enum):
    """Canonical tier identifiers. ``str`` mixin so a ``Tier`` serialises
    to its value (`"free"`) transparently in JSON / SQLite columns."""

    FREE = 'free'
    PRO = 'pro'
    POWER = 'power'
    TEAM = 'team'


# Subscription lifecycle states tracked per user (PRD §4 T-C1 / G2).
class Status(str, enum.Enum):
    ACTIVE = 'active'
    PAST_DUE = 'past_due'
    CANCELED = 'canceled'


# Everyone with no billing row is treated as this (PRD §5 rule 6).
DEFAULT_TIER = Tier.FREE
DEFAULT_STATUS = Status.ACTIVE


@dataclass(frozen=True)
class TierSpec:
    """Immutable limit bundle for one tier (PRD §0)."""

    tier: Tier
    label: str
    price_monthly_usd: int | None
    price_yearly_usd: int | None
    storage_gb: int | None
    idle_hibernate_minutes: int | None
    history_days: int | None
    concurrent_loops: int | None
    private_mcps: bool

    @property
    def always_warm(self) -> bool:
        """True when sandboxes for this tier are never idle-reaped."""
        return self.idle_hibernate_minutes is None

    @property
    def unlimited_history(self) -> bool:
        return self.history_days is None

    @property
    def is_custom(self) -> bool:
        """Team/Enterprise — numbers are negotiated, not self-serve."""
        return self.concurrent_loops is None


# ─── The table (PRD §0) ──────────────────────────────────────────────────────

_TIERS: dict[Tier, TierSpec] = {
    Tier.FREE: TierSpec(
        tier=Tier.FREE,
        label='Free',
        price_monthly_usd=0,
        price_yearly_usd=0,
        storage_gb=1,
        idle_hibernate_minutes=10,
        history_days=30,
        concurrent_loops=1,
        private_mcps=False,
    ),
    Tier.PRO: TierSpec(
        tier=Tier.PRO,
        label='Pro',
        price_monthly_usd=9,
        price_yearly_usd=90,
        storage_gb=10,
        idle_hibernate_minutes=30,
        history_days=None,
        concurrent_loops=3,
        private_mcps=True,
    ),
    Tier.POWER: TierSpec(
        tier=Tier.POWER,
        label='Power',
        price_monthly_usd=25,
        price_yearly_usd=240,
        storage_gb=100,
        idle_hibernate_minutes=None,
        history_days=None,
        concurrent_loops=10,
        private_mcps=True,
    ),
    Tier.TEAM: TierSpec(
        tier=Tier.TEAM,
        label='Team/Enterprise',
        price_monthly_usd=None,
        price_yearly_usd=None,
        storage_gb=None,
        idle_hibernate_minutes=None,
        history_days=None,
        concurrent_loops=None,
        private_mcps=True,
    ),
}


# ─── Accessors ───────────────────────────────────────────────────────────────


def normalize_tier(value: str | Tier) -> Tier:
    """Coerce a string / ``Tier`` to a ``Tier``; ValueError on anything else.

    Case-insensitive and whitespace-tolerant so an API caller passing
    ``"Pro"`` or ``" power "`` resolves cleanly.
    """
    if isinstance(value, Tier):
        return value
    if isinstance(value, str):
        try:
            return Tier(value.strip().lower())
        except ValueError:
            pass
    raise ValueError(f'unknown tier: {value!r}')


def normalize_status(value: str | Status) -> Status:
    """Coerce a string / ``Status`` to a ``Status``; ValueError otherwise."""
    if isinstance(value, Status):
        return value
    if isinstance(value, str):
        try:
            return Status(value.strip().lower())
        except ValueError:
            pass
    raise ValueError(f'unknown status: {value!r}')


def get_tier_spec(tier: str | Tier) -> TierSpec:
    """Limit bundle for a tier. Accepts the same inputs as `normalize_tier`."""
    return _TIERS[normalize_tier(tier)]


def all_tiers() -> list[TierSpec]:
    """Every tier spec, in display order (Free → Team)."""
    return [_TIERS[t] for t in (Tier.FREE, Tier.PRO, Tier.POWER, Tier.TEAM)]


__all__ = [
    'DEFAULT_STATUS',
    'DEFAULT_TIER',
    'Status',
    'Tier',
    'TierSpec',
    'all_tiers',
    'get_tier_spec',
    'normalize_status',
    'normalize_tier',
]
