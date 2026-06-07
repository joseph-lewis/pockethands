"""PWA / Add-to-Home-Screen synthesis for the GoCode "Install → Web" pipeline
(PRD §3.6.1, T-W8).

The operator's ask: a published site should be **installable to the home screen**
on iOS *and* Android, **using the site's own favicon** as the launcher icon. The
server side of that is three pure pieces, all framework-free so they unit-test on
the Mac dev box exactly like the rest of the web-deploy overlay:

* **A per-site ``manifest.webmanifest``** — name, ``start_url``, ``display:
  standalone``, ``theme_color``, and the required icon set (192 / 512 / a maskable
  512 / and — via the injected ``apple-touch-icon`` link — 180 for iOS). The icon
  ``src`` points at the site's resolved favicon when it has one, else at a
  generated fallback icon derived from the app-name initial.
* **A generated fallback icon** (:func:`pwa_icon_svg`) — a deterministic, scalable
  SVG (rounded square + the name initial) used only when the built bundle ships no
  favicon. SVG scales to every requested size, so one asset covers 192/512/180/
  maskable without a raster toolchain on the box.
* **``index.html`` head injection** (:func:`inject_pwa_head`) — idempotently adds
  ``<link rel="manifest">``, ``<link rel="apple-touch-icon">``,
  ``apple-mobile-web-app-capable`` / ``mobile-web-app-capable`` and a
  ``theme-color`` meta to the served shell **iff absent**, so a bundle that already
  ships its own PWA wiring is left untouched.

This module imports **zero web framework** and only stdlib — :mod:`web_host` calls
it from the raw-ASGI serving path; :mod:`web_deploy` never needs it directly. The
favicon-PREFERENCE policy (use the bundle's icon when present, fall back to the
generated one) lives in :mod:`web_host` where the published files are visible; this
module is the pure rendering/decision layer it composes.
"""
from __future__ import annotations

import hashlib
import html as _html
import json
import re
from dataclasses import dataclass
from typing import Optional

# --------------------------------------------------------------------------
# Synthetic route constants (served by web_host, not files on disk)
# --------------------------------------------------------------------------

#: The canonical PWA manifest path (synthesised when the bundle ships none).
MANIFEST_ROUTE = '/manifest.webmanifest'
#: The generated fallback-icon path (used only when the bundle has no favicon).
ICON_ROUTE = '/_pwa/icon.svg'
#: ``Content-Type`` for the generated fallback icon.
ICON_CONTENT_TYPE = 'image/svg+xml'
#: ``Content-Type`` for a manifest (matches web_host's ``.webmanifest`` override).
MANIFEST_CONTENT_TYPE = 'application/manifest+json; charset=utf-8'

#: A small, pleasant palette for the generated icon background (picked
#: deterministically from the app name so the same site always gets the same hue).
_ICON_PALETTE = (
    '#4f46e5', '#0891b2', '#0d9488', '#16a34a', '#ca8a04',
    '#ea580c', '#dc2626', '#db2777', '#9333ea', '#2563eb',
)
#: Default theme colour when none is derivable (the app-shell dark surface).
_DEFAULT_THEME = '#0b0d12'


# --------------------------------------------------------------------------
# App name + colour derivation (pure)
# --------------------------------------------------------------------------


def derive_app_name(repo: Optional[str], slug: str) -> str:
    """A human display name for the manifest, from the repo name or the slug.

    ``owner/My-Cool-App`` → ``My-Cool-App`` → ``My Cool App``; a bare slug
    ``mvrassist`` → ``Mvrassist``. Never empty (falls back to ``Site``).
    """
    base = ''
    if repo:
        base = repo.rstrip('/').split('/')[-1]
        base = re.sub(r'\.git$', '', base, flags=re.IGNORECASE)
    if not base:
        base = slug or ''
    words = re.split(r'[\s._-]+', base.strip())
    words = [w for w in words if w]
    if not words:
        return 'Site'
    return ' '.join(w[:1].upper() + w[1:] if len(w) > 1 else w.upper() for w in words)


def _initial(name: str) -> str:
    """The first alphanumeric character of ``name`` (uppercased), else ``A``."""
    for ch in name:
        if ch.isalnum():
            return ch.upper()
    return 'A'


def theme_color_for(name: str) -> str:
    """A deterministic theme/background colour seeded from the app name."""
    h = int(hashlib.sha1((name or 'site').encode('utf-8')).hexdigest(), 16)
    return _ICON_PALETTE[h % len(_ICON_PALETTE)]


# --------------------------------------------------------------------------
# Generated fallback icon (pure → bytes). Scalable SVG, no raster toolchain.
# --------------------------------------------------------------------------


