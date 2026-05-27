"""Integration tests for T-AP2-RC3a — category-A create/archive/delete actions.

Headline exit criterion from `.ralph/tracker.md`:
    "integration test using ephemeral fake-Docker shim asserts correct calls
     in correct order for 2 synthetic opt-in users."

Test plan:
  1. Set up an ephemeral tmp filesystem (`vault_root/`, `palace_root/`, a
     template vault) and a recording fake-Docker shim + recording fake
     SentinelCaller.
  2. Build a desired-state list for two synthetic opt-in users — joseph-lewis
     and brother — both opted into all three category-A MCPs (Obsidian,
     MemPalace, Sentinel).
  3. Run `apply_category_a_actions` and assert:
       - the action list is the expected 6-entry sequence in the expected
         order (CREATE phase, per-mcp alphabetical, per-user alphabetical);
       - the on-disk filesystem reflects the create operations;
       - the fake Sentinel caller saw `ensure_prefix(joseph-lewis)` and
         `ensure_prefix(brother)` in that order;
       - the fake Docker shim recorded ZERO invocations (category A is
         filesystem + Sentinel, not docker).
  4. Re-run with the same inputs → no new actions (idempotency).

Additional scoped tests cover:
  - the archive phase (a user opts out → existing resources renamed
    `.archived-DATE/`, Sentinel prefix soft-deleted),
  - the reaper / hard-delete phase (archive older than `archive_days` is
    `rmtree`'d),
  - adversarial `user_safe_id` rejection (path-traversal guard per T-AP-E5
    lesson + RC3a's defence-in-depth re-sanitiser).
"""
from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

import pytest

