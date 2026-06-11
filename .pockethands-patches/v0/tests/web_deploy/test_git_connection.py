"""Unit tests for the per-user `GitConnection` store (`git_connection.py`, T-G2).

These exercise the §3.1 auto-deploy data layer WITHOUT any FastAPI or network: the
record round-trip, the per-user JSON registry, the global identity-free webhook
resolver (`connection_for_event`), migration-safety, secret hygiene (stored hashed
only, constant-time verify), and — the security crux — per-user isolation (user A
can neither read, list, nor delete user B's connection). All against a temp root.

Mirrors `test_web_registry.py` deliberately: `GitConnectionRegistry` is the
`WebRegistry` analogue for connections (T-G1 infra audit §5).
"""
from __future__ import annotations

import json

import pytest

from openhands.server.routes.apk_build_flow import BuildError
from openhands.server.routes import git_connection as gc
from openhands.server.routes.git_connection import (
    GitConnection,
    GitConnectionRegistry,
    hash_secret,
    new_connection_id,
    new_webhook_secret,
)


# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------


def _registry(tmp_path):
    return GitConnectionRegistry(root=tmp_path / 'conn')


def _conn(
    connection_id='gc_one',
    user_id='github:1',
    provider='github',
    repo_full_name='owner/site',
    repo_id='12345',
    branch='main',
    site_slug='mysite',
    secret='top-secret',
    **kw,
):
    return GitConnection(
        connection_id=connection_id,
        user_id=user_id,
        provider=provider,
        repo_full_name=repo_full_name,
        repo_id=repo_id,
        branch=branch,
        site_slug=site_slug,
        webhook_secret_hash=hash_secret(secret),
        installation_id=kw.pop('installation_id', 99),
        created_at=kw.pop('created_at', 1000.0),
        **kw,
    )


# --------------------------------------------------------------------------
# id / secret generators
# --------------------------------------------------------------------------


def test_new_connection_id_is_unique_and_prefixed():
    a, b = new_connection_id(), new_connection_id()
    assert a.startswith('gc_') and b.startswith('gc_')
    assert a != b


def test_new_webhook_secret_is_unique():
    assert new_webhook_secret() != new_webhook_secret()


def test_hash_secret_is_sha256_hex():
    # Byte-for-byte the digest push.models.hash_api_key uses (T-G1 §5 reuse).
    import hashlib
    assert hash_secret('abc') == hashlib.sha256(b'abc').hexdigest()


# --------------------------------------------------------------------------
# Registry round-trip + on-disk layout
# --------------------------------------------------------------------------


def test_put_get_round_trip(tmp_path):
    r = _registry(tmp_path)
    rec = _conn(connection_id='gc_rt', user_id='github:1')
    r.put(rec)
    got = r.get('github:1', 'gc_rt')
    assert got is not None
    assert got.connection_id == 'gc_rt'
    assert got.user_id == 'github:1'
    assert got.repo_id == '12345'
    assert got.branch == 'main'
    assert got.site_slug == 'mysite'
    assert got.auto_deploy_enabled is True


def test_record_path_on_disk(tmp_path):
    r = _registry(tmp_path)
    r.put(_conn(connection_id='gc_disk', user_id='github:1'))
    path = r.record_path('github:1', 'gc_disk')
    assert path.is_file()
    data = json.loads(path.read_text())
    assert data['connection_id'] == 'gc_disk'
    assert data['user_id'] == 'github:1'
    # Plaintext secret is NEVER on disk — only the hash.
    assert 'webhook_secret' not in data or data.get('webhook_secret') is None
    assert data['webhook_secret_hash'] == hash_secret('top-secret')
    assert 'top-secret' not in path.read_text()


def test_to_public_omits_user_id_and_secret(tmp_path):
    pub = _conn().to_public()
    assert pub['connectionId'] == 'gc_one'
    assert pub['repoFullName'] == 'owner/site'
    assert pub['branch'] == 'main'
    assert 'user_id' not in pub
    assert 'userId' not in pub
    assert 'webhook_secret_hash' not in pub
    assert 'webhookSecretHash' not in pub


# --------------------------------------------------------------------------
# Secret hygiene (PRD §5.3) — stored hashed, constant-time verify
# --------------------------------------------------------------------------


