"""Host-header routing for the GoCode "Install → Web" pipeline (PRD §3.5, T-W5).

One app server, many sites. An inbound request whose ``Host`` is
``<slug>.jeltechsolutions.com`` is served the published static bundle for that
slug's owner (SPA fallback, correct MIME, immutable cache for hashed assets,
on-the-fly gzip). Anything else — the apex domain, a *reserved* label
(``oh``/``www``/``api``/…), a multi-level subdomain, or a non-matching host —
**falls through unchanged** to the normal OpenHands app, so
``oh.jeltechsolutions.com`` keeps working. An unknown or expired slug returns a
friendly 404 (never a 500).

Design (mirrors the apk pure-flow split so it unit-tests headless on the Mac):

* This module imports **ZERO web framework** at top level — only stdlib plus the
  pure ``web_registry`` / ``web_build_flow`` helpers. FastAPI/Starlette are NOT
  installed on the dev box, so :class:`WebHostMiddleware` is a **raw ASGI**
  middleware (``scope``/``receive``/``send``) rather than a Starlette
  ``BaseHTTPMiddleware`` — it never imports a framework, yet ``add_middleware``
  instantiates it exactly like any other ASGI middleware.
* The routing + serving DECISIONS are pure functions (``decide_host_route``,
  ``resolve_request_path``, ``resolve_site_file``, ``site_serve_plan``, the
  MIME/cache/gzip helpers) — all unit-tested without a live socket.

Security (PRD §5): the slug→user map (the registry) is authoritative — a slug can
NEVER serve another user's bundle; the served root is recomputed CANONICALLY from
the owner+slug (never trusted from the stored record), and every request path is
traversal-checked twice (a ``..`` segment is rejected pre-join, and the resolved
file is re-confirmed to live inside the site root).
"""
from __future__ import annotations

import asyncio
import gzip as _gzip
import logging
import mimetypes
import os
import re
import time
import urllib.parse
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Optional

from openhands.server.routes.web_build_flow import publish_dir, web_base_domain
from openhands.server.routes.web_detect_flow import slugify
from openhands.server.routes.web_pwa import (
    ICON_CONTENT_TYPE,
    ICON_ROUTE,
    MANIFEST_CONTENT_TYPE,
    MANIFEST_ROUTE,
    derive_app_name,
    find_bundle_icons,
    inject_pwa_head,
    manifest_bytes,
    pwa_icon_svg,
    theme_color_for,
)
from openhands.server.routes.web_registry import WebRegistry, reserved_slugs

logger = logging.getLogger(__name__)


# --------------------------------------------------------------------------
# Host-header → route decision (pure, no FS)
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class RouteDecision:
    """What to do with an inbound request, decided purely from its ``Host``.

    ``kind`` is ``'site'`` (serve the slug's bundle — even an unknown slug, which
    the serving layer turns into a friendly 404) or ``'fallthrough'`` (hand the
    request to the normal OpenHands app unchanged).
    """

    kind: str  # 'site' | 'fallthrough'
    slug: Optional[str] = None


_FALLTHROUGH = RouteDecision('fallthrough')


def decide_host_route(
    host: Optional[str],
    *,
    base_domain: str,
    reserved: frozenset[str],
) -> RouteDecision:
    """Decide a request's fate from its ``Host`` header (PRD §3.5).

    Returns a ``'site'`` decision (with the normalized slug) iff ``host`` is a
    SINGLE-label, non-reserved subdomain of ``base_domain``. The apex domain, a
    reserved label (``oh``/``www``/``api``/… — these keep serving the normal app),
    a multi-level subdomain, or any host outside ``base_domain`` → ``'fallthrough'``.
    Never raises.
    """
    if not host:
        return _FALLTHROUGH
    h = host.strip().lower()
    if not h:
        return _FALLTHROUGH
    # Drop the port (Host: example.com:443) and a trailing FQDN dot.
    if ']' in h:  # IPv6 literal like [::1]:443 — never a site host.
        return _FALLTHROUGH
    if ':' in h:
        h = h.split(':', 1)[0]
    h = h.rstrip('.')
    base = base_domain.strip().lower().rstrip('.')
    if not base:
        return _FALLTHROUGH
    suffix = '.' + base
    if not h.endswith(suffix):
        return _FALLTHROUGH
    label = h[: -len(suffix)]
    if not label or '.' in label:
        # apex (empty) or a multi-level subdomain (foo.bar.<base>) — not a slug.
        return _FALLTHROUGH
    if label in reserved:
        return _FALLTHROUGH
    slug = slugify(label)
    if not slug or slug in reserved:
        return _FALLTHROUGH
    return RouteDecision('site', slug)


