# T-W8 — PWA / Add-to-Home-Screen with the favicon icon (iOS + Android)

**Date:** 2026-06-07 · **Iter:** iter-008 · **PRD:** §3.6.1
**Status:** IMPLEMENTED + unit/integration/ASGI-verified. The on-device
emulator screenshot leg is **BLOCKED-ON-OPERATOR** (same Caddy wildcard-TLS
dependency flagged in `tls.md`/T-W6 — opening `https://<slug>…` in the emulator
browser needs the operator to apply the DNS-01 block).

---

## 1. What shipped

### Server (overlay, framework-free so it unit-tests on the Mac)

- **`openhands/server/routes/web_pwa.py`** (new, pure):
  - `derive_app_name(repo, slug)` — display name from the repo tail
    (`mvr/mvrassist-flutter` → `Mvrassist Flutter`).
  - `pwa_icon_svg(name)` — a deterministic **scalable SVG** launcher icon (rounded
    square + the name initial, colour seeded from the name). Used only as the
    **fallback** when the bundle ships no favicon — SVG covers every manifest size
    (192/512/180/maskable) with no raster toolchain on the box.
  - `find_bundle_icons(index_html)` — parses `<link rel=icon / apple-touch-icon /
    manifest>` so we **prefer the site's own favicon** (the operator's explicit ask).
  - `manifest_dict` / `manifest_bytes` — the per-site `manifest.webmanifest`
    (`name`, `start_url:/`, `display:standalone`, `theme_color`, and the 192 / 512
    / maskable icon set; SVG src → `sizes:"any"`).
  - `inject_pwa_head(html, …)` — **idempotent, absent-only** injection of
    `<link rel=manifest>`, `<link rel=apple-touch-icon sizes=180x180>`,
    `apple-mobile-web-app-capable` / `mobile-web-app-capable`,
    `apple-mobile-web-app-title`, status-bar style, and `theme-color`. A bundle
    that already wires its own PWA tags is left untouched.

- **`web_host.py`** (extended) — the raw-ASGI host middleware now:
  - serves `GET /manifest.webmanifest` (synthesised from the live registry record;
    **defers** to a bundle that ships its own manifest),
  - serves `GET /_pwa/icon.svg` (the generated fallback icon),
  - **injects the PWA head tags into the served `index.html`** (entry shell + SPA
    fallback) via `maybe_inject_index`,
  - resolves the launcher icon by preference: bundle `<link>` icon → conventional
    root `favicon.*` / `apple-touch-icon.png` → generated SVG.
  - Path-safety is unchanged (the §5 traversal checks still gate every file).

### In-app (Flutter `lib/features/web_install/web_opener.dart`)

- The Add-to-Home-Screen coach now renders a **favicon preview** (`_FaviconPreview`):
  an explicit favicon URL renders via `flutter_svg`/`Image.network`, degrading to a
  deterministic initial badge whose palette **mirrors the server's generated icon**
  (so a favicon-less site previews as the exact icon its shortcut will get).
- **Platform-correct A2HS guidance:** Android — "Open & Install" (opening the site
  lets Chrome's native install prompt fire); iOS — "Open in Safari" + the manual
  Share → Add to Home Screen steps. The server-injected `apple-touch-icon`/manifest
  make the resulting home-screen icon the site's own favicon (PRD §3.6.1).
- `generatedIconUrlFor(siteUrl)` exposes `…/_pwa/icon.svg` for a caller that wants
  the preview to render the exact server icon.

---

## 2. Automated coverage (all green this iter)

| Suite | Result |
|---|---|
| `tests/web_deploy/test_web_pwa.py` (new) | name/colour/SVG/parse/manifest/inject |
| `tests/web_deploy/test_web_host_pwa.py` (new) | context (favicon vs generated), synthetic manifest+icon, index injection |
| `tests/web_deploy/` (full) | **174 passed** |
| `test/features/web_install/web_opener_test.dart` (new) | **5 passed** (preview, platform copy, opener routing) |
| `test/features/web_install/` + `apk_install/` | **109 passed** (no regressions) |
| `flutter analyze` (touched files) | **No issues** |

---

## 3. Local LIVE verification (ASGI, no operator dependency)

Drove `WebHostMiddleware` in-process against a temp registry + a CRA-style bundle
that ships its OWN `/favicon.ico` but **no manifest** (script + raw output saved at
`.ralph/iterations/iter-008/pwa_asgi_smoke.py` + `pwa-asgi-smoke.txt`):

```
GET /                          → 200 text/html
  has manifest link : True     (rel="manifest" href="/manifest.webmanifest")
  has apple-touch   : True
  has a2hs capable  : True
  kept own favicon  : True     (bundle's /favicon.ico preserved, not clobbered)

GET /manifest.webmanifest      → 200 application/manifest+json
  {"name":"Mvrassist Flutter","display":"standalone","start_url":"/",
   "icons":[{"src":"/favicon.ico","sizes":"192x192",…,"purpose":"any"},
            {"src":"/favicon.ico","sizes":"512x512",…,"purpose":"any"},
            {"src":"/favicon.ico","sizes":"512x512",…,"purpose":"maskable"}]}

GET /_pwa/icon.svg             → 200 image/svg+xml   (generated fallback icon)

GET / on oh.jeltechsolutions.com → 200 "NORMAL-OPENHANDS-APP"  (fall-through intact)
```

This proves the full served-bytes contract: index injection, manifest synthesis
with favicon preference, the generated-icon fallback route, and that the normal
OpenHands app is untouched.

---

## 4. The one deferred leg (honest)

**On-device emulator screenshot** ("open `https://<slug>…` on emulator-5554,
confirm the manifest loads + the install/A2HS affordance appears + the icon is the
site favicon; screenshot it"). This is **operator-blocked**, identically to
T-W5/T-W6: opening the slug host over `https` in the emulator's browser needs the
**wildcard DNS-01 Caddy block applied** (see `tls.md` + `CADDY_BLOCK.md`), which is
the operator-only host change. Until then the slug resolves but TLS won't issue, so
the emulator browser can't load the live `https` URL to render the manifest.

The underlying behaviour the screenshot would assert is fully implemented and
covered by the automated + ASGI verification above. **Manual one-liner to close
the deferral once the Caddy block is live:** on emulator-5554, open
`https://<slug>.jeltechsolutions.com/`, then `chrome://flags`-free check the ⋮ menu
shows *Install app*, and `curl -s https://<slug>.jeltechsolutions.com/manifest.webmanifest`
returns the standalone manifest with the favicon icon — screenshot the install
prompt + the home-screen icon. (The in-app coach is already proven by the widget
tests above.)
