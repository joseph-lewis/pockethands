"""Tests for the tier enforcement gates (Commercial PRD §4 T-C6/T-C7/T-C8).

Three gates, every number sourced from `tiers` config (§5 rule 5), all pure /
injectable so this runs on the Mac with no Docker, DB, or real clock:

  * T-C6 — concurrent-loop cap (`check_loop_start`).
  * T-C7 — tier-aware idle→hibernate (`make_tier_ttl_resolver` driving the REAL
    `sandbox_reaper.reaper_tick`).
  * T-C8 — storage cap + auto-archive + Free 30-day history (`plan_storage_archive`).

    pytest tests/billing/test_enforcement.py -q
"""
from __future__ import annotations

import asyncio
from datetime import datetime, timedelta, timezone

from openhands.app_server.sandbox.sandbox_reaper import reaper_tick
from openhands.server.billing.enforcement import (
    GB_BYTES,
    NEVER_REAP_TTL,
    ArchivePlan,
    LoopCapDecision,
    StorageItem,
    check_loop_start,
    history_window_days_for_tier,
    idle_ttl_seconds_for_tier,
    loop_cap_for_tier,
    make_tier_ttl_resolver,
    over_history_window,
    plan_storage_archive,
    reaper_ttl_for_tier,
    storage_cap_bytes_for_tier,
    storage_usage_exceeds_cap,
)
from openhands.server.billing.tiers import Tier

_NOW = datetime(2026, 6, 6, 12, 0, 0, tzinfo=timezone.utc)


# ═══════════════════════════════════════════════════════════════════════════
# T-C6 — concurrent-loop cap
# ═══════════════════════════════════════════════════════════════════════════


def test_loop_cap_numbers_come_from_config():
    # §0 table — read from config, never hard-coded in the gate (§5 rule 5).
    assert loop_cap_for_tier(Tier.FREE) == 1
    assert loop_cap_for_tier(Tier.PRO) == 3
    assert loop_cap_for_tier(Tier.POWER) == 10
    assert loop_cap_for_tier(Tier.TEAM) is None  # custom


def test_free_allows_first_loop_blocks_second():
    d0 = check_loop_start(0, Tier.FREE)
    assert isinstance(d0, LoopCapDecision)
    assert d0.allowed is True
    assert d0.cap == 1 and d0.active == 0
    assert d0.upgrade_prompt is None

    d1 = check_loop_start(1, Tier.FREE)
    assert d1.allowed is False
    assert d1.cap == 1 and d1.active == 1
    # Gating prompt is set + names the higher tiers and their caps (G4).
    assert d1.upgrade_prompt is not None
    assert 'Free' in d1.upgrade_prompt
    assert 'Pro (3)' in d1.upgrade_prompt
    assert 'Power (10)' in d1.upgrade_prompt


def test_pro_allows_under_cap_blocks_at_cap():
    assert check_loop_start(2, Tier.PRO).allowed is True
    blocked = check_loop_start(3, Tier.PRO)
    assert blocked.allowed is False
    assert blocked.cap == 3
    assert 'Power (10)' in blocked.upgrade_prompt
    # Pro's own cap (3) is not suggested as an upgrade target.
    assert 'Pro (3)' not in blocked.upgrade_prompt


def test_power_allows_up_to_ten():
    assert check_loop_start(9, Tier.POWER).allowed is True
    over = check_loop_start(10, Tier.POWER)
    assert over.allowed is False
    # Nothing higher than Power exists in self-serve config → no suggestions.
    assert 'Upgrade' not in (over.upgrade_prompt or '')


def test_team_has_no_self_serve_cap():
    d = check_loop_start(999, Tier.TEAM)
    assert d.allowed is True
    assert d.cap is None
    assert d.upgrade_prompt is None


def test_negative_active_count_cannot_spoof_headroom():
    d = check_loop_start(-5, Tier.FREE)
    assert d.active == 0  # clamped
    assert d.allowed is True


