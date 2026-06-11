"""T-9 — per-user MemPalace mining trigger: isolation + no-raise contract.

Proves the smallest-correct-increment trigger (`per_user_mining`) is STRICTLY
per-user (a mine for user A can never reach user B's container/volume), rejects
argv-injection ids before any docker call, never raises, and that the idle gate
skips while a session is active. Pure-stdlib (no fastapi/pydantic) → runs on a
bare host python as well as in the throwaway venv.
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from openhands.server.mcp_catalog.per_user_mining import (
    MineOutcome,
    _get_age_probe_path,
    _resolve_user_memory_path,
    mine_on_session_end,
    mine_user_now,
    should_mine_on_idle,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun


# ─── Fake docker runner ───────────────────────────────────────────────────────


@dataclass
class FakeDocker:
    """Records every docker shell-out; answers `ps` and `exec` independently.

    `ps_stdout` is what `docker ps --filter ...` returns (the set of RUNNING
    container names matching the anchored filter). `exec_returncode`/`exec_stderr`
    drive the mine result. `raises` forces the runner itself to throw to exercise
    the no-raise contract.
    """

    ps_stdout: str = ''
    ps_returncode: int = 0
    exec_returncode: int = 0
    exec_stderr: str = ''
    exec_stdout: str = ''
    raises: BaseException | None = None
    calls: list[list[str]] = field(default_factory=list)

    def __call__(
        self,
        argv: list[str],
        *,
        cwd: Any = None,
        timeout: Any = None,
    ) -> CompletedRun:
        self.calls.append(list(argv))
        if self.raises is not None:
            raise self.raises
        sub = argv[1] if len(argv) > 1 else ''
        if sub == 'ps':
            return CompletedRun(self.ps_returncode, stdout=self.ps_stdout)
        if sub == 'exec':
            return CompletedRun(
                self.exec_returncode, stdout=self.exec_stdout, stderr=self.exec_stderr,
            )
        return CompletedRun(0)

    def execs(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'exec']

    def ps_calls(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'ps']


_USER_A = 'github-42229769'
_USER_B = 'gitlab-99887766'


def _running(user_safe_id: str) -> FakeDocker:
    """A FakeDocker whose ONLY running mempalace container is this user's."""
    return FakeDocker(ps_stdout=f'oh-mcp-mempalace-{user_safe_id}\n')


# ─── Happy path ───────────────────────────────────────────────────────────────


def test_mine_targets_only_the_requesting_users_container():
    docker = _running(_USER_A)
    res = mine_user_now(_USER_A, docker_runner=docker)

    assert res.outcome is MineOutcome.MINED
    assert res.ok is True
    assert res.container == f'oh-mcp-mempalace-{_USER_A}'

    execs = docker.execs()
    assert len(execs) == 1
    # docker exec <this user's container> mempalace mine
    assert execs[0][:3] == ['docker', 'exec', f'oh-mcp-mempalace-{_USER_A}']
    assert execs[0][3:] == ['mempalace', 'mine']


def test_probe_filter_is_anchored_to_the_single_user_container():
    docker = _running(_USER_A)
    mine_user_now(_USER_A, docker_runner=docker)
    ps = docker.ps_calls()
    assert len(ps) == 1
    # Anchored name filter — can only match the one container, not a prefix sib.
    assert f'name=^oh-mcp-mempalace-{_USER_A}$' in ps[0]
    assert 'status=running' in ps[0]


def test_session_end_alias_mines_same_user():
    docker = _running(_USER_A)
    res = mine_on_session_end(_USER_A, docker_runner=docker)
    assert res.outcome is MineOutcome.MINED
    assert docker.execs()[0][2] == f'oh-mcp-mempalace-{_USER_A}'


# ─── Cross-user isolation (rule 3) ────────────────────────────────────────────


def test_no_cross_user_bleed_only_b_running():
    """User A asks to mine, but only B's container is running → A is a no-op and
    B's container is NEVER exec'd into."""
    docker = _running(_USER_B)  # only B is up
    res = mine_user_now(_USER_A, docker_runner=docker)

    assert res.outcome is MineOutcome.CONTAINER_NOT_RUNNING
    assert res.container == f'oh-mcp-mempalace-{_USER_A}'
    # Critically: no exec at all, and certainly not into B's container.
    assert docker.execs() == []
    for call in docker.calls:
        assert f'oh-mcp-mempalace-{_USER_B}' not in call