from openhands.server.mcp_catalog.per_user_category_a_actions import (
    ActionKind,
    ActionRecord,
    CategoryAExistingState,
    CategoryARuntime,
    apply_category_a_actions,
    inspect_existing_state,
)
from openhands.server.mcp_catalog.per_user_desired_state import (
    PerUserResourceEntry,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun

# Deprecated 2026-05-27 — category A is legacy after the MCP A→C promotion.
# Kept passing so we know the code still works if a future MCP ever needs it.
pytestmark = [pytest.mark.integration, pytest.mark.deprecated]


# ─── Fakes ───────────────────────────────────────────────────────────────────


@dataclass
class FakeDocker:
    """Records every docker shell-out. Category A should produce ZERO calls."""

    calls: list[list[str]] = field(default_factory=list)

    def __call__(
        self,
        argv: list[str],
        *,
        cwd: Path | None = None,
        timeout: Any = None,
    ) -> CompletedRun:
        self.calls.append(list(argv))
        return CompletedRun(0)


@dataclass
class FakeSentinelCaller:
    """Records ensure/soft-delete/hard-delete in the order they were called.

    `fail_on` lets a test force an exception on the matching `(op, uid)` pair
    so the failure-recording path is exercised.
    """

    ensure_calls: list[str] = field(default_factory=list)
    soft_delete_calls: list[str] = field(default_factory=list)
    hard_delete_calls: list[str] = field(default_factory=list)
    fail_on: tuple[str, str] | None = None

    def ensure_prefix(self, user_safe_id: str) -> None:
        if self.fail_on == ('ensure', user_safe_id):
            raise RuntimeError('boom-ensure')
        self.ensure_calls.append(user_safe_id)

    def soft_delete_prefix(self, user_safe_id: str) -> None:
        if self.fail_on == ('soft', user_safe_id):
            raise RuntimeError('boom-soft')
        self.soft_delete_calls.append(user_safe_id)

    def hard_delete_prefix(self, user_safe_id: str) -> None:
        if self.fail_on == ('hard', user_safe_id):
            raise RuntimeError('boom-hard')
        self.hard_delete_calls.append(user_safe_id)


# ─── Common fixtures ─────────────────────────────────────────────────────────


@pytest.fixture
def runtime_paths(tmp_path: Path) -> dict[str, Path]:
    """Three sibling dirs the runtime will own."""
    vault_root = tmp_path / 'vaults'
    palace_root = tmp_path / 'palaces'
    template = tmp_path / 'obsidian-template'
    vault_root.mkdir()
    palace_root.mkdir()
    template.mkdir()
    (template / 'welcome.md').write_text('# Welcome to your vault\n')
    (template / '.obsidian').mkdir()
    (template / '.obsidian' / 'app.json').write_text('{}\n')
    return {'vault_root': vault_root, 'palace_root': palace_root, 'template': template}


@pytest.fixture
def fixed_clock() -> datetime:
    """Single deterministic UTC `now` used everywhere a test pins time."""
    return datetime(2026, 5, 21, 14, 30, 0, tzinfo=timezone.utc)


def _two_user_desired() -> list[PerUserResourceEntry]:
    """The headline 2-user opt-in fixture — both into all category-A MCPs."""
    return [
        PerUserResourceEntry('obsidian', 'joseph-lewis', 'vault_dir'),
        PerUserResourceEntry('mempalace', 'joseph-lewis', 'sqlite_file'),
        PerUserResourceEntry('sentinel', 'joseph-lewis', 'sentinel_project_prefix'),
        PerUserResourceEntry('obsidian', 'brother', 'vault_dir'),
        PerUserResourceEntry('mempalace', 'brother', 'sqlite_file'),
        PerUserResourceEntry('sentinel', 'brother', 'sentinel_project_prefix'),
    ]


def _build_runtime(
    paths: dict[str, Path],
    sentinel: FakeSentinelCaller,
    docker: FakeDocker,
    clock_at: datetime,
    archive_days: int = 7,
) -> CategoryARuntime:
    return CategoryARuntime(
        vault_root=paths['vault_root'],
        palace_root=paths['palace_root'],
        sentinel_caller=sentinel,
        vault_template=paths['template'],
        clock=lambda: clock_at,
        archive_days=archive_days,
        docker_runner=docker,
    )


# ─── Headline test ───────────────────────────────────────────────────────────


def test_two_users_opt_into_all_category_a_mcps_in_correct_order(
    runtime_paths: dict[str, Path],
    fixed_clock: datetime,
) -> None:
    """The RC3a exit criterion.

    Two synthetic users → expected 6 create actions, in the sorted
    (mcp_name, user_safe_id) order produced by the implementation. Filesystem
    must reflect the changes. Sentinel must have been called twice in the
    expected order. Docker shim must record ZERO calls (category A doesn't
    shell to docker; that's RC3b/c/d).
    """
    docker = FakeDocker()
    sentinel = FakeSentinelCaller()
    runtime = _build_runtime(runtime_paths, sentinel, docker, fixed_clock)
    state = CategoryAExistingState()

    actions = apply_category_a_actions(_two_user_desired(), state, runtime)

    # 1) Action list — exact order.
    expected_order: list[tuple[ActionKind, str, str]] = [
        (ActionKind.CREATE_PALACE_DIR, 'mempalace', 'brother'),
        (ActionKind.CREATE_PALACE_DIR, 'mempalace', 'joseph-lewis'),
        (ActionKind.CREATE_VAULT_DIR, 'obsidian', 'brother'),
        (ActionKind.CREATE_VAULT_DIR, 'obsidian', 'joseph-lewis'),
        (ActionKind.ENSURE_SENTINEL_PREFIX, 'sentinel', 'brother'),
        (ActionKind.ENSURE_SENTINEL_PREFIX, 'sentinel', 'joseph-lewis'),
    ]
    got_order = [(a.kind, a.mcp_name, a.user_safe_id) for a in actions]
    assert got_order == expected_order, f'unexpected order: {got_order}'
    assert all(a.success for a in actions), [a for a in actions if not a.success]

    # 2) Filesystem reality.
    assert (runtime_paths['vault_root'] / 'joseph-lewisDefault').is_dir()
    assert (runtime_paths['vault_root'] / 'brotherDefault').is_dir()
    # Template seed copied into each vault.
    assert (runtime_paths['vault_root'] / 'joseph-lewisDefault' / 'welcome.md').read_text() == '# Welcome to your vault\n'
    assert (runtime_paths['vault_root'] / 'brotherDefault' / '.obsidian' / 'app.json').exists()
    assert (runtime_paths['palace_root'] / 'joseph-lewis').is_dir()
    assert (runtime_paths['palace_root'] / 'brother').is_dir()
    # The palace.db file is NOT created here — RC3a only owns the dir.
    assert not (runtime_paths['palace_root'] / 'joseph-lewis' / 'palace.db').exists()

    # 3) Sentinel calls — order matches the create phase's iteration.
    assert sentinel.ensure_calls == ['brother', 'joseph-lewis']
    assert sentinel.soft_delete_calls == []
    assert sentinel.hard_delete_calls == []

    # 4) Docker shim — category A doesn't shell to docker.
    assert docker.calls == []

    # 5) In-state mutation reflects what was created.
    assert state.existing_vault_dirs == {'brotherDefault', 'joseph-lewisDefault'}
    assert state.existing_palace_dirs == {'brother', 'joseph-lewis'}
    assert state.existing_sentinel_prefixes == {'brother', 'joseph-lewis'}


def test_second_pass_with_same_desired_is_a_no_op(
    runtime_paths: dict[str, Path],
    fixed_clock: datetime,
) -> None:
    """Idempotency — the 60s timer must not re-create what already exists."""
    docker = FakeDocker()
    sentinel = FakeSentinelCaller()
    runtime = _build_runtime(runtime_paths, sentinel, docker, fixed_clock)
    state = CategoryAExistingState()

    apply_category_a_actions(_two_user_desired(), state, runtime)
    # Reset the sentinel/docker recorders, but keep `state` — that's what
    # production carries forward between passes.
    sentinel.ensure_calls.clear()
    docker.calls.clear()

    actions_2 = apply_category_a_actions(_two_user_desired(), state, runtime)

    assert actions_2 == [], f'second pass produced actions: {actions_2}'
    assert sentinel.ensure_calls == []
    assert docker.calls == []


# ─── Archive phase ───────────────────────────────────────────────────────────


def test_user_opt_out_archives_vault_palace_and_soft_deletes_sentinel(
    runtime_paths: dict[str, Path],
    fixed_clock: datetime,
) -> None:
    """A user previously opted in, now NOT in desired → archive + soft-delete."""
    docker = FakeDocker()
    sentinel = FakeSentinelCaller()
    runtime = _build_runtime(runtime_paths, sentinel, docker, fixed_clock)
    state = CategoryAExistingState()

    # Seed the two-user world first.
    apply_category_a_actions(_two_user_desired(), state, runtime)
    sentinel.ensure_calls.clear()

    # Now only joseph-lewis is opted in; brother is gone.
    only_joseph = [e for e in _two_user_desired() if e.user_safe_id == 'joseph-lewis']
    actions = apply_category_a_actions(only_joseph, state, runtime)

    # The kinds we expect — order matches the implementation's per-MCP loop
    # blocks (obsidian → mempalace → sentinel) within the ARCHIVE phase.
    kinds = [(a.kind, a.user_safe_id) for a in actions]
    assert kinds == [
        (ActionKind.ARCHIVE_VAULT_DIR, 'brother'),
        (ActionKind.ARCHIVE_PALACE_DIR, 'brother'),
        (ActionKind.SOFT_DELETE_SENTINEL_PREFIX, 'brother'),
    ]
    assert all(a.success for a in actions)
    assert sentinel.soft_delete_calls == ['brother']

    # Brother's resources moved to archive names.
    assert not (runtime_paths['vault_root'] / 'brotherDefault').exists()
    assert not (runtime_paths['palace_root'] / 'brother').exists()
    archived_vault = runtime_paths['vault_root'] / f'brotherDefault.archived-{fixed_clock.strftime("%Y-%m-%d")}'
    archived_palace = runtime_paths['palace_root'] / f'brother.archived-{fixed_clock.strftime("%Y-%m-%d")}'
    assert archived_vault.is_dir()
    assert archived_palace.is_dir()
    # Brother's welcome.md still exists inside the archived vault — archive
    # preserves contents.
    assert (archived_vault / 'welcome.md').exists()

    # Joseph-lewis's resources untouched.
    assert (runtime_paths['vault_root'] / 'joseph-lewisDefault').is_dir()
    assert (runtime_paths['palace_root'] / 'joseph-lewis').is_dir()

    # Existing-state mutation reflects the archive.
    assert 'brotherDefault' not in state.existing_vault_dirs
    assert 'brother' not in state.existing_palace_dirs
    assert 'brother' not in state.existing_sentinel_prefixes
    assert any(a.mcp_name == 'obsidian' and a.user_safe_id == 'brother' for a in state.archives)
    assert any(a.mcp_name == 'mempalace' and a.user_safe_id == 'brother' for a in state.archives)
    assert any(a.mcp_name == 'sentinel' and a.user_safe_id == 'brother' for a in state.archives)


# ─── Reaper phase ────────────────────────────────────────────────────────────


def test_reaper_hard_deletes_archives_older_than_archive_days(
    runtime_paths: dict[str, Path],
    fixed_clock: datetime,
) -> None:
    """Archives older than 7 days get rmtree'd; younger ones are left alone."""
    docker = FakeDocker()
    sentinel = FakeSentinelCaller()
    runtime = _build_runtime(runtime_paths, sentinel, docker, fixed_clock, archive_days=7)

    old_date = fixed_clock - timedelta(days=10)
    young_date = fixed_clock - timedelta(days=3)

    # Hand-place two archive dirs + register them in state.
    old_vault = runtime_paths['vault_root'] / f'old-userDefault.archived-{old_date.strftime("%Y-%m-%d")}'
    young_vault = runtime_paths['vault_root'] / f'young-userDefault.archived-{young_date.strftime("%Y-%m-%d")}'
    old_vault.mkdir()
    (old_vault / 'note.md').write_text('archived note\n')
    young_vault.mkdir()
    (young_vault / 'note.md').write_text('young note\n')

    state = CategoryAExistingState()
    state.archives = [
        # We'll keep the file-path archives plus a sentinel-only archive.
        # Using the public dataclass so the test reads cleanly.
    ]
    # Use inspect_existing_state to populate vault archives from disk + add a sentinel-only one.
    state = inspect_existing_state(
        vault_root=runtime_paths['vault_root'],
        palace_root=runtime_paths['palace_root'],
    )
    # Add a Sentinel archive (no on-disk path) hand-built so the reaper exercise is full.
    from openhands.server.mcp_catalog.per_user_category_a_actions import ArchiveRecord
    state.archives.append(ArchiveRecord(
        mcp_name='sentinel',
        user_safe_id='gone-sentinel-user',
        archived_at=old_date,
        path=None,
    ))

    # Empty desired set — no creates/archives, only reaper.
    actions = apply_category_a_actions([], state, runtime)

    # Both old archives reaped; young one untouched.
    kinds = [(a.kind, a.mcp_name, a.user_safe_id) for a in actions]
    assert (ActionKind.HARD_DELETE_ARCHIVE, 'obsidian', 'old-user') in kinds
    assert (ActionKind.HARD_DELETE_ARCHIVE, 'sentinel', 'gone-sentinel-user') in kinds
    # Young vault NOT in the action list.
    assert not any(
        a.kind == ActionKind.HARD_DELETE_ARCHIVE and a.user_safe_id == 'young-user'
        for a in actions
    )
    assert all(a.success for a in actions)

    # Filesystem: old vault dir gone; young vault dir still there.
    assert not old_vault.exists()
    assert young_vault.exists()
    assert (young_vault / 'note.md').read_text() == 'young note\n'

    # Sentinel hard-delete was called once.
    assert sentinel.hard_delete_calls == ['gone-sentinel-user']


# ─── Hardening ───────────────────────────────────────────────────────────────


@pytest.mark.parametrize(
    'bad_uid',
    [
        '.',
        '..',
        '',
        '../escape',
        '/abs-path',
        '-leading-dash',
    ],
)
def test_adversarial_user_safe_ids_are_rejected_without_touching_disk(
    runtime_paths: dict[str, Path],
    fixed_clock: datetime,
    bad_uid: str,
) -> None:
    """Defence-in-depth: invalid ids must produce a SKIP record, no FS writes."""
    docker = FakeDocker()
    sentinel = FakeSentinelCaller()
    runtime = _build_runtime(runtime_paths, sentinel, docker, fixed_clock)
    state = CategoryAExistingState()

    desired = [
        PerUserResourceEntry('obsidian', bad_uid, 'vault_dir'),
        PerUserResourceEntry('mempalace', bad_uid, 'sqlite_file'),
        PerUserResourceEntry('sentinel', bad_uid, 'sentinel_project_prefix'),
    ]
    actions = apply_category_a_actions(desired, state, runtime)

    # All three desired entries collapse to SKIP records.
    assert len(actions) == 3
    assert all(a.kind == ActionKind.SKIP_INVALID_USER_SAFE_ID for a in actions)
    assert all(not a.success for a in actions)

    # Nothing touched on disk.
    assert list(runtime_paths['vault_root'].iterdir()) == []
    assert list(runtime_paths['palace_root'].iterdir()) == []
    assert sentinel.ensure_calls == []
    assert docker.calls == []


def test_sentinel_failure_is_recorded_does_not_raise(
    runtime_paths: dict[str, Path],
    fixed_clock: datetime,
) -> None:
    """If Sentinel raises, the action lands as success=False — never propagates."""
    docker = FakeDocker()
    sentinel = FakeSentinelCaller(fail_on=('ensure', 'joseph-lewis'))
    runtime = _build_runtime(runtime_paths, sentinel, docker, fixed_clock)
    state = CategoryAExistingState()

    desired = [PerUserResourceEntry('sentinel', 'joseph-lewis', 'sentinel_project_prefix')]
    actions = apply_category_a_actions(desired, state, runtime)

    assert len(actions) == 1
    rec = actions[0]
    assert rec.kind == ActionKind.ENSURE_SENTINEL_PREFIX
    assert rec.success is False
    assert 'RuntimeError' in (rec.error or '')
    # Existing state was NOT updated — the failing prefix isn't tracked as done.
    assert state.existing_sentinel_prefixes == set()


def test_inspect_existing_state_round_trips_live_dirs_and_archives(
    runtime_paths: dict[str, Path],
    fixed_clock: datetime,
) -> None:
    """`inspect_existing_state` reads disk reality back into a state object
    that the reconciler can act on without losing fidelity."""
    # Hand-place: one live, one archived, in each of vault/palace.
    (runtime_paths['vault_root'] / 'liveUserDefault').mkdir()
    (runtime_paths['vault_root'] / 'oldUserDefault.archived-2026-05-10').mkdir()
    (runtime_paths['palace_root'] / 'liveUser').mkdir()
    (runtime_paths['palace_root'] / 'oldUser.archived-2026-05-10').mkdir()

    state = inspect_existing_state(
        vault_root=runtime_paths['vault_root'],
        palace_root=runtime_paths['palace_root'],
        sentinel_prefixes_seed={'liveUser', 'oldSentinelUser'},
    )

    assert state.existing_vault_dirs == {'liveUserDefault'}
    assert state.existing_palace_dirs == {'liveUser'}
    assert state.existing_sentinel_prefixes == {'liveUser', 'oldSentinelUser'}
    mcp_archives = {(a.mcp_name, a.user_safe_id) for a in state.archives}
    assert mcp_archives == {('obsidian', 'oldUser'), ('mempalace', 'oldUser')}
    # Archive datetime parsed back correctly.
    for a in state.archives:
        assert a.archived_at.date().isoformat() == '2026-05-10'
        assert a.archived_at.tzinfo is timezone.utc