def pwa_icon_svg(name: str) -> bytes:
    """A deterministic 512×512 SVG launcher icon from the app-name initial.

    Used ONLY when the built bundle ships no favicon (PRD §3.6.1 "fallback to a
    generated icon from the app-name initial"). A scalable SVG renders crisply at
    every manifest size (192/512/180/maskable) and needs no font/raster
    dependency on the build box. The glyph is centred with generous padding so it
    survives a maskable safe-zone crop.
    """
    bg = theme_color_for(name)
    initial = _html.escape(_initial(name))
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512" '
        'viewBox="0 0 512 512" role="img" aria-label="app icon">'
        f'<rect width="512" height="512" rx="96" fill="{bg}"/>'
        '<text x="50%" y="50%" dy=".07em" text-anchor="middle" '
        'dominant-baseline="central" '
        'font-family="-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif" '
        f'font-size="280" font-weight="700" fill="#ffffff">{initial}</text>'
        '</svg>'
    ).encode('utf-8')


# --------------------------------------------------------------------------
# Favicon discovery in the built index.html (pure parse)
# --------------------------------------------------------------------------

_LINK_RE = re.compile(r'<link\b[^>]*>', re.IGNORECASE)
_REL_RE = re.compile(r'\brel\s*=\s*("([^"]*)"|\'([^\']*)\'|([^\s>]+))', re.IGNORECASE)
_HREF_RE = re.compile(r'\bhref\s*=\s*("([^"]*)"|\'([^\']*)\'|([^\s>]+))', re.IGNORECASE)


def _attr(match: Optional[re.Match]) -> str:
    if not match:
        return ''
    return (match.group(2) or match.group(3) or match.group(4) or '').strip()


@dataclass(frozen=True)
class BundleIcons:
    """Favicon hrefs discovered in a built ``index.html`` (PRD §3.6.1).

    ``icon`` is the best ``rel="icon"``/``shortcut icon`` href; ``apple`` is the
    ``rel="apple-touch-icon"`` href. Either may be ``''`` (none declared). Hrefs are
    returned verbatim (web_host normalises them to site-absolute paths).
    """

    icon: str = ''
    apple: str = ''
    has_manifest: bool = False


def find_bundle_icons(index_html: str) -> BundleIcons:
    """Parse favicon / apple-touch-icon / manifest links from a built index.html.

    Degrades gracefully — a malformed tag is skipped, never raised. Used by
    web_host to PREFER the site's own favicon for the launcher icon before falling
    back to the generated one.
    """
    icon = ''
    apple = ''
    has_manifest = False
    for tag in _LINK_RE.findall(index_html or ''):
        rel = _attr(_REL_RE.search(tag)).lower()
        if not rel:
            continue
        rels = set(rel.split())
        href = _attr(_HREF_RE.search(tag))
        if 'manifest' in rels:
            has_manifest = True
            continue
        if not href:
            continue
        if 'apple-touch-icon' in rels and not apple:
            apple = href
        elif ('icon' in rels or 'shortcut' in rels) and not icon:
            icon = href
    return BundleIcons(icon=icon, apple=apple, has_manifest=has_manifest)


# --------------------------------------------------------------------------
# Manifest synthesis (pure → bytes)
# --------------------------------------------------------------------------


def _icon_type(href: str) -> str:
    h = href.lower().split('?', 1)[0]
    if h.endswith('.svg'):
        return 'image/svg+xml'
    if h.endswith('.png'):
        return 'image/png'
    if h.endswith('.ico'):
        return 'image/x-icon'
    if h.endswith('.webp'):
        return 'image/webp'
    if h.endswith('.jpg') or h.endswith('.jpeg'):
        return 'image/jpeg'
    return 'image/png'


def manifest_dict(
    name: str,
    *,
    icon_href: str,
    theme_color: Optional[str] = None,
    background_color: Optional[str] = None,
) -> dict:
    """The PWA manifest as a dict (PRD §3.6.1): 192 / 512 / maskable icons.

    ``icon_href`` is the site-absolute path of the launcher icon (the bundle's
    favicon, or the generated :data:`ICON_ROUTE`). An SVG ``src`` is emitted with
    ``sizes:"any"`` (it scales); a raster src gets explicit 192/512 entries. A
    maskable variant is always included so Android renders an adaptive icon.
    """
    display_name = name or 'Site'
    theme = theme_color or theme_color_for(display_name)
    bg = background_color or theme
    itype = _icon_type(icon_href)
    if itype == 'image/svg+xml':
        icons = [
            {'src': icon_href, 'sizes': 'any', 'type': itype, 'purpose': 'any'},
            {'src': icon_href, 'sizes': 'any', 'type': itype, 'purpose': 'maskable'},
        ]
    else:
        icons = [
            {'src': icon_href, 'sizes': '192x192', 'type': itype, 'purpose': 'any'},
            {'src': icon_href, 'sizes': '512x512', 'type': itype, 'purpose': 'any'},
            {'src': icon_href, 'sizes': '512x512', 'type': itype, 'purpose': 'maskable'},
        ]
    return {
        'name': display_name,
        'short_name': display_name[:12],
        'start_url': '/',
        'scope': '/',
        'display': 'standalone',
        'theme_color': theme,
        'background_color': bg,
        'icons': icons,
    }


