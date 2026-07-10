"""Unit tests for `openhands.server.services.ralph_supervisor` (T-RP-J5).

Covers every supervisor dispatch method plus the load-bearing invariants from
PRD §5.4 / §5.4.1 / §7.5:

- §5.4.1 HALT-equivalent statuses — `failed_to_start` is terminal & NOT
  respawnable; the embedded fallback set matches `pockethands/ralph/halt_statuses.txt`.
- §5.4 file-derived registry reconstruction (`refresh()`).
- `/status` with the §5.2 `current_iter_*` fields (incl. §7.5 extension count).
- `run_report` success / non-zero exit / non-JSON output / archive variant.
- `open_stream` content + the 1-stream-per-project limit (`StreamBusyError`),
  with slot release on both exhaustion and `aclose()`.
- `start_loop` argv construction, hang-override folding, path-traversal guard,
  and the already-running conflict (`LoopConflictError`).
- `handle_request` Unix-socket dispatch + error mapping, and a real Unix
  socket round-trip via `serve()`.
"""
from __future__ import annotations

import asyncio
import json
import os
import shutil
import tempfile
from pathlib import Path
from typing import Optional

import pytest

from openhands.server.services.ralph_supervisor import (
    HANG_DEFAULTS,
    CommandResult,
    LoopConflictError,
    ProjectNotFoundError,
    RalphSupervisor,
    StreamBusyError,
    SupervisorError,
    _DEFAULT_HALT_STATUSES,
    load_halt_statuses,
)

_REPO_ROOT = Path(__file__).resolve().parents[4]
_HALT_FILE = _REPO_ROOT / 'pockethands' / 'ralph' / 'halt_statuses.txt'


# --------------------------------------------------------------------------
# Fixtures / helpers
# --------------------------------------------------------------------------


def _make_project(projects_root: Path, project_id: str) -> Path:
    """Create `<projects_root>/<id>/workspace/.ralph/` and return the workspace."""
    workspace = projects_root / project_id / 'workspace'
    (workspace / '.ralph').mkdir(parents=True, exist_ok=True)
    return workspace


def _write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2), encoding='utf-8')


class FakeRunner:
    """Records `command_runner` calls and replays scripted results.

    Accepts the optional `env=` kwarg the supervisor passes for the
    openhands-conversation runner's JWT (`RALPH_OH_JWT`); the most recent env
    per script is recorded in `self.envs` so tests can assert the JWT was
    injected into the spawned loop (and NOT into the init step).
    """

    def __init__(self) -> None:
        self.calls: list[list[str]] = []
        self.envs: list[Optional[dict]] = []  # parallel to self.calls
        self._results: dict[str, CommandResult] = {}
        self._side_effects: dict[str, callable] = {}

    def script(self, name: str, result: CommandResult, side_effect=None) -> None:
        self._results[name] = result
        if side_effect is not None:
            self._side_effects[name] = side_effect

    def __call__(self, argv, cwd, timeout, env=None) -> CommandResult:
        argv = list(argv)
        self.calls.append(argv)
        self.envs.append(env)
        name = os.path.basename(argv[0])
        if name in self._side_effects:
            self._side_effects[name](argv, Path(cwd))
        return self._results.get(name, CommandResult(0, '', ''))


async def _collect(handle) -> list[bytes]:
    return [chunk async for chunk in handle]


def _drain(handle) -> list[bytes]:
    return asyncio.run(_collect(handle))


# --------------------------------------------------------------------------
# §5.4.1 — HALT-equivalent statuses
# --------------------------------------------------------------------------


def test_embedded_halt_set_matches_shared_file():
    """The embedded fallback MUST match halt_statuses.txt — drift guard."""
    assert _HALT_FILE.is_file(), f'missing shared file: {_HALT_FILE}'
    assert load_halt_statuses(_HALT_FILE) == _DEFAULT_HALT_STATUSES


def test_failed_to_start_is_terminal_not_respawnable():
    sup = RalphSupervisor(Path('/nonexistent'))
    assert sup.is_terminal('failed_to_start') is True
    assert sup.is_respawnable('failed_to_start') is False


@pytest.mark.parametrize(
    'status',
    [
        'completed',
        'finished',
        'stopped',
        'killed',
        'paused_max_failures',
        'awaiting_human',
        'blocked',
        'paused_oracle_failures',
        'failed_to_start',
    ],
)
def test_all_halt_statuses_are_terminal(status):
    sup = RalphSupervisor(Path('/nonexistent'))
    assert sup.is_terminal(status) is True
    assert sup.is_respawnable(status) is False


@pytest.mark.parametrize('status', ['running', 'waiting_for_network'])
def test_active_statuses_are_respawnable(status):
    sup = RalphSupervisor(Path('/nonexistent'))
    assert sup.is_terminal(status) is False
    assert sup.is_respawnable(status) is True


def test_load_halt_statuses_falls_back_when_file_missing():
    assert load_halt_statuses(None) == _DEFAULT_HALT_STATUSES
    assert load_halt_statuses(Path('/no/such/file.txt')) == _DEFAULT_HALT_STATUSES


# --------------------------------------------------------------------------
# §5.4 — file-derived registry reconstruction
# --------------------------------------------------------------------------


