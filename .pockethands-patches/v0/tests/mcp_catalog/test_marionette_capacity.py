"""Unit tests for T-AP2-MAR5 — Marionette capacity enforcement.

Headline exit criterion from `.ralph/tracker.md`:
    "Capacity enforcement: reconciler refuses Marionette opt-in past 3
     concurrent emulators. UI shows queue position. Auto-grant when slot
     opens. Exit: synthetic 4-user opt-in scenario; 4th sees `queued` status;
     freeing a slot promotes to `active`."

Test plan:
  1. Four synthetic users opt into Marionette with the default ceiling of 3
     (PRD §4.6 / §13.3): three are admitted, the 4th is queued. Applying the
     decision back into each user's settings → the 4th's opt-in entry carries
     the `provisioning_queued` status; the other three do not.
  2. Free a slot — one admitted user opts out — and re-run: the previously
     queued user is now admitted and `apply_capacity_statuses` flips them from
     `provisioning_queued` to `active` (the auto-grant / promotion edge).

Additional scoped tests:
  - under-ceiling → everyone admitted, nobody queued;
  - incumbency beats id sort order — a running user is never evicted by a
    lower-sorting newcomer (no churn);
  - Playwright (no catalog ceiling) is unlimited pass-through;
  - queue positions are 1-based and contiguous;
  - an unsafe `user_safe_id` is rejected and consumes no slot;
  - `enforce_capacity` is idempotent — running twice yields the same split;
  - `load_capacity_ceilings` reads `resource_limits.max_concurrent_users`
    from the catalog YAML and falls back to the default on bad input;
  - `apply_capacity_statuses` is idempotent and is a no-op for an
    unaffected user.
"""
from __future__ import annotations

from pathlib import Path
from typing import Any

from openhands.server.mcp_catalog.capacity import (
    DEFAULT_CAPACITY_CEILINGS,
    PROMOTED_STATUS,
    QUEUED_STATUS,
    CapacityDecision,
    apply_capacity_statuses,
    enforce_capacity,
    load_capacity_ceilings,
)
from openhands.server.mcp_catalog.per_user_category_c_actions import (
    CategoryCContainerInfo,
    CategoryCExistingState,
)
from openhands.server.mcp_catalog.per_user_desired_state import (
    PerUserContainerEntry,
)


# ─── Builders ────────────────────────────────────────────────────────────────


def _entry(mcp: str, user: str) -> PerUserContainerEntry:
    return PerUserContainerEntry(
        mcp_name=mcp,
        user_safe_id=user,
        resource_type='emulator_avd' if mcp == 'marionette' else 'container_per_user',
    )


def _marionette(*users: str) -> list[PerUserContainerEntry]:
    return [_entry('marionette', u) for u in users]


def _existing(*pairs: tuple[str, str]) -> CategoryCExistingState:
    """Build a CategoryCExistingState from (mcp, user) pairs."""
    state = CategoryCExistingState()
    for idx, (mcp, user) in enumerate(pairs):
        name = f'oh-mcp-{mcp}-{user}'
        state.existing_containers[name] = CategoryCContainerInfo(
            mcp_name=mcp, user_safe_id=user, port=6100 + idx,
        )
    return state


def _settings(user: str, *opt_ins: str) -> dict[str, Any]:
    """A minimal per-user settings dict with the given MCP opt-ins."""
    return {
        'user_id': user,
        'agent_settings': {
            'model': 'claude-opus-4-7',
            'mcp_opt_ins': [{'name': name, 'status': 'active'} for name in opt_ins],
        },
    }


def _status_of(settings: dict[str, Any], name: str) -> str | None:
    for entry in settings['agent_settings']['mcp_opt_ins']:
        if isinstance(entry, dict) and entry.get('name') == name:
            return entry.get('status')
        if isinstance(entry, str) and entry == name:
            return 'active'
    return None


# ─── 1. The headline exit criterion — 4 users, 4th queued ────────────────────


