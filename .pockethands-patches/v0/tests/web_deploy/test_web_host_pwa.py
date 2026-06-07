"""Integration tests for PWA serving in `web_host.py` (T-W8, PRD §3.6.1).

Exercise the registry-backed PWA seam end-to-end against a temp registry + temp
published bundle (no socket, no framework):

* ``pwa_site_context`` — prefers the bundle's own favicon, else the generated icon.
* ``pwa_synthetic_response`` — synthesises the manifest + the fallback icon, and
  defers to a bundle that ships its own manifest.
* ``maybe_inject_index`` — injects head tags into the served index.html only.
"""
from __future__ import annotations

import json

from openhands.server.routes.web_host import (
    ServePlan,
    maybe_inject_index,
    pwa_site_context,
    pwa_synthetic_response,
)
from openhands.server.routes.web_pwa import ICON_ROUTE, MANIFEST_ROUTE
from openhands.server.routes.web_registry import WebRegistry, WebSiteRecord

NOW = 2_000_000_000.0


def _registry_with_site(tmp_path, *, user='github:1', slug='mysite',
                        expires_at=NOW + 90 * 24 * 3600, index_html=None,
                        extra_files=()):
    reg = WebRegistry(root=tmp_path / 'reg')
    sites_root = tmp_path / 'sites'

    def resolver(owner, s):
        return sites_root / owner.replace(':', '_') / s

    root = resolver(user, slug)
    root.mkdir(parents=True, exist_ok=True)
    if index_html is None:
        index_html = '<!doctype html><html><head><title>live</title></head><body></body></html>'
    (root / 'index.html').write_text(index_html)
    for rel in extra_files:
        f = root / rel
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_bytes(b'x')
    reg.put(WebSiteRecord(
        slug=slug, user_id=user, repo='owner/My-Cool-App', git_provider='github',
        kind='vite', created_at=NOW, expires_at=expires_at,
        publish_dir=str(root), url=f'https://{slug}.jeltechsolutions.com',
    ))
    return reg, resolver, root


# --------------------------------------------------------------------------
# pwa_site_context
# --------------------------------------------------------------------------


def test_context_uses_bundle_favicon_when_present(tmp_path):
    html = (
        '<head><link rel="icon" href="/favicon.ico">'
        '<link rel="apple-touch-icon" href="/logo192.png"></head>'
    )
    reg, resolver, _ = _registry_with_site(tmp_path, index_html=html)
    ctx = pwa_site_context('mysite', registry=reg, now=NOW, root_resolver=resolver)
    assert ctx is not None
    assert ctx.app_name == 'My Cool App'  # derived from repo tail
    assert ctx.icon_href == '/favicon.ico'
    assert ctx.apple_href == '/logo192.png'
    assert not ctx.has_own_manifest


def test_context_probes_root_favicon_file(tmp_path):
    html = '<head><title>x</title></head>'
    reg, resolver, _ = _registry_with_site(
        tmp_path, index_html=html, extra_files=('favicon.svg',)
    )
    ctx = pwa_site_context('mysite', registry=reg, now=NOW, root_resolver=resolver)
    assert ctx.icon_href == '/favicon.svg'


def test_context_falls_back_to_generated_icon(tmp_path):
    reg, resolver, _ = _registry_with_site(tmp_path, index_html='<head></head>')
    ctx = pwa_site_context('mysite', registry=reg, now=NOW, root_resolver=resolver)
    assert ctx.icon_href == ICON_ROUTE
    assert ctx.apple_href == ICON_ROUTE


def test_context_none_for_unknown_or_expired(tmp_path):
    reg, resolver, _ = _registry_with_site(tmp_path, expires_at=NOW - 1)
    assert pwa_site_context('mysite', registry=reg, now=NOW, root_resolver=resolver) is None
    assert pwa_site_context('nope', registry=reg, now=NOW, root_resolver=resolver) is None


# --------------------------------------------------------------------------
# pwa_synthetic_response
# --------------------------------------------------------------------------


def _syn(tmp_path, path, **kw):
    reg, resolver, _ = _registry_with_site(tmp_path, **kw)
    return pwa_synthetic_response(
        'mysite', path, registry=reg, now=NOW, root_resolver=resolver
    )


def test_synthetic_manifest_is_generated(tmp_path):
    r = _syn(tmp_path, MANIFEST_ROUTE)
    assert r is not None and r.status == 200
    assert r.content_type.startswith('application/manifest+json')
    data = json.loads(r.body.decode('utf-8'))
    assert data['name'] == 'My Cool App'
    assert data['icons']  # at least one icon entry


def test_synthetic_manifest_deferred_when_bundle_has_one(tmp_path):
    html = '<head><link rel="manifest" href="/site.webmanifest"></head>'
    assert _syn(tmp_path, MANIFEST_ROUTE, index_html=html) is None


def test_synthetic_icon_is_svg(tmp_path):
    r = _syn(tmp_path, ICON_ROUTE)
    assert r is not None and r.status == 200
    assert r.content_type == 'image/svg+xml'
    assert r.body.startswith(b'<svg')


def test_synthetic_none_for_other_paths(tmp_path):
    assert _syn(tmp_path, '/index.html') is None
    assert _syn(tmp_path, '/assets/app.js') is None


def test_synthetic_none_for_expired_slug(tmp_path):
    assert _syn(tmp_path, MANIFEST_ROUTE, expires_at=NOW - 1) is None


# --------------------------------------------------------------------------
# maybe_inject_index
# --------------------------------------------------------------------------


def _plan(root, name='index.html'):
    return ServePlan(200, 'mysite', file_path=root / name, relpath='', reason='ok')


def test_inject_index_adds_pwa_tags(tmp_path):
    reg, resolver, root = _registry_with_site(tmp_path)
    body = (root / 'index.html').read_bytes()
    out = maybe_inject_index(
        body, _plan(root), registry=reg, now=NOW, root_resolver=resolver
    ).decode('utf-8')
    assert f'<link rel="manifest" href="{MANIFEST_ROUTE}">' in out
    assert 'apple-touch-icon' in out
    assert 'apple-mobile-web-app-capable' in out


def test_inject_index_noop_for_non_index(tmp_path):
    reg, resolver, root = _registry_with_site(tmp_path, extra_files=('about.html',))
    body = b'<head></head>'
    out = maybe_inject_index(
        body, _plan(root, 'about.html'), registry=reg, now=NOW, root_resolver=resolver
    )
    assert out == body  # only index.html is rewritten


def test_inject_index_idempotent(tmp_path):
    reg, resolver, root = _registry_with_site(tmp_path)
    body = (root / 'index.html').read_bytes()
    once = maybe_inject_index(body, _plan(root), registry=reg, now=NOW, root_resolver=resolver)
    twice = maybe_inject_index(once, _plan(root), registry=reg, now=NOW, root_resolver=resolver)
    assert once == twice
