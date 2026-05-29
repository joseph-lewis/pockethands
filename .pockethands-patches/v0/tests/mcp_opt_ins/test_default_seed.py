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


# --------------------------------------------------------------------------- #
# Catalog-derived default (admin requirement: all catalog MCPs ON except dbmcp) #
# --------------------------------------------------------------------------- #


def test_default_is_catalog_minus_dbmcp_when_env_unset(
    env: SimpleNamespace,
) -> None:
    # OH_DEFAULT_MCP_OPT_INS unset (the env fixture deletes it) → derive from the
    # six-entry catalog minus the built-in dbmcp exclusion → the five generals.
    names = default_seed.default_opt_in_names()
    assert sorted(names) == ['marionette', 'mempalace', 'obsidian', 'playwright', 'sentinel']
    assert 'dbmcp' not in names


def test_new_catalog_mcp_auto_enrolls_in_default(
    env: SimpleNamespace,
) -> None:
    # Drop a brand-new catalog YAML; with no code change it must become default-ON.
    (env.catalog_dir / 'firecrawl.yml').write_text(
        'name: firecrawl\nimage: built-locally\nport: 7300\nisolation:\n  category: C\n'
    )
    names = default_seed.default_opt_in_names()
    assert 'firecrawl' in names
    assert 'dbmcp' not in names  # exclusion still holds


def test_exclude_env_overrides_which_mcps_are_opt_in_only(
    env: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Exclude playwright instead of dbmcp → dbmcp becomes default-ON, playwright not.
    monkeypatch.setenv('OH_DEFAULT_MCP_EXCLUDE', 'playwright')
    names = default_seed.default_opt_in_names()
    assert 'dbmcp' in names
    assert 'playwright' not in names


def test_empty_exclude_env_makes_every_catalog_mcp_default_on(
    env: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Empty exclusion → ALL six catalog MCPs default-ON (dbmcp included).
    monkeypatch.setenv('OH_DEFAULT_MCP_EXCLUDE', '')
    names = default_seed.default_opt_in_names()
    assert sorted(names) == ['dbmcp', 'marionette', 'mempalace', 'obsidian', 'playwright', 'sentinel']


def test_explicit_opt_ins_env_wins_over_catalog(
    env: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    # When OH_DEFAULT_MCP_OPT_INS is set it is authoritative; catalog not consulted.
    monkeypatch.setenv('OH_DEFAULT_MCP_OPT_INS', 'sentinel')
    monkeypatch.setenv('OH_DEFAULT_MCP_EXCLUDE', '')  # ignored when explicit list set
    assert default_seed.default_opt_in_names() == ['sentinel']


# --------------------------------------------------------------------------- #
# Raw-id wrapper used by the first-sign-in settings hook                       #
# --------------------------------------------------------------------------- #


def test_seed_for_user_sanitises_raw_github_id(
    env: SimpleNamespace,
) -> None:
    # github:42229769 → github-42229769 (the opt-in subsystem's id); the seeded
    # file is written at <settings_dir>/github-42229769.json.
    env.seed_settings('github-42229769')
    result = default_seed.seed_default_opt_ins_for_user('github:42229769')
    assert sorted(result['seeded']) == ['marionette', 'mempalace', 'obsidian', 'playwright', 'sentinel']
    assert (env.settings_dir / 'github-42229769.json').exists()


def test_seed_for_user_noop_on_anonymous(
    env: SimpleNamespace,
) -> None:
    # An empty / unsanitisable raw id never touches disk.
    result = default_seed.seed_default_opt_ins_for_user('')
    assert result['seeded'] == []
    assert result['skipped_unknown'] == ['']