def test_four_user_opt_in_fourth_is_queued() -> None:
    """Synthetic 4-user Marionette opt-in: 3 admitted, the 4th queued."""
    desired = _marionette('u1', 'u2', 'u3', 'u4')

    decision = enforce_capacity(desired)  # default ceiling: marionette=3

    assert decision.ceilings == {'marionette': 3}
    assert sorted(decision.admitted_users('marionette')) == ['u1', 'u2', 'u3']
    assert decision.queued_users('marionette') == ['u4']
    assert decision.is_queued('marionette', 'u4')
    assert not decision.is_admitted('marionette', 'u4')
    assert decision.queue_position('marionette', 'u4') == 1
    # The capacity-filtered list handed to RC3c omits the queued user.
    assert len(decision.admitted) == 3


def test_fourth_user_settings_show_queued_status() -> None:
    """The 4th user's opt-in entry status becomes `provisioning_queued`."""
    desired = _marionette('u1', 'u2', 'u3', 'u4')
    decision = enforce_capacity(desired)

    settings = {u: _settings(u, 'marionette') for u in ('u1', 'u2', 'u3', 'u4')}
    for user, s in settings.items():
        apply_capacity_statuses(s, user, decision)

    assert _status_of(settings['u4'], 'marionette') == QUEUED_STATUS
    # The three admitted users are NOT flipped to queued.
    for user in ('u1', 'u2', 'u3'):
        assert _status_of(settings[user], 'marionette') != QUEUED_STATUS


# ─── 2. Freeing a slot promotes the queued user to `active` ──────────────────


def test_freeing_a_slot_promotes_queued_user_to_active() -> None:
    """An admitted user opts out → the queued user is admitted and promoted."""
    # State after the first pass: u1/u2/u3 running, u4 queued.
    queued_settings = _settings('u4', 'marionette')
    first = enforce_capacity(_marionette('u1', 'u2', 'u3', 'u4'))
    apply_capacity_statuses(queued_settings, 'u4', first)
    assert _status_of(queued_settings, 'marionette') == QUEUED_STATUS

    # u2 opts out: it leaves the desired set; its container is still running
    # this pass. Incumbents = {u1, u3}; u4 is the sole newcomer → admitted.
    running = _existing(
        ('marionette', 'u1'), ('marionette', 'u2'), ('marionette', 'u3'),
    )
    second = enforce_capacity(_marionette('u1', 'u3', 'u4'), running)

    assert decision_admits(second, 'marionette', 'u1', 'u3', 'u4')
    assert second.queued == []

    apply_capacity_statuses(queued_settings, 'u4', second)
    assert _status_of(queued_settings, 'marionette') == PROMOTED_STATUS


def decision_admits(
    decision: CapacityDecision, mcp: str, *users: str
) -> bool:
    return all(decision.is_admitted(mcp, u) for u in users)


# ─── Under-ceiling: nobody queued ────────────────────────────────────────────


def test_under_ceiling_all_admitted() -> None:
    decision = enforce_capacity(_marionette('a', 'b'))
    assert sorted(decision.admitted_users('marionette')) == ['a', 'b']
    assert decision.queued == []


def test_at_exactly_ceiling_all_admitted() -> None:
    decision = enforce_capacity(_marionette('a', 'b', 'c'))
    assert len(decision.admitted) == 3
    assert decision.queued == []


# ─── Incumbency beats sort order — no churn ──────────────────────────────────


def test_incumbents_keep_their_slots_over_lower_sorting_newcomer() -> None:
    """A running user is never evicted by a lower-sorting newcomer.

    Running: u2, u3, u4 (the ceiling-full incumbent set). A new user `u1`
    opts in — `u1` sorts FIRST alphabetically, but must NOT bump a live
    container. The incumbents keep their slots; `u1` is queued.
    """
    running = _existing(
        ('marionette', 'u2'), ('marionette', 'u3'), ('marionette', 'u4'),
    )
    decision = enforce_capacity(
        _marionette('u1', 'u2', 'u3', 'u4'), running,
    )
    assert sorted(decision.admitted_users('marionette')) == ['u2', 'u3', 'u4']
    assert decision.queued_users('marionette') == ['u1']
    assert decision.queue_position('marionette', 'u1') == 1


