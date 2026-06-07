"""Unit tests for Host-header routing + the live static site (`web_host.py`, T-W5).

These exercise the §3.5 routing decision and the §3.3 static-serve plan WITHOUT a
live socket or any web framework (FastAPI/Starlette are not installed on the dev
box — `web_host` is a raw-ASGI middleware that imports zero framework):

* `decide_host_route` — slug subdomain → serve; reserved/apex/multi-level/foreign
  host → fall through to the normal app (so `oh.jeltechsolutions.com` still works).
* `resolve_request_path` — normalization + the REQUIRED path-traversal rejection.
* `resolve_site_file` / `site_serve_plan` — happy path, SPA fallback, MIME, cache,
  unknown + expired slug 404s, and traversal blocked end-to-end against a temp
  registry + temp published bundles.
"""
from __future__ import annotations

import pytest

from openhands.server.routes.web_host import (
    RouteDecision,
    ServePlan,
    cache_control_for,
    content_type_for,
    decide_host_route,
    is_compressible,
    looks_hashed,
    not_found_html,
    resolve_request_path,
    resolve_site_file,
    site_serve_plan,
    tls_ask_is_live,
)
from openhands.server.routes.web_registry import (
    WebRegistry,
    WebSiteRecord,
    reserved_slugs,
)

BASE = 'jeltechsolutions.com'
RESERVED = reserved_slugs()


# --------------------------------------------------------------------------
# decide_host_route (PRD §3.5)
# --------------------------------------------------------------------------


def _decide(host):
    return decide_host_route(host, base_domain=BASE, reserved=RESERVED)


def test_slug_subdomain_is_a_site():
    d = _decide('mvrassist.jeltechsolutions.com')
    assert d == RouteDecision('site', 'mvrassist')


def test_slug_host_strips_port_and_case_and_trailing_dot():
    assert _decide('MyApp.jeltechsolutions.com:443').slug == 'myapp'
    assert _decide('myapp.jeltechsolutions.com.').slug == 'myapp'


@pytest.mark.parametrize('label', ['oh', 'www', 'api', 'ai2', 'admin', 'app'])
def test_reserved_labels_fall_through(label):
    # oh.jeltechsolutions.com etc. MUST keep serving the normal OpenHands app.
    assert _decide(f'{label}.{BASE}').kind == 'fallthrough'


def test_apex_domain_falls_through():
    assert _decide('jeltechsolutions.com').kind == 'fallthrough'
    assert _decide('jeltechsolutions.com:443').kind == 'fallthrough'


def test_multi_level_subdomain_falls_through():
    assert _decide('foo.bar.jeltechsolutions.com').kind == 'fallthrough'


def test_foreign_domain_falls_through():
    assert _decide('evil.com').kind == 'fallthrough'
    assert _decide('notjeltechsolutions.com').kind == 'fallthrough'
    # A look-alike that does not end with `.<base>` must not match.
    assert _decide('xjeltechsolutions.com').kind == 'fallthrough'


def test_empty_or_none_host_falls_through():
    assert _decide(None).kind == 'fallthrough'
    assert _decide('').kind == 'fallthrough'


def test_ipv6_literal_host_falls_through():
    assert _decide('[::1]:3000').kind == 'fallthrough'


# --------------------------------------------------------------------------
# resolve_request_path — normalization + the REQUIRED traversal test (PRD §5)
# --------------------------------------------------------------------------


def test_resolve_request_path_normal():
    assert resolve_request_path('/assets/app.js') == 'assets/app.js'
    assert resolve_request_path('/') == ''
    assert resolve_request_path('/index.html') == 'index.html'
    assert resolve_request_path('/a/./b/') == 'a/b'


@pytest.mark.parametrize(
    'attack',
    [
        '/../etc/passwd',
        '/assets/../../secret',
        '/..',
        '/%2e%2e/%2e%2e/etc/passwd',      # percent-encoded .. (one decode → ..)
        '/foo/%00/bar',                   # NUL byte
    ],
)
def test_resolve_request_path_blocks_traversal(attack):
    assert resolve_request_path(attack) is None


# --------------------------------------------------------------------------
# resolve_site_file — SPA fallback + within-root safety
# --------------------------------------------------------------------------


def _site(tmp_path):
    root = tmp_path / 'site'
    (root / 'assets').mkdir(parents=True)
    (root / 'index.html').write_text('<!doctype html><title>app</title>')
    (root / 'assets' / 'app.4af3b1c0.js').write_text('console.log(1)')
    return root


def test_resolve_site_file_serves_existing(tmp_path):
    root = _site(tmp_path)
    fp, fallback = resolve_site_file(root, 'assets/app.4af3b1c0.js')
    assert fp == root / 'assets' / 'app.4af3b1c0.js'
    assert fallback is False


