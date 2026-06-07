---
tags: [project-doc, pockethands, web-deploy, vercel-clone, on-demand-tls, wildcard-dns, pwa, install, gocode]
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
| Wildcard TLS (DNS-01 cert, the Vercel model) | ⚠️ mostly | one-time host change on the Windows box (xcaddy DNS-plugin build + a `*.jeltechsolutions.com` DNS-01 block + a DNS-API token) — Ralph drafts it; the operator applies+reloads ONCE, then every site is automatic forever. See §3.4 + §3.7 + §7. |
| 90-day TTL reaper | ✅ yes | background sweep, mirrors sandbox_reaper |
| PWA install (add-to-home-screen, favicon icon) | ✅ yes | inject/serve a manifest; deep-link the OS A2HS |
| Real E2E on operator repos + emulator | ✅ yes | curl the live endpoints + drive Chrome on emulator-5554 |

The ONLY genuinely host-bound step is the **one-time DNS-01 wildcard Caddy setup**
on the Windows box (xcaddy build w/ a DNS plugin + a `*.jeltechsolutions.com`
DNS-01 block + a DNS-API token — §3.4/§3.7). Applied ONCE; thereafter every new
site is fully automatic forever: wildcard DNS already resolves all prefixes, and
ONE auto-renewed `*.jeltechsolutions.com` Let's Encrypt wildcard cert covers
unlimited subdomains (NO per-site cert issuance, NO Let's Encrypt rate-limit
concern, NO Namecheap edit per site, NO manual renewal — exactly like Vercel; see
§3.4). Everything else Ralph owns.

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

## 3. Design details

### 3.1 Web detection (any stack — be generous but honest)

Probe the repo tree (provider tree API, no full clone — mirror apk detect) and
classify by signal files, returning the build recipe:

| kind | signal | build (in sandbox) | output dir |
|---|---|---|---|
| `next` | `next.config.*` / `"next"` dep | `npm ci && npm run build` (+ export if static) | `.next` (SSR → container) or `out/` (static export) |
| `vite` | `vite.config.*` | `npm ci && npm run build` | `dist/` |
| `cra` | `react-scripts` dep | `npm ci && npm run build` | `build/` |
| `node` (generic) | `package.json` w/ `build`+`start` | `npm ci && npm run build` | per `start` (container) |
| `static` | `index.html` at root/`public/` and NO package.json build | none (publish as-is) | repo/subdir root |
| `blazor_wasm` | `*.csproj` w/ `Components.WebAssembly` | `dotnet publish -c Release` | `bin/Release/**/wwwroot` |
| `dotnet` (server) | `*.csproj` (Razor Pages/MVC, not WASM) | `dotnet publish -c Release` | container (kestrel) |
| `unknown` | none of the above | — | not installable-as-web + reason |

- Respect the package-manager lockfile (`pnpm-lock.yaml`→pnpm, `yarn.lock`→yarn,
  else npm). Respect an explicit `"build"`/`"start"` script over heuristics.
- **Monorepo:** return MULTIPLE `candidates[]` (each with its own
  `moduleDir`/`kind`/`buildCmd`/`outputDir`) so the UI shows a picker — same as
  the APK monorepo path. Rank by signal score.
- Detection NEVER throws out of a single file fetch (degrade to skip); only a
  tree-list failure marks an infra error. Mirror `apk_detect_flow`.

### 3.2 Build sandbox (mirror apk-builder; add a web-builder image)

- Add a **`web-builder:v1`** container image (Node LTS + pnpm + yarn + the .NET 8
  SDK + a static file server), non-root uid 10001 (match the apk chown convention),
  authored in the same build context as apk-builder.
- `web_deploy._build` mirrors `apk_build._build`: clone as root → `chown -R
  10001:10001 <checkout>` → run the build in a one-shot `web-builder` container
  with `--network bridge` (deps need the registry), `--memory`/`--cpus` caps,
  `-v <checkout>:/work`. Capture full stdout/stderr; keep a rich `logTail` AND a
  parsed `classified` (kind/hint/file/line) so error→Send-to-AI gets a good seed
  (fix the classification-quality gap noted in the APK work here).