def test_loop_cap_accepts_string_tier():
    assert check_loop_start(0, 'free').allowed is True
    assert check_loop_start(1, 'Free').allowed is False


# ═══════════════════════════════════════════════════════════════════════════
# T-C7 — tier-aware idle→hibernate
# ═══════════════════════════════════════════════════════════════════════════


def test_idle_ttl_seconds_per_tier_from_config():
    assert idle_ttl_seconds_for_tier(Tier.FREE) == 10 * 60
    assert idle_ttl_seconds_for_tier(Tier.PRO) == 30 * 60
    assert idle_ttl_seconds_for_tier(Tier.POWER) is None  # always-warm
    assert idle_ttl_seconds_for_tier(Tier.TEAM) is None


def test_reaper_ttl_maps_always_warm_to_never_reap():
    assert reaper_ttl_for_tier(Tier.FREE) == 600.0
    assert reaper_ttl_for_tier(Tier.PRO) == 1800.0
    assert reaper_ttl_for_tier(Tier.POWER) == NEVER_REAP_TTL  # 0.0 → never reaped
    assert reaper_ttl_for_tier(Tier.TEAM) == NEVER_REAP_TTL


# --- the resolver maps a sandbox → owner → tier → TTL -----------------------


class _Sandbox:
    """Duck-typed SandboxInfo: id + owning user + age."""

    def __init__(self, sandbox_id, *, user_id, created_at):
        self.id = sandbox_id
        self.created_by_user_id = user_id
        self.created_at = created_at


def test_ttl_resolver_picks_owner_tier_window():
    lookup = {'github:free': Tier.FREE, 'github:pro': Tier.PRO,
              'github:power': Tier.POWER}.get
    resolve = make_tier_ttl_resolver(lookup)

    free_box = _Sandbox('b1', user_id='github:free', created_at=_NOW)
    pro_box = _Sandbox('b2', user_id='github:pro', created_at=_NOW)
    power_box = _Sandbox('b3', user_id='github:power', created_at=_NOW)

    assert resolve(free_box) == 600.0
    assert resolve(pro_box) == 1800.0
    assert resolve(power_box) == NEVER_REAP_TTL


def test_ttl_resolver_orphan_uses_default_free_window():
    resolve = make_tier_ttl_resolver(lambda uid: None)
    orphan = _Sandbox('b', user_id=None, created_at=_NOW)
    assert resolve(orphan) == 600.0  # Free default → cleaned for host-health


def test_ttl_resolver_lookup_error_fails_safe_never_reap():
    def boom(_uid):
        raise RuntimeError('db down')

    resolve = make_tier_ttl_resolver(boom)
    box = _Sandbox('b', user_id='github:someone', created_at=_NOW)
    # Infra hiccup must NOT over-reap a possibly-paid user.
    assert resolve(box) == NEVER_REAP_TTL


# --- end-to-end: the REAL reaper reaps per-tier windows ----------------------


class _FakePage:
    def __init__(self, items):
        self.items = items
        self.next_page_id = None


class _Service:
    def __init__(self, sandboxes):
        self._sandboxes = list(sandboxes)
        self.deleted: list[str] = []

    async def search_sandboxes(self, page_id=None, limit=100):
        return _FakePage(self._sandboxes)

    async def delete_sandbox(self, sandbox_id):
        self.deleted.append(sandbox_id)
        return True


def test_reaper_reaps_free_at_10min_keeps_pro_until_30min():
    # All three idle for 20 min: Free (10m) reaped, Pro (30m) kept, Power never.
    idle20 = _NOW - timedelta(minutes=20)
    free_box = _Sandbox('oh-free', user_id='github:free', created_at=idle20)
    pro_box = _Sandbox('oh-pro', user_id='github:pro', created_at=idle20)
    power_box = _Sandbox('oh-power', user_id='github:power', created_at=idle20)
    service = _Service([free_box, pro_box, power_box])
    lookup = {'github:free': Tier.FREE, 'github:pro': Tier.PRO,
              'github:power': Tier.POWER}.get

    summary = asyncio.run(
        reaper_tick(
            service,
            ttl=1.0,  # scalar ignored when a resolver is supplied
            now=_NOW,
            ttl_resolver=make_tier_ttl_resolver(lookup),
        )
    )

    assert service.deleted == ['oh-free']
    assert summary.reaped == 1
    assert summary.scanned == 3


