"""Tests for default MCP opt-in seeding (T16, PRD §5.2).

Acceptance (tracker T16): "first sign-in seeds the five (not dbmcp); idempotent
on re-sign-in; never duplicates."

`seed_default_opt_ins` is called directly (it is the server-side hook Part 1's
first-sign-in settings-file creation invokes — no HTTP layer). On-disk locations
(settings dir, locks dir, catalog dir, reconciler queue) are redirected into
`tmp_path` via the same env-var overrides the opt-in router reads, so no test
touches `/data/openhands`. A tiny six-entry catalog (the five defaults + dbmcp)
is seeded so the test can prove dbmcp is present in the catalog yet never seeded.
"""
from __future__ import annotations

import json
from pathlib import Path
from types import SimpleNamespace

import pytest

from openhands.server.mcp_catalog.opt_in_queue import JOB_PROVISION, read_queue
from openhands.server.mcp_opt_ins import default_seed

# Minimal catalog entries — name + image + port + isolation category is enough
# for `_server_entry` / `_load_catalog_entry`.
_CATALOG_YML = {
    'sentinel': 'name: sentinel\nimage: built-locally\nport: 7777\nisolation:\n  category: A\n',
    'obsidian': 'name: obsidian\nimage: built-locally\nport: 7001\nisolation:\n  category: C\n',
    'mempalace': 'name: mempalace\nimage: built-locally\nport: 7002\nisolation:\n  category: C\n',
    'playwright': 'name: playwright\nimage: built-locally\nport: 6080\nisolation:\n  category: C\n',
    'marionette': 'name: marionette\nimage: built-locally\nport: 6090\nisolation:\n  category: C\n',
    'dbmcp': 'name: dbmcp\nimage: built-locally\nport: 6100\nisolation:\n  category: B\n',
}


@pytest.fixture
def env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> SimpleNamespace:
    """Redirect every on-disk location into tmp_path and seed the catalog."""
    settings_dir = tmp_path / 'settings'
    locks_dir = tmp_path / 'locks'
    catalog_dir = tmp_path / 'catalog'
    queue_path = tmp_path / 'reconciler-queue.json'
    settings_dir.mkdir()
    catalog_dir.mkdir()

    monkeypatch.setenv('OH_USER_SETTINGS_DIR', str(settings_dir))
    monkeypatch.setenv('OH_USER_LOCKS_DIR', str(locks_dir))
    monkeypatch.setenv('OH_MCP_CATALOG_REPO_PATH', str(catalog_dir))
    monkeypatch.setenv('OH_RECONCILER_QUEUE_PATH', str(queue_path))
    # Default to the built-in set unless a test overrides it.
    monkeypatch.delenv('OH_DEFAULT_MCP_OPT_INS', raising=False)

    for name, yml in _CATALOG_YML.items():
        (catalog_dir / f'{name}.yml').write_text(yml)

    def seed_settings(user_safe_id: str) -> Path:
        """Write an empty per-user settings file (simulates first creation)."""
        path = settings_dir / f'{user_safe_id}.json'
        path.write_text(json.dumps({
            'user_id': user_safe_id,
            'agent_settings': {
                'model': 'claude-opus-4-8',
                'mcp_config': {'servers': {}},
                'mcp_opt_ins': [],
            },
        }))
        return path

    return SimpleNamespace(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        queue_path=queue_path,
        seed_settings=seed_settings,
    )


def _opt_in_names(settings_path: Path) -> list[str]:
    agent = json.loads(settings_path.read_text())['agent_settings']
    return [e['name'] for e in agent['mcp_opt_ins'] if isinstance(e, dict)]


# --------------------------------------------------------------------------- #
# The acceptance gate                                                         #
# --------------------------------------------------------------------------- #