def test_resolve_site_file_spa_fallback(tmp_path):
    root = _site(tmp_path)
    fp, fallback = resolve_site_file(root, 'dashboard/settings')
    assert fp == root / 'index.html'
    assert fallback is True


def test_resolve_site_file_root_is_index(tmp_path):
    root = _site(tmp_path)
    fp, fallback = resolve_site_file(root, '')
    assert fp == root / 'index.html'
    assert fallback is False


# --------------------------------------------------------------------------
# MIME / cache / compressibility (pure)
# --------------------------------------------------------------------------


def test_content_type_overrides():
    assert content_type_for('app.js').startswith('text/javascript')
    assert content_type_for('a.mjs').startswith('text/javascript')
    assert content_type_for('site.webmanifest').startswith('application/manifest+json')
    assert content_type_for('x.wasm') == 'application/wasm'
    assert content_type_for('logo.svg').startswith('image/svg+xml')
    assert content_type_for('blob.bin') == 'application/octet-stream'


def test_content_type_text_gets_charset():
    assert 'charset=utf-8' in content_type_for('index.html')
    assert 'charset=utf-8' in content_type_for('data.json')


def test_looks_hashed():
    assert looks_hashed('assets/app.4af3b1c0.js')
    assert looks_hashed('_next/static/chunks/main-9F8a1b2c.js')
    assert looks_hashed('index.abcdef12.css')
    assert not looks_hashed('index.html')
    assert not looks_hashed('robots.txt')


def test_cache_control_policy():
    assert cache_control_for('index.html', is_fallback=False) == 'no-cache'
    assert cache_control_for('dashboard', is_fallback=True) == 'no-cache'
    assert cache_control_for('site.webmanifest', is_fallback=False) == 'no-cache'
    assert 'immutable' in cache_control_for('assets/app.4af3b1c0.js', is_fallback=False)
    assert cache_control_for('robots.txt', is_fallback=False) == 'public, max-age=3600'


def test_is_compressible():
    assert is_compressible('text/html; charset=utf-8')
    assert is_compressible('application/json')
    assert is_compressible('text/javascript')
    assert not is_compressible('image/png')
    assert not is_compressible('font/woff2')


# --------------------------------------------------------------------------
# site_serve_plan — registry-backed, end-to-end (PRD §3.5 + §5)
# --------------------------------------------------------------------------

NOW = 2_000_000_000.0  # fixed "now" for deterministic expiry tests


def _registry_with_site(tmp_path, *, user='github:1', slug='mysite',
                        expires_at=NOW + 90 * 24 * 3600):
    """A temp registry holding one site owned by ``user``, plus its published root
    on disk; returns (registry, root_resolver, root)."""
    reg = WebRegistry(root=tmp_path / 'reg')
    sites_root = tmp_path / 'sites'

    def resolver(owner, s):
        return sites_root / owner.replace(':', '_') / s

    root = resolver(user, slug)
    (root / 'assets').mkdir(parents=True)
    (root / 'index.html').write_text('<!doctype html><title>live</title>')
    (root / 'assets' / 'app.4af3b1c0.js').write_text('console.log(2)')
    reg.put(WebSiteRecord(
        slug=slug, user_id=user, repo='owner/mysite', git_provider='github',
        kind='vite', created_at=NOW, expires_at=expires_at,
        publish_dir=str(root), url=f'https://{slug}.{BASE}',
    ))
    return reg, resolver, root


def _plan(tmp_path, slug, path, *, now=NOW, **kw):
    reg, resolver, _ = _registry_with_site(tmp_path, **kw)
    return site_serve_plan(slug, path, registry=reg, now=now, root_resolver=resolver)


def test_serve_plan_happy_root(tmp_path):
    p = _plan(tmp_path, 'mysite', '/')
    assert p.status == 200
    assert p.file_path.name == 'index.html'
    assert p.is_fallback is False


def test_serve_plan_serves_asset(tmp_path):
    p = _plan(tmp_path, 'mysite', '/assets/app.4af3b1c0.js')
    assert p.status == 200
    assert p.file_path.name == 'app.4af3b1c0.js'


def test_serve_plan_spa_fallback(tmp_path):
    p = _plan(tmp_path, 'mysite', '/some/client/route')
    assert p.status == 200
    assert p.file_path.name == 'index.html'
    assert p.is_fallback is True


def test_serve_plan_unknown_slug_404(tmp_path):
    p = _plan(tmp_path, 'nosuchsite', '/')
    assert p.status == 404
    assert p.reason == 'unknown'
    assert p.file_path is None


def test_serve_plan_expired_slug_404(tmp_path):
    p = _plan(tmp_path, 'mysite', '/', expires_at=NOW - 1)
    assert p.status == 404
    assert p.reason == 'expired'