# --------------------------------------------------------------------------
# On-demand-TLS gate decision (PRD §3.4, T-W6) — pure, registry-backed
# --------------------------------------------------------------------------


def tls_ask_is_live(
    domain: Optional[str],
    *,
    registry: WebRegistry,
    now: float,
    base_domain: Optional[str] = None,
    reserved: Optional[frozenset[str]] = None,
) -> bool:
    """True iff ``domain`` is a LIVE, non-expired app slug under the base domain.

    This is the decision behind the PUBLIC ``GET /api/v1/web/tls-ask`` endpoint —
    Caddy's on-demand-TLS ``ask`` gate (PRD §3.4 fallback leg) and the reaper's
    "should this host still resolve" probe. It reuses :func:`decide_host_route` to
    parse the domain (so the apex, a reserved label like ``oh``/``api``, a
    multi-level subdomain, or any foreign host is rejected EXACTLY as the host
    router rejects it — Caddy must never be told to mint a cert for a reserved or
    non-site host), then confirms the slug maps to a live, non-expired registry
    record. Never raises; leaks nothing beyond "is this slug live" (already public
    via DNS). The wildcard DNS-01 cert (the PRIMARY path) needs no per-host ask —
    this guards only the on-demand fallback and the reaper.
    """
    base = base_domain if base_domain is not None else web_base_domain()
    reserved_set = reserved if reserved is not None else reserved_slugs()
    decision = decide_host_route(domain, base_domain=base, reserved=reserved_set)
    if decision.kind != 'site' or not decision.slug:
        return False
    return registry.live_record(decision.slug, now) is not None


# --------------------------------------------------------------------------
# Request-path normalization (pure, traversal-safe)
# --------------------------------------------------------------------------


def resolve_request_path(url_path: str) -> Optional[str]:
    """Normalize a URL path into a SAFE relative path within a site root.

    Returns the cleaned ``a/b/c`` form (``''`` for the root), or ``None`` if the
    path tries to escape the root (a ``..`` segment, a NUL byte, or an embedded
    separator after decoding). ASGI delivers ``scope['path']`` already
    percent-decoded; we decode once more defensively so a double-encoded
    ``%252e%252e`` can't slip through.
    """
    raw = url_path or '/'
    decoded = urllib.parse.unquote(raw)
    parts: list[str] = []
    for seg in decoded.split('/'):
        if seg in ('', '.'):
            continue
        if seg == '..':
            return None
        if '\x00' in seg or '/' in seg or '\\' in seg:
            return None
        parts.append(seg)
    return '/'.join(parts)


def _is_within(root: Path, target: Path) -> bool:
    """True iff ``target`` resolves inside ``root`` (symlink-safe final check)."""
    try:
        root_r = os.path.realpath(str(root))
        target_r = os.path.realpath(str(target))
    except OSError:
        return False
    return target_r == root_r or target_r.startswith(root_r + os.sep)


def resolve_site_file(root: Path, relpath: str) -> tuple[Path, bool]:
    """Map a safe relative path to the file to serve, with SPA fallback.

    Returns ``(file_path, is_fallback)``: the concrete file under ``root`` if it
    exists and stays inside ``root``; otherwise ``(root/index.html, True)`` so a
    client-routed SPA path (``/dashboard``) still loads the app shell. The caller
    must still confirm the returned path ``is_file()`` (a site with no
    ``index.html`` then 404s).
    """
    index = root / 'index.html'
    if not relpath:
        return index, False
    candidate = root / relpath
    if candidate.is_file() and _is_within(root, candidate):
        return candidate, False
    return index, True


