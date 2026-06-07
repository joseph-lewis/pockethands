---
tags: [project-doc, pockethands, web-deploy, vercel-clone, wildcard-tls, pwa, install, gocode]
date: 2026-06-07
status: planned
owner: ralph
queue: pockethands
mirrors: docs/POCKETHANDS_APK_REAL_E2E_VERIFY_PRD_2026-06-06.md (the Android pipeline this copies)
---

# GoCode — Web App Build → Host → Install Sub-PRD (the "Vercel-clone" for the Install button)

## 0. The pitch (verbatim operator intent, distilled)

> "Exactly what we did for Android we need to do for a web application of any
> sort — React, HTML, Razor/Blazor, or any others. Build on the server and
> deploy to a website on our live site, then 'install' a web app on their device
> to quickly visit the website. Do what Vercel does and deploy to
> `TheirAppName.jeltechsolutions.com` — if the name is taken, let them enter a
> name or auto-generate a unique one (not too long!). On the Install button, if
> you detect multiple installable projects (e.g. a repo with BOTH an Android app
> AND a React site), the button should offer BOTH. Once installed, the Install
> button becomes an Open button that opens the website/app. A bookmarked
> web-app should be saveable on the home screen for iOS and Android — use the
> site's favicon for the icon. Create our own wildcard cert for the domain so
> anyone can launch their site live like Vercel. Host on our end, only 90 days
> before deleting files. Still locked to their docker container but publicly
> available to anyone. Do REAL E2E testing on my git repos again on my emulator
> and check the server building + hosting is fully functional. This is massive
> and may take several days — that's fine."

**One-liner:** add a **web target** to the existing GoCode "Install" pipeline so a
detected web project (any stack) is **built on the server**, **hosted at
`<slug>.jeltechsolutions.com`** with **auto-TLS** (Vercel-style), and **installed
as a PWA / home-screen shortcut** on the device — with the SAME Install→Open
button semantics, multi-target picker, error→Send-to-AI, and per-user isolation
the Android path already ships.

## 0.1 What Ralph CAN automate vs. the human/operator tail (be honest)

| Leg | Ralph automatable? | Notes |
|---|---|---|
| Web-project detection (any stack) | ✅ yes | tree/file probe, same shape as `apk_detect_flow` |
| Server build (npm/pnpm/yarn, dotnet, static) in a sandbox container | ✅ yes | mirror the apk-builder one-shot container |
| Subdomain allocation + collision handling | ✅ yes | server-side registry, slug generator |
| Per-app static hosting + reverse-proxy by Host header | ✅ yes | openhands-app serves/proxies keyed on subdomain |
| Caddy on-demand TLS wiring (`ask` endpoint) | ⚠️ mostly | the **Caddyfile edit on the Windows box** is a host-config change — Ralph drafts it; the operator (or the host-diagnostics seam) applies+reloads. See §3.7 + §7. |
| 90-day TTL reaper | ✅ yes | background sweep, mirrors sandbox_reaper |
| PWA install (add-to-home-screen, favicon icon) | ✅ yes | inject/serve a manifest; deep-link the OS A2HS |
| Real E2E on operator repos + emulator | ✅ yes | curl the live endpoints + drive Chrome on emulator-5554 |

The ONLY genuinely host-bound step is the **one-time Caddyfile wildcard +
on-demand-TLS block** on the Windows box (§3.7). Everything else Ralph owns.

## 1. Ground truth (audited 2026-06-07 — infra is READY)

### 1.1 Verified-live prerequisites (all GREEN as of 2026-06-07)

- **Wildcard DNS already exists:** `*.jeltechsolutions.com` A-record → the box's
  public IP (159.196.60.200). So `anything.jeltechsolutions.com` already resolves
  to the Windows host. **No new DNS records are needed per-app.** (Runbook §0,
  verified `dig`.)
- **Caddy v2.7.6** runs on the Windows box at `C:\Caddy\Caddyfile`, ACME via
  Let's Encrypt (`acme_ca …/directory`, email admin@iworkrapp.com). v2.7.6
  supports **on-demand TLS** (`on_demand` + `tls { on_demand }` + an `ask`
  endpoint) — this is the Vercel-style "issue a cert the first time a new
  subdomain is hit" mechanism. **No wildcard cert / DNS-01 needed.**