# ─── Playwright is unlimited pass-through ────────────────────────────────────


def test_playwright_has_no_ceiling_all_admitted() -> None:
    """Playwright declares no catalog ceiling → every desired user admitted."""
    desired = [_entry('playwright', f'p{i}') for i in range(5)]
    decision = enforce_capacity(desired)
    assert len(decision.admitted) == 5
    assert decision.queued == []
    assert 'playwright' not in decision.ceilings


def test_mixed_mcps_capacity_applied_per_mcp() -> None:
    """Marionette is capped; Playwright in the same pass is not."""
    desired = _marionette('m1', 'm2', 'm3', 'm4') + [
        _entry('playwright', 'p1'), _entry('playwright', 'p2'),
    ]
    decision = enforce_capacity(desired)
    assert len(decision.admitted_users('marionette')) == 3
    assert decision.queued_users('marionette') == ['m4']
    assert sorted(decision.admitted_users('playwright')) == ['p1', 'p2']
    assert decision.queued_users('playwright') == []


# ─── Queue positions are 1-based and contiguous ──────────────────────────────


def test_queue_positions_are_one_based_and_contiguous() -> None:
    """Six users, ceiling 3 → three queued at positions 1, 2, 3."""
    decision = enforce_capacity(_marionette('u1', 'u2', 'u3', 'u4', 'u5', 'u6'))
    assert decision.queued_users('marionette') == ['u4', 'u5', 'u6']
    assert decision.queue_position('marionette', 'u4') == 1
    assert decision.queue_position('marionette', 'u5') == 2
    assert decision.queue_position('marionette', 'u6') == 3
    assert decision.queue_position('marionette', 'u1') is None


# ─── Unsafe user_safe_id is rejected, consumes no slot ───────────────────────


def test_unsafe_user_safe_id_rejected_and_consumes_no_slot() -> None:
    """A traversal-bait id is skipped — it does not occupy a capacity slot."""
    desired = [
        _entry('marionette', '../evil'),
        *_marionette('u1', 'u2', 'u3'),
    ]
    decision = enforce_capacity(desired)
    assert ('marionette', '../evil') in decision.skipped_invalid
    assert not decision.is_admitted('marionette', '../evil')
    assert not decision.is_queued('marionette', '../evil')
    # The three valid users still all fit — the bad id did not steal a slot.
    assert sorted(decision.admitted_users('marionette')) == ['u1', 'u2', 'u3']
    assert decision.queued == []


# ─── Idempotency ─────────────────────────────────────────────────────────────


def test_enforce_capacity_is_idempotent() -> None:
    """Running the pass twice on identical input yields the same split."""
    desired = _marionette('u1', 'u2', 'u3', 'u4', 'u5')
    first = enforce_capacity(desired)
    second = enforce_capacity(desired)
    assert first.admitted_users('marionette') == second.admitted_users('marionette')
    assert first.queued_users('marionette') == second.queued_users('marionette')
    assert [q.queue_position for q in first.queued] == [
        q.queue_position for q in second.queued
    ]


def test_duplicate_desired_entry_counts_once() -> None:
    """A duplicated (mcp, user) entry does not double-count toward the ceiling."""
    desired = _marionette('u1', 'u1', 'u2', 'u3')
    decision = enforce_capacity(desired)
    assert sorted(decision.admitted_users('marionette')) == ['u1', 'u2', 'u3']
    assert decision.queued == []