# --------------------------------------------------------------------------
# MIME / cache-control / compressibility (pure)
# --------------------------------------------------------------------------

#: Explicit content types for extensions Python's mimetypes gets wrong or omits.
_MIME_OVERRIDES = {
    '.js': 'text/javascript',
    '.mjs': 'text/javascript',
    '.cjs': 'text/javascript',
    '.css': 'text/css',
    '.html': 'text/html',
    '.htm': 'text/html',
    '.json': 'application/json',
    '.map': 'application/json',
    '.wasm': 'application/wasm',
    '.webmanifest': 'application/manifest+json',
    '.svg': 'image/svg+xml',
    '.ico': 'image/x-icon',
    '.woff': 'font/woff',
    '.woff2': 'font/woff2',
    '.ttf': 'font/ttf',
    '.otf': 'font/otf',
    '.txt': 'text/plain',
    '.xml': 'application/xml',
}

_TEXTUAL_CT = {
    'application/javascript',
    'text/javascript',
    'application/json',
    'application/manifest+json',
    'image/svg+xml',
    'application/xml',
}

#: A content-hashed asset filename, e.g. ``index.4af3b1c0.js`` / ``app-9F8a1b2C.css``.
_HASHED_RE = re.compile(r'[.\-_][0-9a-fA-F]{8,}\.[A-Za-z0-9]+$')


def content_type_for(name: str) -> str:
    """The ``Content-Type`` for a filename (overrides first, then mimetypes)."""
    ext = os.path.splitext(name)[1].lower()
    ct = _MIME_OVERRIDES.get(ext)
    if ct is None:
        guessed, _ = mimetypes.guess_type(name)
        ct = guessed or 'application/octet-stream'
    if ct.startswith('text/') or ct in _TEXTUAL_CT:
        if 'charset' not in ct:
            ct = f'{ct}; charset=utf-8'
    return ct


def looks_hashed(relpath: str) -> bool:
    """Heuristic: is ``relpath`` an immutable, content-hashed build asset?

    True for files under the conventional immutable dirs (Vite ``assets/``,
    Next ``_next/static/``) or whose name carries a content hash. Used to pick the
    1-year ``immutable`` cache vs. the ``no-cache`` HTML/entry policy.
    """
    p = relpath.lower()
    if '/_next/static/' in f'/{p}' or p.startswith('_next/static/'):
        return True
    if '/assets/' in f'/{p}' or p.startswith('assets/'):
        return True
    name = relpath.rsplit('/', 1)[-1]
    return bool(_HASHED_RE.search(name))


def cache_control_for(relpath: str, *, is_fallback: bool) -> str:
    """The ``Cache-Control`` value for a served path (PRD §3.3 immutable cache).

    HTML / the SPA-fallback shell / the manifest are ``no-cache`` (always
    revalidate so a re-deploy is picked up); content-hashed assets are
    ``immutable`` for a year; everything else gets a short shared cache.
    """
    name = relpath.rsplit('/', 1)[-1] if relpath else 'index.html'
    ext = os.path.splitext(name)[1].lower()
    if is_fallback or ext in ('.html', '.htm', '.webmanifest') or not ext:
        return 'no-cache'
    if looks_hashed(relpath):
        return 'public, max-age=31536000, immutable'
    return 'public, max-age=3600'


def is_compressible(content_type: str) -> bool:
    """True for text-ish types worth gzipping on the fly (skip already-compressed)."""
    ct = content_type.split(';', 1)[0].strip().lower()
    if ct.startswith('text/'):
        return True
    return ct in _TEXTUAL_CT or ct == 'application/wasm'


#: Don't gzip a payload larger than this (CPU guard; big media is rarely textual).
_GZIP_MAX_BYTES = int(os.getenv('POCKETHANDS_WEB_GZIP_MAX_BYTES', str(8 * 1024 * 1024)))


