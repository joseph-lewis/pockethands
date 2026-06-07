"""Unit tests for PWA / Add-to-Home-Screen synthesis (`web_pwa.py`, T-W8).

Exercise the §3.6.1 pure layer headless (no framework, no socket):

* ``derive_app_name`` / ``theme_color_for`` — display name + deterministic colour.
* ``pwa_icon_svg`` — the generated fallback icon (name initial, scalable SVG).
* ``find_bundle_icons`` — favicon/apple-touch/manifest discovery in index.html.
* ``manifest_dict`` / ``manifest_bytes`` — the 192/512/maskable icon set.
* ``inject_pwa_head`` — idempotent, absent-only head injection.
"""
from __future__ import annotations

import json

from openhands.server.routes.web_pwa import (
    ICON_ROUTE,
    MANIFEST_ROUTE,
    BundleIcons,
    derive_app_name,
    find_bundle_icons,
    inject_pwa_head,
    manifest_bytes,
    manifest_dict,
    pwa_icon_svg,
    theme_color_for,
)


# --------------------------------------------------------------------------
# derive_app_name
# --------------------------------------------------------------------------


def test_derive_app_name_from_repo_tail():
    assert derive_app_name('owner/My-Cool-App', 'x') == 'My Cool App'


def test_derive_app_name_strips_git_suffix():
    assert derive_app_name('grp/sub/mvrassist-flutter.git', 's') == 'Mvrassist Flutter'


def test_derive_app_name_falls_back_to_slug_then_site():
    assert derive_app_name('', 'mvrassist') == 'Mvrassist'
    assert derive_app_name(None, '') == 'Site'


# --------------------------------------------------------------------------
# theme_color_for / pwa_icon_svg
# --------------------------------------------------------------------------


def test_theme_color_is_deterministic_and_a_hex():
    a = theme_color_for('Acme')
    assert a == theme_color_for('Acme')
    assert a.startswith('#') and len(a) == 7


def test_pwa_icon_svg_uses_the_name_initial():
    svg = pwa_icon_svg('zebra').decode('utf-8')
    assert svg.startswith('<svg')
    assert '>Z<' in svg  # the centred glyph
    assert 'viewBox="0 0 512 512"' in svg
    # background colour matches the deterministic theme colour.
    assert theme_color_for('zebra') in svg


def test_pwa_icon_svg_non_alnum_name_defaults_to_A():
    assert '>A<' in pwa_icon_svg('!!!').decode('utf-8')


# --------------------------------------------------------------------------
# find_bundle_icons
# --------------------------------------------------------------------------


def test_find_bundle_icons_parses_icon_apple_and_manifest():
    html = (
        '<head>'
        '<link rel="icon" href="/favicon.ico">'
        '<link rel="apple-touch-icon" href="/logo192.png">'
        '<link rel="manifest" href="/manifest.json">'
        '</head>'
    )
    bi = find_bundle_icons(html)
    assert bi == BundleIcons(icon='/favicon.ico', apple='/logo192.png', has_manifest=True)


def test_find_bundle_icons_handles_shortcut_icon_and_single_quotes():
    html = "<link rel='shortcut icon' href='fav.png'>"
    bi = find_bundle_icons(html)
    assert bi.icon == 'fav.png'
    assert not bi.has_manifest


def test_find_bundle_icons_empty_on_no_links():
    assert find_bundle_icons('<html><body>hi</body></html>') == BundleIcons()


# --------------------------------------------------------------------------
# manifest_dict / manifest_bytes
# --------------------------------------------------------------------------


def test_manifest_dict_raster_icon_emits_192_512_maskable():
    m = manifest_dict('Acme', icon_href='/favicon.png', theme_color='#123456')
    assert m['name'] == 'Acme'
    assert m['display'] == 'standalone'
    assert m['start_url'] == '/'
    assert m['theme_color'] == '#123456'
    sizes = {(i['sizes'], i['purpose']) for i in m['icons']}
    assert ('192x192', 'any') in sizes
    assert ('512x512', 'any') in sizes
    assert ('512x512', 'maskable') in sizes
    assert all(i['type'] == 'image/png' for i in m['icons'])


def test_manifest_dict_svg_icon_uses_any_size():
    m = manifest_dict('Acme', icon_href=ICON_ROUTE)
    assert all(i['sizes'] == 'any' for i in m['icons'])
    assert {i['purpose'] for i in m['icons']} == {'any', 'maskable'}
    assert all(i['type'] == 'image/svg+xml' for i in m['icons'])


def test_manifest_bytes_is_valid_json():
    data = json.loads(manifest_bytes('Acme', icon_href='/favicon.svg').decode('utf-8'))
    assert data['icons'][0]['src'] == '/favicon.svg'


# --------------------------------------------------------------------------
# inject_pwa_head
# --------------------------------------------------------------------------


def _inject(html):
    return inject_pwa_head(
        html, app_name='Acme', apple_touch_href='/apple.png', theme_color='#111111'
    )


def test_inject_adds_manifest_apple_and_capable_metas():
    out = _inject('<html><head><title>x</title></head><body></body></html>')
    assert f'<link rel="manifest" href="{MANIFEST_ROUTE}">' in out
    assert '<link rel="apple-touch-icon" sizes="180x180" href="/apple.png">' in out
    assert 'name="apple-mobile-web-app-capable" content="yes"' in out
    assert 'name="theme-color" content="#111111"' in out
    # inserted before </head>, document still well-formed.
    assert out.index('rel="manifest"') < out.index('</head>')


def test_inject_is_idempotent():
    once = _inject('<head></head>')
    twice = _inject(once)
    assert once == twice


def test_inject_respects_existing_manifest_and_apple_icon():
    html = (
        '<head>'
        '<link rel="manifest" href="/mine.json">'
        '<link rel="apple-touch-icon" href="/mine.png">'
        '<meta name="theme-color" content="#abcdef">'
        '</head>'
    )
    out = _inject(html)
    assert out.count('rel="manifest"') == 1
    assert '/mine.json' in out and MANIFEST_ROUTE not in out
    assert out.count('rel="apple-touch-icon"') == 1
    assert '#abcdef' in out and '#111111' not in out


def test_inject_without_head_tag_wraps_one():
    out = _inject('<html><body>hi</body></html>')
    assert '<head>' in out and '</head>' in out
    assert 'rel="manifest"' in out


def test_inject_empty_html_still_produces_head():
    out = _inject('')
    assert '<head>' in out and 'rel="manifest"' in out