- **The `oh.jeltechsolutions.com` block** already reverse-proxies to WSL
  `localhost:3000` (the openhands-app container). The new per-app subdomains will
  proxy to the SAME app server, which routes by Host header (§3.5).
- **openhands-app** runs as a systemd `--user` unit (`docker run --rm`), image
  tag in `/home/claude/openhands-app.env` → `POCKETHANDS_IMAGE=`. Current live
  image: `pockethands-openhands:e3d9abf-patches-v60`. Deploy = bump that tag +
  `systemctl --user restart openhands-app` (a raw `docker run` is reverted by the
  `--rm` supervisor — learned in the APK E2E, see that PRD's PROGRESS.md).
- **The container already has** the docker socket mounted (docker-out-of-docker),
  `/tmp/apk` + `/home/claude/apk-secrets` bind mounts (reuse this pattern for a
  `/home/claude/web-sites` host dir), and a JWT auth seam (`_require_user_id`).
- **JWT for E2E** is at `~/.config/openhandapp/e2e_jwt` (operator `jlewi142`,
  `sub: github:42229769`), valid. Provider tokens (GitHub + GitLab) are valid in
  the server `provider_token_store`. The GitLab clone-URL `oauth2:TOKEN@` form is
  deployed (v56+). **Do NOT re-link providers — the tokens are fine.**

### 1.2 The pattern to MIRROR (already shipped + production-verified for Android)

The Android "Install" pipeline (see `POCKETHANDS_APK_REAL_E2E_VERIFY_PRD` +
its PROGRESS.md/REPORT.md) is the blueprint. Copy its shape, do NOT reinvent:

- Server overlay routes: `.pockethands-patches/v0/openhands/server/routes/apk_build.py`
  (`POST /api/v1/apk/build`, `GET .../stream` SSE, `.../result`, `.../apk`),
  `apk_detect_flow.py` (tree/file probe), `apk_build_flow.py` (pure state machine).
- Build runs in a one-shot **non-root, resource-capped** sidecar container via the
  docker socket; clone runs as root then `chown -R <builduid>` the checkout
  (the v58 fix); build container gets `--network bridge` for dep fetch.
- Per-user isolation: `user_id = JWT sub`; request body `extra="forbid"`; every
  follow-up call re-derives ownership server-side (a non-owner build id → 404).
- Flutter UI: `lib/features/apk_install/` — `install_app_bar_action.dart`
  (Install/Open gate + multi-candidate picker), `apk_build_sheet.dart` (SSE
  progress), `apk_error_dialog.dart` (`Send to AI` self-heal), `apk_detect_service.dart`.

### 1.3 Candidate operator repos for the REAL test (a MIX of stacks)

Use the operator's real repos across GitHub + GitLab. Confirm the live set with
`GET /api/v1/projects` (or the provider tree API) but expect a mix like:
- **React/Vite/Next** web apps (the common case)
- **Static HTML** sites
- **A repo that has BOTH** an Android app AND a web front-end (test the
  multi-target Install offering BOTH — §3.6)
- A **non-web** repo (assert detect → not installable-as-web)
Record the exact repo paths you use in the E2E report (§T-W tasks below).

## 2. Architecture (mirror Android; new web-specific pieces called out)

### 2.1 New server overlay files (author on the Mac, deploy per AGENTS.md rule 1)

All under `.pockethands-patches/v0/openhands/server/routes/`:
- `web_detect_flow.py` — pure web-project detection (tree/file probe). Mirrors
  `apk_detect_flow.py`. Returns `installable`, `kind` (one of
  `static|node|next|vite|cra|blazor_wasm|dotnet|unknown`), `moduleDir`,
  `buildCmd`, `outputDir`, `candidates[]` (for monorepos), `reason`.
- `web_build_flow.py` — pure build+publish state machine
  (`clone → detect → build → publish → ready` / `*_failed`). Mirrors
  `apk_build_flow.py`. NO network/docker calls in the pure module — those are
  injected `BuildDeps` (so it unit-tests headless).
- `web_deploy.py` — the FastAPI router (`/api/v1/web/...`, §2.2). Mirrors
  `apk_build.py`. Wired in `app.py` via a `configure_web_deploy(token_resolver=…)`
  seam (the SAME provider-token-store resolver `app.py` already builds for APK —
  reuse it; do NOT add a second token store).
- `web_host.py` — the **per-app static/host server**: given an inbound request
  whose `Host` is `<slug>.jeltechsolutions.com`, serve that app's published
  bundle (static files) OR reverse-proxy to that app's per-app container (for
  server-rendered stacks — §3.4). Read-only to the published dir; never serves
  one user's site under another's slug (the slug→user map is authoritative).