# --------------------------------------------------------------------------
# Serve plan (pure-ish: registry + FS, but no framework)
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class ServePlan:
    """The decision for one site request: what file (if any) and the status.

    ``status`` 200 → serve ``file_path``; 404 → friendly not-found page; 405 →
    method not allowed. ``reason`` is a short machine tag for logs/tests.
    """

    status: int
    slug: str
    file_path: Optional[Path] = None
    relpath: str = ''
    is_fallback: bool = False
    reason: str = ''


#: ``(owner_user_id, slug) -> the canonical published-bundle root``. Default is the
#: per-user/slug static dir; tests inject a temp-dir resolver.
RootResolver = Callable[[str, str], Path]


def site_serve_plan(
    slug: str,
    url_path: str,
    *,
    registry: WebRegistry,
    now: float,
    root_resolver: RootResolver = publish_dir,
) -> ServePlan:
    """Resolve a site request to a concrete :class:`ServePlan` (PRD §3.5 + §5).

    Looks up the slug's owner in the registry (the authoritative slug→user map),
    rejects unknown/expired slugs with a 404, recomputes the served root
    CANONICALLY from ``(owner, slug)`` (never the stored ``publish_dir``), then
    safely resolves the request path under it (traversal → 404). Never raises.
    """
    s = slugify(slug)
    if not s:
        return ServePlan(404, slug, reason='unknown')
    owner = registry.slug_owner(s)
    if not owner:
        return ServePlan(404, s, reason='unknown')
    record = registry.get(owner, s)
    if record is None:
        return ServePlan(404, s, reason='unknown')
    if record.expires_at is not None and now >= record.expires_at:
        return ServePlan(404, s, reason='expired')

    relpath = resolve_request_path(url_path)
    if relpath is None:
        return ServePlan(404, s, reason='traversal')

    try:
        root = root_resolver(owner, s)
    except Exception:  # pragma: no cover - defensive (bad user/slug seg)
        return ServePlan(404, s, reason='unknown')
    if not root.exists():
        return ServePlan(404, s, reason='gone')

    file_path, is_fallback = resolve_site_file(root, relpath)
    if not (file_path.is_file() and _is_within(root, file_path)):
        return ServePlan(404, s, relpath=relpath, reason='not_found')
    return ServePlan(
        200, s, file_path=file_path, relpath=relpath,
        is_fallback=is_fallback, reason='ok',
    )


# --------------------------------------------------------------------------
# PWA / Add-to-Home-Screen (PRD §3.6.1, T-W8) — manifest + favicon-derived icons
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class PwaContext:
    """Resolved per-site PWA facts used to synthesise the manifest + inject head.

    ``icon_href`` / ``apple_href`` are SITE-ABSOLUTE paths (the bundle's own
    favicon when it ships one — PRD §3.6.1 "use the site's favicon" — else the
    generated :data:`ICON_ROUTE`). ``has_own_manifest`` is True when the built
    ``index.html`` already links a manifest, so we never shadow the bundle's.
    """

    app_name: str
    icon_href: str
    apple_href: str
    theme_color: str
    has_own_manifest: bool


def _site_abs_href(href: str) -> str:
    """Normalise a bundle favicon href to a site-absolute path (or keep absolute URL)."""
    h = (href or '').strip()
    if not h:
        return ''
    low = h.lower()
    if low.startswith(('http://', 'https://', 'data:', '//')):
        return h
    if h.startswith('/'):
        return h
    if h.startswith('./'):
        h = h[2:]
    return '/' + h.lstrip('/')


#: Root-level favicon filenames probed when index.html declares no icon link.
_FAVICON_CANDIDATES = ('favicon.svg', 'favicon.png', 'favicon.ico', 'icon.png', 'logo.png')
_APPLE_CANDIDATES = ('apple-touch-icon.png', 'apple-touch-icon-precomposed.png')