def test_reaper_power_never_reaped_even_when_ancient():
    ancient = _NOW - timedelta(days=30)
    power_box = _Sandbox('oh-power', user_id='github:power', created_at=ancient)
    service = _Service([power_box])
    lookup = {'github:power': Tier.POWER}.get

    asyncio.run(
        reaper_tick(service, ttl=1.0, now=_NOW,
                    ttl_resolver=make_tier_ttl_resolver(lookup))
    )
    assert service.deleted == []  # always-warm → never reaped


def test_reaper_without_resolver_unchanged_flat_ttl():
    # Backward compat: no resolver → original flat-ttl behavior (one knob).
    idle = _NOW - timedelta(minutes=40)
    box = _Sandbox('oh-x', user_id='github:any', created_at=idle)
    service = _Service([box])
    asyncio.run(reaper_tick(service, ttl=1800.0, now=_NOW))
    assert service.deleted == ['oh-x']


def test_reaper_resolver_error_counts_as_error_not_reap():
    box = _Sandbox('oh-x', user_id='github:any', created_at=_NOW - timedelta(hours=1))
    service = _Service([box])

    def boom(_sandbox):
        raise ValueError('resolver kaput')

    summary = asyncio.run(
        reaper_tick(service, ttl=1.0, now=_NOW, ttl_resolver=boom)
    )
    assert service.deleted == []
    assert summary.errors == 1
    assert summary.reaped == 0


# ═══════════════════════════════════════════════════════════════════════════
# T-C8 — storage cap + auto-archive (+ Free 30-day history)
# ═══════════════════════════════════════════════════════════════════════════


def test_storage_cap_bytes_per_tier_from_config():
    assert storage_cap_bytes_for_tier(Tier.FREE) == 1 * GB_BYTES
    assert storage_cap_bytes_for_tier(Tier.PRO) == 10 * GB_BYTES
    assert storage_cap_bytes_for_tier(Tier.POWER) == 100 * GB_BYTES
    assert storage_cap_bytes_for_tier(Tier.TEAM) is None  # custom


def test_history_window_days_per_tier():
    assert history_window_days_for_tier(Tier.FREE) == 30
    assert history_window_days_for_tier(Tier.PRO) is None  # unlimited
    assert history_window_days_for_tier(Tier.POWER) is None
    assert history_window_days_for_tier(Tier.TEAM) is None


def test_usage_exceeds_cap_helper():
    assert storage_usage_exceeds_cap(2 * GB_BYTES, Tier.FREE) is True
    assert storage_usage_exceeds_cap(1 * GB_BYTES, Tier.FREE) is False
    # Uncapped (Team) never exceeds.
    assert storage_usage_exceeds_cap(999 * GB_BYTES, Tier.TEAM) is False


def _item(item_id, *, gb=0.0, bytes_=None, age_days=0.0):
    size = bytes_ if bytes_ is not None else int(gb * GB_BYTES)
    return StorageItem(
        item_id=item_id,
        size_bytes=size,
        created_at=_NOW - timedelta(days=age_days),
    )


def test_under_cap_archives_nothing():
    items = [_item('a', gb=0.3, age_days=1), _item('b', gb=0.3, age_days=2)]
    plan = plan_storage_archive(items, Tier.FREE, now=_NOW)
    assert isinstance(plan, ArchivePlan)
    assert plan.archived_ids == []
    assert plan.retained_bytes == plan.total_bytes
    assert plan.over_cap is False