def test_refresh_reconstructs_registry_from_disk(tmp_path):
    root = tmp_path / 'projects'
    ws_a = _make_project(root, 'proj-a')
    _write_json(
        ws_a / '.ralph' / 'state.json',
        {'status': 'running', 'last_pid': 4242, 'current_iter': 5,
         'completed_tasks': 3, 'total_tasks': 18, 'loop_id': 'proj-a-001'},
    )
    _write_json(
        ws_a / '.ralph' / 'queue.json',
        {'version': 1, 'entries': [
            {'id': 'q-1', 'status': 'pending'},
            {'id': 'q-2', 'status': 'pending'},
        ]},
    )
    ws_b = _make_project(root, 'proj-b')
    _write_json(ws_b / '.ralph' / 'state.json', {'status': 'completed'})
    # proj-c has a dir but no workspace/.ralph/state.json → skipped.
    (root / 'proj-c').mkdir()
    # a stray file at the projects root → skipped.
    (root / 'README').write_text('ignore me', encoding='utf-8')

    sup = RalphSupervisor(root)
    loops = sup.refresh()

    assert set(loops) == {'proj-a', 'proj-b'}
    assert loops['proj-a'].status == 'running'
    assert loops['proj-a'].pid == 4242
    assert loops['proj-a'].iter_current == 5
    assert loops['proj-a'].tracker_done == 3
    assert loops['proj-a'].tracker_total == 18
    assert loops['proj-a'].queue_pending_count == 2
    assert loops['proj-b'].status == 'completed'
    assert loops['proj-b'].queue_pending_count == 0


def test_refresh_on_empty_root_is_empty(tmp_path):
    sup = RalphSupervisor(tmp_path / 'does-not-exist')
    assert sup.refresh() == {}


# --------------------------------------------------------------------------
# /status — current_iter_* fields (§5.2 + §7.5)
# --------------------------------------------------------------------------


def test_get_status_unknown_project_raises(tmp_path):
    sup = RalphSupervisor(tmp_path)
    with pytest.raises(ProjectNotFoundError):
        sup.get_status('ghost')


def test_get_status_current_iter_fields_with_extensions(tmp_path):
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    ralph = ws / '.ralph'
    _write_json(ralph / 'state.json', {
        'status': 'running', 'current_iter': 3, 'total_iters_run': 2,
        'completed_tasks': 1, 'total_tasks': 9, 'last_pid': 0,
    })
    _write_json(ralph / 'config.json', {'loop': {}})

    iter_dir = ralph / 'iterations' / 'iter-003'
    iter_dir.mkdir(parents=True)
    prompt = iter_dir / 'prompt.md'
    prompt.write_text('iter 3 prompt', encoding='utf-8')
    os.utime(prompt, (1000.0, 1000.0))

    (ralph / 'iterations' / 'runner.log').write_text(
        '[hang-watchdog] iter=3 extended limit=1800→3000 '
        'extensions_used=1/3 reason=productive growth=3247 bytes\n'
        '[hang-watchdog] iter=3 extended limit=3000→4200 '
        'extensions_used=2/3 reason=productive growth=2010 bytes\n'
        '[hang-watchdog] iter=2 extended limit=1800→3000 '
        'extensions_used=1/3 reason=productive growth=9000 bytes\n',
        encoding='utf-8',
    )

    sup = RalphSupervisor(root, clock=lambda: 1000.0 + 2400)
    status = sup.get_status('p')

    assert status['current_iter_elapsed_sec'] == 2400
    # iter 3 got 2 extensions (the iter=2 line must not bleed in).
    assert status['current_iter_extensions_used'] == 2
    # budget = 1800 + 2 * 1200 = 4200, under the 5400 cap.
    assert status['current_iter_hang_budget_sec'] == 4200
    assert status['iter_current'] == 3
    assert status['tracker_done'] == 1
    assert status['tracker_total'] == 9


def test_get_status_surfaces_initer_prime_takeover_counts(tmp_path):
    """In-iter Prime takeover counters from state.json (written by the OH runner)
    must surface in /status so the GoCode app can show "Prime stepped in N times"
    — the Autopilot parity for Homer's GUI rescue panel (2026-06-10)."""
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    ralph = ws / '.ralph'
    _write_json(ralph / 'state.json', {
        'status': 'running', 'current_iter': 2, 'total_iters_run': 1,
        'prime_takeovers_total': 5,
        'prime_takeovers_spiral': 2,
        'prime_takeovers_progress_stall': 3,
    })
    _write_json(ralph / 'config.json', {'loop': {}})

    sup = RalphSupervisor(root, clock=lambda: 1000.0)
    status = sup.get_status('p')

    assert status['prime_takeovers_total'] == 5
    assert status['prime_takeovers_spiral'] == 2
    assert status['prime_takeovers_progress_stall'] == 3


def test_get_status_prime_takeover_counts_default_zero(tmp_path):
    """Loops that predate the OH runner change have no takeover keys in
    state.json — the fields must default to 0, never KeyError/None."""
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    ralph = ws / '.ralph'
    _write_json(ralph / 'state.json', {'status': 'running', 'current_iter': 1})
    _write_json(ralph / 'config.json', {'loop': {}})

    sup = RalphSupervisor(root, clock=lambda: 1000.0)
    status = sup.get_status('p')

    assert status['prime_takeovers_total'] == 0
    assert status['prime_takeovers_spiral'] == 0
    assert status['prime_takeovers_progress_stall'] == 0