def test_apply_capacity_statuses_idempotent_and_returns_change_count() -> None:
    decision = enforce_capacity(_marionette('u1', 'u2', 'u3', 'u4'))
    settings = _settings('u4', 'marionette')

    first = apply_capacity_statuses(settings, 'u4', decision)
    assert first == 1
    assert _status_of(settings, 'marionette') == QUEUED_STATUS

    # Second application is a no-op — already queued.
    second = apply_capacity_statuses(settings, 'u4', decision)
    assert second == 0
    assert _status_of(settings, 'marionette') == QUEUED_STATUS


def test_apply_capacity_statuses_no_op_for_admitted_non_queued_user() -> None:
    """An admitted user already `active` is left untouched (not the queue edge)."""
    decision = enforce_capacity(_marionette('u1', 'u2', 'u3', 'u4'))
    settings = _settings('u1', 'marionette')
    changes = apply_capacity_statuses(settings, 'u1', decision)
    assert changes == 0
    assert _status_of(settings, 'marionette') == 'active'


def test_apply_capacity_statuses_ignores_non_category_c_opt_ins() -> None:
    """A user opted into a non-category-C MCP only is unaffected."""
    decision = enforce_capacity(_marionette('u1', 'u2', 'u3', 'u4'))
    settings = _settings('someone', 'obsidian', 'sentinel')
    changes = apply_capacity_statuses(settings, 'someone', decision)
    assert changes == 0
    assert _status_of(settings, 'obsidian') == 'active'


# ─── Catalog ceiling loader ──────────────────────────────────────────────────


def test_load_capacity_ceilings_reads_marionette_yaml(tmp_path: Path) -> None:
    (tmp_path / 'marionette.yml').write_text(
        'name: marionette\n'
        'isolation:\n'
        '  category: C\n'
        '  resource_limits:\n'
        '    max_concurrent_users: 5\n'
    )
    ceilings = load_capacity_ceilings(tmp_path)
    assert ceilings['marionette'] == 5


def test_load_capacity_ceilings_defaults_when_field_absent(tmp_path: Path) -> None:
    (tmp_path / 'marionette.yml').write_text(
        'name: marionette\nisolation:\n  category: C\n'
    )
    ceilings = load_capacity_ceilings(tmp_path)
    # No max_concurrent_users in the YAML → the built-in default of 3 stands.
    assert ceilings['marionette'] == DEFAULT_CAPACITY_CEILINGS['marionette'] == 3


def test_load_capacity_ceilings_rejects_bad_value(tmp_path: Path) -> None:
    (tmp_path / 'marionette.yml').write_text(
        'name: marionette\n'
        'isolation:\n'
        '  category: C\n'
        '  resource_limits:\n'
        '    max_concurrent_users: -1\n'
    )
    ceilings = load_capacity_ceilings(tmp_path)
    assert ceilings['marionette'] == 3  # negative rejected → default kept


def test_load_capacity_ceilings_missing_dir_returns_defaults(tmp_path: Path) -> None:
    ceilings = load_capacity_ceilings(tmp_path / 'does-not-exist')
    assert ceilings == DEFAULT_CAPACITY_CEILINGS


def test_loaded_ceiling_drives_enforcement(tmp_path: Path) -> None:
    """End-to-end: a catalog-declared ceiling of 2 queues the 3rd user."""
    (tmp_path / 'marionette.yml').write_text(
        'name: marionette\n'
        'isolation:\n'
        '  category: C\n'
        '  resource_limits:\n'
        '    max_concurrent_users: 2\n'
    )
    ceilings = load_capacity_ceilings(tmp_path)
    decision = enforce_capacity(_marionette('u1', 'u2', 'u3'), ceilings=ceilings)
    assert sorted(decision.admitted_users('marionette')) == ['u1', 'u2']
    assert decision.queued_users('marionette') == ['u3']


# ─── Empty input ─────────────────────────────────────────────────────────────


def test_empty_desired_state_yields_empty_decision() -> None:
    decision = enforce_capacity([])
    assert decision.admitted == []
    assert decision.queued == []
    assert decision.skipped_invalid == []