def pwa_site_context(
    slug: str,
    *,
    registry: WebRegistry,
    now: float,
    root_resolver: RootResolver = publish_dir,
) -> Optional[PwaContext]:
    """Build the :class:`PwaContext` for a live slug, or ``None`` if not serveable.

    Resolves the live (non-expired) registry record for ``slug`` (the authoritative
    slug→user map), derives the display name from the repo, then PREFERS the
    bundle's own favicon — first any ``<link rel=icon/apple-touch-icon>`` in the
    built ``index.html``, then a conventional root-level ``favicon.*`` /
    ``apple-touch-icon.png`` — falling back to the generated SVG icon. Never raises.
    """
    s = slugify(slug)
    if not s:
        return None
    record = registry.live_record(s, now)
    if record is None:
        return None
    owner = record.user_id
    app_name = derive_app_name(record.repo, s)
    theme = theme_color_for(app_name)

    try:
        root = root_resolver(owner, s)
    except Exception:  # pragma: no cover - defensive (bad user/slug seg)
        return None

    index_html = ''
    index = root / 'index.html'
    try:
        if index.is_file() and _is_within(root, index):
            index_html = index.read_text(encoding='utf-8', errors='replace')
    except OSError:  # pragma: no cover - race with reaper
        index_html = ''

    bundle = find_bundle_icons(index_html)
    icon = _site_abs_href(bundle.icon)
    apple = _site_abs_href(bundle.apple)

    if not icon:
        for cand in _FAVICON_CANDIDATES:
            f = root / cand
            if f.is_file() and _is_within(root, f):
                icon = '/' + cand
                break
    if not apple:
        for cand in _APPLE_CANDIDATES:
            f = root / cand
            if f.is_file() and _is_within(root, f):
                apple = '/' + cand
                break

    if not icon:
        icon = ICON_ROUTE
    if not apple:
        apple = icon if icon != ICON_ROUTE else ICON_ROUTE

    return PwaContext(
        app_name=app_name,
        icon_href=icon,
        apple_href=apple,
        theme_color=theme,
        has_own_manifest=bundle.has_manifest,
    )


@dataclass(frozen=True)
class SyntheticResponse:
    """A generated (non-file) PWA response: the manifest or the fallback icon."""

    status: int
    body: bytes
    content_type: str
    cache_control: str = 'no-cache'


def pwa_synthetic_response(
    slug: str,
    url_path: str,
    *,
    registry: WebRegistry,
    now: float,
    root_resolver: RootResolver = publish_dir,
) -> Optional[SyntheticResponse]:
    """Serve a synthesised manifest / generated icon, or ``None`` to fall through.

    * :data:`MANIFEST_ROUTE` → the per-site manifest, UNLESS the bundle ships its
      own (then ``None`` so the on-disk file is served verbatim) or the slug isn't
      live (``None`` → normal flow returns the friendly 404).
    * :data:`ICON_ROUTE` → the generated fallback SVG icon (always ours; it lives
      under a reserved ``/_pwa/`` prefix a real bundle never uses).
    * anything else → ``None``.
    """
    path = (resolve_request_path(url_path) or '')
    norm = '/' + path
    if norm not in (MANIFEST_ROUTE, ICON_ROUTE):
        return None
    ctx = pwa_site_context(
        slug, registry=registry, now=now, root_resolver=root_resolver
    )
    if ctx is None:
        return None
    if norm == ICON_ROUTE:
        return SyntheticResponse(
            200, pwa_icon_svg(ctx.app_name), ICON_CONTENT_TYPE,
            cache_control='public, max-age=86400',
        )
    # MANIFEST_ROUTE — defer to the bundle's own manifest file if present.
    if ctx.has_own_manifest:
        return None
    body = manifest_bytes(
        ctx.app_name, icon_href=ctx.icon_href, theme_color=ctx.theme_color,
    )
    return SyntheticResponse(200, body, MANIFEST_CONTENT_TYPE)


