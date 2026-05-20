"""Integration tests for mcp_catalog.reconciler (PRD §10 T-AP-G3).

Per PRD: marked `pytest.mark.integration`. Docker is shelled out via a
`DockerRunner` protocol so the test gate runs without a live daemon — the
fake runner records every argv and replays scripted (stdout, stderr, rc)
tuples. Production swaps in `real_docker_runner` (subprocess.run wrapper).

Required cases:
  1. Reconcile empty catalog → no containers, no errors
  2. Reconcile catalog with one valid registry entry → container appears, healthy
  3. Reconcile same catalog twice → second call reports all `unchanged`
  4. Reconcile catalog where Dockerfile changes → `built` includes that name
  5. Reconcile catalog where one entry's Dockerfile is broken → others up, broken in `build_failed`
  6. Reconcile catalog after removing an entry → orphan removed (compose `--remove-orphans` invoked)
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest
import yaml

from openhands.server.mcp_catalog.reconciler import (
    CompletedRun,
    reconcile,
)

pytestmark = pytest.mark.integration


# --------------------------------------------------------------------------- #
# Fake docker runner                                                          #
# --------------------------------------------------------------------------- #


@dataclass
class FakeDocker:
    """Records every call; routes by argv prefix to scripted return codes."""
    calls: list[list[str]] = field(default_factory=list)
    build_rc_by_name: dict[str, int] = field(default_factory=dict)
    compose_up_rc: int = 0
    ps_lines: list[str] = field(default_factory=list)

    def __call__(self, argv: list[str], *, cwd: Path | None = None, timeout: Any = None) -> CompletedRun:
        self.calls.append(list(argv))
        if argv[:2] == ['docker', 'build']:
            tag = argv[argv.index('-t') + 1]
            name = tag.split('pockethands-mcp-', 1)[1].split(':', 1)[0]
            rc = self.build_rc_by_name.get(name, 0)
            if rc == 0:
                return CompletedRun(0, stdout=f'Successfully built {tag}\n')
            return CompletedRun(rc, stdout='', stderr=f'ERROR: build for {name} failed\n' * 10)
        if argv[:2] == ['docker', 'compose']:
            return CompletedRun(self.compose_up_rc)
        if argv[:2] == ['docker', 'ps']:
            return CompletedRun(0, stdout='\n'.join(self.ps_lines))
        return CompletedRun(0)


def _tmp_paths(tmp_path: Path) -> dict[str, Path]:
    """Standard fan-out of reconcile-injectable directories under a tmp_path."""
    return {
        'generated_dir': tmp_path / 'generated',
        'build_context_root': tmp_path / 'build-contexts',
        'build_injections_root': tmp_path / 'build-injections',
        'build_logs_dir': tmp_path / 'build-logs',
        'hash_state_dir': tmp_path / 'build-state',
    }


def _seed_catalog(tmp_path: Path) -> tuple[Path, Path]:
    """Create `<tmp>/pockethands/mcp-catalog/` and return (catalog_dir, repo_root)."""
    repo_root = tmp_path
    catalog_dir = repo_root / 'pockethands' / 'mcp-catalog'
    catalog_dir.mkdir(parents=True)
    return catalog_dir, repo_root


def _write_yaml(path: Path, body: dict[str, Any]) -> None:
    path.write_text(yaml.safe_dump(body, sort_keys=True))


def _seed_built_locally(
    catalog_dir: Path,
    repo_root: Path,
    name: str,
    *,
    port: int,
    dockerfile_body: str = 'FROM scratch\nLABEL purpose=test\n',
) -> Path:
    """Drop a built-locally yaml + Dockerfile under the standard PRD layout."""
    build_dir = repo_root / 'pockethands' / 'mcp-catalog' / 'builds' / name
    build_dir.mkdir(parents=True, exist_ok=True)
    (build_dir / 'Dockerfile').write_text(dockerfile_body)
    _write_yaml(
        catalog_dir / f'{name}.yml',
        {
            'name': name,
            'image': 'built-locally',
            'build_from': f'pockethands/mcp-catalog/builds/{name}',
            'port': port,
            'description': f'{name} mcp test entry for reconciler suite',
        },
    )
    return build_dir / 'Dockerfile'


# --------------------------------------------------------------------------- #
# 1. Empty catalog                                                            #
# --------------------------------------------------------------------------- #


def test_reconcile_empty_catalog_emits_clean_report(tmp_path: Path) -> None:
    catalog, repo_root = _seed_catalog(tmp_path)
    docker = FakeDocker()

    report = reconcile(catalog, repo_root=repo_root, docker_runner=docker, **_tmp_paths(tmp_path))

    assert report.valid_entries == 0
    assert report.built == []
    assert report.pulled == []
    assert report.started == []
    assert report.unchanged == []
    assert report.build_failed == {}
    assert report.validation_errors == []
    assert report.runtime_errors == []
    # No `docker build` and no `docker compose up` should run on empty catalog.
    assert not any(c[:2] == ['docker', 'build'] for c in docker.calls)
    assert not any(c[:2] == ['docker', 'compose'] for c in docker.calls)


# --------------------------------------------------------------------------- #
# 2. Single registry entry                                                    #
# --------------------------------------------------------------------------- #


def test_reconcile_single_registry_entry_starts_container(tmp_path: Path) -> None:
    catalog, repo_root = _seed_catalog(tmp_path)
    _write_yaml(
        catalog / 'obsidian.yml',
        {
            'name': 'obsidian',
            'image': 'ghcr.io/cyanheads/obsidian-mcp-server:3.1.4',
            'port': 3030,
            'description': 'obsidian registry mcp test',
            'env_passthrough': ['OBSIDIAN_API_KEY'],
        },
    )
    docker = FakeDocker(ps_lines=['oh-mcp-obsidian|Up 30 seconds (healthy)'])

    paths = _tmp_paths(tmp_path)
    report = reconcile(catalog, repo_root=repo_root, docker_runner=docker, **paths)

    assert report.valid_entries == 1
    assert report.started == ['obsidian']
    assert report.built == []
    assert report.build_failed == {}
    assert report.runtime_errors == []
    # compose file actually written with the service
    compose_text = (paths['generated_dir'] / 'docker-compose.yml').read_text()
    assert 'oh-mcp-obsidian' in compose_text
    # compose up called with --remove-orphans
    assert any(
        c[:2] == ['docker', 'compose'] and '--remove-orphans' in c
        for c in docker.calls
    )


# --------------------------------------------------------------------------- #
# 3. Same catalog twice → unchanged on second                                 #
# --------------------------------------------------------------------------- #


def test_reconcile_same_catalog_twice_reports_unchanged_on_second_pass(tmp_path: Path) -> None:
    catalog, repo_root = _seed_catalog(tmp_path)
    _seed_built_locally(catalog, repo_root, 'sentinel', port=7777)
    docker = FakeDocker()
    paths = _tmp_paths(tmp_path)

    r1 = reconcile(catalog, repo_root=repo_root, docker_runner=docker, **paths)
    assert r1.built == ['sentinel']
    assert r1.unchanged == []
    assert r1.build_failed == {}

    r2 = reconcile(catalog, repo_root=repo_root, docker_runner=docker, **paths)
    assert r2.built == []
    assert r2.unchanged == ['sentinel']
    assert r2.build_failed == {}
    # Second pass must not have invoked `docker build` again
    builds_total = sum(1 for c in docker.calls if c[:2] == ['docker', 'build'])
    assert builds_total == 1, f'expected exactly one build across two passes, got {builds_total}'


# --------------------------------------------------------------------------- #
# 4. Dockerfile changes → rebuild                                             #
# --------------------------------------------------------------------------- #


def test_reconcile_rebuilds_when_dockerfile_changes(tmp_path: Path) -> None:
    catalog, repo_root = _seed_catalog(tmp_path)
    dockerfile = _seed_built_locally(catalog, repo_root, 'mempalace', port=8765)
    docker = FakeDocker()
    paths = _tmp_paths(tmp_path)

    r1 = reconcile(catalog, repo_root=repo_root, docker_runner=docker, **paths)
    assert r1.built == ['mempalace']

    dockerfile.write_text('FROM scratch\nLABEL purpose=test-changed\nLABEL version=v2\n')
    r2 = reconcile(catalog, repo_root=repo_root, docker_runner=docker, **paths)
    assert r2.built == ['mempalace']
    assert r2.unchanged == []


# --------------------------------------------------------------------------- #
# 5. One broken Dockerfile → others still come up                             #
# --------------------------------------------------------------------------- #


def test_reconcile_broken_dockerfile_isolates_failure(tmp_path: Path) -> None:
    catalog, repo_root = _seed_catalog(tmp_path)
    _seed_built_locally(catalog, repo_root, 'sentinel', port=7777)
    _seed_built_locally(catalog, repo_root, 'mempalace', port=8765)
    _write_yaml(
        catalog / 'obsidian.yml',
        {
            'name': 'obsidian',
            'image': 'ghcr.io/cyanheads/obsidian-mcp-server:3.1.4',
            'port': 3030,
            'description': 'obsidian registry mcp test',
        },
    )

    docker = FakeDocker(build_rc_by_name={'sentinel': 1})
    paths = _tmp_paths(tmp_path)
    report = reconcile(catalog, repo_root=repo_root, docker_runner=docker, **paths)

    assert 'sentinel' in report.build_failed
    assert report.build_failed['sentinel']  # log tail captured
    assert 'mempalace' in report.built
    # Surviving services land in started (obsidian registry + mempalace built ok)
    assert set(report.started) == {'mempalace', 'obsidian'}
    # Compose file omits the failed sentinel service
    compose_text = (paths['generated_dir'] / 'docker-compose.yml').read_text()
    assert 'oh-mcp-mempalace' in compose_text
    assert 'oh-mcp-obsidian' in compose_text
    assert 'oh-mcp-sentinel' not in compose_text


# --------------------------------------------------------------------------- #
# 6. Removed entry → orphan removed via --remove-orphans                      #
# --------------------------------------------------------------------------- #


def test_reconcile_removes_orphans_when_entry_disappears(tmp_path: Path) -> None:
    catalog, repo_root = _seed_catalog(tmp_path)
    _write_yaml(
        catalog / 'obsidian.yml',
        {
            'name': 'obsidian',
            'image': 'ghcr.io/cyanheads/obsidian-mcp-server:3.1.4',
            'port': 3030,
            'description': 'obsidian registry mcp test',
        },
    )
    _write_yaml(
        catalog / 'playwright.yml',
        {
            'name': 'playwright',
            'image': 'mcr.microsoft.com/playwright/mcp:1.50.0',
            'port': 8931,
            'description': 'playwright registry mcp test',
        },
    )
    docker = FakeDocker()
    paths = _tmp_paths(tmp_path)

    r1 = reconcile(catalog, repo_root=repo_root, docker_runner=docker, **paths)
    assert set(r1.started) == {'obsidian', 'playwright'}

    (catalog / 'playwright.yml').unlink()

    r2 = reconcile(catalog, repo_root=repo_root, docker_runner=docker, **paths)
    assert r2.started == ['obsidian']
    compose_text = (paths['generated_dir'] / 'docker-compose.yml').read_text()
    assert 'oh-mcp-obsidian' in compose_text
    assert 'oh-mcp-playwright' not in compose_text
    # Both compose invocations carried --remove-orphans (orphan removal is what
    # docker actually does for us; this asserts we wired the flag in correctly).
    compose_calls = [c for c in docker.calls if c[:2] == ['docker', 'compose']]
    assert len(compose_calls) >= 2
    for c in compose_calls:
        assert '--remove-orphans' in c, f'compose call missing --remove-orphans: {c}'