def test_get_status_hang_budget_respects_cap_and_overrides(tmp_path):
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    ralph = ws / '.ralph'
    _write_json(ralph / 'state.json', {'status': 'running', 'current_iter': 1})
    # Override the extend amount; defaults would give a different budget.
    _write_json(ralph / 'config.json', {
        'loop': {'hang_productive_extend_seconds': 600,
                 'hang_max_total_seconds': 2500}})

    iter_dir = ralph / 'iterations' / 'iter-001'
    iter_dir.mkdir(parents=True)
    (iter_dir / 'prompt.md').write_text('x', encoding='utf-8')
    (ralph / 'iterations' / 'runner.log').write_text(
        '[hang-watchdog] iter=1 extended limit=1800→2400 '
        'extensions_used=3/3 reason=productive growth=5000 bytes\n',
        encoding='utf-8',
    )

    sup = RalphSupervisor(root)
    status = sup.get_status('p')
    # 1800 + 3*600 = 3600, capped at the 2500 override.
    assert status['current_iter_extensions_used'] == 3
    assert status['current_iter_hang_budget_sec'] == 2500


def test_get_status_no_current_iter(tmp_path):
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    _write_json(ws / '.ralph' / 'state.json', {'status': 'completed'})
    sup = RalphSupervisor(root)
    status = sup.get_status('p')
    assert status['current_iter_elapsed_sec'] is None
    assert status['current_iter_extensions_used'] == 0
    assert status['current_iter_hang_budget_sec'] == HANG_DEFAULTS['hang_timeout_seconds']


@pytest.mark.parametrize(
    'status_value,expect_halted',
    [
        ('paused_max_failures', True),
        ('awaiting_human', True),
        ('failed_to_start', True),
        ('completed', False),   # clean finish → queue auto-advances, not halted
        ('finished', False),
        ('running', False),
    ],
)
def test_get_status_queue_halted_flag(tmp_path, status_value, expect_halted):
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    _write_json(ws / '.ralph' / 'state.json', {'status': status_value})
    _write_json(ws / '.ralph' / 'queue.json',
                {'entries': [{'id': 'q-1', 'status': 'pending'}]})
    sup = RalphSupervisor(root)
    status = sup.get_status('p')
    assert status['queue_halted'] is expect_halted
    assert status['queue_pending_count'] == 1
    if expect_halted:
        assert status['queue_halt_reason'] == status_value
    else:
        assert status['queue_halt_reason'] is None


def test_get_status_carries_last_block_reason(tmp_path):
    """`/status` surfaces the driver-persisted `last_block_reason` (PRD §4.3/T2).

    The capability-probe PRD has the loop driver (T6) persist the most recent
    `RALPH_BLOCKED:` marker into `state.json` as `last_block_reason`; `get_status`
    must echo it verbatim so the dashboard shows the SPECIFIC pause reason.
    """
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    reason = (
        'RALPH_BLOCKED: context too long for cp/claude-sonnet-4-7 — the system '
        'prompt + rules + history exceeded its context window'
    )
    _write_json(
        ws / '.ralph' / 'state.json',
        {'status': 'awaiting_human', 'last_block_reason': reason},
    )
    sup = RalphSupervisor(root)
    status = sup.get_status('p')
    assert status['last_block_reason'] == reason


def test_get_status_last_block_reason_absent_is_none(tmp_path):
    """No block has occurred → `last_block_reason` is None (not missing/KeyError)."""
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    _write_json(ws / '.ralph' / 'state.json', {'status': 'running'})
    sup = RalphSupervisor(root)
    status = sup.get_status('p')
    assert status['last_block_reason'] is None


# --------------------------------------------------------------------------
# run_report
# --------------------------------------------------------------------------