def maybe_inject_index(
    body: bytes,
    plan: ServePlan,
    *,
    registry: WebRegistry,
    now: float,
    root_resolver: RootResolver = publish_dir,
) -> bytes:
    """Inject PWA head tags into a served ``index.html`` body (PRD §3.6.1).

    Returns ``body`` unchanged unless the served file is the site's
    ``index.html`` (the entry shell / SPA fallback) — then the manifest +
    apple-touch-icon + a2hs metas are added iff absent. Best-effort: any failure
    (non-UTF-8, missing context) returns the original bytes so serving never
    breaks.
    """
    if plan.file_path is None or plan.file_path.name.lower() != 'index.html':
        return body
    ctx = pwa_site_context(
        plan.slug, registry=registry, now=now, root_resolver=root_resolver
    )
    if ctx is None:
        return body
    try:
        text = body.decode('utf-8')
    except UnicodeDecodeError:  # pragma: no cover - index.html is text
        return body
    injected = inject_pwa_head(
        text,
        app_name=ctx.app_name,
        manifest_href=MANIFEST_ROUTE,
        apple_touch_href=ctx.apple_href,
        theme_color=ctx.theme_color,
    )
    if injected == text:
        return body
    return injected.encode('utf-8')


# --------------------------------------------------------------------------
# Friendly 404 page
# --------------------------------------------------------------------------


def not_found_html(slug: str, reason: str) -> bytes:
    """A small, friendly 404 body for an unknown/expired/missing slug (never 500)."""
    msg = {
        'expired': 'This site has expired and is no longer hosted.',
        'gone': 'This site is no longer available.',
        'traversal': 'Not found.',
        'not_found': 'The requested file was not found on this site.',
    }.get(reason, 'No site is published at this address.')
    safe_slug = (slug or '').replace('<', '&lt;').replace('>', '&gt;')
    return (
        '<!doctype html><html lang="en"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        '<title>Site not found</title>'
        '<style>body{font-family:-apple-system,Segoe UI,Roboto,sans-serif;'
        'background:#0b0d12;color:#e7e9ee;display:flex;min-height:100vh;margin:0;'
        'align-items:center;justify-content:center;text-align:center}'
        '.card{max-width:30rem;padding:2rem}h1{font-size:3rem;margin:0 0 .5rem}'
        'p{color:#9aa0ab;line-height:1.5}code{color:#cbd2dc}</style></head>'
        f'<body><div class="card"><h1>404</h1><p>{msg}</p>'
        f'<p><code>{safe_slug}.{web_base_domain()}</code></p></div></body></html>'
    ).encode('utf-8')


# --------------------------------------------------------------------------
# Raw-ASGI middleware (no framework import; add_middleware-compatible)
# --------------------------------------------------------------------------


def _header(scope_headers: list, name: bytes) -> Optional[str]:
    for k, v in scope_headers:
        if k == name:
            try:
                return v.decode('latin-1')
            except Exception:  # pragma: no cover - defensive
                return None
    return None


