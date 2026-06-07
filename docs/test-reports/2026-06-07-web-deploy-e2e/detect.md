# T-W1 — Web detection flow + `GET /api/v1/web/detect` — LIVE E2E

**Date:** 2026-06-07
**Iteration:** ralph iter-001 (GoCode Web-Deploy Sub-PRD)
**Deployed image:** `pockethands-openhands:e3d9abf-patches-v61` (FROM v60)
**Endpoint:** `https://oh.jeltechsolutions.com/api/v1/web/detect`
**Auth:** operator JWT (`github:42229769` / login `joseph-lewis`), provider token
resolved server-side via the **existing** APK per-user provider-token resolver
(`_apk_token_resolver`) — no second token store (PRD §2.1).

## What shipped

- `web_detect_flow.py` — pure tree/file probe (§3.1), FastAPI-free, unit-tested
  on the Mac. Classifies `static | node | next | vite | cra | blazor_wasm |
  dotnet | unknown`, returns `buildCmd + outputDir + hostMode + packageManager +
  candidates[] + slugSuggestion`. Includes the slug suggester (≤30 chars) + the
  reserved-slug denylist seed (full allocation/registry is T-W4).
- `web_deploy.py` — `GET /api/v1/web/detect` router + `configure_web_deploy(
  token_resolver=…)` seam + per-(user,repo,provider,ref) TTL cache + real
  GitHub/GitLab HTTP provider client (recursive tree API, no clone).
- `app_server/app.py` — mounts `web_deploy_router` and wires the seam to the same
  per-user provider-token resolver as APK.
- **Unit tests:** `tests/web_deploy/test_web_detect_flow.py` — **24 passed** (one
  fixture per kind + monorepo + non-web + library-package + slug suggester +
  reserved-slug denylist + infra-failure → `probe_failed`).

## Deploy verification

| Check | Result |
|---|---|
| Docker build v61 (FROM v60) | ✅ `BUILD_V61_ALL_OK` |
| In-image mount smoke (`/api/v1/web/detect` mounted, `/api/v1/apk/detect` not regressed) | ✅ `web v61 detect mount smoke OK` |
| Full-app import smoke in container | ✅ `IMPORTS_OK` |
| `systemctl --user restart openhands-app` boot health | ✅ `REDEPLOY_V61_BOOT_OK` (active, running v61, 0 tracebacks) |
| Route mounted (no-auth) | ✅ `401 application/json` (was `200 text/html` SPA-fallback before deploy) |
| Bad repo shape with JWT | ✅ `422 {"reason":"invalid_request",...}` |
| Cache (2nd identical call) | ✅ `cached=true` |
| Bad ref (tree 404) | ✅ `probe_failed` (502 infra branch — no crash) |

## LIVE detection results — operator's REAL repos

All probed live via the deployed endpoint with the operator JWT.

| Repo | Result | Verdict |
|---|---|---|
| `joseph-lewis/gen-test` | `installable=true kind=next hostMode=container outputDir=.next pm=npm slug=gen-test` | ✅ **React/Next web app** correctly detected installable |
| `joseph-lewis/gocode-sync` | `installable=false` — "package.json with no recognised web build" | ✅ Node **library** correctly rejected (not a web app) |
| `joseph-lewis/gocode-notify` | `installable=false` — "package.json with no recognised web build" | ✅ Node library correctly rejected |
| `joseph-lewis/WirelessDataTransfer-App` | `installable=false` — language gate (Java) | ✅ **Android/Java app repo** → not installable-as-web |
| `joseph-lewis/flutter-braintree` | `installable=false` — language gate (Dart, Java, Objective-C, Ruby, Swift) | ✅ Flutter/Android repo → not web |
| `joseph-lewis/CP1404` | `installable=false` — language gate (Python) | ✅ **Non-web repo** correctly rejected |
| `joseph-lewis/Sandbox` | `installable=false` — language gate (Python) | ✅ Non-web repo rejected |
| `joseph-lewis/TranslateForLocalizationApps` | `installable=false` — language gate (Python) | ✅ Non-web repo rejected |
| `joseph-lewis/theadviceshop` | `installable=false` — "No installable web app …" (PHP site, no `index.html`/`package.json`/`.csproj`) | ✅ PHP app → not installable-as-web (out of v1 scope) |
| `joseph-lewis/EyeShop` | `installable=false` (README-only repo) | ✅ Empty repo rejected |
| `joseph-lewis/zutapp-ewd-guide` | `installable=false` (probed, no web signals) | ✅ Rejected |

### Full JSON for the installable case (`gen-test`)

```json
{
  "installable": true,
  "kind": "next",
  "moduleDir": "",
  "buildCmd": "npm ci && npm run build",
  "outputDir": ".next",
  "hostMode": "container",
  "packageManager": "npm",
  "candidates": [
    {"kind": "next", "moduleDir": "", "buildCmd": "npm ci && npm run build",
     "outputDir": ".next", "hostMode": "container", "packageManager": "npm",
     "signalScore": 100.0}
  ],
  "slugSuggestion": "gen-test",
  "reason": null,
  "languageGateApplied": false,
  "probed": true
}
```

## Coverage of the four PRD-required cases (§T-W1 / §1.3)

1. **React/Vite app** → `gen-test` (a real Next.js + React app) → ✅ installable, `kind=next`.
2. **Repo that ALSO has an Android app** → `WirelessDataTransfer-App` (Java),
   `flutter-braintree` (Dart/Java) → ✅ correctly NOT installable-as-web (the
   multi-target *offering* of both Android + web is T-W7; this leg only proves
   web-detect does the right thing on an Android-bearing repo).
3. **Non-web repo** → `CP1404` / `Sandbox` / `TranslateForLocalizationApps`
   (Python) → ✅ not installable, language gate fires.
4. **Static HTML site** → ⚠️ none of the operator's accessible GitHub repos was a
   pure static-HTML site (`theadviceshop` is a **PHP** app → correctly rejected;
   `EyeShop` is empty). The static branch is covered by the headless unit tests
   (`test_detect_static_html_at_root`, `test_detect_static_html_in_public`) and
   will activate on any repo with a root/`public/` `index.html` and no governing
   package.json build. Recorded honestly — not faked.

## Notes / caveats

- `next` is classified **container** mode here (no `next export`) — v1 ships
  static mode first (PRD §3.3), so the T-W3 build for an SSR `next` repo will
  return a classified `needs_container_mode` (not a crash). A `vite`/`cra`/static
  repo would build+publish in static mode.
- The language cheap gate is doing real work live (Java/Dart/Python repos skip
  the deep tree probe entirely).
- Per-user isolation: the probe used the caller's own server-resolved token; a
  non-existent/foreign-private repo returns `probe_failed` (tree 404), never
  another user's data.
- Rollback: `/home/claude/openhands-app.env.bak-pre-v61-*` preserves the v60 tag;
  v60 image retained.