- The clone token is embedded ONLY in the clone URL (GitLab `oauth2:TOKEN@`,
  GitHub `TOKEN@`), never logged, never inside the build container.

### 3.3 Publish + hosting (static vs. server-rendered)

Two hosting modes, both locked to the user's per-app sandbox but publicly reachable:
- **Static mode** (vite/cra/static/next-export/blazor-wasm): copy the build
  `outputDir` into `/home/claude/web-sites/<user_id>/<slug>/` (bind-mounted into
  openhands-app). `web_host.py` serves it directly (SPA fallback to `index.html`,
  correct MIME, gzip, immutable cache for hashed assets).
- **Container mode** (next-SSR/node/dotnet-server): build a per-app image and run
  a long-lived **non-root, resource-capped, no-inbound-host-port** container on an
  internal docker network; `web_host.py` reverse-proxies `<slug>` → that
  container. This is the "still locked to their docker container but publicly
  available" requirement. The reaper stops+rm it at TTL.
- **v1 default:** ship **static mode first** (covers React/Vite/CRA/HTML/
  Blazor-WASM = the bulk). Container mode (SSR/dotnet-server) is a `kind`-gated
  follow-up within this PRD; if a kind needs container mode before it's built,
  detect returns installable but the build returns a classified
  `needs_container_mode` error with a clear message (NOT a crash).

### 3.4 TLS: DNS-01 wildcard cert (the ACTUAL Vercel model) — PRIMARY mechanism