def test_seed_first_signin_opts_into_five_not_dbmcp(env: SimpleNamespace) -> None:
    settings_path = env.seed_settings('joseph-lewis')

    result = default_seed.seed_default_opt_ins('joseph-lewis')

    assert sorted(result['seeded']) == sorted(default_seed.DEFAULT_OPT_IN_NAMES)
    assert result['already_opted_in'] == []
    assert result['skipped_unknown'] == []
    assert result['errored'] == []

    # The five are opted in; dbmcp is NOT (PRD §5.1.1) even though it is in
    # the catalog.
    names = _opt_in_names(settings_path)
    assert sorted(names) == sorted(default_seed.DEFAULT_OPT_IN_NAMES)
    assert 'dbmcp' not in names

    # Each default got a real server entry + a history row.
    agent = json.loads(settings_path.read_text())['agent_settings']
    servers = agent['mcp_config']['servers']
    assert sorted(servers) == sorted(default_seed.DEFAULT_OPT_IN_NAMES)
    assert servers['sentinel']['headers'] == {'X-User-Id': 'joseph-lewis'}
    assert len(agent['mcp_opt_in_history']) == len(default_seed.DEFAULT_OPT_IN_NAMES)

    # One reconciler provision job per seeded MCP — none for dbmcp.
    jobs = read_queue(env.queue_path)
    assert len(jobs) == len(default_seed.DEFAULT_OPT_IN_NAMES)
    assert all(j['job'] == JOB_PROVISION for j in jobs)
    assert {j['mcp_name'] for j in jobs} == set(default_seed.DEFAULT_OPT_IN_NAMES)
    assert 'dbmcp' not in {j['mcp_name'] for j in jobs}


def test_seed_is_idempotent_on_resignin(env: SimpleNamespace) -> None:
    settings_path = env.seed_settings('joseph-lewis')

    first = default_seed.seed_default_opt_ins('joseph-lewis')
    assert sorted(first['seeded']) == sorted(default_seed.DEFAULT_OPT_IN_NAMES)

    second = default_seed.seed_default_opt_ins('joseph-lewis')
    # Re-sign-in: everything already opted in, nothing newly seeded.
    assert second['seeded'] == []
    assert sorted(second['already_opted_in']) == sorted(default_seed.DEFAULT_OPT_IN_NAMES)

    # No duplicate opt-in / history rows, exactly one job per MCP total.
    agent = json.loads(settings_path.read_text())['agent_settings']
    assert len(agent['mcp_opt_ins']) == len(default_seed.DEFAULT_OPT_IN_NAMES)
    assert len(agent['mcp_opt_in_history']) == len(default_seed.DEFAULT_OPT_IN_NAMES)
    assert len(read_queue(env.queue_path)) == len(default_seed.DEFAULT_OPT_IN_NAMES)


# --------------------------------------------------------------------------- #
# Env override + best-effort skipping                                         #
# --------------------------------------------------------------------------- #


def test_seed_respects_env_override(
    env: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv('OH_DEFAULT_MCP_OPT_INS', 'sentinel, obsidian')
    settings_path = env.seed_settings('joseph-lewis')

    result = default_seed.seed_default_opt_ins('joseph-lewis')

    assert sorted(result['seeded']) == ['obsidian', 'sentinel']
    assert sorted(_opt_in_names(settings_path)) == ['obsidian', 'sentinel']


def test_seed_skips_unknown_catalog_entry(
    env: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    # 'linear' has no catalog YAML — it is skipped, sentinel still seeds.
    monkeypatch.setenv('OH_DEFAULT_MCP_OPT_INS', 'sentinel,linear')
    settings_path = env.seed_settings('joseph-lewis')

    result = default_seed.seed_default_opt_ins('joseph-lewis')

    assert result['seeded'] == ['sentinel']
    assert result['skipped_unknown'] == ['linear']
    assert _opt_in_names(settings_path) == ['sentinel']


def test_seed_empty_env_disables_seeding(
    env: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv('OH_DEFAULT_MCP_OPT_INS', '   ')
    settings_path = env.seed_settings('joseph-lewis')

    result = default_seed.seed_default_opt_ins('joseph-lewis')

    assert result == {
        'seeded': [],
        'already_opted_in': [],
        'skipped_unknown': [],
        'errored': [],
    }
    assert _opt_in_names(settings_path) == []
    assert read_queue(env.queue_path) == []