def test_run_report_parses_json(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    runner = FakeRunner()
    runner.script('report.sh', CommandResult(0, '{"progress": {"tasks_done": 4}}'))
    sup = RalphSupervisor(root, command_runner=runner)

    report = sup.run_report('p')
    assert report['progress']['tasks_done'] == 4
    assert os.path.basename(runner.calls[0][0]) == 'report.sh'
    assert '--json' in runner.calls[0]


def test_run_report_archive_variant_targets_archive_dir(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    runner = FakeRunner()
    runner.script('report.sh', CommandResult(0, '{}'))
    sup = RalphSupervisor(root, command_runner=runner)

    sup.run_report('p', archive='Auth Refactor!')
    argv = runner.calls[0]
    assert '--ralph-dir' in argv
    # slug lowercases + hyphenates non-alnum runs.
    assert argv[argv.index('--ralph-dir') + 1].endswith('.ralph-auth-refactor')


def test_run_report_nonzero_exit_raises(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    runner = FakeRunner()
    runner.script('report.sh', CommandResult(2, '', 'boom'))
    sup = RalphSupervisor(root, command_runner=runner)
    with pytest.raises(SupervisorError, match='report.sh exited 2'):
        sup.run_report('p')


def test_run_report_bad_json_raises(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    runner = FakeRunner()
    runner.script('report.sh', CommandResult(0, 'not json at all'))
    sup = RalphSupervisor(root, command_runner=runner)
    with pytest.raises(SupervisorError, match='valid JSON'):
        sup.run_report('p')


def test_run_report_unknown_project_raises(tmp_path):
    sup = RalphSupervisor(tmp_path)
    with pytest.raises(ProjectNotFoundError):
        sup.run_report('ghost')


# --------------------------------------------------------------------------
# open_stream + the 1-stream-per-project limit
# --------------------------------------------------------------------------


def _fake_stream_factory(chunks):
    async def factory(argv, cwd):
        for chunk in chunks:
            yield chunk
    return factory


def test_open_stream_yields_factory_output(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    sup = RalphSupervisor(
        root, stream_factory=_fake_stream_factory([b'event: header\n', b'event: end\n'])
    )
    handle = sup.open_stream('p')
    assert _drain(handle) == [b'event: header\n', b'event: end\n']


def test_open_stream_second_concurrent_raises_busy(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    sup = RalphSupervisor(root, stream_factory=_fake_stream_factory([b'x\n']))

    first = sup.open_stream('p')
    with pytest.raises(StreamBusyError):
        sup.open_stream('p')

    # Draining the first handle to exhaustion frees the slot.
    _drain(first)
    second = sup.open_stream('p')  # no longer busy
    _drain(second)


def test_open_stream_slot_released_on_aclose(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    sup = RalphSupervisor(
        root, stream_factory=_fake_stream_factory([b'a\n', b'b\n', b'c\n'])
    )
    handle = sup.open_stream('p')
    # Early disconnect: close without consuming.
    asyncio.run(handle.aclose())
    # Slot is free again immediately.
    sup.open_stream('p')


def test_open_stream_distinct_projects_are_independent(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p1')
    _make_project(root, 'p2')
    sup = RalphSupervisor(root, stream_factory=_fake_stream_factory([b'x\n']))
    h1 = sup.open_stream('p1')
    h2 = sup.open_stream('p2')  # different project → not busy
    _drain(h1)
    _drain(h2)


def test_open_stream_unknown_project_raises(tmp_path):
    sup = RalphSupervisor(tmp_path)
    with pytest.raises(ProjectNotFoundError):
        sup.open_stream('ghost')


# --------------------------------------------------------------------------
# start_loop
# --------------------------------------------------------------------------


def _init_side_effect(argv, cwd):
    """Simulate ralph_init.sh: create a fresh .ralph/ with config + state."""
    ralph = cwd / '.ralph'
    ralph.mkdir(parents=True, exist_ok=True)
    _write_json(ralph / 'config.json', {'loop': {'max_rounds': 60}})
    _write_json(ralph / 'state.json',
                {'status': 'running', 'current_iter': 1, 'loop_id': 'p-001'})


def test_start_loop_runs_init_then_run_and_returns_status(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner)

    status = sup.start_loop('p', prd_markdown='# PRD\n- [ ] task one\n',
                            branch_suffix='auth', oh_jwt='jwt-abc')

    scripts_run = [os.path.basename(c[0]) for c in runner.calls]
    assert scripts_run == ['ralph_init.sh', 'ralph_run.sh']
    init_argv = runner.calls[0]
    assert '--branch-suffix' in init_argv and 'auth' in init_argv
    assert '--prd' in init_argv
    # The server defaults loops to the openhands-conversation runner.
    assert '--runner-kind' in init_argv
    assert init_argv[init_argv.index('--runner-kind') + 1] == 'openhands-conversation'
    assert '--unlimited' in runner.calls[1]
    # The JWT is injected into the spawned loop's env (RALPH_OH_JWT), NOT into
    # the init step, and never appears in any argv.
    assert runner.envs[0] is None  # ralph_init.sh got no env
    assert runner.envs[1] == {'RALPH_OH_JWT': 'jwt-abc'}  # ralph_run.sh did
    assert all('jwt-abc' not in ' '.join(c) for c in runner.calls)
    assert status['status'] == 'running'
    # PRD was written into the workspace.
    assert (root / 'p' / 'workspace' / 'ralph-prd.md').read_text().startswith('# PRD')


def test_start_loop_applies_hang_overrides_to_config(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner)

    sup.start_loop('p', prd_markdown='- [ ] x', oh_jwt='jwt-abc',
                   hang_overrides={'hang_max_extensions': 5,
                                   'hang_max_total_seconds': 7200})

    config = json.loads(
        (root / 'p' / 'workspace' / '.ralph' / 'config.json').read_text())
    assert config['loop']['hang_max_extensions'] == 5
    assert config['loop']['hang_max_total_seconds'] == 7200
    # Pre-existing config keys are preserved.
    assert config['loop']['max_rounds'] == 60


def test_start_loop_rejects_unknown_hang_override(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner)

    with pytest.raises(ValueError, match='unknown hang override'):
        sup.start_loop('p', prd_markdown='- [ ] x', oh_jwt='jwt-abc',
                       hang_overrides={'hang_max_typo': 1})


def test_start_loop_conflict_when_live_loop_exists(tmp_path):
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    # A running loop owned by THIS process (a guaranteed-alive PID).
    _write_json(ws / '.ralph' / 'state.json',
                {'status': 'running', 'last_pid': os.getpid(),
                 'loop_id': 'p-existing'})
    runner = FakeRunner()
    sup = RalphSupervisor(root, command_runner=runner)

    with pytest.raises(LoopConflictError) as excinfo:
        sup.start_loop('p', prd_markdown='- [ ] x', oh_jwt='jwt-abc')
    assert excinfo.value.loop_id == 'p-existing'
    # No scripts were run.
    assert runner.calls == []


def test_start_loop_second_project_runs_independently(tmp_path):
    """0..N concurrent loops: a 2nd project (= a 2nd conversation) starts its own
    isolated loop while the 1st is live — no LoopConflictError, both registered,
    separate workspace/.ralph/state dirs. The per-project single-loop guard from
    `test_start_loop_conflict_when_live_loop_exists` stays intact."""
    root = tmp_path / 'projects'
    # project_a already owns a genuinely-live loop (this process's PID).
    ws_a = _make_project(root, 'project_a')
    _write_json(ws_a / '.ralph' / 'state.json',
                {'status': 'running', 'last_pid': os.getpid(),
                 'loop_id': 'project_a-live'})
    # project_b exists but has no loop yet.
    _make_project(root, 'project_b')

    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner)

    # Starting a 2nd loop for a DIFFERENT project must succeed — the conflict
    # guard is scoped per project_id, not global.
    status_b = sup.start_loop('project_b', prd_markdown='- [ ] task for b',
                              oh_jwt='jwt-b')
    assert status_b['status'] == 'running'
    scripts_run = [os.path.basename(c[0]) for c in runner.calls]
    assert scripts_run == ['ralph_init.sh', 'ralph_run.sh']

    # Both loops coexist in the registry (keyed by project_id).
    assert 'project_a' in sup.loops
    assert 'project_b' in sup.loops
    assert sup.get_status('project_a')['status'] == 'running'
    assert sup.get_status('project_b')['status'] == 'running'

    # Isolation: distinct workspaces and distinct .ralph / state.json paths.
    assert sup._workspace('project_a') != sup._workspace('project_b')
    assert sup._ralph_dir('project_a') != sup._ralph_dir('project_b')
    state_a = sup._ralph_dir('project_a') / 'state.json'
    state_b = sup._ralph_dir('project_b') / 'state.json'
    assert state_a != state_b
    assert state_a.is_file() and state_b.is_file()

    # The per-project single-loop guard is still enforced: re-starting the
    # already-live project_a raises LoopConflictError (mirrors the conflict test).
    with pytest.raises(LoopConflictError) as excinfo:
        sup.start_loop('project_a', prd_markdown='- [ ] x', oh_jwt='jwt-a')
    assert excinfo.value.loop_id == 'project_a-live'


def test_start_loop_allows_restart_after_terminal_status(tmp_path):
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    _write_json(ws / '.ralph' / 'state.json',
                {'status': 'completed', 'last_pid': os.getpid()})
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner)

    status = sup.start_loop('p', prd_markdown='- [ ] x', oh_jwt='jwt-abc')
    assert status['status'] == 'running'


def test_start_loop_init_failure_raises(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(1, '', 'no checkboxes'))
    sup = RalphSupervisor(root, command_runner=runner)
    with pytest.raises(SupervisorError, match='ralph_init.sh exited 1'):
        sup.start_loop('p', prd_markdown='no tasks here', oh_jwt='jwt-abc')
    # ralph_run.sh must not run after a failed init.
    assert [os.path.basename(c[0]) for c in runner.calls] == ['ralph_init.sh']


_UNSET = object()


def _write_user_settings(
    users_root: Path, user_id: str, *, worker=_UNSET, oracle=_UNSET, prime=_UNSET
) -> None:
    """Write a per-user settings.json under `users_root/<user_id>/` with the
    worker/oracle/prime Ralph profile fields (omitted entirely when left `_UNSET`).

    Mirrors the storage shape `ralph_runner_profile` reads (the `agent_settings`
    blob), so the supervisor's settings reads resolve against a test-isolated
    tree (no `$HOME` / `OPENHANDS_USERS_DIR` dependency)."""
    agent_settings: dict = {}
    if worker is not _UNSET:
        agent_settings['default_ralph_runner_profile'] = worker
    if oracle is not _UNSET:
        agent_settings['default_ralph_oracle_profile'] = oracle
    if prime is not _UNSET:
        agent_settings['default_ralph_oracle_prime_profile'] = prime
    path = users_root / user_id / 'settings.json'
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({'agent_settings': agent_settings}), encoding='utf-8')


def test_start_loop_plumbs_both_profiles_when_both_set(tmp_path):
    """T9 (ORACLE_WORKER §4.2): with BOTH per-user settings set, the init argv
    carries the worker via --model-override AND the oracle via the new
    --oracle-model-override."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    users_root = tmp_path / 'users'
    _write_user_settings(
        users_root, 'github:42', worker='cheap-worker', oracle='opus-oracle'
    )
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner, users_root=users_root)

    status = sup.start_loop(
        'p', prd_markdown='- [ ] x', oh_jwt='jwt-abc', user_id='github:42'
    )

    init_argv = runner.calls[0]
    assert init_argv[init_argv.index('--model-override') + 1] == 'cheap-worker'
    assert (
        init_argv[init_argv.index('--oracle-model-override') + 1] == 'opus-oracle'
    )
    assert status['status'] == 'running'


def test_start_loop_omits_oracle_override_when_oracle_null(tmp_path):
    """T9: a null oracle setting yields ONLY the worker override — ralph_init.sh
    applies the §4.2 oracle→worker fallback itself, so the wire stays honest
    (no pre-resolved --oracle-model-override)."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    users_root = tmp_path / 'users'
    _write_user_settings(
        users_root, 'github:42', worker='cheap-worker', oracle=None
    )
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner, users_root=users_root)

    sup.start_loop(
        'p', prd_markdown='- [ ] x', oh_jwt='jwt-abc', user_id='github:42'
    )

    init_argv = runner.calls[0]
    assert init_argv[init_argv.index('--model-override') + 1] == 'cheap-worker'
    assert '--oracle-model-override' not in init_argv


def test_start_loop_unknown_oracle_profile_does_not_crash(tmp_path):
    """T9 (PRD §7.4): an oracle setting naming a profile that doesn't exist is
    passed through verbatim — the supervisor never validates profiles (the runner
    falls back at loop start). start_loop MUST still succeed."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    users_root = tmp_path / 'users'
    _write_user_settings(
        users_root, 'github:42', worker='cheap-worker', oracle='ghost-profile-xyz'
    )
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner, users_root=users_root)

    status = sup.start_loop(
        'p', prd_markdown='- [ ] x', oh_jwt='jwt-abc', user_id='github:42'
    )

    assert status['status'] == 'running'
    init_argv = runner.calls[0]
    assert (
        init_argv[init_argv.index('--oracle-model-override') + 1]
        == 'ghost-profile-xyz'
    )


def test_start_loop_explicit_overrides_win_over_settings(tmp_path):
    """T9: explicit model_override / oracle_model_override take precedence over
    the per-user settings (the caller's intent wins)."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    users_root = tmp_path / 'users'
    _write_user_settings(
        users_root, 'github:42', worker='settings-worker', oracle='settings-oracle'
    )
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner, users_root=users_root)

    sup.start_loop(
        'p', prd_markdown='- [ ] x', oh_jwt='jwt-abc', user_id='github:42',
        model_override='explicit-worker', oracle_model_override='explicit-oracle',
    )

    init_argv = runner.calls[0]
    assert init_argv[init_argv.index('--model-override') + 1] == 'explicit-worker'
    assert (
        init_argv[init_argv.index('--oracle-model-override') + 1]
        == 'explicit-oracle'
    )


def test_start_loop_no_user_id_passes_no_profile_overrides(tmp_path):
    """T9 backward-compat: with no user_id and no explicit overrides, neither
    profile flag is emitted (identical to pre-T9 behaviour)."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner)

    sup.start_loop('p', prd_markdown='- [ ] x', oh_jwt='jwt-abc')

    init_argv = runner.calls[0]
    assert '--model-override' not in init_argv
    assert '--oracle-model-override' not in init_argv


def test_start_loop_plumbs_all_three_profiles_when_all_set(tmp_path):
    """T9 (ORACLE_PRIME §4.5): with all THREE per-user settings set, the init argv
    carries the worker via --model-override, the oracle via --oracle-model-override,
    AND the prime via the new --oracle-prime-model-override."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    users_root = tmp_path / 'users'
    _write_user_settings(
        users_root, 'github:42',
        worker='cheap-worker', oracle='mid-oracle', prime='opus-prime',
    )
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner, users_root=users_root)

    status = sup.start_loop(
        'p', prd_markdown='- [ ] x', oh_jwt='jwt-abc', user_id='github:42'
    )

    init_argv = runner.calls[0]
    assert init_argv[init_argv.index('--model-override') + 1] == 'cheap-worker'
    assert (
        init_argv[init_argv.index('--oracle-model-override') + 1] == 'mid-oracle'
    )
    assert (
        init_argv[init_argv.index('--oracle-prime-model-override') + 1]
        == 'opus-prime'
    )
    assert status['status'] == 'running'


def test_start_loop_omits_prime_override_when_prime_null(tmp_path):
    """T9 (§4.5): a null prime setting yields NO --oracle-prime-model-override —
    ralph_init.sh applies the prime→oracle→worker fallback itself, so the wire
    stays honest. The oracle override (set) still rides along."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    users_root = tmp_path / 'users'
    _write_user_settings(
        users_root, 'github:42',
        worker='cheap-worker', oracle='mid-oracle', prime=None,
    )
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner, users_root=users_root)

    sup.start_loop(
        'p', prd_markdown='- [ ] x', oh_jwt='jwt-abc', user_id='github:42'
    )

    init_argv = runner.calls[0]
    assert init_argv[init_argv.index('--oracle-model-override') + 1] == 'mid-oracle'
    assert '--oracle-prime-model-override' not in init_argv


def test_start_loop_omits_oracle_and_prime_when_both_null(tmp_path):
    """T9 (§4.5): with worker set but oracle AND prime null, only --model-override
    is emitted — both downstream tiers fall back inside ralph_init.sh."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    users_root = tmp_path / 'users'
    _write_user_settings(
        users_root, 'github:42', worker='cheap-worker', oracle=None, prime=None
    )
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner, users_root=users_root)

    sup.start_loop(
        'p', prd_markdown='- [ ] x', oh_jwt='jwt-abc', user_id='github:42'
    )

    init_argv = runner.calls[0]
    assert init_argv[init_argv.index('--model-override') + 1] == 'cheap-worker'
    assert '--oracle-model-override' not in init_argv
    assert '--oracle-prime-model-override' not in init_argv


def test_start_loop_prime_independent_of_oracle(tmp_path):
    """T9 (§4.5 / §7.2): the prime field is independent — a prime set while the
    oracle is null still emits --oracle-prime-model-override (and omits oracle)."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    users_root = tmp_path / 'users'
    _write_user_settings(
        users_root, 'github:42', worker='cheap-worker', oracle=None, prime='opus-prime'
    )
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner, users_root=users_root)

    sup.start_loop(
        'p', prd_markdown='- [ ] x', oh_jwt='jwt-abc', user_id='github:42'
    )

    init_argv = runner.calls[0]
    assert '--oracle-model-override' not in init_argv
    assert (
        init_argv[init_argv.index('--oracle-prime-model-override') + 1]
        == 'opus-prime'
    )


def test_start_loop_unknown_prime_profile_does_not_crash(tmp_path):
    """T9 (PRD §7.4 / §7.5): a prime setting naming a profile that doesn't exist is
    passed through verbatim — the supervisor never validates profiles (the runner
    falls back at loop start per §4.5). start_loop MUST still succeed."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    users_root = tmp_path / 'users'
    _write_user_settings(
        users_root, 'github:42',
        worker='cheap-worker', oracle='mid-oracle', prime='ghost-prime-xyz',
    )
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner, users_root=users_root)

    status = sup.start_loop(
        'p', prd_markdown='- [ ] x', oh_jwt='jwt-abc', user_id='github:42'
    )

    assert status['status'] == 'running'
    init_argv = runner.calls[0]
    assert (
        init_argv[init_argv.index('--oracle-prime-model-override') + 1]
        == 'ghost-prime-xyz'
    )


def test_start_loop_explicit_prime_override_wins_over_settings(tmp_path):
    """T9: an explicit oracle_prime_model_override takes precedence over the
    per-user default_ralph_oracle_prime_profile setting (caller intent wins)."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    users_root = tmp_path / 'users'
    _write_user_settings(
        users_root, 'github:42',
        worker='settings-worker', oracle='settings-oracle', prime='settings-prime',
    )
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner, users_root=users_root)

    sup.start_loop(
        'p', prd_markdown='- [ ] x', oh_jwt='jwt-abc', user_id='github:42',
        model_override='explicit-worker',
        oracle_model_override='explicit-oracle',
        oracle_prime_model_override='explicit-prime',
    )

    init_argv = runner.calls[0]
    assert init_argv[init_argv.index('--model-override') + 1] == 'explicit-worker'
    assert (
        init_argv[init_argv.index('--oracle-model-override') + 1]
        == 'explicit-oracle'
    )
    assert (
        init_argv[init_argv.index('--oracle-prime-model-override') + 1]
        == 'explicit-prime'
    )


def test_start_loop_no_user_id_passes_no_prime_override(tmp_path):
    """T9 backward-compat: with no user_id and no explicit overrides, the prime
    flag is not emitted (identical to pre-T9 behaviour)."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner)

    sup.start_loop('p', prd_markdown='- [ ] x', oh_jwt='jwt-abc')

    init_argv = runner.calls[0]
    assert '--oracle-prime-model-override' not in init_argv


def test_handle_request_start_forwards_prime_override(tmp_path):
    """T9: the Unix-socket 'start' op forwards oracle_prime_model_override through
    to start_loop so the REST router can plumb an explicit prime profile."""
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner)

    resp = sup.handle_request({
        'op': 'start',
        'project_id': 'p',
        'prd_markdown': '- [ ] x',
        'oh_jwt': 'jwt-abc',
        'oracle_prime_model_override': 'wire-prime',
    })

    assert resp['ok'] is True
    init_argv = runner.calls[0]
    assert (
        init_argv[init_argv.index('--oracle-prime-model-override') + 1]
        == 'wire-prime'
    )


