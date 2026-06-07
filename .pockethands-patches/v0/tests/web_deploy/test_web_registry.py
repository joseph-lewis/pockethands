"""Unit tests for the slug allocator + per-user site registry (`web_registry.py`, T-W4).

These exercise the §2.3 "Vercel name" data layer WITHOUT any FastAPI or network:
the slug suggester reuse, the reserved denylist (static seed + env-injected Caddy
hosts), collision auto-suffixing, the per-user JSON registry round-trip, and — the
security crux — per-user isolation (user A can neither read nor delete user B's
slug). All against a temp registry root.
"""
from __future__ import annotations

import json

import pytest

from openhands.server.routes.apk_build_flow import BuildError
from openhands.server.routes import web_registry as reg
from openhands.server.routes.web_registry import (
    WebRegistry,
    WebSiteRecord,
    reserved_slugs,
)


# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------


def _registry(tmp_path, rand=lambda: 'xyz'):
    """A registry rooted in a temp dir with a deterministic collision suffix."""
    return WebRegistry(root=tmp_path / 'reg', rand=rand)


def _record(slug='mysite', user_id='github:1', repo='owner/mysite', **kw):
    return WebSiteRecord(
        slug=slug, user_id=user_id, repo=repo,
        git_provider=kw.pop('git_provider', 'github'),
        created_at=kw.pop('created_at', 1000.0),
        expires_at=kw.pop('expires_at', 1000.0 + 90 * 24 * 3600),
        kind=kw.pop('kind', 'vite'),
        url=kw.pop('url', f'https://{slug}.jeltechsolutions.com'),
        **kw,
    )


# --------------------------------------------------------------------------
# Reserved denylist (PRD §2.3)
# --------------------------------------------------------------------------


def test_reserved_seed_present():
    rs = reserved_slugs()
    for name in ('oh', 'ai', 'ai2', 'www', 'api', 'admin', 'app'):
        assert name in rs


def test_reserved_extra_from_env(monkeypatch):
    monkeypatch.setenv('POCKETHANDS_WEB_RESERVED_EXTRA', 'storefront, MyHost  another')
    rs = reserved_slugs()
    assert 'storefront' in rs
    assert 'myhost' in rs  # slugified
    assert 'another' in rs


def test_reserved_extra_blank_is_noop(monkeypatch):
    monkeypatch.delenv('POCKETHANDS_WEB_RESERVED_EXTRA', raising=False)
    assert 'oh' in reserved_slugs()


# --------------------------------------------------------------------------
# Availability + suggester
# --------------------------------------------------------------------------


def test_is_available_for_fresh_slug(tmp_path):
    r = _registry(tmp_path)
    assert r.is_available('brandnew') is True


def test_is_available_false_for_reserved(tmp_path):
    r = _registry(tmp_path)
    assert r.is_available('api') is False
    assert r.is_available('oh') is False


def test_is_available_false_for_invalid(tmp_path):
    r = _registry(tmp_path)
    assert r.is_available('!!!') is False
    assert r.is_available('') is False


def test_allocate_derives_from_repo(tmp_path):
    r = _registry(tmp_path)
    assert r.allocate_slug(None, 'github:1', repo='owner/my-cool-site') == 'my-cool-site'


def test_allocate_uses_module_dir_for_monorepo(tmp_path):
    r = _registry(tmp_path)
    slug = r.allocate_slug(None, 'github:1', repo='owner/mono', module_dir='apps/storefront')
    assert slug == 'storefront'


def test_allocate_derived_reserved_gets_app_suffix(tmp_path):
    r = _registry(tmp_path)
    # A repo literally named a reserved slug → softened (not rejected) since the
    # user didn't explicitly ask for it.
    assert r.allocate_slug(None, 'github:1', repo='owner/api') == 'api-app'


# --------------------------------------------------------------------------
# Reserved rejection on EXPLICIT request (PRD §2.3 — denylist)
# --------------------------------------------------------------------------