def test_two_users_each_hit_only_their_own_container():
    da = _running(_USER_A)
    db = _running(_USER_B)
    mine_user_now(_USER_A, docker_runner=da)
    mine_user_now(_USER_B, docker_runner=db)
    assert da.execs()[0][2] == f'oh-mcp-mempalace-{_USER_A}'
    assert db.execs()[0][2] == f'oh-mcp-mempalace-{_USER_B}'
    # Neither runner ever saw the other user's id on any argv.
    assert all(f'oh-mcp-mempalace-{_USER_B}' not in c for c in da.calls)
    assert all(f'oh-mcp-mempalace-{_USER_A}' not in c for c in db.calls)


# ─── argv-injection / invalid id guard ────────────────────────────────────────


def test_injection_ids_rejected_before_any_docker_call():
    for bad in [
        'a; rm -rf /',
        '../../etc',
        'github:42229769',          # raw JWT sub (has ':') — must be pre-sanitised
        'oh-mcp-mempalace-x -v /:/h',
        '',
        None,
        42,
    ]:
        docker = FakeDocker(ps_stdout='oh-mcp-mempalace-anything\n')
        res = mine_user_now(bad, docker_runner=docker)
        assert res.outcome is MineOutcome.INVALID_USER
        assert res.user_safe_id is None
        assert docker.calls == []  # nothing ever shelled out


# ─── No-raise contract ────────────────────────────────────────────────────────


def test_docker_unavailable_when_ps_nonzero():
    docker = FakeDocker(ps_returncode=127)  # docker binary missing
    res = mine_user_now(_USER_A, docker_runner=docker)
    assert res.outcome is MineOutcome.DOCKER_UNAVAILABLE
    assert docker.execs() == []


def test_runner_raising_is_swallowed():
    docker = FakeDocker(raises=RuntimeError('docker daemon down'))
    res = mine_user_now(_USER_A, docker_runner=docker)
    assert res.outcome is MineOutcome.DOCKER_UNAVAILABLE  # raised on the ps probe
    # And if it raises only on exec:
    docker2 = _running(_USER_A)
    docker2.raises = None

    class _ExecRaiser(FakeDocker):
        def __call__(self, argv, *, cwd=None, timeout=None):
            self.calls.append(list(argv))
            if len(argv) > 1 and argv[1] == 'exec':
                raise RuntimeError('exec boom')
            return CompletedRun(0, stdout=f'oh-mcp-mempalace-{_USER_A}\n')

    er = _ExecRaiser()
    res2 = mine_user_now(_USER_A, docker_runner=er)
    assert res2.outcome is MineOutcome.DOCKER_UNAVAILABLE


def test_mine_failed_on_nonzero_exec():
    docker = _running(_USER_A)
    docker.exec_returncode = 1
    docker.exec_stderr = 'refusing to mine -- concurrent writers'
    res = mine_user_now(_USER_A, docker_runner=docker)
    assert res.outcome is MineOutcome.MINE_FAILED
    assert 'concurrent writers' in res.detail


# ─── Configurable in-container mine command ───────────────────────────────────


def test_mine_command_overridable_via_env(monkeypatch):
    monkeypatch.setenv('OH_MEMPALACE_MINE_COMMAND', 'mempalace mine --wing default')
    docker = _running(_USER_A)
    mine_user_now(_USER_A, docker_runner=docker)
    assert docker.execs()[0][3:] == ['mempalace', 'mine', '--wing', 'default']


def test_blank_env_falls_back_to_default(monkeypatch):
    monkeypatch.setenv('OH_MEMPALACE_MINE_COMMAND', '   ')
    docker = _running(_USER_A)
    mine_user_now(_USER_A, docker_runner=docker)
    assert docker.execs()[0][3:] == ['mempalace', 'mine']


# ─── Idle gate ────────────────────────────────────────────────────────────────


def test_idle_gate_skips_while_session_active():
    assert should_mine_on_idle(age_hours=999.0, session_active=True) is False


def test_idle_gate_mines_when_stale_and_idle():
    assert should_mine_on_idle(age_hours=48.0, session_active=False) is True