class WebHostMiddleware:
    """Intercept ``<slug>.<base>`` requests and serve the published bundle; pass
    everything else through to the wrapped ASGI app unchanged (PRD §3.5).

    Outermost middleware (added LAST) so a site's asset fan-out bypasses the app's
    auth/CORS/rate-limit layers — a static page loading 20 hashed assets must not
    trip the app's 10-req/s limiter.
    """

    def __init__(
        self,
        app,
        *,
        registry: Optional[WebRegistry] = None,
        base_domain: Optional[str] = None,
        root_resolver: RootResolver = publish_dir,
    ) -> None:
        self.app = app
        self._registry = registry if registry is not None else WebRegistry()
        self._base_domain = base_domain
        self._root_resolver = root_resolver

    def _base(self) -> str:
        return self._base_domain or web_base_domain()

    async def __call__(self, scope, receive, send) -> None:
        if scope.get('type') != 'http':
            await self.app(scope, receive, send)
            return
        host = _header(scope.get('headers') or [], b'host')
        decision = decide_host_route(
            host, base_domain=self._base(), reserved=reserved_slugs()
        )
        if decision.kind != 'site' or not decision.slug:
            await self.app(scope, receive, send)
            return

        method = (scope.get('method') or 'GET').upper()
        if method not in ('GET', 'HEAD'):
            await _send_response(
                send, 405, content_type='text/plain; charset=utf-8',
                body=b'method not allowed',
                extra_headers=[(b'allow', b'GET, HEAD')], head=False,
            )
            return

        head = method == 'HEAD'

        # Synthetic PWA routes (manifest / generated fallback icon) are rendered
        # from the site's registry metadata + bundle, not a file on disk.
        synthetic = await asyncio.to_thread(
            pwa_synthetic_response,
            decision.slug, scope.get('path') or '/',
            registry=self._registry, now=time.time(),
            root_resolver=self._root_resolver,
        )
        if synthetic is not None:
            await _send_response(
                send, synthetic.status, content_type=synthetic.content_type,
                body=synthetic.body,
                extra_headers=[
                    (b'cache-control', synthetic.cache_control.encode('latin-1')),
                ],
                head=head,
            )
            return

        plan = await asyncio.to_thread(
            site_serve_plan,
            decision.slug, scope.get('path') or '/',
            registry=self._registry, now=time.time(),
            root_resolver=self._root_resolver,
        )
        if plan.status != 200 or plan.file_path is None:
            await _send_response(
                send, 404, content_type='text/html; charset=utf-8',
                body=not_found_html(plan.slug, plan.reason),
                extra_headers=[(b'cache-control', b'no-cache')], head=head,
            )
            return

        await self._serve_file(send, scope, plan, head=head)

    async def _serve_file(self, send, scope, plan: ServePlan, *, head: bool) -> None:
        try:
            body = await asyncio.to_thread(plan.file_path.read_bytes)
        except OSError:
            # Race with the reaper / a vanished file — friendly 404, never 500.
            await _send_response(
                send, 404, content_type='text/html; charset=utf-8',
                body=not_found_html(plan.slug, 'gone'),
                extra_headers=[(b'cache-control', b'no-cache')], head=head,
            )
            return

        # Inject the PWA / A2HS head tags into the served index.html (PRD §3.6.1)
        # so an Install→Open site is home-screen-installable with its own favicon.
        body = await asyncio.to_thread(
            maybe_inject_index, body, plan,
            registry=self._registry, now=time.time(),
            root_resolver=self._root_resolver,
        )

        ctype = content_type_for(plan.file_path.name)
        cache = cache_control_for(plan.relpath, is_fallback=plan.is_fallback)
        extra: list[tuple[bytes, bytes]] = [
            (b'cache-control', cache.encode('latin-1')),
            (b'vary', b'Accept-Encoding'),
        ]

        accept_enc = (_header(scope.get('headers') or [], b'accept-encoding') or '')
        if (
            'gzip' in accept_enc.lower()
            and is_compressible(ctype)
            and 0 < len(body) <= _GZIP_MAX_BYTES
        ):
            gz = await asyncio.to_thread(_gzip.compress, body, 6)
            if len(gz) < len(body):
                body = gz
                extra.append((b'content-encoding', b'gzip'))

        await _send_response(
            send, 200, content_type=ctype, body=body,
            extra_headers=extra, head=head,
        )


async def _send_response(
    send,
    status: int,
    *,
    content_type: str,
    body: bytes,
    extra_headers: Optional[list[tuple[bytes, bytes]]] = None,
    head: bool = False,
) -> None:
    """Emit a complete raw-ASGI HTTP response (start + body)."""
    headers: list[tuple[bytes, bytes]] = [
        (b'content-type', content_type.encode('latin-1')),
        (b'content-length', str(len(body)).encode('latin-1')),
    ]
    if extra_headers:
        headers.extend(extra_headers)
    await send({'type': 'http.response.start', 'status': status, 'headers': headers})
    await send({'type': 'http.response.body', 'body': b'' if head else body})


__all__ = [
    'WebHostMiddleware',
    'RouteDecision',
    'ServePlan',
    'decide_host_route',
    'tls_ask_is_live',
    'resolve_request_path',
    'resolve_site_file',
    'site_serve_plan',
    'content_type_for',
    'cache_control_for',
    'looks_hashed',
    'is_compressible',
    'not_found_html',
    'PwaContext',
    'SyntheticResponse',
    'pwa_site_context',
    'pwa_synthetic_response',
    'maybe_inject_index',
]