def test_secret_matches_true_for_correct_secret(tmp_path):
    rec = _conn(secret='hunter2')
    assert GitConnectionRegistry.secret_matches(rec, 'hunter2') is True


def test_secret_matches_false_for_wrong_secret(tmp_path):
    rec = _conn(secret='hunter2')
    assert GitConnectionRegistry.secret_matches(rec, 'wrong') is False
    assert GitConnectionRegistry.secret_matches(rec, '') is False


def test_secret_matches_false_when_no_hash():
    rec = _conn()
    rec.webhook_secret_hash = ''
    assert GitConnectionRegistry.secret_matches(rec, 'anything') is False


# --------------------------------------------------------------------------
# Global webhook resolver (PRD §3.3 step 4) — no caller identity
# --------------------------------------------------------------------------


def test_connection_for_event_resolves_by_provider_repo_branch(tmp_path):
    r = _registry(tmp_path)
    r.put(_conn(connection_id='gc_a', user_id='github:1', repo_id='777', branch='main'))
    got = r.connection_for_event('github', '777', 'main')
    assert got is not None
    assert got.connection_id == 'gc_a'
    assert got.user_id == 'github:1'  # owner comes from the ROW, not the event


def test_connection_for_event_repo_id_match_is_string_safe(tmp_path):
    r = _registry(tmp_path)
    # repo_id stored as int vs queried as str (provider payloads vary) — must match.
    r.put(_conn(connection_id='gc_int', repo_id=777, branch='main'))
    assert r.connection_for_event('github', '777', 'main') is not None
    assert r.connection_for_event('github', 777, 'main') is not None


def test_connection_for_event_no_match_returns_none(tmp_path):
    r = _registry(tmp_path)
    r.put(_conn(repo_id='777', branch='main'))
    assert r.connection_for_event('github', '777', 'other-branch') is None  # wrong branch
    assert r.connection_for_event('github', '999', 'main') is None          # wrong repo
    assert r.connection_for_event('gitlab', '777', 'main') is None          # wrong provider


def test_connection_for_event_skips_disabled_by_default(tmp_path):
    r = _registry(tmp_path)
    r.put(_conn(repo_id='777', branch='main', auto_deploy_enabled=False))
    # Paused connection → no auto-deploy (200 no-op at the endpoint).
    assert r.connection_for_event('github', '777', 'main') is None
    # ...but still discoverable when the caller asks for disabled too.
    assert r.connection_for_event('github', '777', 'main', enabled_only=False) is not None


def test_connection_for_event_blank_args_return_none(tmp_path):
    r = _registry(tmp_path)
    r.put(_conn(repo_id='777', branch='main'))
    assert r.connection_for_event('', '777', 'main') is None
    assert r.connection_for_event('github', '', 'main') is None
    assert r.connection_for_event('github', '777', '') is None


# --------------------------------------------------------------------------
# Per-user isolation (PRD §5 — the security crux)
# --------------------------------------------------------------------------


def test_get_is_owner_scoped(tmp_path):
    r = _registry(tmp_path)
    r.put(_conn(connection_id='gc_s', user_id='github:A'))
    assert r.get('github:A', 'gc_s') is not None
    # User B cannot read user A's connection → None (router maps to 404).
    assert r.get('github:B', 'gc_s') is None


def test_delete_is_owner_scoped(tmp_path):
    r = _registry(tmp_path)
    r.put(_conn(connection_id='gc_s', user_id='github:A'))
    assert r.delete('github:B', 'gc_s') is False
    assert r.get('github:A', 'gc_s') is not None  # still there
    assert r.delete('github:A', 'gc_s') is True
    assert r.get('github:A', 'gc_s') is None


def test_delete_absent_returns_false(tmp_path):
    r = _registry(tmp_path)
    assert r.delete('github:A', 'nope') is False


def test_list_for_user_only_returns_own(tmp_path):
    r = _registry(tmp_path)
    r.put(_conn(connection_id='gc_a1', user_id='github:A'))
    r.put(_conn(connection_id='gc_a2', user_id='github:A'))
    r.put(_conn(connection_id='gc_b1', user_id='github:B'))
    a_ids = {c.connection_id for c in r.list_for_user('github:A')}
    b_ids = {c.connection_id for c in r.list_for_user('github:B')}
    assert a_ids == {'gc_a1', 'gc_a2'}
    assert b_ids == {'gc_b1'}


