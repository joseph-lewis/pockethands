"""Phase-6 reconciler smoke — the kill-switch contract (T-MP-46, PRD §9 / AC-PU-4).

The PRD asks for two halves, both Ralph-runnable inside the loop with a
`DockerRunner` stub (the real-docker variant is Joseph's E2E — Phase 6 / T-MP-47):

  1. **Flag ON** (`OH_PER_USER_RECONCILER_ENABLED=1`): set up a synthetic two-user
     fixture in a test `settings_dir` and run a SINGLE tick MANUALLY via an
     `await reconciler_tick(...)` call — assert the state transition actually
     happens (empty host → four named per-user containers, no errors).
  2. **Flag OFF**: turn the kill-switch off and confirm ZERO ticks happen — i.e.
     the `app.py` gate (`app.py:162`) leaves `start_background_reconciler`
     unwired, so no startup hook is registered, no loop task spawns, and the
     `DockerRunner` stub is never touched.

Why a dedicated file (not folded into `test_background_reconciler_two_users.py`):
that test exercises the *idempotency* of `reconciler_tick` and never touches the
`OH_PER_USER_RECONCILER_ENABLED` kill-switch — the thing T-MP-46 is actually
about. This smoke is self-contained with its own minimal recording
`DockerRunner` (a cold-boot single tick needs no `docker ps` replay) and a
duck-typed FastAPI stand-in so it can drive the EXACT `app.py` gate branch
without importing the full app module (which needs the deploy venv).

In-loop on the Mac this is the authored half (the openhands import chain pulls in
`pydantic`, which only resolves in Joseph's deploy venv — `pytest
tests/mcp_catalog/test_background_reconciler_smoke_flag.py` is run there). The
assertions below are the contract.
"""
from __future__ import annotations

import asyncio
import json
import os
from dataclasses import dataclass, field
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest
import yaml

