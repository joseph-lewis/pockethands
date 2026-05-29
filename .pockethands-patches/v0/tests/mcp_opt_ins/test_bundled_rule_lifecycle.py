"""Tests for the bidirectional bundled-rule lifecycle (T17, PRD §5.3.1 / §5.3.2).

Exit criterion (tracker T17 / PRD §10.2): "opt-IN attaches `mcp-<name>-*.md`;
opt-OUT detaches ONLY this MCP's rules and leaves the user's own + other MCPs'
rules untouched; restore re-attaches; double-toggle is a no-op; a user-edited
bundled rule survives re-attach but is removed on detach; attach/detach failures
don't fail the opt-in/opt-out."

These call the blocking `_do_opt_in` / `_do_opt_out` / `_do_restore` bodies
directly (the auth/router layer is covered by the sibling opt-in/opt-out/restore
tests). On-disk locations — settings, locks, catalog, queue, and the per-user
microagents dir (`OPENHANDS_STATE_DIR`) — are redirected into `tmp_path` via the
env overrides the router reads, so no test touches `/data/openhands` or
`/.openhands`.
"""
from __future__ import annotations

import json
from pathlib import Path
from types import SimpleNamespace

import pytest

from openhands.server.mcp_opt_ins import router as router_module

# Two catalog MCPs that each carry a bundled rule, plus a rules/ dir holding the
# source markdown the lifecycle attaches.
_SENTINEL_YML = """\
name: sentinel
image: built-locally
port: 7777
bundled_rules:
  - rules/sentinel.md
isolation:
  category: C
  cleanup_on_optout:
    strategy: hard_delete_immediate
"""

_OBSIDIAN_YML = """\
name: obsidian
image: built-locally
port: 7778
bundled_rules:
  - rules/obsidian.md
isolation:
  category: C
"""

# A catalog MCP with NO bundled_rules (mirrors dbmcp) — opt-in must attach
# nothing and record an empty list.
_DBMCP_YML = """\
name: dbmcp
image: built-locally
port: 7779
isolation:
  category: B
"""

_SENTINEL_RULE = "# Sentinel\nRun sentinel_review after non-trivial changes.\n"
_OBSIDIAN_RULE = "# Obsidian\nSearch the vault before answering.\n"


def _catalog_entry(name: str) -> dict:
    return router_module._load_catalog_entry(router_module._catalog_dir(), name)


@pytest.fixture
def env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> SimpleNamespace:
    settings_dir = tmp_path / 'settings'
    locks_dir = tmp_path / 'locks'
    catalog_dir = tmp_path / 'catalog'
    state_dir = tmp_path / 'state'
    queue_path = tmp_path / 'reconciler-queue.json'
    settings_dir.mkdir()
    catalog_dir.mkdir()
    (catalog_dir / 'rules').mkdir()

    monkeypatch.setenv('OH_USER_SETTINGS_DIR', str(settings_dir))
    monkeypatch.setenv('OH_USER_LOCKS_DIR', str(locks_dir))
    monkeypatch.setenv('OH_MCP_CATALOG_REPO_PATH', str(catalog_dir))
    monkeypatch.setenv('OPENHANDS_STATE_DIR', str(state_dir))
    monkeypatch.setenv('OH_RECONCILER_QUEUE_PATH', str(queue_path))

    (catalog_dir / 'sentinel.yml').write_text(_SENTINEL_YML)
    (catalog_dir / 'obsidian.yml').write_text(_OBSIDIAN_YML)
    (catalog_dir / 'dbmcp.yml').write_text(_DBMCP_YML)
    (catalog_dir / 'rules' / 'sentinel.md').write_text(_SENTINEL_RULE)
    (catalog_dir / 'rules' / 'obsidian.md').write_text(_OBSIDIAN_RULE)

    def seed(user_safe_id: str, opt_ins: list | None = None) -> Path:
        path = settings_dir / f'{user_safe_id}.json'
        path.write_text(json.dumps({
            'user_id': user_safe_id,
            'agent_settings': {
                'model': 'claude-opus-4-8',
                'mcp_config': {'servers': {}},
                'mcp_opt_ins': opt_ins if opt_ins is not None else [],
            },
        }))
        return path

    def microagents_dir(user_safe_id: str) -> Path:
        return state_dir / 'users' / user_safe_id / 'microagents'

    def read_settings(path: Path) -> dict:
        return json.loads(path.read_text())

    return SimpleNamespace(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        state_dir=state_dir,
        seed=seed,
        microagents_dir=microagents_dir,
        read_settings=read_settings,
    )


