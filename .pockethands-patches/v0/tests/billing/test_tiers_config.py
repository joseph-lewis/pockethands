"""Tier config load tests (Commercial PRD §0 / §4 T-C1).

Locks the §0 numbers in code so a future accidental edit fails CI rather
than silently shipping the wrong price/limit (PRD §5 rule 5).
"""
from __future__ import annotations

import pytest

from openhands.server.billing.tiers import (
    DEFAULT_STATUS,
    DEFAULT_TIER,
    Status,
    Tier,
    all_tiers,
    get_tier_spec,
    normalize_status,
    normalize_tier,
)


def test_all_four_tiers_present_in_display_order() -> None:
    specs = all_tiers()
    assert [s.tier for s in specs] == [
        Tier.FREE,
        Tier.PRO,
        Tier.POWER,
        Tier.TEAM,
    ]


def test_default_tier_and_status_are_free_active() -> None:
    assert DEFAULT_TIER is Tier.FREE
    assert DEFAULT_STATUS is Status.ACTIVE


def test_free_numbers_match_section_0() -> None:
    free = get_tier_spec(Tier.FREE)
    assert free.price_monthly_usd == 0
    assert free.price_yearly_usd == 0
    assert free.storage_gb == 1
    assert free.idle_hibernate_minutes == 10
    assert free.history_days == 30
    assert free.concurrent_loops == 1
    assert free.private_mcps is False
    assert free.always_warm is False
    assert free.unlimited_history is False
    assert free.is_custom is False


def test_pro_numbers_match_section_0() -> None:
    pro = get_tier_spec(Tier.PRO)
    assert (pro.price_monthly_usd, pro.price_yearly_usd) == (9, 90)
    assert pro.storage_gb == 10
    assert pro.idle_hibernate_minutes == 30
    assert pro.history_days is None  # unlimited
    assert pro.concurrent_loops == 3
    assert pro.private_mcps is True
    assert pro.unlimited_history is True
    assert pro.always_warm is False


def test_power_is_always_warm_and_unlimited() -> None:
    power = get_tier_spec(Tier.POWER)
    assert (power.price_monthly_usd, power.price_yearly_usd) == (25, 240)
    assert power.storage_gb == 100
    assert power.idle_hibernate_minutes is None  # always-warm
    assert power.always_warm is True
    assert power.history_days is None
    assert power.concurrent_loops == 10
    assert power.private_mcps is True


def test_team_is_custom_contact_us() -> None:
    team = get_tier_spec(Tier.TEAM)
    assert team.price_monthly_usd is None
    assert team.price_yearly_usd is None
    assert team.storage_gb is None
    assert team.concurrent_loops is None
    assert team.is_custom is True
    assert team.private_mcps is True


@pytest.mark.parametrize(
    'value,expected',
    [
        ('free', Tier.FREE),
        ('FREE', Tier.FREE),
        (' Pro ', Tier.PRO),
        ('Power', Tier.POWER),
        (Tier.TEAM, Tier.TEAM),
    ],
)
def test_normalize_tier_accepts_valid(value: object, expected: Tier) -> None:
    assert normalize_tier(value) is expected  # type: ignore[arg-type]


@pytest.mark.parametrize('bad', ['', 'enterprise', 'gold', None, 7])
def test_normalize_tier_rejects_junk(bad: object) -> None:
    with pytest.raises(ValueError):
        normalize_tier(bad)  # type: ignore[arg-type]


@pytest.mark.parametrize(
    'value,expected',
    [
        ('active', Status.ACTIVE),
        ('PAST_DUE', Status.PAST_DUE),
        (' canceled ', Status.CANCELED),
        (Status.ACTIVE, Status.ACTIVE),
    ],
)
def test_normalize_status_accepts_valid(
    value: object, expected: Status,
) -> None:
    assert normalize_status(value) is expected  # type: ignore[arg-type]


@pytest.mark.parametrize('bad', ['', 'cancelled', 'paused', None])
def test_normalize_status_rejects_junk(bad: object) -> None:
    with pytest.raises(ValueError):
        normalize_status(bad)  # type: ignore[arg-type]


def test_get_tier_spec_accepts_string() -> None:
    assert get_tier_spec('power').tier is Tier.POWER
