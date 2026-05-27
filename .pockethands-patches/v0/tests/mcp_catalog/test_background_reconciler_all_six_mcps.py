"""Integration test for T-MP-35 (PRD §7.3 / AC-PU-3) — the FULL cat-C matrix.

The two-user opt-in keystone (`test_background_reconciler_two_users.py`) and its
opt-out mirror (`test_background_reconciler_opt_out.py`) only drive FOUR of the
six MCPs through `reconciler_tick` — mempalace, sentinel, obsidian, playwright.
They deliberately skip Marionette (needs a windows-bridge AVD clone) and DBMCP
(needs a per-user secrets `.env`), because those two need extra DI seams the
four-MCP fixture doesn't wire.

T-MP-35 closes that gap: it asserts the category-C action module is invoked for
ALL SIX catalog MCPs through the real `reconciler_tick` path (not just a direct
`apply_category_c_actions` call), and that each per-MCP helper — i.e. each
declarative config factory in `per_user_category_c_actions` — is exercised at
least once across the create + opt-out matrix:

    create:                                         opt-out cleanup strategy:
      playwright  — BIND vol, publish, no env         hard_delete_immediate
      marionette  — BIND vol, publish, AVD clone       hard_delete_immediate (+AVD del)
      sentinel    — BIND vol, publish, env passthrough hard_delete_immediate
      obsidian    — NONE vol, publish, --add-host      container_hard_then_vault_archive
      mempalace   — NAMED vol, --user 0:0, bootstrap   container_hard_then_volume_archive
      dbmcp       — NONE vol, NO publish, --env-file    container_hard_then_secrets_archive

Two synthetic users carry the six between them so both extra seams are live:
    user A (`alice`) → playwright + marionette + sentinel  (A also drives the bridge)
    user B (`bob`)   → obsidian + mempalace + dbmcp         (B drives the secrets .env)

This is the in-loop, DockerRunner-stubbed variant. The real-docker six-MCP
provisioning is Joseph's E2E job per Phase 6 (T-MP-47).
"""
from __future__ import annotations

import asyncio
import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest
import yaml

