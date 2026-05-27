"""Integration test for T-MP-33 (PRD §7.3 / AC-PU-4 + AC-PU-5).

The synthetic two-user opt-in smoke the PRD calls the keystone of Phase 4:

    settings dir with two user JSONs —
        user A (`alice`) opts into MemPalace + Sentinel,
        user B (`bob`)   opts into Obsidian  + Playwright.
    Run ONE `reconciler_tick`. Assert all four per-user containers
        `oh-mcp-mempalace-alice`, `oh-mcp-sentinel-alice`,
        `oh-mcp-obsidian-bob`,    `oh-mcp-playwright-bob`
    were launched, each per-user volume exists with the right name/shape, there
    is NO cross-talk (alice never gets bob's containers or vice versa), and a
    re-run of the tick yields ZERO new actions (idempotency, AC-PU-5).

Unlike the single-tick happy-path test in `test_background_reconciler.py`, this
exercises idempotency at the **`reconciler_tick` boundary**, not just at the
`apply_category_c_actions` boundary. Each tick rebuilds existing-state fresh
from `docker ps` (`inspect_existing_state`), so a stub that always reports an
empty `docker ps` would make every tick re-create everything. The
`StatefulFakeDocker` here therefore RECORDS each `docker run` (name + published
loopback port + any docker named volume) and replays them through `docker ps`,
so the second tick's cold-boot scan recovers the four live containers and the
create-diff is empty — the same way real docker would behave across two passes.

This is the in-loop, DockerRunner-stubbed variant of AC-PU-4. The real-docker
multi-user variant (containers + volumes actually present on the host) is
Joseph's E2E job per Phase 6 (T-MP-47).
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest
import yaml

from openhands.server.mcp_catalog.background_reconciler import reconciler_tick
from openhands.server.mcp_catalog.opt_in_queue import JOB_PROVISION, enqueue_job
from openhands.server.mcp_catalog.per_user_category_c_actions import (
    ActionKind,
    CategoryCRuntime,
    default_category_c_configs,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun

pytestmark = pytest.mark.integration


# ─── Argv parsing helpers (a `docker run`/`-p`/`-v` argv is flag/value pairs) ─


def _flag_value(argv: list[str], flag: str) -> str | None:
    """First value following `flag` in `argv`, or None."""
    for i, tok in enumerate(argv):
        if tok == flag and i + 1 < len(argv):
            return argv[i + 1]
    return None


def _flag_values(argv: list[str], flag: str) -> list[str]:
    """Every value following each occurrence of `flag` in `argv`."""
    out: list[str] = []
    for i, tok in enumerate(argv):
        if tok == flag and i + 1 < len(argv):
            out.append(argv[i + 1])
    return out


# ─── Stateful fake docker — replays created containers through `docker ps` ────


@dataclass
class StatefulFakeDocker:
    """Records every docker shell-out AND tracks live containers + volumes.

    `run` registers the container under its `--name` with a synthesised
    `docker ps` Ports column derived from its `-p 127.0.0.1:<host>:<cport>`
    publish (so the loopback-port scan in `inspect_existing_state` recovers the
    host port). `ps` replays those registrations in the
    `{{.Names}}|{{.Ports}}` shape the reconciler asks for, so a SECOND tick
    sees the containers already exist — the only way to assert tick-level
    idempotency. `rm` removes the named container (opt-out path, unused here).

    A `-v <src>:/data` mount whose `src` is not an absolute host path is a
    docker NAMED volume that `docker run -v` auto-creates; those are recorded
    in `named_volumes` so the test can assert MemPalace's per-user volume came
    into being with the right name.
    """

    calls: list[list[str]] = field(default_factory=list)
    containers: dict[str, str] = field(default_factory=dict)  # name -> Ports col
    named_volumes: set[str] = field(default_factory=set)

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
            ports = ''
            pub = _flag_value(argv, '-p')  # e.g. 127.0.0.1:8700:8765
            if pub:
                host_part, _, cport = pub.rpartition(':')
                ports = f'{host_part}->{cport}/tcp'  # 127.0.0.1:8700->8765/tcp
            for mount in _flag_values(argv, '-v'):
                src = mount.split(':', 1)[0]
                if not src.startswith('/'):  # named volume, not a host bind path
                    self.named_volumes.add(src)
            if name:
                self.containers[name] = ports
            return CompletedRun(0)
        if sub == 'ps':
            out = '\n'.join(f'{n}|{p}' for n, p in sorted(self.containers.items()))
            return CompletedRun(0, stdout=out)
        if sub == 'rm':
            self.containers.pop(argv[-1], None)
            return CompletedRun(0)
        return CompletedRun(0)

    def runs(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'run']

    def run_argv_for(self, container: str) -> list[str]:
        """The `docker run` argv that launched `container` (asserted on)."""
        for c in self.runs():
            if _flag_value(c, '--name') == container:
                return c
        raise AssertionError(f'no docker run for container {container!r}')


# ─── Fixture builders ─────────────────────────────────────────────────────────

USER_A = 'alice'
USER_B = 'bob'

# (mcp, user) → expected per-user container name.
EXPECTED_CONTAINERS = {
    'oh-mcp-mempalace-alice',
    'oh-mcp-sentinel-alice',
    'oh-mcp-obsidian-bob',
    'oh-mcp-playwright-bob',
}


def _write_catalog_yaml(catalog_dir: Path, name: str, rtype: str) -> None:
    """Minimal category-C catalog entry — desired-state reads only category +
    per_user_resource.type; the launch shape comes from the runtime configs."""
    body: dict[str, Any] = {
        'name': name,
        'image': f'pockethands-mcp-{name}:from-catalog',
        'port': 9000,
        'description': f'fixture entry for {name}',
        'isolation': {
            'category': 'C',
            'per_user_resource': {'type': rtype, 'template': '${user_safe_id}/'},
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


def _build_fixture(tmp_path: Path) -> tuple[Path, Path, Path, CategoryCRuntime, StatefulFakeDocker]:
    """Two-user opt-in fixture: A→mempalace+sentinel, B→obsidian+playwright."""
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'mempalace', 'container_per_user')
    _write_catalog_yaml(catalog_dir, 'sentinel', 'container_per_user')
    _write_catalog_yaml(catalog_dir, 'obsidian', 'container_per_user')
    _write_catalog_yaml(catalog_dir, 'playwright', 'container_per_user')

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_settings_json(settings_dir, USER_A, ['mempalace', 'sentinel'])
    _write_settings_json(settings_dir, USER_B, ['obsidian', 'playwright'])

    docker = StatefulFakeDocker()
    runtime = CategoryCRuntime(
        # Point the BIND data roots (playwright/marionette/sentinel) at tmp_path
        # so the per-user `mkdir` lands under the test sandbox, not `/data`.
        mcp_configs=default_category_c_configs(
            playwright_data_root=tmp_path / 'playwright',
            marionette_data_root=tmp_path / 'marionette',
            sentinel_data_root=tmp_path / 'sentinel',
        ),
        docker_runner=docker,
    )
    queue_path = tmp_path / 'reconciler-queue.json'
    return settings_dir, catalog_dir, queue_path, runtime, docker


# ─── Headline: two users opt in → four per-user containers, no cross-talk ────


def test_two_user_opt_in_provisions_four_per_user_containers(tmp_path: Path) -> None:
    """A→mempalace+sentinel, B→obsidian+playwright → one tick → 4 containers."""
    import asyncio

    settings_dir, catalog_dir, queue_path, runtime, docker = _build_fixture(tmp_path)
    # Drop one advisory provision job per (user, mcp) so the drain path runs too.
    enqueue_job(JOB_PROVISION, USER_A, 'mempalace', path=queue_path)
    enqueue_job(JOB_PROVISION, USER_A, 'sentinel', path=queue_path)
    enqueue_job(JOB_PROVISION, USER_B, 'obsidian', path=queue_path)
    enqueue_job(JOB_PROVISION, USER_B, 'playwright', path=queue_path)

    report = asyncio.run(reconciler_tick(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        runtime=runtime,
        queue_path=queue_path,
    ))

    assert report.ok and report.error is None
    assert report.jobs_processed == 4          # all four advisory jobs drained
    assert report.desired_containers == 4      # build_desired_state found 4 cat-C

    # Exactly four creates, all succeeded, all CREATE_C_CONTAINER.
    assert len(report.actions) == 4
    assert all(a.kind is ActionKind.CREATE_C_CONTAINER for a in report.actions)
    assert all(a.success for a in report.actions)
    assert report.failed() == []

    created_names = {a.container_name for a in report.actions}
    assert created_names == EXPECTED_CONTAINERS

    # All four are present in the docker stub's live-container state — AND no
    # cross-talk: alice never gets a playwright/obsidian container, bob never a
    # mempalace/sentinel one.
    assert set(docker.containers) == EXPECTED_CONTAINERS
    assert 'oh-mcp-playwright-alice' not in docker.containers
    assert 'oh-mcp-mempalace-bob' not in docker.containers

    # Exactly four `docker run`s fired.
    assert len(docker.runs()) == 4

    # Queue is now drained — the second tick will process zero jobs.
    assert json.loads(queue_path.read_text())['jobs'] == []


def test_per_user_volumes_exist_with_right_names_and_shape(tmp_path: Path) -> None:
    """Each MCP's per-user storage is provisioned with the right identity.

    MemPalace → a docker NAMED volume `oh-mcp-mempalace-alice-data`;
    Sentinel/Playwright → a per-user host BIND dir actually `mkdir`'d;
    Obsidian → no per-user data volume (vault lives on the Windows host).
    """
    import asyncio

    settings_dir, catalog_dir, queue_path, runtime, docker = _build_fixture(tmp_path)
    report = asyncio.run(reconciler_tick(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        runtime=runtime,
        queue_path=queue_path,
    ))
    assert report.ok
    by_container = {a.container_name: a for a in report.actions}

    # MemPalace — per-user NAMED volume, mounted + auto-created by `docker run`.
    mem = by_container['oh-mcp-mempalace-alice']
    assert mem.volume_name == 'oh-mcp-mempalace-alice-data'
    assert mem.volume_path is None
    assert 'oh-mcp-mempalace-alice-data' in docker.named_volumes
    mem_argv = docker.run_argv_for('oh-mcp-mempalace-alice')
    assert '-v' in mem_argv
    assert _flag_value(mem_argv, '-v') == 'oh-mcp-mempalace-alice-data:/data'

    # Sentinel — per-user BIND dir under the (tmp) sentinel data root, created.
    sen = by_container['oh-mcp-sentinel-alice']
    sentinel_dir = tmp_path / 'sentinel' / USER_A
    assert sen.volume_path == str(sentinel_dir)
    assert sen.volume_name is None
    assert sentinel_dir.is_dir()
    assert _flag_value(docker.run_argv_for('oh-mcp-sentinel-alice'), '-v') == f'{sentinel_dir}:/data'

    # Playwright — per-user BIND dir under the (tmp) playwright data root.
    pw = by_container['oh-mcp-playwright-bob']
    playwright_dir = tmp_path / 'playwright' / USER_B
    assert pw.volume_path == str(playwright_dir)
    assert playwright_dir.is_dir()

    # Obsidian — NO per-user data volume; the run has no `-v` mount.
    obs = by_container['oh-mcp-obsidian-bob']
    assert obs.volume_path is None and obs.volume_name is None
    assert '-v' not in docker.run_argv_for('oh-mcp-obsidian-bob')

    # Each published container got a loopback port from its OWN pool.
    assert 8700 <= mem.port <= 8799
    assert 7700 <= sen.port <= 7799
    assert 6000 <= pw.port <= 6099
    assert 3000 <= obs.port <= 3099
    # All distinct (different pools, but pin it anyway).
    ports = [mem.port, sen.port, pw.port, obs.port]
    assert len(set(ports)) == 4


def test_two_user_tick_is_idempotent(tmp_path: Path) -> None:
    """Re-running the tick with no opt-in changes takes no new actions (AC-PU-5).

    The stateful docker stub replays the four created containers through
    `docker ps`, so ticks 2 and 3 find them already live and the create-diff is
    empty — no extra `docker run`, no removes, container set unchanged.
    """
    import asyncio

    settings_dir, catalog_dir, queue_path, runtime, docker = _build_fixture(tmp_path)

    async def _tick() -> Any:
        return await reconciler_tick(
            settings_dir=settings_dir,
            catalog_dir=catalog_dir,
            runtime=runtime,
            queue_path=queue_path,
        )

    first = asyncio.run(_tick())
    assert first.ok
    assert len(first.actions) == 4          # cold boot: four creates
    assert len(docker.runs()) == 4
    assert set(docker.containers) == EXPECTED_CONTAINERS

    # Ticks 2 and 3: same inputs → desired-state still 4, but zero actions.
    for _ in range(2):
        again = asyncio.run(_tick())
        assert again.ok and again.error is None
        assert again.desired_containers == 4
        assert again.actions == []           # nothing created, nothing removed
        assert again.jobs_processed == 0     # queue stays drained

    # Still exactly four `docker run`s in total and the same four containers.
    assert len(docker.runs()) == 4
    assert set(docker.containers) == EXPECTED_CONTAINERS