def test_start_loop_sanitises_traversal_filename(tmp_path):
    root = tmp_path / 'projects'
    _make_project(root, 'p')
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner)

    sup.start_loop('p', prd_markdown='- [ ] x', oh_jwt='jwt-abc',
                   prd_filename='../../../etc/evil.md')
    ws = root / 'p' / 'workspace'
    # PRD landed at the leaf basename inside the workspace, not outside it.
    assert (ws / 'evil.md').is_file()
    assert not (tmp_path / 'etc' / 'evil.md').exists()


def test_start_loop_auto_provisions_missing_workspace(tmp_path):
    """Regression for Q-20260710T194500Z: the phone never materializes a
    `projects_root/<id>/workspace` before the first Autopilot launch, so
    `start_loop` must auto-create it (via `_ensure_workspace`) instead of
    404-ing with `ProjectNotFoundError`."""
    root = tmp_path / 'projects'
    # Deliberately do NOT call _make_project — no workspace exists yet.
    assert not (root / 'p').exists()
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner)

    status = sup.start_loop('p', prd_markdown='# PRD\n- [ ] task one\n',
                            oh_jwt='jwt-abc')

    assert status['status'] == 'running'
    assert (root / 'p' / 'workspace').is_dir()
    assert (root / 'p' / 'workspace' / 'ralph-prd.md').is_file()