from openhands.server.mcp_catalog.background_reconciler import reconciler_tick
from openhands.server.mcp_catalog.opt_in_queue import JOB_PROVISION, enqueue_job
from openhands.server.mcp_catalog.per_user_category_c_actions import (
    CATEGORY_C_MCPS,
    ActionKind,
    AvdInfo,
    CategoryCRuntime,
    default_category_c_configs,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun

pytestmark = pytest.mark.integration


# ─── Argv parsing helpers (a `docker run`/`-p`/`-v`/`-e` argv is flag/value) ──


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


def _env_values(argv: list[str]) -> list[str]:
    """Every `-e <value>` payload in `argv`."""
    return _flag_values(argv, '-e')


# ─── Stateful fake docker — replays created containers through `docker ps` ────


@dataclass
class StatefulFakeDocker:
    """Records every docker shell-out AND tracks live containers + volumes.

    Same shape as the two-user / opt-out fixtures: `run` registers the
    container under its `--name` with a synthesised `docker ps` Ports column
    derived from any `-p 127.0.0.1:<host>:<cport>` publish, `ps` replays those
    so a later tick's cold-boot scan recovers them, and `rm` removes the named
    container. A `-v <src>:/data` whose `src` is not an absolute host path is a
    docker NAMED volume that `docker run -v` auto-creates — recorded in
    `named_volumes`. DBMCP publishes no port, so its replayed Ports column is
    empty (recovered with `port=None`) — the create-diff still skips it on the
    second tick because the container name is present.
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
            self.containers.pop(argv[-1], None)  # `docker rm -f <name>`
            return CompletedRun(0)
        return CompletedRun(0)

    def runs(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'run']

    def rms(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'rm']

    def run_argv_for(self, container: str) -> list[str]:
        """The `docker run` argv that launched `container` (asserted on)."""
        for c in self.runs():
            if _flag_value(c, '--name') == container:
                return c
        raise AssertionError(f'no docker run for container {container!r}')


@dataclass
class FakeWindowsBridge:
    """Records per-user AVD clone/delete calls for the Marionette path.

    `clone_avd` hands back a deterministic `AvdInfo` (adb port 5554, 5556, …
    per the PRD §4.6 even-port scheme, assigned in first-seen order)."""

    cloned: list[str] = field(default_factory=list)
    deleted: list[str] = field(default_factory=list)
    _ports: dict[str, int] = field(default_factory=dict)

    def clone_avd(self, user_safe_id: str) -> AvdInfo:
        self.cloned.append(user_safe_id)
        if user_safe_id not in self._ports:
            self._ports[user_safe_id] = 5554 + 2 * len(self._ports)
        return AvdInfo(
            avd_name=f'AVD_{user_safe_id}_Pixel6API34',
            adb_port=self._ports[user_safe_id],
        )

    def delete_avd(self, user_safe_id: str) -> None:
        self.deleted.append(user_safe_id)


# ─── Fixture builders ─────────────────────────────────────────────────────────

USER_A = 'alice'
USER_B = 'bob'

# (user → opted-in MCPs) — the six split across the two users so both the
# windows-bridge (marionette/alice) and the secrets .env (dbmcp/bob) are live.
A_MCPS = ['playwright', 'marionette', 'sentinel']
B_MCPS = ['obsidian', 'mempalace', 'dbmcp']

ALL_CONTAINERS = {
    'oh-mcp-playwright-alice',
    'oh-mcp-marionette-alice',
    'oh-mcp-sentinel-alice',
    'oh-mcp-obsidian-bob',
    'oh-mcp-mempalace-bob',
    'oh-mcp-dbmcp-bob',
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
    """(Re)write a user's settings JSON. A SHORTER `opt_ins` list is exactly
    how a user opts out — the reconcile is level-triggered off it."""
    (settings_dir / f'{user_safe_id}.json').write_text(json.dumps({
        'user_id': user_safe_id,
        'agent_settings': {
            'mcp_opt_ins': opt_ins,
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    }))


def _build_fixture(
    tmp_path: Path,
) -> tuple[Path, Path, Path, CategoryCRuntime, StatefulFakeDocker, FakeWindowsBridge]:
    """Six-MCP opt-in fixture: A→playwright+marionette+sentinel,
    B→obsidian+mempalace+dbmcp. Wires the windows-bridge (marionette) AND the
    per-user secrets `.env` for DBMCP (bob), the two seams the four-MCP
    two-user fixture omits."""
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'playwright', 'container_per_user')
    _write_catalog_yaml(catalog_dir, 'marionette', 'emulator_avd')
    _write_catalog_yaml(catalog_dir, 'sentinel', 'container_per_user')
    _write_catalog_yaml(catalog_dir, 'obsidian', 'container_per_user')
    _write_catalog_yaml(catalog_dir, 'mempalace', 'container_per_user')
    _write_catalog_yaml(catalog_dir, 'dbmcp', 'container_per_user')

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_settings_json(settings_dir, USER_A, list(A_MCPS))
    _write_settings_json(settings_dir, USER_B, list(B_MCPS))

    # DBMCP refuses to launch without its per-user secrets `.env`; seed bob's.
    secrets_root = tmp_path / 'secrets'
    dbmcp_env = secrets_root / USER_B / 'dbmcp.env'
    dbmcp_env.parent.mkdir(parents=True)
    dbmcp_env.write_text('DBMCP_TARGETS=Server=db;...\n')

    docker = StatefulFakeDocker()
    bridge = FakeWindowsBridge()
    runtime = CategoryCRuntime(
        # BIND data roots (playwright/marionette/sentinel) under the sandbox so
        # the per-user mkdir (create) + rmtree (hard-delete opt-out) stay in tmp.
        mcp_configs=default_category_c_configs(
            playwright_data_root=tmp_path / 'playwright',
            marionette_data_root=tmp_path / 'marionette',
            sentinel_data_root=tmp_path / 'sentinel',
        ),
        docker_runner=docker,
        windows_bridge=bridge,
        secrets_root=secrets_root,
    )
    queue_path = tmp_path / 'reconciler-queue.json'
    return settings_dir, catalog_dir, queue_path, runtime, docker, bridge


def _tick(settings_dir: Path, catalog_dir: Path, runtime: CategoryCRuntime, queue_path: Path) -> Any:
    return asyncio.run(reconciler_tick(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        runtime=runtime,
        queue_path=queue_path,
    ))


def _set_passthrough_env(monkeypatch: pytest.MonkeyPatch) -> None:
    """Set the env vars the sentinel + obsidian configs thread through, so the
    `-e NAME=VALUE` passthrough branch is actually exercised + assertable."""
    monkeypatch.setenv('SENTINEL_API_TOKEN', 'sek-ret')
    monkeypatch.setenv('OBSIDIAN_API_KEY', 'obs-key')
    monkeypatch.setenv('OBSIDIAN_BASE_URL', 'https://host.docker.internal:27124')


# ─── Headline: one tick invokes the cat-C module for ALL SIX MCPs ─────────────


def test_one_tick_invokes_cat_c_action_module_for_all_six_mcps(tmp_path: Path) -> None:
    """The T-MP-35 headline. Two users carry all six cat-C MCPs between them;
    one `reconciler_tick` provisions all six per-user containers, and the set of
    MCPs that went through a CREATE_C_CONTAINER action equals `CATEGORY_C_MCPS`
    exactly — proving the module is invoked for every MCP, not just the original
    Playwright/Marionette pair."""
    settings_dir, catalog_dir, queue_path, runtime, docker, bridge = _build_fixture(tmp_path)
    # Drain path: one advisory provision job per (user, mcp).
    for mcp in A_MCPS:
        enqueue_job(JOB_PROVISION, USER_A, mcp, path=queue_path)
    for mcp in B_MCPS:
        enqueue_job(JOB_PROVISION, USER_B, mcp, path=queue_path)

    report = _tick(settings_dir, catalog_dir, runtime, queue_path)

    assert report.ok and report.error is None
    assert report.jobs_processed == 6        # all six advisory jobs drained
    assert report.desired_containers == 6    # build_desired_state found 6 cat-C

    # Exactly six creates, all succeeded, all CREATE_C_CONTAINER.
    assert len(report.actions) == 6
    assert all(a.kind is ActionKind.CREATE_C_CONTAINER for a in report.actions)
    assert all(a.success for a in report.actions), report.failed()

    # HEADLINE: the cat-C module was invoked for ALL SIX MCPs (= the closed set).
    created_mcps = {a.mcp_name for a in report.actions}
    assert created_mcps == set(CATEGORY_C_MCPS)
    assert created_mcps == {
        'playwright', 'marionette', 'sentinel', 'obsidian', 'mempalace', 'dbmcp',
    }

    # Container names + live docker state cover all six, no cross-talk.
    assert {a.container_name for a in report.actions} == ALL_CONTAINERS
    assert set(docker.containers) == ALL_CONTAINERS
    assert len(docker.runs()) == 6           # every MCP (incl. unpublished dbmcp) ran
    # Only Marionette touched the windows-bridge, and only for its owner.
    assert bridge.cloned == [USER_A]
    # Queue drained.
    assert json.loads(queue_path.read_text())['jobs'] == []


# ─── Each per-MCP create helper's distinguishing quirk is exercised ───────────


def test_each_per_mcp_create_helper_distinguishing_quirk(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Every per-MCP config factory produces its OWN launch shape (T-MP-29's
    'isolated quirk' contract), and one tick exercises all six at once."""
    _set_passthrough_env(monkeypatch)
    settings_dir, catalog_dir, queue_path, runtime, docker, bridge = _build_fixture(tmp_path)

    report = _tick(settings_dir, catalog_dir, runtime, queue_path)
    assert report.ok and all(a.success for a in report.actions), report.failed()
    by_container = {a.container_name: a for a in report.actions}

    # ── Playwright — BIND vol created + mounted, loopback :8931, NO env/bridge.
    pw = by_container['oh-mcp-playwright-alice']
    pw_dir = tmp_path / 'playwright' / USER_A
    pw_argv = docker.run_argv_for('oh-mcp-playwright-alice')
    assert pw_dir.is_dir()
    assert _flag_value(pw_argv, '-v') == f'{pw_dir}:/data'
    assert _flag_value(pw_argv, '-p') == f'127.0.0.1:{pw.port}:8931'
    assert 6000 <= pw.port <= 6099
    assert _env_values(pw_argv) == []        # playwright threads no env

    # ── Marionette — BIND vol, AVD cloned via bridge, emulator env threaded.
    mar = by_container['oh-mcp-marionette-alice']
    mar_dir = tmp_path / 'marionette' / USER_A
    mar_argv = docker.run_argv_for('oh-mcp-marionette-alice')
    assert mar_dir.is_dir()
    assert _flag_value(mar_argv, '-p') == f'127.0.0.1:{mar.port}:8930'
    assert 6100 <= mar.port <= 6199
    assert mar.avd_name == f'AVD_{USER_A}_Pixel6API34'
    assert USER_A in bridge.cloned
    mar_envs = _env_values(mar_argv)
    assert 'ADB_HOST=host.docker.internal' in mar_envs
    assert any(e.startswith('DEVICE=emulator-') for e in mar_envs)
    assert any(e.startswith('MARIONETTE_AVD=AVD_') for e in mar_envs)
    assert _flag_value(mar_argv, '--add-host') == 'host.docker.internal:host-gateway'

    # ── Sentinel — BIND vol, loopback :7777, SENTINEL_API_TOKEN passthrough.
    sen = by_container['oh-mcp-sentinel-alice']
    sen_dir = tmp_path / 'sentinel' / USER_A
    sen_argv = docker.run_argv_for('oh-mcp-sentinel-alice')
    assert sen_dir.is_dir()
    assert _flag_value(sen_argv, '-v') == f'{sen_dir}:/data'
    assert _flag_value(sen_argv, '-p') == f'127.0.0.1:{sen.port}:7777'
    assert 7700 <= sen.port <= 7799
    assert 'SENTINEL_API_TOKEN=sek-ret' in _env_values(sen_argv)

    # ── Obsidian — NO -v (Windows-host vault), --add-host, env passthrough.
    obs = by_container['oh-mcp-obsidian-bob']
    obs_argv = docker.run_argv_for('oh-mcp-obsidian-bob')
    assert obs.volume_path is None and obs.volume_name is None
    assert _flag_value(obs_argv, '-v') is None
    assert _flag_value(obs_argv, '-p') == f'127.0.0.1:{obs.port}:3010'
    assert 3000 <= obs.port <= 3099
    assert _flag_value(obs_argv, '--add-host') == 'host.docker.internal:host-gateway'
    obs_envs = _env_values(obs_argv)
    assert 'OBSIDIAN_API_KEY=obs-key' in obs_envs
    assert 'OBSIDIAN_BASE_URL=https://host.docker.internal:27124' in obs_envs

    # ── MemPalace — NAMED vol, --user 0:0, bootstrap command, no host dir.
    mem = by_container['oh-mcp-mempalace-bob']
    mem_argv = docker.run_argv_for('oh-mcp-mempalace-bob')
    assert mem.volume_name == 'oh-mcp-mempalace-bob-data'
    assert mem.volume_path is None
    assert _flag_value(mem_argv, '-v') == 'oh-mcp-mempalace-bob-data:/data'
    assert 'oh-mcp-mempalace-bob-data' in docker.named_volumes
    assert _flag_value(mem_argv, '--user') == '0:0'
    assert 8700 <= mem.port <= 8799
    assert not (tmp_path / 'mempalace' / USER_B).exists()   # NAMED → no host dir
    assert mem_argv[-1].startswith('export HOME=/data')     # bootstrap survives

    # ── DBMCP — NO publish (port None / no -p), --env-file from secrets.
    db = by_container['oh-mcp-dbmcp-bob']
    db_argv = docker.run_argv_for('oh-mcp-dbmcp-bob')
    assert db.port is None
    assert _flag_value(db_argv, '-p') is None
    assert _flag_value(db_argv, '--env-file') == str(
        tmp_path / 'secrets' / USER_B / 'dbmcp.env'
    )

    # Every published container drew from its OWN pool → distinct ports.
    published = [pw.port, mar.port, sen.port, obs.port, mem.port]
    assert len(set(published)) == 5


# ─── Opt-out exercises each per-MCP cleanup strategy ──────────────────────────


def test_opt_out_exercises_every_cleanup_strategy(tmp_path: Path) -> None:
    """Both users opt out of everything → one tick tears down all six, and each
    of the four `CleanupStrategy` variants is exercised: hard_delete_immediate
    (playwright/marionette/sentinel BIND dirs gone + AVD deleted), volume_archive
    (mempalace named volume KEPT), vault_archive (obsidian — nothing touched),
    secrets_archive (dbmcp `.env` moved aside)."""
    settings_dir, catalog_dir, queue_path, runtime, docker, bridge = _build_fixture(tmp_path)

    # Tick 1 — provision all six (the opt-in baseline).
    first = _tick(settings_dir, catalog_dir, runtime, queue_path)
    assert first.ok and set(docker.containers) == ALL_CONTAINERS
    pw_dir = tmp_path / 'playwright' / USER_A
    mar_dir = tmp_path / 'marionette' / USER_A
    sen_dir = tmp_path / 'sentinel' / USER_A
    db_env = tmp_path / 'secrets' / USER_B / 'dbmcp.env'
    assert pw_dir.is_dir() and mar_dir.is_dir() and sen_dir.is_dir()
    assert db_env.is_file()

    # ── Both users opt OUT of everything. ──
    _write_settings_json(settings_dir, USER_A, [])
    _write_settings_json(settings_dir, USER_B, [])

    report = _tick(settings_dir, catalog_dir, runtime, queue_path)
    assert report.ok and report.error is None
    assert report.desired_containers == 0
    assert len(report.actions) == 6
    assert all(a.kind is ActionKind.REMOVE_C_CONTAINER for a in report.actions)
    assert all(a.success for a in report.actions), report.failed()
    assert {a.container_name for a in report.actions} == ALL_CONTAINERS
    assert docker.containers == {}                 # all six gone from docker ps

    by_container = {a.container_name: a for a in report.actions}

    # ── hard_delete_immediate: BIND dirs rmtree'd; Marionette AVD deleted. ──
    assert not pw_dir.exists()
    assert not mar_dir.exists()
    assert not sen_dir.exists()
    assert bridge.deleted == [USER_A]              # only marionette's owner

    # ── volume_archive (mempalace): named volume KEPT — no `docker volume rm`. ──
    mem = by_container['oh-mcp-mempalace-bob']
    assert mem.volume_name == 'oh-mcp-mempalace-bob-data'
    assert all(c[:3] != ['docker', 'volume', 'rm'] for c in docker.calls)

    # ── vault_archive (obsidian): no per-user volume to touch. ──
    obs = by_container['oh-mcp-obsidian-bob']
    assert obs.volume_path is None and obs.volume_name is None

    # ── secrets_archive (dbmcp): the `.env` is moved aside, not deleted. ──
    assert not db_env.exists()
    archived = list(db_env.parent.glob('dbmcp.env.archived-*'))
    assert len(archived) == 1


# ─── Idempotency across all six (level-triggered reconcile is stable) ─────────


def test_all_six_tick_is_idempotent(tmp_path: Path) -> None:
    """Re-running the tick with no opt-in changes takes no new actions for any
    of the six MCPs — the stateful docker stub replays the six containers
    (including unpublished DBMCP) through `docker ps`, so ticks 2 + 3 find them
    already live and the create-diff is empty."""
    settings_dir, catalog_dir, queue_path, runtime, docker, bridge = _build_fixture(tmp_path)

    first = _tick(settings_dir, catalog_dir, runtime, queue_path)
    assert first.ok
    assert len(first.actions) == 6
    assert len(docker.runs()) == 6
    assert set(docker.containers) == ALL_CONTAINERS

    for _ in range(2):
        again = _tick(settings_dir, catalog_dir, runtime, queue_path)
        assert again.ok and again.error is None
        assert again.desired_containers == 6
        assert again.actions == []                 # nothing created, nothing removed
        assert again.jobs_processed == 0

    # Still exactly six runs total + one AVD clone (no re-clone on idempotent pass).
    assert len(docker.runs()) == 6
    assert bridge.cloned == [USER_A]
    assert set(docker.containers) == ALL_CONTAINERS