- `web_tls_ask.py` (or a route in `web_deploy.py`): `GET /api/v1/web/tls-ask?domain=…`
  → `200` iff `domain` is a provisioned, non-expired app slug; else `404`. This is
  Caddy's on-demand-TLS gate so Caddy won't mint certs for arbitrary subdomains.

### 2.2 HTTP surface (all under `/api/v1/web`, JWT-guarded except tls-ask)

```
GET  /api/v1/web/detect?repo=&gitProvider=&ref=     -> {installable, kind, candidates[], slugSuggestion, ...}
POST /api/v1/web/deploy   {repo, gitProvider, ref?, moduleDir?, slug?}  -> {deployId, slug, status:queued}
GET  /api/v1/web/deploy/:id/stream                   -> SSE clone→build→publish→ready stages
GET  /api/v1/web/deploy/:id/result                   -> final job JSON {status, url, slug, expiresAt, logTail, classified}
GET  /api/v1/web/slug/check?slug=                    -> {available: bool, suggestion?}
GET  /api/v1/web/sites                               -> caller's deployed sites [{slug,url,repo,expiresAt,kind}]
DELETE /api/v1/web/sites/:slug                       -> tear down early (owner only)
GET  /api/v1/web/tls-ask?domain=                     -> 200/404  (PUBLIC; Caddy on-demand gate)
GET  (Host: <slug>.jeltechsolutions.com) /*          -> served by web_host.py (the live site)
GET  (Host: <slug>...) /manifest.webmanifest          -> PWA manifest (favicon-derived icon) for A2HS
```

Per-user isolation EXACTLY as APK (AGENTS.md rule 3): `user_id = JWT sub`,
body `extra="forbid"`, every `:id`/`:slug` call re-derives ownership → 404 for
non-owners. tls-ask is the ONLY unauthenticated route and it leaks nothing beyond
"is this slug live" (which is already public via DNS).

### 2.3 Subdomain / slug allocation (the "Vercel name" UX)

- **Suggestion:** derive a slug from the repo name → lowercase, `[a-z0-9-]`,
  collapse repeats, trim to **≤ 30 chars** (operator: "not too long!"). E.g.
  `mvr-assist/mvrassist-flutter` → `mvrassist`.
- **Collision:** `GET /web/slug/check?slug=` returns availability. If taken,
  the UI lets the user type their own; if THAT'S taken, auto-append a short
  random suffix (`-a4f`, 3 base36 chars) and re-check until free.
- **Reserved slugs** (never allocatable): `oh`, `ai`, `ai2`, `www`, `api`,
  `bigsmslive`, `sitekee-api`, `zbigsms`, `admin`, `app`, plus anything already
  in the Caddyfile. Keep this denylist in code + assert in a unit test.
- **Registry:** a per-user-namespaced JSON/SQLite under the state dir
  (`/.openhands/web-sites/<user_id>/<slug>.json`) recording
  `{slug,user_id,repo,gitProvider,ref,moduleDir,kind,createdAt,expiresAt,publishDir,containerId?}`.
  The slug→user map is global (uniqueness) but each record is owner-scoped.

### 2.4 90-day TTL + teardown (operator: "only host 90 days")

- `expiresAt = createdAt + 90d`. A background reaper (mirror
  `sandbox_reaper.py`) sweeps on an interval: for any site past `expiresAt`,
  delete the published files / stop+rm the per-app container, drop the registry
  record, and remove the Caddy route hint (on-demand TLS auto-forgets when
  tls-ask starts returning 404 — no Caddyfile edit per teardown). A re-deploy of
  the same repo **resets** the 90-day clock.
- Disk guard: cap total web-sites disk (env `POCKETHANDS_WEB_MAX_DISK_GB`,
  default e.g. 20) and per-site size; refuse a publish that would exceed it with a
  classified `disk_full` error (NOT sent to AI — it's an operator concern).