# --------------------------------------------------------------------------- #
# Opt-IN attaches the namespaced bundled rule + records it on the entry        #
# --------------------------------------------------------------------------- #


def test_opt_in_attaches_namespaced_rule_and_records_it(env: SimpleNamespace) -> None:
    settings_path = env.seed('alice')

    result = router_module._do_opt_in('alice', 'sentinel', _catalog_entry('sentinel'))

    attached = env.microagents_dir('alice') / 'mcp-sentinel-sentinel.md'
    assert attached.is_file(), 'opt-in must attach mcp-<name>-<stem>.md'
    assert attached.read_text() == _SENTINEL_RULE
    assert result['bundled_rules'] == ['mcp-sentinel-sentinel.md']

    # The filename is recorded on the opt-in entry so detach can be surgical.
    data = env.read_settings(settings_path)
    entry = next(
        e for e in data['agent_settings']['mcp_opt_ins'] if e['name'] == 'sentinel'
    )
    assert entry['bundled_rules'] == ['mcp-sentinel-sentinel.md']


def test_opt_in_no_bundled_rules_attaches_nothing(env: SimpleNamespace) -> None:
    """dbmcp has no bundled_rules — opt-in records an empty list, writes no md."""
    env.seed('alice')

    result = router_module._do_opt_in('alice', 'dbmcp', _catalog_entry('dbmcp'))

    assert result['bundled_rules'] == []
    mdir = env.microagents_dir('alice')
    assert not mdir.exists() or list(mdir.glob('*.md')) == []


# --------------------------------------------------------------------------- #
# Opt-OUT detaches ONLY this MCP's rule, leaving others + user rules untouched #
# --------------------------------------------------------------------------- #


def test_opt_out_detaches_only_this_mcp_rule(env: SimpleNamespace) -> None:
    env.seed('alice')
    router_module._do_opt_in('alice', 'sentinel', _catalog_entry('sentinel'))
    router_module._do_opt_in('alice', 'obsidian', _catalog_entry('obsidian'))

    mdir = env.microagents_dir('alice')
    # The user's own hand-written rule must survive any detach.
    user_rule = mdir / 'my-own-rule.md'
    user_rule.write_text('# mine\n')

    result = router_module._do_opt_out('alice', 'sentinel', _catalog_entry('sentinel'))

    assert result['detached_rules'] == ['mcp-sentinel-sentinel.md']
    assert not (mdir / 'mcp-sentinel-sentinel.md').exists(), 'sentinel rule detached'
    assert (mdir / 'mcp-obsidian-obsidian.md').exists(), "other MCP's rule untouched"
    assert user_rule.exists(), "user's own rule untouched"


# --------------------------------------------------------------------------- #
# Restore re-attaches the rule                                                 #
# --------------------------------------------------------------------------- #


def test_restore_reattaches_rule(env: SimpleNamespace) -> None:
    env.seed('alice')
    router_module._do_opt_in('alice', 'sentinel', _catalog_entry('sentinel'))
    router_module._do_opt_out('alice', 'sentinel', _catalog_entry('sentinel'))

    attached = env.microagents_dir('alice') / 'mcp-sentinel-sentinel.md'
    assert not attached.exists(), 'opt-out removed it first'

    result = router_module._do_restore('alice', 'sentinel', _catalog_entry('sentinel'))

    assert result['restored'] is True
    assert result['bundled_rules'] == ['mcp-sentinel-sentinel.md']
    assert attached.is_file(), 'restore re-attaches the bundled rule'
    assert attached.read_text() == _SENTINEL_RULE


# --------------------------------------------------------------------------- #
# Double-toggle is a no-op (idempotent — never duplicate, never double-delete) #
# --------------------------------------------------------------------------- #


def test_double_opt_in_is_idempotent_no_duplicate(env: SimpleNamespace) -> None:
    settings_path = env.seed('alice')
    router_module._do_opt_in('alice', 'sentinel', _catalog_entry('sentinel'))

    second = router_module._do_opt_in('alice', 'sentinel', _catalog_entry('sentinel'))
    assert second['already_opted_in'] is True

    data = env.read_settings(settings_path)
    sentinel_entries = [
        e for e in data['agent_settings']['mcp_opt_ins'] if e['name'] == 'sentinel'
    ]
    assert len(sentinel_entries) == 1, 'no duplicate opt-in entry'
    md_files = list(env.microagents_dir('alice').glob('mcp-sentinel-*.md'))
    assert len(md_files) == 1, 'no duplicate attached rule'