**This is exactly how Vercel/Netlify/Cloudflare Pages serve thousands of
customer subdomains: ONE auto-renewed wildcard certificate, not one cert per
site.** A `*.jeltechsolutions.com` wildcard cert covers **unlimited** subdomains
under a SINGLE certificate, so the Let's Encrypt per-domain new-cert rate limit
(50/week) is **structurally a non-issue** — we issue ONE cert and Caddy renews
that same one cert (~every 60 days; renewals are rate-limit-exempt). New sites
launch **instantly** (the cert already exists — zero per-site issuance, nothing
to fail or throttle). This is all **free** (Let's Encrypt) and **fully automatic**
(Caddy renews via the DNS API — the operator NEVER manually renews anything).

**Two separate, both-already-handled pieces (don't conflate):**

1. **Wildcard DNS A-record** — `*.jeltechsolutions.com` → the box's public IP
   (159.196.60.200) **already exists in Namecheap** (verified live:
   `randomtest123.jeltechsolutions.com` resolves). So ANY new prefix resolves
   automatically, in seconds, with **NO Namecheap change per site, ever.**
2. **Wildcard TLS cert** — `*.jeltechsolutions.com`, obtained by Caddy via the
   **ACME DNS-01 challenge** (Caddy writes a temporary `_acme-challenge` TXT
   record via the DNS provider API, Let's Encrypt verifies it, issues the
   wildcard). Caddy then **auto-renews it forever** the same way. DNS-01 is the
   ONLY ACME challenge type Let's Encrypt allows for wildcard certs.

**Why DNS-01 wildcard over per-subdomain on-demand TLS (the comparison that
settles it):**

| | DNS-01 wildcard (PRIMARY) | On-demand per-subdomain (fallback only) |
|---|---|---|
| Certs issued | **1, covers all subdomains** | 1 per site |
| LE 50-new-certs/week limit | **never relevant** (one cert) | **hits the wall at ~50 sites/week** |
| New-site launch | **instant** (cert already exists) | Caddy must call LE per site (can throttle/fail) |
| Renewal | Caddy auto-renews the 1 cert | Caddy auto-renews each cert |
| Operator manual renewal | **none** | none |
| One-time setup cost | a DNS-API token + an xcaddy build w/ the DNS plugin | a Caddyfile `on_demand` block |

The "manual renewal" worry is unfounded: **DNS-01 is auto-renewed by Caddy** —
the only one-time cost is giving Caddy a DNS-provider API token once.

**DECISION MADE — Cloudflare (Option A), ALREADY PARTLY SET UP (2026-06-07):**
The operator chose Cloudflare. A human/agent has ALREADY: added the
`jeltechsolutions.com` zone to the **Admin@stakksoftware.com** Cloudflare account
(id `437f6efaf58b9cfb66385dc30d54687b`), verified the auto-scan imported ALL
records (wildcard `*`, apex, www, the Microsoft-365 MX/SPF/MS-verify/autodiscover
— nothing breaks on cutover), and obtained the assigned nameservers
`alaric.ns.cloudflare.com` + `carlane.ns.cloudflare.com`. The FULL remaining
runbook (set records to DNS-only, switch Namecheap nameservers, create the
`CF_API_TOKEN`, xcaddy-build + Caddyfile block) is written verbatim in
`docs/test-reports/2026-06-07-web-deploy-e2e/CADDY_BLOCK.md`. **Ralph CANNOT do
these legs** (no browser, no STAKK/Namecheap creds, no Windows-host access) — they
are the operator tail. Ralph DOES build the server `tls-ask` endpoint + web
hosting that the Caddy block proxies to. Use `caddy-dns/cloudflare`.

**DNS provider (verified):** `jeltechsolutions.com` nameservers are
`dns1/dns2.registrar-servers.com` → **Namecheap** (being delegated to Cloudflare
per the decision above). Two supported options were considered; Cloudflare won:
- **Option A (recommended): delegate `jeltechsolutions.com` DNS to Cloudflare
  (free)** and use the `caddy-dns/cloudflare` plugin. Cloudflare's DNS API is the
  gold standard for ACME DNS-01 (fast, reliable, a scoped API token). This is the
  most Vercel-like, most robust path. Migration = change the 2 NS records at the
  registrar + re-create existing records in Cloudflare (one-time, ~15 min).
- **Option B (no DNS migration): `caddy-dns/namecheap` plugin** against
  Namecheap's API directly. Works, but Namecheap's API requires API-access
  enabled on the account + the server's public IP allowlisted, and is more flaky
  for ACME than Cloudflare. Acceptable if the operator won't move DNS.

**The one-time host change (drafted by Ralph, applied by operator — §3.7/§7):**
1. Build a **custom Caddy with the DNS plugin** via `xcaddy`
   (`xcaddy build --with github.com/caddy-dns/cloudflare` — or `/namecheap`).
   Stock `caddy.exe` v2.7.6 does NOT include DNS plugins; this replaces the
   binary (back up the old one). Verify `caddy list-modules | findstr dns`.
2. Put the DNS-API token in the Caddyfile global block + a wildcard site block:
   ```
   {
     # ...existing email/acme_ca...
   }
   *.jeltechsolutions.com {
     tls {
       dns cloudflare {env.CF_API_TOKEN}   # or: dns namecheap {env.NAMECHEAP_API_KEY} {env.NAMECHEAP_API_USER}
     }
     reverse_proxy localhost:3000 {
       header_up Host {host}
       header_up X-Forwarded-Proto {scheme}
       header_up X-Forwarded-For {remote}
     }
     encode zstd gzip
   }
   ```
   Caddy obtains + auto-renews the `*.jeltechsolutions.com` wildcard via DNS-01.
   Existing `oh.`/`ai2.` explicit blocks still match first (Caddy prefers the most
   specific host), so nothing existing breaks.
3. `caddy validate` + reload. Done — every future site is automatic forever.

**On-demand TLS = OPTIONAL fallback only.** If the operator declines the DNS-API
token / xcaddy build, the system still works via Caddy `on_demand` TLS gated by
`GET /api/v1/web/tls-ask` (200 for live slugs). This issues a free LE cert
per-subdomain on first hit — fine for low volume but subject to the 50/week cap.
The `tls-ask` endpoint MUST be built regardless (it's cheap and also used by the
reaper to stop serving expired slugs), but the PRIMARY production path is the
DNS-01 wildcard above.

**E2E for T-W6:** prove the wildcard path — after the DNS-01 block is applied,
`https://<any-new-slug>.jeltechsolutions.com/` serves over a valid
`*.jeltechsolutions.com` Let's Encrypt cert WITHOUT any new per-site issuance
(record cert subject `CN=*.jeltechsolutions.com` + issuer + dates). If the
operator hasn't applied the DNS-01 block during the run, fall back to the
on-demand path for the test and mark the wildcard leg BLOCKED-ON-OPERATOR (do NOT
fake it).

### 3.5 Host-header routing (one app server, many sites)

`web_host.py` middleware: if `request.url.hostname` ends with
`.jeltechsolutions.com` AND the label is a known slug → serve/proxy that site;
else fall through to the normal OpenHands app (so `oh.jeltechsolutions.com` keeps
working unchanged). Unknown/expired slug → a friendly 404 page. Never 500. Add a
pure-function unit test for the routing decision.

### 3.6 Multi-target Install (the operator's key ask)

Generalize `InstallAppBarAction` (today APK-only):
- A unified detect returns BOTH `androidInstallable` (existing apk detect) and
  `webInstallable` (new). When >1 target type is available (repo has an Android
  app AND a web front-end), the Install button opens a sheet:
  **"Install as… [Android app] [Web app]"** (+ the existing monorepo candidate
  picker within each).
- After install, the button flips to **Open**:
  - Android installed → Open launches the package (existing behavior).
  - Web installed → Open opens `https://<slug>.jeltechsolutions.com` + offers
    **Add to Home Screen** (§3.6.1).
  - If BOTH installed, Open shows a menu listing both.
- Keep ALL existing APK code paths intact; add web as a sibling, not a rewrite.

### 3.6.1 PWA / Add-to-Home-Screen with the site favicon (iOS + Android)

- `web_host.py` serves a `manifest.webmanifest` per site: `name` (app/repo name),
  `start_url: /`, `display: standalone`, `theme_color`, and **icons derived from
  the site's favicon** (operator's explicit ask). Resolve via the repo's
  `favicon.ico`/`apple-touch-icon`/`<link rel=icon>` in the built `index.html`;
  fallback to a generated icon from the app-name initial. Emit the required sizes
  (192/512/maskable/apple-touch 180). Inject `<link rel=manifest>` +
  `apple-touch-icon` + `apple-mobile-web-app-capable` into the served index.html
  if absent.
- **Android:** Chrome shows the native install/A2HS prompt for a valid PWA; GoCode
  deep-links it.
- **iOS:** Safari A2HS is manual (Share → Add to Home Screen); GoCode shows a
  one-time coach overlay with the steps + favicon preview. Our injected
  `apple-touch-icon` becomes the home-screen icon. No app required.
- Result: a real home-screen launcher on BOTH platforms with the site's own
  favicon — no store, no review.

### 3.7 The one host-config change (Caddy) — drafted by Ralph, applied by operator

Ralph writes the full **DNS-01 wildcard** setup (PRIMARY, §3.4) into
`docs/test-reports/2026-06-07-web-deploy-e2e/CADDY_BLOCK.md`: the `xcaddy` build
command with the DNS plugin (`caddy-dns/cloudflare` recommended, `/namecheap`
alternative), the Windows `caddy.exe` backup+swap, the global block + the
`*.jeltechsolutions.com { tls { dns ... } reverse_proxy localhost:3000 }` block,
the DNS-API-token env wiring, `caddy validate`, and reload — PLUS the on-demand
fallback block as a secondary option. The operator applies it **once**; after
that EVERY future site is automatic forever (wildcard DNS already resolves; the
one wildcard cert covers all subdomains and Caddy auto-renews it). Until applied,
slugs resolve via DNS but TLS won't issue — the E2E can still verify
build+publish+routing via a `Host:`-header fallback harness against the existing
`oh` host (note this clearly; do not fake the TLS leg).

## 4. Task breakdown (REAL repos, REAL emulator, REAL build+host — test & fix)

> Ralph parses the `- [ ]` lines below into its tracker. Each task is
> independently verifiable and ends with an explicit live-verification step.
> Author all server code as overlays on the Mac under `.pockethands-patches/v0`
> (AGENTS.md rule 1), deploy via the env-file image-tag bump + `systemctl --user
> restart` (NOT a raw `docker run`), and COMMIT before any branch switch (rule 5).
> The JWT + clone tokens are at `~/.config/openhandapp/e2e_jwt`. Do NOT re-link
> providers — the tokens are valid.

<!-- TASKS_START -->
- [ ] T-W1 — Web detection flow + endpoint. Author `web_detect_flow.py` (pure tree/file probe, §3.1) + `GET /api/v1/web/detect` in `web_deploy.py`, wired in `app.py` via the EXISTING provider-token resolver (reuse the APK one; do not add a second token store). Classify static/node/next/vite/cra/blazor_wasm/dotnet/unknown with buildCmd+outputDir+candidates[]+slugSuggestion. Unit-test the pure classifier headless (a fixture per kind + a monorepo + a non-web repo + the reserved-slug denylist). Deploy (vNN overlay). VERIFY LIVE: `GET /api/v1/web/detect` against the operator's REAL repos (a React/Vite app, a static HTML site, a repo that ALSO has an Android app, and a non-web repo) returns correct installable/kind/candidates; write results to `docs/test-reports/2026-06-07-web-deploy-e2e/detect.md`.
- [ ] T-W2 — web-builder container image. Author the `web-builder:v1` Dockerfile (Node LTS + pnpm + yarn + .NET 8 SDK + a static server), non-root uid 10001, same build context as apk-builder. Build it on the WSL host. VERIFY: `docker run --rm web-builder:v1 bash -lc 'node -v; pnpm -v; yarn -v; dotnet --version'` prints all versions; record in `docs/test-reports/2026-06-07-web-deploy-e2e/builder.md`.
- [ ] T-W3 — Build+publish state machine (static mode). Author `web_build_flow.py` (pure clone→detect→build→publish→ready machine, injected BuildDeps) + the prod `_default_build_deps` in `web_deploy.py` mirroring apk_build (clone as root → chown -R 10001:10001 → one-shot web-builder `--network bridge` build → copy outputDir into `/home/claude/web-sites/<user_id>/<slug>/`). Add `POST /api/v1/web/deploy` + `GET .../stream` (SSE) + `.../result`. Unit-test the pure flow. Deploy. VERIFY LIVE: a real `POST /api/v1/web/deploy` for the operator's REAL React/Vite repo reaches `status:ready` with a published bundle on disk (list files, assert `index.html` + hashed assets). FIX any build failure at its real layer; capture rich logTail+classified. Save to `.../deploy-static.md`.
- [ ] T-W4 — Slug allocation + collision + registry + reserved denylist. Implement the slug suggester (≤30 chars), `GET /api/v1/web/slug/check`, auto-suffix on collision, the reserved denylist (oh/ai/ai2/www/api/admin/app + existing Caddy hosts), and the per-user registry under `/.openhands/web-sites/<user_id>/<slug>.json` with createdAt/expiresAt(90d). Unit-test suggester + collision + denylist + per-user isolation (user A cannot read/delete user B's slug → 404). VERIFY LIVE: deploy two repos → distinct slugs; a reserved slug → rejected; `GET /api/v1/web/sites` returns only the caller's sites. Save to `.../slugs.md`.
- [ ] T-W5 — Host-header routing + the live site (web_host.py). Implement Host-based routing: `<slug>.jeltechsolutions.com` → serve that user's published static bundle (SPA fallback, MIME, gzip, immutable cache); unknown/expired → friendly 404; everything else falls through to the normal OpenHands app unchanged. Pure routing-decision fn unit-tested + a path-traversal test. Deploy. VERIFY LIVE (fallback harness until the Caddy TLS block is applied): hit the app server with `Host: <slug>.jeltechsolutions.com` (curl `--resolve` or `-H Host`) → published `index.html` + an asset served; `Host: oh.jeltechsolutions.com` still serves the normal app. Save to `.../routing.md`.
- [ ] T-W6 — Wildcard TLS (DNS-01 PRIMARY) + on-demand fallback gate (§3.4). PRIMARY: draft the full DNS-01 wildcard setup into `docs/test-reports/2026-06-07-web-deploy-e2e/CADDY_BLOCK.md` — the `xcaddy build --with github.com/caddy-dns/cloudflare` (and the `/namecheap` variant), the binary-swap + backup steps, the global block + `*.jeltechsolutions.com { tls { dns ... } reverse_proxy localhost:3000 }` block, the DNS-API-token env wiring, `caddy validate`, and reload. ALSO implement `GET /api/v1/web/tls-ask?domain=` (200 for live non-expired slugs, 404 otherwise; PUBLIC) — required regardless (reaper + on-demand fallback use it). The on-demand fallback Caddy block goes in the same doc as Option-fallback. Apply the wildcard block via the operator tail (§7). VERIFY LIVE once applied: `https://<any-new-slug>.jeltechsolutions.com/` serves the site over a valid `CN=*.jeltechsolutions.com` Let's Encrypt cert with NO new per-site issuance (`echo | openssl s_client -connect <slug>.jeltechsolutions.com:443 -servername <slug>.jeltechsolutions.com | openssl x509 -noout -subject -issuer -dates` → subject is the wildcard); a brand-new slug works instantly with zero extra cert issuance. If the operator hasn't applied the DNS-01 block during the run, prove the on-demand fallback instead and mark the wildcard leg BLOCKED-ON-OPERATOR (do NOT fake it). Save to `.../tls.md`.
- [ ] T-W7 — Multi-target Install + Install→Open in the Flutter app. Generalize `InstallAppBarAction` so detect surfaces BOTH android + web targets: with >1 target type, an "Install as… [Android] [Web]" sheet (+ the existing monorepo candidate picker within each). Add a web build sheet (SSE progress mirroring apk_build_sheet) + a web error→Send-to-AI dialog (reuse the seed plumbing). After web install, Open opens `https://<slug>...` + offers Add-to-Home-Screen. Keep ALL existing APK paths intact. Widget+unit tests for the target picker + Install→Open flip + the web error gate. VERIFY: `flutter analyze` clean + `flutter test` green for the apk_install feature. Save to `.../app-ui.md`.
- [ ] T-W8 — PWA / Add-to-Home-Screen with the favicon icon (iOS + Android). Serve `manifest.webmanifest` per site with favicon-derived icons (resolve the repo favicon/apple-touch-icon or generate from the name initial; emit 192/512/maskable/180). Inject `<link rel=manifest>` + apple-touch-icon + apple-mobile-web-app-capable into the served index.html if absent. In-app: Android deep-links the Chrome A2HS prompt; iOS shows the Safari Share→Add-to-Home-Screen coach with the favicon preview. VERIFY LIVE on emulator-5554: deploy a real site, open `https://<slug>...` in the emulator browser, confirm the PWA manifest loads + the install/A2HS affordance appears + the icon is the site favicon; screenshot it. Save to `.../pwa.md` + screenshots.
- [ ] T-W9 — 90-day TTL reaper + early teardown + disk guard. Background reaper (mirror sandbox_reaper) deletes published files / stops+rm per-app containers past expiresAt + drops the registry record (on-demand TLS auto-forgets via tls-ask 404). `DELETE /api/v1/web/sites/:slug` (owner-only) for early teardown; re-deploy resets the 90-day clock. Disk cap (POCKETHANDS_WEB_MAX_DISK_GB) → classified `disk_full` (not sent to AI). Unit-test the reaper decision (expired vs not) + owner-only delete. VERIFY LIVE: deploy a site, force-expire its record, run a reaper tick → files gone + slug 404s + tls-ask 404s. Save to `.../ttl.md`.
- [ ] T-W10 — REAL end-to-end on the operator's emulator + repos, final report. Drive the WHOLE flow against the operator's REAL repos on emulator-5554 (already signed in; reuse the JWT seam): detect → Install (web target) → SSE build → published → `https://<slug>...` live → Open in emulator browser → Add-to-Home-Screen with favicon. Use agent-browser/Chrome on the emulator for the OS A2HS step if needed. Test the BOTH-targets repo (Android + web offered). FIX anything unintended at its real layer. Write `docs/test-reports/2026-06-07-web-deploy-e2e/REPORT.md` (final ledger: repos used, slugs, timings clone/build/publish, screenshots, every bug found+fixed, Caddy-block status, caveats) + update the MCP catalog/docs if a new image was added. Mark the PRD verified ONLY when build+host+install are proven live (or honestly flag the Caddy-TLS leg if operator-blocked).
<!-- TASKS_END -->

## 5. Per-user isolation & security (non-negotiable — AGENTS.md rule 3+4)

- `user_id = JWT sub`; bodies `extra="forbid"`; every `:id`/`:slug` call
  re-derives ownership server-side → 404 for non-owners. The slug registry is the
  authority; a slug can NEVER serve another user's bundle.
- Build + per-app containers run **non-root, resource-capped, no inbound host
  port** (only reachable via the app server's internal proxy). The clone token
  lives ONLY in the clone URL — never logged, never inside the build container.
- `tls-ask` is the only public endpoint and leaks nothing beyond "is this slug
  live" (already public via DNS). The reserved-slug denylist prevents hijacking
  `oh`/`api`/etc.
- Published static content is untrusted user output: no server-side execution in
  static mode, and never let a served path traverse outside the site dir
  (path-traversal test required).

## 6. Testing matrix (REAL — the whole point)

| Case | Expect |
|---|---|
| React/Vite real repo | detect web → deploy ready → site live → PWA installable |
| Static HTML real repo | detect static → publish as-is → live |
| Repo with Android + web | Install offers BOTH; each installs independently |
| Non-web repo | detect not-installable-as-web + reason |
| Monorepo, >1 web app | candidate picker; chosen module deploys |
| Slug collision | auto-suffix; reserved slug rejected |
| TTL expiry | reaper deletes; slug + tls-ask 404 |
| Non-owner slug access | 404 (isolation) |
| Path traversal on a site | blocked |
| iOS + Android A2HS | home-screen icon = site favicon |

## 7. Operator tail (MINIMAL)

1. **Pick a DNS-01 provider path** (one-time decision): (A, recommended) delegate
   `jeltechsolutions.com` DNS to Cloudflare (free, ~15 min) for the
   `caddy-dns/cloudflare` plugin, OR (B) keep Namecheap and enable its API +
   IP-allowlist for `caddy-dns/namecheap`. Provide the resulting DNS-API token to
   the box as an env var (e.g. `CF_API_TOKEN`).
2. **One-time host change:** from `.../CADDY_BLOCK.md`, build the custom Caddy with
   the DNS plugin (`xcaddy`), back up + swap `C:\Caddy\caddy.exe`, add the
   `*.jeltechsolutions.com` DNS-01 wildcard block, `caddy validate`, reload. After
   this, EVERY future site is automatic forever — no per-site work, no renewals.
3. (Optional) approve adding a host-diagnostics WRITE command if you want Ralph to
   apply Caddy reloads itself later — default is operator-applies.
4. (Fallback) if you decline the DNS-API token / xcaddy build, apply the simpler
   on-demand-TLS block instead (also in `.../CADDY_BLOCK.md`) — works, but capped
   at ~50 new sites/week by Let's Encrypt.
5. emulator-5554 is already signed in; adb/Chrome on it need no extra steps.

## 8. Non-goals (v1)

- Custom user-owned domains (only `*.jeltechsolutions.com` slugs).
- Server-rendered/container hosting is a gated follow-up; static mode ships first.
- Billing/quotas beyond the disk guard + 90-day TTL.
- iOS NATIVE app install — covered by the SEPARATE iOS PRD (read-by-human-first).
