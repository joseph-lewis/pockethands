"""Tests for the per-project settings store (GoCode Project Settings PRD §4.1).

Task T-A2 (server store): a per-user GLOBAL blob + per-repo OVERRIDE rows keyed
by a stable ``repo_key``, mirroring the Notify store. We pin:

- ``init_db`` creates BOTH new tables (and existing tables stay untouched).
- ``repo_key`` normalisation: the ssh and https clone forms of one repo derive
  an IDENTICAL key (PRD §2.5) and therefore address the SAME override row.
- Global upsert/read: one row per user, deep-merged diffs, defaults filled.
- Override upsert/read/delete round-trip; delete reports hit/miss.
- Per-user isolation: a user only ever sees their own global + override rows.
- ``effective_project_settings`` = default ← global ← override deep-merge.

These run against a temp SQLite DB with no FastAPI — the store depends only on
the ORM + the pure schema module.
"""
from __future__ import annotations

from pathlib import Path

import pytest

pytest.importorskip('sqlalchemy')

from sqlalchemy import inspect  # noqa: E402

from openhands.server.push.models import (  # noqa: E402
    DeviceToken,
    init_db,
    make_engine,
    make_session_factory,
)
from openhands.server.push.project_settings_store import (  # noqa: E402
    delete_override,
    effective_project_settings,
    list_overrides,
    normalize_remote_url,
    read_global_blob,
    read_override,
    repo_key_for_remote,
    repo_key_from_normalized,
    upsert_override,
    write_global,
)


def _factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'push-project-settings.db'))
    init_db(engine)
    return engine, make_session_factory(engine)


# --------------------------------------------------------------------------
# init_db creates the new tables alongside the existing ones
# --------------------------------------------------------------------------


def test_init_db_creates_project_settings_tables(tmp_path):
    engine, _ = _factory(tmp_path)
    tables = set(inspect(engine).get_table_names())
    assert {'project_settings', 'project_settings_overrides'} <= tables
    # existing tables untouched
    assert {'device_tokens', 'notify_settings', 'notify_project_settings'} <= tables


def test_overrides_user_id_index_exists(tmp_path):
    engine, _ = _factory(tmp_path)
    idx_names = {
        ix['name'] for ix in inspect(engine).get_indexes('project_settings_overrides')
    }
    assert 'ix_project_settings_overrides_user_id' in idx_names


# --------------------------------------------------------------------------
# repo_key normalisation — ssh/https equivalence (PRD §2.5)
# --------------------------------------------------------------------------


def test_normalize_ssh_and_https_canonicalise_identically():
    ssh = normalize_remote_url('git@github.com:owner/repo.git')
    https = normalize_remote_url('https://github.com/owner/repo.git')
    assert ssh == https == 'github.com/owner/repo'


def test_normalize_strips_scheme_userinfo_port_and_dotgit():
    assert (
        normalize_remote_url('ssh://git@GitHub.com:22/Owner/Repo.git')
        == 'github.com/owner/repo'
    )
    assert (
        normalize_remote_url('https://x-access-token:tok@github.com/owner/repo.git')
        == 'github.com/owner/repo'
    )
    assert normalize_remote_url('') == ''
    assert normalize_remote_url('   ') == ''


def test_repo_key_for_remote_ssh_equals_https():
    k_ssh = repo_key_for_remote('git@github.com:owner/repo.git')
    k_https = repo_key_for_remote('https://github.com/owner/repo')
    assert k_ssh == k_https
    assert k_ssh == repo_key_from_normalized('github.com/owner/repo')
    assert len(k_ssh) == 16
    assert repo_key_for_remote('') == ''


def test_ssh_and_https_address_the_same_override_row(tmp_path):
    """Upsert under the ssh-derived key, read under the https-derived key."""
    _, factory = _factory(tmp_path)
    key_ssh = repo_key_for_remote('git@github.com:owner/repo.git')
    key_https = repo_key_for_remote('https://github.com/owner/repo.git')
    assert key_ssh == key_https  # the whole point

    upsert_override(
        factory, 'github:1', key_ssh, {'git_publish': {'mode': 'create_pr'}}
    )
    # The https clone of the same repo resolves the same row.
    got = read_override(factory, 'github:1', key_https)
    assert got == {'git_publish': {'mode': 'create_pr'}}


# --------------------------------------------------------------------------
# Global blob — one row per user, deep-merge diffs, defaults filled
# --------------------------------------------------------------------------


def test_write_global_then_read_blob_round_trip(tmp_path):
    _, factory = _factory(tmp_path)
    merged = write_global(
        factory,
        'github:1',
        {'git_publish': {'default_branch': 'dev'}},
        updated_by='app',
    )
    # full canonical blob returned, version stamped, defaults present
    assert merged['version'] == 1
    assert merged['git_publish']['default_branch'] == 'dev'
    assert merged['git_publish']['mode'] == 'merge_push'  # default preserved
    assert merged['git_publish']['auto_on_finish'] is False
    # raw stored blob holds ONLY the user-set keys
    assert read_global_blob(factory, 'github:1') == {
        'git_publish': {'default_branch': 'dev'}
    }


def test_write_global_is_upsert_and_deep_merges(tmp_path):
    _, factory = _factory(tmp_path)
    write_global(factory, 'github:1', {'git_publish': {'default_branch': 'dev'}})
    write_global(factory, 'github:1', {'git_publish': {'mode': 'create_pr'}})
    stored = read_global_blob(factory, 'github:1')
    # both keys survive the merge (no clobber); still one row
    assert stored == {'git_publish': {'default_branch': 'dev', 'mode': 'create_pr'}}
    assert len(list_overrides(factory, 'github:1')) == 0  # global != override