def test_serve_plan_traversal_blocked(tmp_path):
    p = _plan(tmp_path, 'mysite', '/../../etc/passwd')
    assert p.status == 404
    assert p.reason == 'traversal'
    assert p.file_path is None


def test_serve_plan_missing_root_404(tmp_path):
    # Registry record exists but the published dir was reaped/never created.
    reg = WebRegistry(root=tmp_path / 'reg')
    reg.put(WebSiteRecord(
        slug='ghost', user_id='github:9', repo='o/ghost', git_provider='github',
        created_at=NOW, expires_at=NOW + 1000, publish_dir=str(tmp_path / 'gone'),
    ))
    p = site_serve_plan(
        'ghost', '/', registry=reg, now=NOW,
        root_resolver=lambda o, s: tmp_path / 'definitely-missing' / s,
    )
    assert p.status == 404
    assert p.reason == 'gone'


def test_serve_plan_owner_resolved_from_registry(tmp_path):
    # The served root is keyed on the slug's REAL owner (the registry map),
    # never an attacker-supplied identity — different owners cannot collide.
    reg, resolver, root = _registry_with_site(tmp_path, user='github:42', slug='alpha')
    p = site_serve_plan('alpha', '/', registry=reg, now=NOW, root_resolver=resolver)
    assert p.status == 200
    assert str(root) in str(p.file_path)


# --------------------------------------------------------------------------
# Friendly 404 (never 500)
# --------------------------------------------------------------------------


def test_not_found_html_is_html_and_escapes_slug():
    body = not_found_html('<script>', 'expired')
    assert b'404' in body
    assert b'expired' in body or b'no longer hosted' in body
    assert b'<script>' not in body  # slug is HTML-escaped


def test_serve_plan_returns_serveplan_type(tmp_path):
    assert isinstance(_plan(tmp_path, 'mysite', '/'), ServePlan)


# --------------------------------------------------------------------------
# tls_ask_is_live — the PUBLIC on-demand-TLS gate decision (PRD §3.4, T-W6)
# --------------------------------------------------------------------------


def _ask(tmp_path, domain, *, now=NOW, **kw):
    reg, _resolver, _root = _registry_with_site(tmp_path, **kw)
    return tls_ask_is_live(domain, registry=reg, now=now, base_domain=BASE)


def test_tls_ask_live_slug_authorized(tmp_path):
    assert _ask(tmp_path, 'mysite.jeltechsolutions.com') is True


def test_tls_ask_strips_port_and_case(tmp_path):
    assert _ask(tmp_path, 'MySite.jeltechsolutions.com:443') is True


def test_tls_ask_unknown_slug_denied(tmp_path):
    assert _ask(tmp_path, 'nosuchsite.jeltechsolutions.com') is False


def test_tls_ask_expired_slug_denied(tmp_path):
    # Past expiresAt → deny (Caddy must not mint/serve a cert for a dead site).
    assert _ask(tmp_path, 'mysite.jeltechsolutions.com',
                now=NOW + 91 * 24 * 3600) is False


@pytest.mark.parametrize('label', ['oh', 'www', 'api', 'admin', 'app'])
def test_tls_ask_reserved_label_denied(tmp_path, label):
    assert _ask(tmp_path, f'{label}.jeltechsolutions.com') is False


def test_tls_ask_apex_denied(tmp_path):
    assert _ask(tmp_path, 'jeltechsolutions.com') is False


def test_tls_ask_multilevel_subdomain_denied(tmp_path):
    # foo.mysite.<base> is not a single-label slug host — deny.
    assert _ask(tmp_path, 'foo.mysite.jeltechsolutions.com') is False


def test_tls_ask_foreign_host_denied(tmp_path):
    reg, _resolver, _root = _registry_with_site(tmp_path)
    for host in ('mysite.evil.com', 'mysite.jeltechsolutions.com.evil.com'):
        assert tls_ask_is_live(host, registry=reg, now=NOW, base_domain=BASE) is False


def test_tls_ask_blank_or_none_denied(tmp_path):
    reg, _resolver, _root = _registry_with_site(tmp_path)
    for host in ('', None):
        assert tls_ask_is_live(host, registry=reg, now=NOW, base_domain=BASE) is False


def test_tls_ask_does_not_leak_other_state(tmp_path):
    # A different live slug owned by another user IS authorized (the gate is
    # global by design — Caddy has no JWT), but an unrelated name is not.
    reg, _resolver, _root = _registry_with_site(
        tmp_path, user='github:B', slug='ownedbyb')
    assert tls_ask_is_live('ownedbyb.jeltechsolutions.com',
                           registry=reg, now=NOW, base_domain=BASE) is True
    assert tls_ask_is_live('somethingelse.jeltechsolutions.com',
                           registry=reg, now=NOW, base_domain=BASE) is False