def test_allocate_explicit_reserved_rejected(tmp_path):
    r = _registry(tmp_path)
    with pytest.raises(BuildError) as ei:
        r.allocate_slug('api', 'github:1', repo='owner/whatever')
    assert ei.value.reason == 'invalid_slug'
    assert ei.value.status == 409


def test_allocate_explicit_reserved_via_env(tmp_path, monkeypatch):
    monkeypatch.setenv('POCKETHANDS_WEB_RESERVED_EXTRA', 'fenced')
    r = _registry(tmp_path)
    with pytest.raises(BuildError):
        r.allocate_slug('fenced', 'github:1')


def test_allocate_empty_request_no_repo_raises(tmp_path):
    r = _registry(tmp_path)
    with pytest.raises(BuildError) as ei:
        r.allocate_slug('!!!', 'github:1', repo='')
    assert ei.value.reason == 'invalid_slug'


# --------------------------------------------------------------------------
# Collision auto-suffix (PRD §2.3)
# --------------------------------------------------------------------------


def test_allocate_collision_across_users_gets_suffix(tmp_path):
    r = _registry(tmp_path, rand=lambda: 'a4f')
    first = r.allocate_slug('mysite', 'github:1')
    r.put(_record(slug=first, user_id='github:1'))
    second = r.allocate_slug('mysite', 'github:2')  # different user, same name
    assert first == 'mysite'
    assert second == 'mysite-a4f'
    assert second != first


def test_allocate_same_user_reuses_slug(tmp_path):
    r = _registry(tmp_path)
    slug = r.allocate_slug('mysite', 'github:1')
    r.put(_record(slug=slug, user_id='github:1'))
    # A re-deploy by the SAME user keeps the slug (no suffix).
    assert r.allocate_slug('mysite', 'github:1') == 'mysite'


def test_allocate_suffix_stays_within_max_len(tmp_path):
    long = 'a' * 40
    r = _registry(tmp_path, rand=lambda: 'a4f')
    first = r.allocate_slug(long, 'github:1')
    r.put(_record(slug=first, user_id='github:1'))
    second = r.allocate_slug(long, 'github:2')
    assert len(second) <= reg.SLUG_MAX_LEN
    assert second.endswith('-a4f')


# --------------------------------------------------------------------------
# Registry round-trip + slug_owner authority
# --------------------------------------------------------------------------


def test_put_get_round_trip(tmp_path):
    r = _registry(tmp_path)
    rec = _record(slug='roundtrip', user_id='github:1')
    r.put(rec)
    got = r.get('github:1', 'roundtrip')
    assert got is not None
    assert got.slug == 'roundtrip'
    assert got.user_id == 'github:1'
    assert got.kind == 'vite'
    assert got.expires_at == rec.expires_at


def test_record_path_on_disk(tmp_path):
    r = _registry(tmp_path)
    r.put(_record(slug='ondisk', user_id='github:1'))
    path = r.record_path('github:1', 'ondisk')
    assert path.is_file()
    data = json.loads(path.read_text())
    assert data['slug'] == 'ondisk'
    assert data['user_id'] == 'github:1'


def test_slug_owner_uses_stored_user_id_not_dirname(tmp_path):
    r = _registry(tmp_path)
    r.put(_record(slug='shared', user_id='github:1'))
    assert r.slug_owner('shared') == 'github:1'
    assert r.slug_owner('nobody') is None


def test_to_public_omits_nothing_sensitive(tmp_path):
    rec = _record(slug='pub', user_id='github:1')
    pub = rec.to_public()
    assert pub['slug'] == 'pub'
    assert 'user_id' not in pub  # the caller already knows it's theirs
    assert pub['url'] == 'https://pub.jeltechsolutions.com'


# --------------------------------------------------------------------------
# Per-user isolation (PRD §5 — the security crux)
# --------------------------------------------------------------------------