def test_over_cap_archives_oldest_first_until_under_cap():
    # Pro cap 10 GB; 4×4 GB = 16 GB → archive the two oldest (8 GB) → 8 GB left.
    items = [
        _item('newest', gb=4, age_days=1),
        _item('mid', gb=4, age_days=5),
        _item('old', gb=4, age_days=10),
        _item('oldest', gb=4, age_days=20),
    ]
    plan = plan_storage_archive(items, Tier.PRO, now=_NOW)
    assert plan.over_cap is True
    assert plan.archived_for_cap == ['oldest', 'old']  # oldest-first
    assert plan.archived_ids == ['oldest', 'old']
    assert plan.retained_bytes == 8 * GB_BYTES
    assert plan.retained_bytes <= plan.cap_bytes


def test_free_history_window_archives_old_regardless_of_size():
    # Tiny but 40-day-old item → archived by the Free 30-day rolling window.
    items = [
        _item('fresh', bytes_=1000, age_days=2),
        _item('stale', bytes_=1000, age_days=40),
    ]
    plan = plan_storage_archive(items, Tier.FREE, now=_NOW)
    assert plan.archived_for_history == ['stale']
    assert plan.archived_for_cap == []  # well under 1 GB
    assert plan.archived_ids == ['stale']


def test_pro_keeps_history_forever():
    items = [_item('ancient', bytes_=1000, age_days=400)]
    plan = plan_storage_archive(items, Tier.PRO, now=_NOW)
    assert plan.archived_for_history == []  # unlimited history
    assert plan.archived_ids == []


def test_free_history_and_cap_both_apply():
    # One stale (history) + over-cap fresh items. Free cap = 1 GB.
    items = [
        _item('stale', bytes_=1000, age_days=45),       # history-archived
        _item('big_old', gb=0.6, age_days=10),          # within window, fresh
        _item('big_new', gb=0.6, age_days=1),           # within window, fresh
    ]
    # Fresh survivors = 1.2 GB > 1 GB → archive oldest survivor (big_old).
    plan = plan_storage_archive(items, Tier.FREE, now=_NOW)
    assert 'stale' in plan.archived_for_history
    assert plan.archived_for_cap == ['big_old']
    assert plan.retained_bytes <= plan.cap_bytes
    assert set(plan.archived_ids) == {'stale', 'big_old'}


def test_over_history_window_helper():
    old = _NOW - timedelta(days=31)
    new = _NOW - timedelta(days=29)
    assert over_history_window(old, Tier.FREE, now=_NOW) is True
    assert over_history_window(new, Tier.FREE, now=_NOW) is False
    # Unlimited-history tiers are never "over the window".
    assert over_history_window(old, Tier.PRO, now=_NOW) is False


def test_team_uncapped_archives_nothing():
    items = [_item('huge', gb=500, age_days=999)]
    plan = plan_storage_archive(items, Tier.TEAM, now=_NOW)
    assert plan.cap_bytes is None
    assert plan.archived_ids == []
    assert plan.retained_bytes == plan.total_bytes


def test_storage_accounting_is_per_user_isolated():
    # §5 rule 4: two users' plans are computed independently; neither sees the
    # other's items. Alice is over her Free cap; Bob is not.
    alice = [_item('a1', gb=0.7, age_days=1), _item('a2', gb=0.7, age_days=2)]
    bob = [_item('b1', gb=0.2, age_days=1)]
    plan_a = plan_storage_archive(alice, Tier.FREE, now=_NOW)
    plan_b = plan_storage_archive(bob, Tier.FREE, now=_NOW)

    assert plan_a.over_cap is True
    assert plan_a.archived_for_cap == ['a2']  # oldest of alice's
    assert plan_b.archived_ids == []  # bob untouched, never sees alice's data
    assert all(i.startswith('a') for i in plan_a.archived_ids)


def test_naive_datetimes_are_treated_as_utc():
    naive_old = datetime(2026, 4, 1, 0, 0, 0)  # > 30 days before _NOW, no tzinfo
    item = StorageItem(item_id='n', size_bytes=10, created_at=naive_old)
    plan = plan_storage_archive([item], Tier.FREE, now=_NOW)
    assert plan.archived_for_history == ['n']
