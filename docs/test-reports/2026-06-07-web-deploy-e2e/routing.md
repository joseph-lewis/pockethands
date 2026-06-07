# T-W5 — Host-header routing + the live static site (`web_host.py`)

**Iteration:** ralph iter-005 (GoCode Web-Deploy Sub-PRD)
**Deployed image:** `pockethands-openhands:e3d9abf-patches-v65` (FROM v64 ← v63 ← v62 ← v61)
**Surface added:** a raw-ASGI `WebHostMiddleware` (PRD §3.5) — no new HTTP route; it
intercepts inbound requests by `Host` header BEFORE the app's auth/CORS/rate-limit
layers (added LAST → outermost).

## What shipped

- **`openhands/server/routes/web_host.py`** (new) — Host-header routing + static
  serving for published web sites. Imports **zero web framework** (FastAPI/Starlette
  are not on the Mac dev box), so every decision is a pure, headless-testable
  function and the middleware is raw ASGI (`scope`/`receive`/`send`):
  - `decide_host_route(host, base_domain, reserved)` → `RouteDecision('site', slug)`
    iff `host` is a SINGLE-label, non-reserved subdomain of the base domain;
    `'fallthrough'` for the apex, a reserved label (`oh`/`www`/`api`/…), a
    multi-level subdomain, an IPv6 literal, or any foreign host. Port + case +
    trailing-dot normalized.
  - `resolve_request_path(url_path)` → safe relative path, or `None` on traversal
    (a `..` segment, NUL byte, or embedded separator after one extra decode).
  - `resolve_site_file(root, relpath)` → the concrete file or the SPA fallback
    (`index.html`), with a symlink-safe within-root check.
  - `content_type_for` / `looks_hashed` / `cache_control_for` / `is_compressible`
    — MIME (with overrides for js/mjs/wasm/webmanifest/svg/…), immutable cache for
    content-hashed assets (`assets/`, `_next/static/`, hash-in-name) vs `no-cache`
    for HTML/the SPA shell/the manifest, and on-the-fly gzip for textual types.
  - `site_serve_plan(slug, url_path, registry, now, root_resolver)` → the
    end-to-end decision: registry slug→owner lookup (authoritative), unknown/expired
    → 404, served root recomputed CANONICALLY from `(owner, slug)` (never the
    stored `publish_dir`), traversal → 404, else the file (or SPA shell).
  - `WebHostMiddleware` — wraps the app; site hosts are served (200 / friendly 404
    / 405 for non-GET/HEAD), everything else passes through unchanged.
- **`openhands/app_server/app.py`** — wires `app.add_middleware(WebHostMiddleware)`
  as the LAST `add_middleware` call (outermost), so a static page's asset fan-out
  does not trip the app's 10-req/s limiter and a public site needs no JWT.

## Unit tests (`tests/web_deploy/test_web_host.py`, 37 new)

`tests/web_deploy/` total **124 passed** (87 prior + 37). Covers the routing
decision (slug host, reserved-label/apex/multi-level/foreign fall-through, port/
case/dot normalization, IPv6, empty host), the **REQUIRED path-traversal test**
(`/../etc/passwd`, percent-encoded `..`, NUL byte → `None`), SPA fallback, MIME +
cache + compressibility helpers, and the registry-backed serve plan (happy root,
asset, SPA fallback, unknown slug 404, expired 404, traversal 404, missing-root
404, owner-resolved-from-registry).

## LIVE verification (fallback `Host:`-header harness against the app server)

> Caddy DNS-01 wildcard TLS block is T-W6 / operator-applied; per the PRD this leg
> is proven via the `Host:`-header fallback against the running app server
> (`http://localhost:3000` inside WSL). The published bundle used is the operator's
> real `octocat/Spoon-Knife` static deploy from T-W3 (slug `spoon-knife`, owner
> `github:42229769`, registry record + on-disk bundle present).

| # | Request | Result |
|---|---|---|
| 1 | `Host: spoon-knife…` `GET /` | **200** `text/html` — served body byte-for-byte matches the on-disk `…/spoon-knife/index.html` (`<title>Spoon-Knife</title>`, "Fork me? Fork you, @octocat!"); gzip applied (Vary: Accept-Encoding) |
| 2 | `Host: spoon-knife…` `GET /styles.css` | **200** `text/css; charset=utf-8`, `cache-control: public, max-age=3600`, gzip |
| 3 | `Host: spoon-knife…` `GET /some/spa/route` | **200** `text/html`, `no-cache` — SPA fallback to `index.html` (257 B) |
| 4 | `Host: spoon-knife…` `GET /../../../../etc/passwd` | **200** `text/html` — serves the SPA shell `index.html` (257 B), **NOT** `/etc/passwd`; path safely contained |
| 5 | `Host: nosuchslug123…` `GET /` | **404** `text/html` — friendly "Site not found" page (642 B), `no-cache`; never 500 |
| 6 | `Host: oh.jeltechsolutions.com` `GET /` | **200** `text/html` — the normal OpenHands SPA (`<title>OpenHands</title>`, 2929 B) — falls through UNCHANGED |

Boot health after `systemctl --user restart openhands-app`: running image label
`e3d9abf-patches-v65`, root `200`. Build smoke (in-image): routing asserts +
traversal-reject + app.py wiring grep → `web v65 host-routing smoke OK`.

## Notes / honesty

- **Traversal:** uvicorn pre-normalizes `..` out of the request path before the
  ASGI app sees it, so case #4 reached the serving layer as `etc/passwd` (no
  such file in the bundle) → SPA fallback to `index.html`. `resolve_request_path`
  still independently rejects any literal `..` (unit-tested), and the final
  `_is_within(root, file)` realpath check is the backstop — defense in depth.
- **Cache policy:** `styles.css` is NOT content-hashed (Spoon-Knife is a hand-
  written static repo), so it correctly got `max-age=3600` rather than `immutable`;
  a real Vite/CRA build's `assets/app.<hash>.js` would get the 1-year immutable
  cache (`looks_hashed` unit-tested).
- The reserved-label fall-through (`oh`) is what keeps `oh.jeltechsolutions.com`
  serving the normal app; the denylist is the same `reserved_slugs()` the deploy
  path enforces (T-W4), so a site can never be allocated AND can never shadow a
  service host.
- The DNS-01 wildcard TLS verification (a real `https://<slug>…` over the wildcard
  cert) is T-W6 and operator-applied; this task proves build→publish→host routing
  end-to-end at the app layer.