def test_list_for_user_empty_when_none(tmp_path):
    r = _registry(tmp_path)
    assert r.list_for_user('github:nobody') == []


def test_get_rejects_tampered_owner_field(tmp_path):
    # Defence-in-depth: a file moved into A's dir but stamped user_id=B reads as None
    # for A (stored owner authoritative, never the dir name) — mirror web_registry.
    r = _registry(tmp_path)
    rec = _conn(connection_id='gc_tamper', user_id='github:B')
    path = r.record_path('github:A', 'gc_tamper')  # placed under A's dir
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({**rec.__dict__}), encoding='utf-8')
    assert r.get('github:A', 'gc_tamper') is None


# --------------------------------------------------------------------------
# all_records — admin enumeration
# --------------------------------------------------------------------------


def test_all_records_spans_users(tmp_path):
    r = _registry(tmp_path)
    r.put(_conn(connection_id='gc_a', user_id='github:A'))
    r.put(_conn(connection_id='gc_b', user_id='github:B'))
    ids = {c.connection_id for c in r.all_records()}
    assert ids == {'gc_a', 'gc_b'}


def test_all_records_empty_root(tmp_path):
    r = _registry(tmp_path)
    assert r.all_records() == []


def test_all_records_skips_record_without_user_id(tmp_path):
    r = _registry(tmp_path)
    r.put(_conn(connection_id='gc_ok', user_id='github:A'))
    # A stray file with no user_id is skipped (can't attribute an owner).
    bad = r._user_dir('github:A') / 'stray.json'
    bad.write_text(json.dumps({'connection_id': 'stray'}), encoding='utf-8')
    ids = {c.connection_id for c in r.all_records()}
    assert ids == {'gc_ok'}


# --------------------------------------------------------------------------
# Migration-safety (PRD T-G2 "migration-safe") — tolerate old/new schemas
# --------------------------------------------------------------------------


def test_from_dict_ignores_unknown_keys(tmp_path):
    # A record written by a FUTURE schema (extra key) still loads.
    r = _registry(tmp_path)
    rec = _conn(connection_id='gc_fwd', user_id='github:1')
    data = {**rec.__dict__, 'some_future_field': 'ignored'}
    path = r.record_path('github:1', 'gc_fwd')
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data), encoding='utf-8')
    got = r.get('github:1', 'gc_fwd')
    assert got is not None
    assert not hasattr(got, 'some_future_field')


def test_from_dict_tolerates_missing_optional_keys(tmp_path):
    # A record written by an OLDER schema (no last_* fields) still loads with defaults.
    r = _registry(tmp_path)
    minimal = {
        'connection_id': 'gc_old',
        'user_id': 'github:1',
        'provider': 'gitlab',
        'repo_full_name': 'owner/legacy',
        'repo_id': '42',
        'branch': 'develop',
        'site_slug': 'legacy',
        'webhook_secret_hash': hash_secret('s'),
    }
    path = r.record_path('github:1', 'gc_old')
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(minimal), encoding='utf-8')
    got = r.get('github:1', 'gc_old')
    assert got is not None
    assert got.provider == 'gitlab'
    assert got.installation_id is None
    assert got.gitlab_project_hook_id is None
    assert got.auto_deploy_enabled is True
    assert got.last_deployed_commit is None


# --------------------------------------------------------------------------
# Identity guards + root env override
# --------------------------------------------------------------------------


def test_invalid_user_id_raises(tmp_path):
    r = _registry(tmp_path)
    with pytest.raises(BuildError) as ei:
        r.record_path('', 'gc_x')
    assert ei.value.status == 422


def test_invalid_connection_id_raises(tmp_path):
    r = _registry(tmp_path)
    with pytest.raises(BuildError) as ei:
        r.record_path('github:1', '..')
    assert ei.value.status == 422


def test_connection_root_env_override(tmp_path, monkeypatch):
    monkeypatch.setenv('POCKETHANDS_GIT_CONNECTION_ROOT', str(tmp_path / 'custom'))
    assert gc.git_connection_root() == tmp_path / 'custom'