def test_double_opt_out_is_idempotent_no_double_delete(env: SimpleNamespace) -> None:
    env.seed('alice')
    router_module._do_opt_in('alice', 'sentinel', _catalog_entry('sentinel'))
    router_module._do_opt_out('alice', 'sentinel', _catalog_entry('sentinel'))

    # Second opt-out: not opted in → no-op, no detach work, no crash.
    second = router_module._do_opt_out('alice', 'sentinel', _catalog_entry('sentinel'))
    assert second['already_opted_out'] is True
    assert 'detached_rules' not in second  # the no-op path reports no detach


# --------------------------------------------------------------------------- #
# A user-edited bundled rule survives re-attach but is removed on detach       #
# --------------------------------------------------------------------------- #


def test_user_edited_rule_survives_reattach(env: SimpleNamespace) -> None:
    env.seed('alice')
    router_module._do_opt_in('alice', 'sentinel', _catalog_entry('sentinel'))

    attached = env.microagents_dir('alice') / 'mcp-sentinel-sentinel.md'
    attached.write_text('# my edits\n')  # user customises the bundled rule

    # Re-opting-in (after an opt-out) must NOT clobber the user's edit.
    router_module._do_opt_out('alice', 'sentinel', _catalog_entry('sentinel'))
    # ...but opt-out removes it (it was ours to manage).
    assert not attached.exists()

    # Re-attach on a fresh opt-in writes the catalog content (the edit was
    # detached). To prove never-overwrite, re-create an edited file then opt-in.
    attached.parent.mkdir(parents=True, exist_ok=True)
    attached.write_text('# my edits round 2\n')
    router_module._do_opt_in('alice', 'sentinel', _catalog_entry('sentinel'))
    assert attached.read_text() == '# my edits round 2\n', 'never-overwrite kept edit'


def test_user_edited_rule_removed_on_detach(env: SimpleNamespace) -> None:
    env.seed('alice')
    router_module._do_opt_in('alice', 'sentinel', _catalog_entry('sentinel'))
    attached = env.microagents_dir('alice') / 'mcp-sentinel-sentinel.md'
    attached.write_text('# heavily customised\n')

    router_module._do_opt_out('alice', 'sentinel', _catalog_entry('sentinel'))
    assert not attached.exists(), 'a user-edited bundled rule is still removed on detach'


# --------------------------------------------------------------------------- #
# Attach/detach failures must NOT fail the opt-in / opt-out                    #
# --------------------------------------------------------------------------- #


def test_attach_failure_does_not_fail_opt_in(
    env: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    settings_path = env.seed('alice')

    def _boom(_entry):  # noqa: ANN001
        raise OSError('disk on fire')
    monkeypatch.setattr(router_module, '_bundled_rule_sources', _boom)

    # opt-in still succeeds; bundled_rules is empty (nothing attached).
    result = router_module._do_opt_in('alice', 'sentinel', _catalog_entry('sentinel'))
    assert result['already_opted_in'] is False
    assert result['bundled_rules'] == []
    data = env.read_settings(settings_path)
    names = [e['name'] for e in data['agent_settings']['mcp_opt_ins']]
    assert 'sentinel' in names, 'opt-in persisted despite attach failure'


def test_detach_failure_does_not_fail_opt_out(
    env: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    settings_path = env.seed('alice')
    router_module._do_opt_in('alice', 'sentinel', _catalog_entry('sentinel'))

    # Simulate an unexpected failure deep in detach; opt-out must still complete.
    def _explode(_user):  # noqa: ANN001
        raise RuntimeError('boom')
    monkeypatch.setattr(router_module, '_microagents_dir', _explode)

    result = router_module._do_opt_out('alice', 'sentinel', _catalog_entry('sentinel'))
    assert result['already_opted_out'] is False
    data = env.read_settings(settings_path)
    names = [e['name'] for e in data['agent_settings']['mcp_opt_ins']]
    assert 'sentinel' not in names, 'opt-out persisted despite detach failure'