def test_read_global_blob_absent_is_empty(tmp_path):
    _, factory = _factory(tmp_path)
    assert read_global_blob(factory, 'nobody') == {}


# --------------------------------------------------------------------------
# Override upsert / read / delete
# --------------------------------------------------------------------------


def test_override_upsert_read_delete(tmp_path):
    _, factory = _factory(tmp_path)
    upsert_override(
        factory,
        'github:1',
        'repokey0001',
        {'git_publish': {'auto_on_finish': True}},
        repo_label='owner/repo',
    )
    assert read_override(factory, 'github:1', 'repokey0001') == {
        'git_publish': {'auto_on_finish': True}
    }
    rows = list_overrides(factory, 'github:1')
    assert len(rows) == 1
    assert rows[0]['repo_label'] == 'owner/repo'

    # second upsert deep-merges
    upsert_override(
        factory, 'github:1', 'repokey0001', {'git_publish': {'mode': 'create_pr'}}
    )
    assert read_override(factory, 'github:1', 'repokey0001') == {
        'git_publish': {'auto_on_finish': True, 'mode': 'create_pr'}
    }

    assert delete_override(factory, 'github:1', 'repokey0001') is True
    assert read_override(factory, 'github:1', 'repokey0001') is None
    # deleting again is a clean miss
    assert delete_override(factory, 'github:1', 'repokey0001') is False


def test_read_override_absent_is_none_not_empty(tmp_path):
    _, factory = _factory(tmp_path)
    assert read_override(factory, 'github:1', 'nope') is None


# --------------------------------------------------------------------------
# Per-user isolation (PRD §A7)
# --------------------------------------------------------------------------


def test_per_user_isolation_global_and_override(tmp_path):
    _, factory = _factory(tmp_path)
    # same repo_key, two users — independent override rows
    upsert_override(factory, 'github:A', 'shared', {'git_publish': {'mode': 'create_pr'}})
    upsert_override(factory, 'github:B', 'shared', {'git_publish': {'mode': 'merge_push'}})
    assert read_override(factory, 'github:A', 'shared') == {
        'git_publish': {'mode': 'create_pr'}
    }
    assert read_override(factory, 'github:B', 'shared') == {
        'git_publish': {'mode': 'merge_push'}
    }

    # global blobs are per-user too
    write_global(factory, 'github:A', {'git_publish': {'default_branch': 'a-main'}})
    write_global(factory, 'github:B', {'git_publish': {'default_branch': 'b-main'}})
    assert read_global_blob(factory, 'github:A') == {
        'git_publish': {'default_branch': 'a-main'}
    }
    assert read_global_blob(factory, 'github:B') == {
        'git_publish': {'default_branch': 'b-main'}
    }

    # a user's listing never leaks another user's rows
    a_keys = {r['repo_key'] for r in list_overrides(factory, 'github:A')}
    b_keys = {r['repo_key'] for r in list_overrides(factory, 'github:B')}
    assert a_keys == {'shared'} and b_keys == {'shared'}
    # cross-user delete is a clean miss (never touches the other row)
    assert delete_override(factory, 'github:A', 'nonexistent-for-A') is False


# --------------------------------------------------------------------------
# effective_project_settings = default ← global ← override
# --------------------------------------------------------------------------


def test_effective_defaults_when_nothing_stored(tmp_path):
    _, factory = _factory(tmp_path)
    eff = effective_project_settings(factory, 'github:1')
    assert eff['version'] == 1
    assert eff['git_publish'] == {
        'default_branch': None,
        'mode': 'merge_push',
        'auto_on_finish': False,
        'allow_protected_branch': False,
    }
    # llm + push defaults present too
    assert eff['llm']['default_profile'] is None
    assert eff['push']['autopilot_finished'] is True


def test_effective_layers_global_then_override(tmp_path):
    _, factory = _factory(tmp_path)
    write_global(factory, 'github:1', {'git_publish': {'default_branch': 'dev'}})
    upsert_override(
        factory, 'github:1', 'repokey0001', {'git_publish': {'mode': 'create_pr'}}
    )
    eff = effective_project_settings(factory, 'github:1', 'repokey0001')
    # global default_branch survives, override mode wins, defaults fill the rest
    assert eff['git_publish']['default_branch'] == 'dev'
    assert eff['git_publish']['mode'] == 'create_pr'
    assert eff['git_publish']['auto_on_finish'] is False

    # without the override, only the global layer applies
    eff_global = effective_project_settings(factory, 'github:1')
    assert eff_global['git_publish']['default_branch'] == 'dev'
    assert eff_global['git_publish']['mode'] == 'merge_push'


def test_effective_is_a_pure_read_no_row_creation(tmp_path):
    _, factory = _factory(tmp_path)
    effective_project_settings(factory, 'github:1', 'repokey0001')
    # reading the effective settings must NOT upsert an override row
    assert read_override(factory, 'github:1', 'repokey0001') is None
    assert list_overrides(factory, 'github:1') == []


# --------------------------------------------------------------------------
# No regression on an existing table
# --------------------------------------------------------------------------


def test_device_tokens_unaffected(tmp_path):
    from sqlalchemy import select

    _, factory = _factory(tmp_path)
    with factory() as s:
        s.add(DeviceToken(user_id='github:1', fcm_token='tok', platform='android'))
        s.commit()
    with factory() as s:
        rows = list(s.scalars(select(DeviceToken)))
        assert len(rows) == 1 and rows[0].fcm_token == 'tok'