def test_idle_gate_holds_when_fresh_and_idle():
    assert should_mine_on_idle(age_hours=1.0, session_active=False) is False


def test_idle_gate_unknown_age_idle_refreshes():
    assert should_mine_on_idle(age_hours=None, session_active=False) is True


def test_idle_gate_threshold_is_inclusive_and_tunable():
    assert should_mine_on_idle(
        age_hours=6.0, session_active=False, stale_after_hours=6.0
    ) is True
    assert should_mine_on_idle(
        age_hours=5.9, session_active=False, stale_after_hours=6.0
    ) is False

# ─── AC-1.2: resolve_user_memory_path and get_age_probe_path ────────────────

def test_resolve_user_memory_path_from_settings_with_memory_path(tmp_path, monkeypatch):
    """AC-1.2-a: resolve memory_path from mcp_opt_ins in settings.json."""
    # Set up a nested settings dir with user github:12345 and mempalace opt-in
    settings_dir = tmp_path / 'users'
    colon_dir = settings_dir / 'github:12345'
    colon_dir.mkdir(parents=True)
    
    settings_data = {
        'agent_settings': {
            'mcp_opt_ins': [
                {'name': 'mempalace', 'memory_path': '/data/users/github:12345/memory'}
            ]
        }
    }
    (colon_dir / 'settings.json').write_text(json.dumps(settings_data))
    
    # Monkeypatch resolve_settings_dir to point to our test dir
    monkeypatch.setattr(
        'openhands.server.mcp_catalog.per_user_mining.resolve_settings_dir',
        lambda: settings_dir
    )
    
    result = _resolve_user_memory_path('github-12345')
    assert result == Path('/data/users/github:12345/memory')

def test_resolve_user_memory_path_fallback_without_memory_path(tmp_path, monkeypatch):
    """AC-1.2-b: fallback when mcp_opt_ins has no memory_path or no mempalace entry."""
    settings_dir = tmp_path / 'users'
    colon_dir = settings_dir / 'github:99887766'
    colon_dir.mkdir(parents=True)
    
    # Settings with no mempalace opt-in
    settings_data = {'agent_settings': {'mcp_opt_ins': []}}
    (colon_dir / 'settings.json').write_text(json.dumps(settings_data))
    
    monkeypatch.setattr(
        'openhands.server.mcp_catalog.per_user_mining.resolve_settings_dir',
        lambda: settings_dir
    )
    
    # When no mempalace entry, should return None (caller uses fallback path)
    result = _resolve_user_memory_path('github-99887766')
    assert result is None

def test_resolve_user_memory_path_missing_settings(tmp_path, monkeypatch):
    """AC-1.2-d: return None when settings file is missing."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir(parents=True)
    
    monkeypatch.setattr(
        'openhands.server.mcp_catalog.per_user_mining.resolve_settings_dir',
        lambda: settings_dir
    )
    
    result = _resolve_user_memory_path('github-12345')
    assert result is None

def test_get_age_probe_path_returns_sentinel(tmp_path, monkeypatch):
    """AC-1.2-c/d: get_age_probe_path returns the sentinel file path."""
    settings_dir = tmp_path / 'users'
    colon_dir = settings_dir / 'github:12345'
    colon_dir.mkdir(parents=True)
    
    memory_path = '/data/users/github:12345/memory'
    settings_data = {
        'agent_settings': {
            'mcp_opt_ins': [
                {'name': 'mempalace', 'memory_path': memory_path}
            ]
        }
    }
    (colon_dir / 'settings.json').write_text(json.dumps(settings_data))
    
    monkeypatch.setattr(
        'openhands.server.mcp_catalog.per_user_mining.resolve_settings_dir',
        lambda: settings_dir
    )
    
    result = _get_age_probe_path('github-12345')
    assert result == Path(f'{memory_path}/.last_mined')

def test_get_age_probe_path_returns_none_when_no_memory_path(tmp_path, monkeypatch):
    """AC-1.2-d: get_age_probe_path returns None when memory path unresolvable."""
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir(parents=True)
    
    monkeypatch.setattr(
        'openhands.server.mcp_catalog.per_user_mining.resolve_settings_dir',
        lambda: settings_dir
    )
    
    result = _get_age_probe_path('github-12345')
    assert result is None