def test_get_is_owner_scoped(tmp_path):
    r = _registry(tmp_path)
    r.put(_record(slug='secret', user_id='github:A'))
    assert r.get('github:A', 'secret') is not None
    # User B cannot read user A's slug → None (router maps to 404).
    assert r.get('github:B', 'secret') is None


def test_delete_is_owner_scoped(tmp_path):
    r = _registry(tmp_path)
    r.put(_record(slug='secret', user_id='github:A'))
    # User B cannot delete user A's slug.
    assert r.delete('github:B', 'secret') is False
    assert r.get('github:A', 'secret') is not None  # still there
    # The owner can.
    assert r.delete('github:A', 'secret') is True
    assert r.get('github:A', 'secret') is None


def test_delete_absent_returns_false(tmp_path):
    r = _registry(tmp_path)
    assert r.delete('github:A', 'nope') is False


def test_list_for_user_only_returns_own(tmp_path):
    r = _registry(tmp_path)
    r.put(_record(slug='a-one', user_id='github:A'))
    r.put(_record(slug='a-two', user_id='github:A'))
    r.put(_record(slug='b-one', user_id='github:B'))
    a_slugs = {rec.slug for rec in r.list_for_user('github:A')}
    b_slugs = {rec.slug for rec in r.list_for_user('github:B')}
    assert a_slugs == {'a-one', 'a-two'}
    assert b_slugs == {'b-one'}


def test_list_for_user_empty_when_none(tmp_path):
    r = _registry(tmp_path)
    assert r.list_for_user('github:nobody') == []


# --------------------------------------------------------------------------
# live_record — the global, expiry-aware lookup behind /web/tls-ask (T-W6)
# --------------------------------------------------------------------------


def test_live_record_returns_non_expired(tmp_path):
    r = _registry(tmp_path)
    # created 1000, expires 1000 + 90d; "now" well within the window.
    r.put(_record(slug='livesite', user_id='github:1'))
    rec = r.live_record('livesite', now=1000.0 + 24 * 3600)
    assert rec is not None
    assert rec.slug == 'livesite'
    assert rec.user_id == 'github:1'


def test_live_record_global_no_caller_identity(tmp_path):
    # No owner_user passed — resolves across users (Caddy/the reaper have no JWT).
    r = _registry(tmp_path)
    r.put(_record(slug='ownedbyb', user_id='github:B'))
    assert r.live_record('ownedbyb', now=1000.0 + 24 * 3600) is not None


def test_live_record_expired_is_none(tmp_path):
    r = _registry(tmp_path)
    r.put(_record(slug='oldsite', user_id='github:1'))
    # past expiresAt → not live (the reaper/tls-ask must 404 it).
    assert r.live_record('oldsite', now=1000.0 + 91 * 24 * 3600) is None


def test_live_record_unknown_is_none(tmp_path):
    r = _registry(tmp_path)
    assert r.live_record('neverpublished', now=2000.0) is None


def test_live_record_reserved_is_none(tmp_path):
    r = _registry(tmp_path)
    # A reserved label can never be a live site (defence-in-depth on the gate).
    assert r.live_record('oh', now=2000.0) is None
    assert r.live_record('api', now=2000.0) is None


def test_live_record_blank_slug_is_none(tmp_path):
    r = _registry(tmp_path)
    assert r.live_record('', now=2000.0) is None
    assert r.live_record('!!!', now=2000.0) is None


def test_live_record_no_expiry_is_live(tmp_path):
    r = _registry(tmp_path)
    r.put(_record(slug='forever', user_id='github:1', expires_at=None))
    assert r.live_record('forever', now=9e12) is not None


# --------------------------------------------------------------------------
# Registry root env override
# --------------------------------------------------------------------------


def test_registry_root_env_override(tmp_path, monkeypatch):
    monkeypatch.setenv('POCKETHANDS_WEB_REGISTRY_ROOT', str(tmp_path / 'custom'))
    assert reg.web_registry_root() == tmp_path / 'custom'