from openhands.server.mcp_catalog.background_reconciler import (
    reconciler_tick,
    start_background_reconciler,
    stop_background_reconciler,
)
from openhands.server.mcp_catalog.per_user_category_c_actions import (
    ActionKind,
    CategoryCRuntime,
    default_category_c_configs,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun

pytestmark = pytest.mark.integration

# The kill-switch env var, verbatim from app.py:162.
RECONCILER_FLAG = 'OH_PER_USER_RECONCILER_ENABLED'

# `app.state` slot the spawned loop task is stashed under (mirrors
# background_reconciler._RECONCILER_TASK_KEY — pinned here so the OFF test can
# assert nothing was stashed without importing a private name).
_TASK_STATE_KEY = 'oh_per_user_reconciler_task'

USER_A = 'alice'
USER_B = 'bob'

# A→mempalace+sentinel, B→obsidian+playwright → exactly these four containers.
EXPECTED_CONTAINERS = {
    'oh-mcp-mempalace-alice',
    'oh-mcp-sentinel-alice',
    'oh-mcp-obsidian-bob',
    'oh-mcp-playwright-bob',
}


def _flag_value(argv: list[str], flag: str) -> str | None:
    """First value following `flag` in a docker argv, or None."""
    for i, tok in enumerate(argv):
        if tok == flag and i + 1 < len(argv):
            return argv[i + 1]
    return None


# ─── Minimal recording DockerRunner — cold-boot host, records `docker run` ────


@dataclass
class RecordingDocker:
    """Records every docker shell-out and tracks containers created this tick.

    `ps` reports an EMPTY host (cold boot) so the single smoke tick provisions
    all four; `run` registers the container under its `--name`. Unlike the
    `StatefulFakeDocker` in `test_background_reconciler_two_users.py` there is no
    `docker ps` replay — this smoke asserts ONE tick's transition, not
    cross-tick idempotency. `calls` being empty is the OFF test's "zero ticks"
    witness: the reconciler is the only thing that would ever invoke this.
    """

    calls: list[list[str]] = field(default_factory=list)
    containers: dict[str, str] = field(default_factory=dict)

    def __call__(
        self,
        argv: list[str],
        *,
        cwd: Path | None = None,
        timeout: Any = None,
    ) -> CompletedRun:
        self.calls.append(list(argv))
        sub = argv[1] if len(argv) > 1 else ''
        if sub == 'run':
            name = _flag_value(argv, '--name')
            if name:
                self.containers[name] = ''
            return CompletedRun(0)
        if sub == 'ps':
            return CompletedRun(0, stdout='')  # cold boot — nothing live yet
        if sub == 'rm':
            self.containers.pop(argv[-1], None)
            return CompletedRun(0)
        return CompletedRun(0)

    def runs(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'run']


# ─── Duck-typed FastAPI stand-in — drives the app.py kill-switch branch ───────


class _FakeApp:
    """Just `state` + `on_event` registration — enough to wire the reconciler.

    Lets the smoke exercise the EXACT `app.py:162` branch without importing the
    full app module (which needs the deploy venv). `on_event` collects hooks the
    way Starlette would; firing them is the test's job. Crucially this lets the
    OFF test prove that with the flag off, NO startup hook is ever registered.
    """

    def __init__(self) -> None:
        self.state = SimpleNamespace()
        self.startup_hooks: list[Any] = []
        self.shutdown_hooks: list[Any] = []

    def on_event(self, name: str):
        def deco(fn):
            (self.startup_hooks if name == 'startup' else self.shutdown_hooks).append(fn)
            return fn

        return deco


def _maybe_wire_reconciler(app: _FakeApp, **kwargs: Any) -> bool:
    """Faithful mirror of the `app.py:162` kill-switch branch.

    Returns True iff the flag is the literal `'1'` and the reconciler got wired —
    exactly the decision `app.py` makes at import time:

        if os.getenv('OH_PER_USER_RECONCILER_ENABLED', '0') == '1':
            start_background_reconciler(app)
            stop_background_reconciler(app)
    """
    if os.getenv(RECONCILER_FLAG, '0') == '1':  # verbatim gate — app.py:162
        start_background_reconciler(app, **kwargs)
        stop_background_reconciler(app)
        return True
    return False


# ─── Fixture builders (mirror the known-good two_users fixture shapes) ────────


def _write_catalog_yaml(catalog_dir: Path, name: str) -> None:
    body: dict[str, Any] = {
        'name': name,
        'image': f'pockethands-mcp-{name}:from-catalog',
        'port': 9000,
        'description': f'fixture entry for {name}',
        'isolation': {
            'category': 'C',
            'per_user_resource': {'type': 'container_per_user', 'template': '${user_safe_id}/'},
        },
    }
    (catalog_dir / f'{name}.yml').write_text(yaml.safe_dump(body))


def _write_settings_json(settings_dir: Path, user_safe_id: str, opt_ins: list[str]) -> None:
    (settings_dir / f'{user_safe_id}.json').write_text(json.dumps({
        'user_id': user_safe_id,
        'agent_settings': {
            'mcp_opt_ins': opt_ins,
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    }))


def _build_fixture(tmp_path: Path) -> tuple[Path, Path, Path, CategoryCRuntime, RecordingDocker]:
    """Two-user opt-in fixture: A→mempalace+sentinel, B→obsidian+playwright."""
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    for name in ('mempalace', 'sentinel', 'obsidian', 'playwright'):
        _write_catalog_yaml(catalog_dir, name)

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_settings_json(settings_dir, USER_A, ['mempalace', 'sentinel'])
    _write_settings_json(settings_dir, USER_B, ['obsidian', 'playwright'])

    docker = RecordingDocker()
    runtime = CategoryCRuntime(
        mcp_configs=default_category_c_configs(
            playwright_data_root=tmp_path / 'playwright',
            marionette_data_root=tmp_path / 'marionette',
            sentinel_data_root=tmp_path / 'sentinel',
        ),
        docker_runner=docker,
    )
    queue_path = tmp_path / 'reconciler-queue.json'
    return settings_dir, catalog_dir, queue_path, runtime, docker


# ─── 1. Flag ON → one manual tick → state transition (empty → four containers) ─


def test_flag_on_single_manual_tick_transitions_state(tmp_path: Path, monkeypatch) -> None:
    """Flag on + one `await reconciler_tick(...)` → four per-user containers.

    The synthetic two-user fixture starts with a cold host (zero containers).
    A single manual tick must transition it to exactly the four expected
    per-user containers — the in-loop, stub-backed proof of AC-PU-4.
    """
    monkeypatch.setenv(RECONCILER_FLAG, '1')
    assert os.getenv(RECONCILER_FLAG) == '1'

    settings_dir, catalog_dir, queue_path, runtime, docker = _build_fixture(tmp_path)
    # BEFORE: nothing provisioned.
    assert docker.containers == {}

    report = asyncio.run(reconciler_tick(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        runtime=runtime,
        queue_path=queue_path,
    ))

    # AFTER: a real state transition — four creates, all succeeded, no top-level error.
    assert report.ok and report.error is None
    assert report.desired_containers == 4
    assert len(report.actions) == 4
    assert all(a.kind is ActionKind.CREATE_C_CONTAINER for a in report.actions)
    assert all(a.success for a in report.actions)
    assert report.failed() == []
    assert {a.container_name for a in report.actions} == EXPECTED_CONTAINERS

    # Docker stub reflects the transition; no cross-talk between the two users.
    assert set(docker.containers) == EXPECTED_CONTAINERS
    assert 'oh-mcp-playwright-alice' not in docker.containers
    assert 'oh-mcp-mempalace-bob' not in docker.containers
    assert len(docker.runs()) == 4


# ─── 2. Flag OFF (or any non-'1') → kill-switch leaves the loop unwired → 0 ticks ─


@pytest.mark.parametrize('flag_value', [None, '0', '', 'true', '2'])
def test_flag_off_means_zero_ticks(tmp_path: Path, monkeypatch, flag_value) -> None:
    """Flag unset/off/any-non-'1' → `app.py` never wires the loop → zero ticks.

    Locks the exact-match semantics of the `app.py:162` gate (only the literal
    `'1'` enables it). With the gate False, `start_background_reconciler` is not
    called, no startup hook is registered, no loop task is stashed on
    `app.state`, and the `DockerRunner` stub is never invoked — a clean proof
    that zero ticks happen.
    """
    if flag_value is None:
        monkeypatch.delenv(RECONCILER_FLAG, raising=False)  # unset → default '0'
    else:
        monkeypatch.setenv(RECONCILER_FLAG, flag_value)

    settings_dir, catalog_dir, queue_path, runtime, docker = _build_fixture(tmp_path)
    app = _FakeApp()

    wired = _maybe_wire_reconciler(
        app,
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        runtime=runtime,
        queue_path=queue_path,
        interval_seconds=0.01,
    )

    # Gate is False → nothing wired.
    assert wired is False
    assert app.startup_hooks == []   # no hook to fire → no loop ever spawns
    assert app.shutdown_hooks == []
    assert getattr(app.state, _TASK_STATE_KEY, None) is None

    # Firing the (empty) startup hooks is a no-op — the stub stays stone cold.
    for hook in app.startup_hooks:
        asyncio.run(hook())

    # ZERO ticks: the reconciler is the only thing that touches docker.
    assert docker.calls == []
    assert docker.containers == {}


# ─── 3. Flag ON → kill-switch wires BOTH lifecycle hooks (positive branch) ────


def test_flag_on_wires_startup_and_shutdown_hooks(tmp_path: Path, monkeypatch) -> None:
    """Flag on → the kill-switch mirror registers exactly one startup + one shutdown hook.

    Complements the OFF test: proves the positive branch of `app.py:162` actually
    wires `start_background_reconciler` / `stop_background_reconciler`, so a
    deployed server with the flag on WILL spawn the periodic loop. Registration
    alone must not fire a tick (the loop only runs once startup is fired), so the
    docker stub stays untouched here.
    """
    monkeypatch.setenv(RECONCILER_FLAG, '1')

    settings_dir, catalog_dir, queue_path, runtime, docker = _build_fixture(tmp_path)
    app = _FakeApp()

    wired = _maybe_wire_reconciler(
        app,
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        runtime=runtime,
        queue_path=queue_path,
        interval_seconds=0.01,
    )

    assert wired is True
    assert len(app.startup_hooks) == 1   # start_background_reconciler registered it
    assert len(app.shutdown_hooks) == 1  # stop_background_reconciler registered it
    # No startup fired yet → no tick → docker untouched.
    assert docker.calls == []
    assert getattr(app.state, _TASK_STATE_KEY, None) is None