def test_start_loop_leaves_existing_workspace_untouched(tmp_path):
    """When the workspace already exists (the common case), `_ensure_workspace`
    must not disturb pre-existing content before `start_loop` writes the PRD."""
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    sentinel = ws / 'pre-existing.txt'
    sentinel.write_text('keep me', encoding='utf-8')
    runner = FakeRunner()
    runner.script('ralph_init.sh', CommandResult(0), side_effect=_init_side_effect)
    runner.script('ralph_run.sh', CommandResult(0))
    sup = RalphSupervisor(root, command_runner=runner)

    sup.start_loop('p', prd_markdown='- [ ] x', oh_jwt='jwt-abc')

    assert sentinel.read_text(encoding='utf-8') == 'keep me'


def test_ensure_workspace_mkdir_failure_raises_project_not_found(tmp_path, monkeypatch):
    """If workspace provisioning hits an OSError (e.g. permissions), the
    defensive `except OSError: pass` in `_ensure_workspace` must degrade to the
    normal `ProjectNotFoundError` from the re-check `_require_workspace` call,
    never a raw unhandled OSError."""
    root = tmp_path / 'projects'
    sup = RalphSupervisor(root)

    real_mkdir = Path.mkdir

    def _boom(self, *args, **kwargs):
        if self == sup._workspace('p'):
            raise OSError('simulated permission denied')
        return real_mkdir(self, *args, **kwargs)

    monkeypatch.setattr(Path, 'mkdir', _boom)

    with pytest.raises(ProjectNotFoundError):
        sup._ensure_workspace('p')


