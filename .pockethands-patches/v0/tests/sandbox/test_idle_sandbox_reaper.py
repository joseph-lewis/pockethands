"""Tests for the idle agent-server sandbox reaper (PRD §7.2).

The reaper removes ``oh-agent-server-*`` containers that have been continuously
non-running (paused/exited/created/dead) for longer than a configurable idle
window, and NEVER touches a running sandbox. These tests pin that contract by
driving ``reap_idle_sandboxes`` with a fake docker client and an injected
monotonic clock + first-seen map (so the idle window is exercised without
sleeping), matching the repo convention of avoiding pytest-asyncio.

openhands is not importable on the Mac, so this runs inside the agent image:

    pytest tests/sandbox/test_idle_sandbox_reaper.py -q
"""

import pytest

# Per the docstring above: openhands' app_server sandbox stack (and its
# upstream-only deps) is not importable on the Mac — skip cleanly during a
# local full-suite run instead of erroring collection; inside the agent image
# the import succeeds and the suite runs in full.
pytest.importorskip(
    "openhands.app_server.sandbox.idle_sandbox_reaper",
    reason="upstream-only deps; this suite runs inside the agent image",
)

from openhands.app_server.sandbox.idle_sandbox_reaper import (  # noqa: E402
    CONTAINER_NAME_PREFIX,
    DEFAULT_REAPER_IDLE_SECONDS,
    DEFAULT_REAPER_INTERVAL_SECONDS,
    reap_idle_sandboxes,
    resolve_idle_seconds,
    resolve_interval_seconds,
)


class _FakeContainer:
    def __init__(self, name, status, *, cid=None, remove_error=None):
        self.name = name
        self.status = status
        self.id = cid or name
        self._remove_error = remove_error
        self.removed = False
        self.remove_kwargs = None

    def remove(self, **kwargs):
        self.remove_kwargs = kwargs
        if self._remove_error is not None:
            raise self._remove_error
        self.removed = True


class _FakeDockerClient:
    def __init__(self, containers, *, list_error=None):
        self._containers = containers
        self._list_error = list_error

        class _Containers:
            def list(inner, all=False):  # noqa: A002 — mirror docker-py signature
                if list_error is not None:
                    raise list_error
                return list(containers)

        self.containers = _Containers()


_AS = CONTAINER_NAME_PREFIX  # 'oh-agent-server-'


def test_paused_container_reaped_only_after_idle_window():
    c = _FakeContainer(f'{_AS}aaa', 'paused')
    client = _FakeDockerClient([c])
    first_seen: dict = {}

    # t=0: first observed paused -> tracked, NOT yet reaped.
    r0 = reap_idle_sandboxes(client, idle_seconds=100, now=0.0, first_seen=first_seen)
    assert r0.scanned == 1
    assert r0.idle_pending == 1
    assert r0.reaped == []
    assert not c.removed
    assert c.id in first_seen

    # t=50: still inside the window -> still not reaped.
    r1 = reap_idle_sandboxes(client, idle_seconds=100, now=50.0, first_seen=first_seen)
    assert r1.idle_pending == 1
    assert r1.reaped == []
    assert not c.removed

    # t=120: past the window -> reaped with force=True, clock cleared.
    r2 = reap_idle_sandboxes(client, idle_seconds=100, now=120.0, first_seen=first_seen)
    assert r2.reaped == [c.name]
    assert c.removed
    assert c.remove_kwargs == {'force': True}
    assert c.id not in first_seen


def test_running_container_never_reaped_and_clears_clock():
    c = _FakeContainer(f'{_AS}live', 'paused')
    client = _FakeDockerClient([c])
    first_seen: dict = {}

    # Observe paused long ago.
    reap_idle_sandboxes(client, idle_seconds=10, now=0.0, first_seen=first_seen)
    assert c.id in first_seen

    # It resumes (running) -> never a candidate even far past the window, and its
    # idle clock is dropped.
    c.status = 'running'
    r = reap_idle_sandboxes(client, idle_seconds=10, now=1000.0, first_seen=first_seen)
    assert r.scanned == 1
    assert r.idle_pending == 0
    assert r.reaped == []
    assert not c.removed
    assert c.id not in first_seen