def manifest_bytes(
    name: str,
    *,
    icon_href: str,
    theme_color: Optional[str] = None,
    background_color: Optional[str] = None,
) -> bytes:
    """:func:`manifest_dict` serialised as compact UTF-8 JSON bytes."""
    return json.dumps(
        manifest_dict(
            name, icon_href=icon_href,
            theme_color=theme_color, background_color=background_color,
        ),
        separators=(',', ':'),
    ).encode('utf-8')


# --------------------------------------------------------------------------
# index.html head injection (pure, idempotent)
# --------------------------------------------------------------------------

_HEAD_CLOSE_RE = re.compile(r'</head\s*>', re.IGNORECASE)
_HEAD_OPEN_RE = re.compile(r'<head\b[^>]*>', re.IGNORECASE)
_HTML_OPEN_RE = re.compile(r'<html\b[^>]*>', re.IGNORECASE)


def _has_link_rel(html: str, rel: str) -> bool:
    low = html.lower()
    needle = f'rel="{rel}"'
    if needle in low or f"rel='{rel}'" in low or f'rel={rel}' in low:
        return True
    # rel may carry multiple tokens (rel="shortcut icon"); scan link tags.
    for tag in _LINK_RE.findall(html):
        if rel in _attr(_REL_RE.search(tag)).lower().split():
            return True
    return False


def _has_meta_name(html: str, name: str) -> bool:
    low = html.lower()
    return (
        f'name="{name}"' in low
        or f"name='{name}'" in low
        or f'name={name}' in low
    )


def inject_pwa_head(
    html: str,
    *,
    app_name: str,
    manifest_href: str = MANIFEST_ROUTE,
    apple_touch_href: str,
    apple_touch_sizes: str = '180x180',
    theme_color: Optional[str] = None,
) -> str:
    """Inject the PWA / A2HS head tags into a served ``index.html`` (PRD §3.6.1).

    Idempotent and conservative: each tag is added ONLY if an equivalent is
    absent, so a bundle that already wires its own manifest/apple-touch-icon is
    left untouched and a re-serve produces identical output. Tags are inserted
    just before ``</head>`` (or after ``<head>``/``<html>``, or prepended) so the
    document stays well-formed even for a minimal shell.
    """
    if not html:
        html = ''
    theme = theme_color or theme_color_for(app_name)
    safe_name = _html.escape(app_name or 'Site', quote=True)
    additions: list[str] = []
    if not _has_link_rel(html, 'manifest'):
        additions.append(f'<link rel="manifest" href="{_html.escape(manifest_href, quote=True)}">')
    if not _has_link_rel(html, 'apple-touch-icon'):
        additions.append(
            f'<link rel="apple-touch-icon" sizes="{apple_touch_sizes}" '
            f'href="{_html.escape(apple_touch_href, quote=True)}">'
        )
    if not _has_meta_name(html, 'apple-mobile-web-app-capable'):
        additions.append('<meta name="apple-mobile-web-app-capable" content="yes">')
    if not _has_meta_name(html, 'mobile-web-app-capable'):
        additions.append('<meta name="mobile-web-app-capable" content="yes">')
    if not _has_meta_name(html, 'apple-mobile-web-app-title'):
        additions.append(f'<meta name="apple-mobile-web-app-title" content="{safe_name}">')
    if not _has_meta_name(html, 'apple-mobile-web-app-status-bar-style'):
        additions.append(
            '<meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">'
        )
    if not _has_meta_name(html, 'theme-color'):
        additions.append(f'<meta name="theme-color" content="{_html.escape(theme, quote=True)}">')
    if not additions:
        return html
    block = ''.join(additions)

    m = _HEAD_CLOSE_RE.search(html)
    if m:
        return html[: m.start()] + block + html[m.start():]
    m = _HEAD_OPEN_RE.search(html)
    if m:
        return html[: m.end()] + block + html[m.end():]
    m = _HTML_OPEN_RE.search(html)
    if m:
        return html[: m.end()] + '<head>' + block + '</head>' + html[m.end():]
    return '<head>' + block + '</head>' + html


__all__ = [
    'MANIFEST_ROUTE',
    'ICON_ROUTE',
    'ICON_CONTENT_TYPE',
    'MANIFEST_CONTENT_TYPE',
    'BundleIcons',
    'derive_app_name',
    'theme_color_for',
    'pwa_icon_svg',
    'find_bundle_icons',
    'manifest_dict',
    'manifest_bytes',
    'inject_pwa_head',
]