# --------------------------------------------------------------------------
# stop_loop
# --------------------------------------------------------------------------


def test_stop_loop_graceful_drops_stop_sentinel(tmp_path):
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    _write_json(ws / '.ralph' / 'state.json', {'status': 'running'})
    sup = RalphSupervisor(root)
    result = sup.stop_loop('p', graceful=True)
    assert result['stopped_via'] == 'stop_sentinel'
    assert (ws / '.ralph' / 'STOP').is_file()


# --------------------------------------------------------------------------
# handle_request — Unix-socket dispatch
# --------------------------------------------------------------------------


def test_handle_request_status_ok(tmp_path):
    root = tmp_path / 'projects'
    ws = _make_project(root, 'p')
    _write_json(ws / '.ralph' / 'state.json', {'status': 'running'})
    sup = RalphSupervisor(root)
    resp = sup.handle_request({'op': 'status', 'project_id': 'p'})
    assert resp['ok'] is True
    assert resp['data']['status'] == 'running'


def test_handle_request_unknown_op(tmp_path):
    sup = RalphSupervisor(tmp_path)
    resp = sup.handle_request({'op': 'frobnicate'})
    assert resp['ok'] is False
    assert resp['error']['code'] == 'bad_request'


def test_handle_request_missing_field(tmp_path):
    sup = RalphSupervisor(tmp_path)
    resp = sup.handle_request({'op': 'status'})
    assert resp['ok'] is False
    assert resp['error']['code'] == 'bad_request'