def test_non_agent_server_containers_ignored():
    other = _FakeContainer('oh-mcp-sentinel-core', 'exited')
    app = _FakeContainer('openhands-app', 'paused')
    client = _FakeDockerClient([other, app])
    first_seen: dict = {}

    r = reap_idle_sandboxes(client, idle_seconds=0, now=10.0, first_seen=first_seen)
    assert r.scanned == 0
    assert r.reaped == []
    assert not other.removed
    assert not app.removed
    assert first_seen == {}


def test_exited_and_created_stubs_are_reapable():
    exited = _FakeContainer(f'{_AS}exit', 'exited')
    created = _FakeContainer(f'{_AS}new', 'created')
    client = _FakeDockerClient([exited, created])
    first_seen: dict = {}

    # idle_seconds=0 -> eligible immediately on first observation.
    r = reap_idle_sandboxes(client, idle_seconds=0, now=5.0, first_seen=first_seen)
    assert sorted(r.reaped) == sorted([exited.name, created.name])
    assert exited.removed and created.removed


def test_remove_failure_captured_not_raised():
    boom = _FakeContainer(
        f'{_AS}boom', 'paused', remove_error=RuntimeError('docker daemon busy')
    )
    ok = _FakeContainer(f'{_AS}ok', 'paused')
    client = _FakeDockerClient([boom, ok])
    first_seen: dict = {}

    r = reap_idle_sandboxes(client, idle_seconds=0, now=1.0, first_seen=first_seen)
    # The failing container is recorded in errors but does NOT abort the pass;
    # the healthy one is still reaped.
    assert any('boom' in e for e in r.errors)
    assert ok.name in r.reaped
    assert ok.removed
    assert not boom.removed
    # boom is NOT cleared from the clock (it still exists, removal failed).
    assert boom.id in first_seen


def test_list_failure_sets_top_level_error_no_raise():
    client = _FakeDockerClient([], list_error=RuntimeError('daemon down'))
    first_seen: dict = {}

    r = reap_idle_sandboxes(client, idle_seconds=0, now=1.0, first_seen=first_seen)
    assert r.error is not None
    assert 'daemon down' in r.error
    assert r.scanned == 0
    assert r.reaped == []


def test_first_seen_pruned_for_vanished_containers():
    c = _FakeContainer(f'{_AS}gone', 'paused')
    client = _FakeDockerClient([c])
    first_seen: dict = {}

    reap_idle_sandboxes(client, idle_seconds=100, now=0.0, first_seen=first_seen)
    assert c.id in first_seen

    # Container disappears from the list (removed elsewhere) -> its idle clock is
    # pruned so first_seen cannot grow without bound.
    client._containers = []
    r = reap_idle_sandboxes(client, idle_seconds=100, now=10.0, first_seen=first_seen)
    assert r.scanned == 0
    assert first_seen == {}


def test_env_resolvers_defaults_and_overrides(monkeypatch):
    monkeypatch.delenv('OH_SANDBOX_REAPER_IDLE_SECONDS', raising=False)
    monkeypatch.delenv('OH_SANDBOX_REAPER_INTERVAL_SECONDS', raising=False)
    assert resolve_idle_seconds() == DEFAULT_REAPER_IDLE_SECONDS
    assert resolve_interval_seconds() == DEFAULT_REAPER_INTERVAL_SECONDS

    monkeypatch.setenv('OH_SANDBOX_REAPER_IDLE_SECONDS', '60')
    monkeypatch.setenv('OH_SANDBOX_REAPER_INTERVAL_SECONDS', '15')
    assert resolve_idle_seconds() == 60.0
    assert resolve_interval_seconds() == 15.0

    # Garbage / non-positive values fall back to the defaults (no raise).
    monkeypatch.setenv('OH_SANDBOX_REAPER_IDLE_SECONDS', 'not-a-number')
    monkeypatch.setenv('OH_SANDBOX_REAPER_INTERVAL_SECONDS', '0')
    assert resolve_idle_seconds() == DEFAULT_REAPER_IDLE_SECONDS
    assert resolve_interval_seconds() == DEFAULT_REAPER_INTERVAL_SECONDS