def test_handle_request_not_found(tmp_path):
    sup = RalphSupervisor(tmp_path)
    resp = sup.handle_request({'op': 'status', 'project_id': 'ghost'})
    assert resp['ok'] is False
    assert resp['error']['code'] == 'not_found'


def test_handle_request_refresh_lists_projects(tmp_path):
    root = tmp_path / 'projects'
    ws = _make_project(root, 'zeta')
    _write_json(ws / '.ralph' / 'state.json', {'status': 'running'})
    sup = RalphSupervisor(root)
    resp = sup.handle_request({'op': 'refresh'})
    assert resp['ok'] is True
    assert resp['data']['loops'] == ['zeta']


def test_serve_unix_socket_round_trip(tmp_path):
    """End-to-end: bind the real Unix socket, send a request, read the reply."""
    root = tmp_path / 'projects'
    ws = _make_project(root, 'sock-proj')
    _write_json(ws / '.ralph' / 'state.json', {'status': 'running'})

    # Short socket path — macOS caps sun_path at ~104 bytes (pytest tmp_path
    # can be longer). Namespaced for parallel-loop hygiene.
    sock_dir = tempfile.mkdtemp(dir='/tmp', prefix='ralphsup-openhandapp-i2-')
    sock_path = os.path.join(sock_dir, 's.sock')
    sup = RalphSupervisor(root, socket_path=sock_path)

    async def _round_trip() -> dict:
        server = await sup.serve()
        try:
            reader, writer = await asyncio.open_unix_connection(sock_path)
            writer.write(
                (json.dumps({'op': 'status', 'project_id': 'sock-proj'}) + '\n')
                .encode('utf-8')
            )
            await writer.drain()
            line = await asyncio.wait_for(reader.readline(), timeout=5)
            writer.close()
            return json.loads(line)
        finally:
            server.close()
            await server.wait_closed()

    try:
        resp = asyncio.run(_round_trip())
    finally:
        shutil.rmtree(sock_dir, ignore_errors=True)

    assert resp['ok'] is True
    assert resp['data']['status'] == 'running'
