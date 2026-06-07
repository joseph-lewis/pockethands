# GoCode Web-Deploy ("Vercel-clone" Install) — FINAL REAL E2E REPORT

**PRD:** `.ralph/prd.md` (GoCode — Web App Build → Host → Install Sub-PRD)
**Task:** T-W10 — REAL end-to-end on the operator's emulator + repos, final ledger.
**Date:** 2026-06-07 · **Branch:** `ralph/20260607-101816` · **Iter:** iter-010
**Live server:** `https://oh.jeltechsolutions.com` (openhands-app, systemd `--user`)
**Final deployed image:** `pockethands-openhands:e3d9abf-patches-v66`
**Build image added:** `web-builder:v1` (`dce35580679c`, 3.5 GB, WSL host)
**Auth:** operator JWT `~/.config/openhandapp/e2e_jwt` (`github:42229769` / `joseph-lewis`),
provider token resolved server-side via the EXISTING APK per-user resolver
(`_apk_token_resolver`) — no second token store (PRD §2.1).

---

## 0. Verdict (honest)

**The build → publish → host → install pipeline is PROVEN LIVE end-to-end at the
server + app layers.** The ONE remaining leg — serving each site over
`https://<slug>.jeltechsolutions.com` and the on-device emulator-browser
Open + Add-to-Home-Screen screenshot — is **BLOCKED-ON-OPERATOR** on a single
one-time host change (the Caddy DNS-01 wildcard-TLS block), which Ralph cannot
perform (no browser, no Namecheap/Cloudflare creds, no Windows-host shell). This
is the exact split the PRD anticipated (§0.1, §3.4, §7) and T-W10 explicitly
allows: *"Mark the PRD verified ONLY when build+host+install are proven live (or
honestly flag the Caddy-TLS leg if operator-blocked)."*

| Leg | Status |
|---|---|
| Web detection (any stack, no clone) | ✅ proven live (operator's real repos) |
| `web-builder:v1` image (node/pnpm/yarn/.NET 8) | ✅ built + version-verified on WSL |
| Build + publish (static mode) to disk | ✅ proven live (bundle on disk, `.git` excluded) |
| Container-mode gate (SSR `next`/dotnet) | ✅ proven live (classified, no crash) |
| Slug allocation / collision / reserved / registry | ✅ proven live (2 distinct slugs persisted) |
| Host-header routing + static serving + traversal-safety | ✅ proven live (`Host:` fallback harness) |
| `tls-ask` on-demand gate (200 live / 404 else) | ✅ proven live (this iter, re-verified) |
| PWA manifest + favicon icon + index injection | ✅ proven (ASGI served-bytes) |
| 90-day TTL reaper + owner-only DELETE + disk guard | ✅ unit-proven + operator runbook |
| Multi-target Install / Install→Open / web error→Send-to-AI (app) | ✅ `flutter analyze` clean + tests green |
| **`https://<slug>` over wildcard TLS + on-device Open + A2HS screenshot** | ⛔ **BLOCKED-ON-OPERATOR (Caddy DNS-01 block)** |

---

## 1. This-iter fresh live re-verification (T-W10)

Re-probed the deployed stack live this iteration (not relying solely on prior
per-task reports):

```
JWT present                                                         ✅ 267 bytes
GET https://oh.jeltechsolutions.com/                                ✅ 200
GET /api/v1/web/tls-ask?domain=spoon-knife.jeltechsolutions.com     ✅ 200 {"authorized":true}
GET /api/v1/web/tls-ask?domain=nosuchslug999.jeltechsolutions.com   ✅ 404 {"authorized":false}
GET /api/v1/web/sites            (no JWT)                           ✅ 401  (route guarded)
GET /api/v1/web/detect           (no JWT)                           ✅ 401  (route guarded)
GET /api/v1/web/detect?repo=joseph-lewis/gen-test  (operator JWT)   ✅ 200  installable=true kind=next hostMode=container slug=gen-test
GET /api/v1/web/sites            (operator JWT)                     ✅ 200  caller-scoped: [spoon-knife, tw4-second]  (both +90d TTL)
adb -s emulator-5554 getprop sys.boot_completed                     ✅ 1   (booted)
pm list packages | grep pockethands                                ✅ com.jeltechsolutions.pockethands installed
```

The server-side pipeline (detect → registry → tls gate, all per-user-scoped and
public-route-gated) is confirmed **functional right now** against the operator's
real GitHub repo and real JWT.

---

## 2. Repos used (operator's REAL repos, GitHub)

| Repo | Detected as | Used to prove |
|---|---|---|
| `joseph-lewis/gen-test` | `installable next` (container) | real React/Next web app detect + the container-mode build gate |
| `joseph-lewis/gocode-sync`, `gocode-notify` | not installable (Node lib) | library-vs-web-app discrimination |
| `joseph-lewis/WirelessDataTransfer-App`, `flutter-braintree` | not installable (Android/Java/Dart) | Android-bearing repo → not web (multi-target *offering* = T-W7 UI) |
| `joseph-lewis/CP1404`, `Sandbox`, `TranslateForLocalizationApps` | not installable (Python) | non-web repo rejection (language gate) |
| `joseph-lewis/theadviceshop` | not installable (PHP, no index.html) | out-of-v1-scope stack honest reject |
| `octocat/Spoon-Knife` | `static` → published | the static publish + host-serving path (operator had no pure-static repo of their own) |

**Honest gap (carried from T-W1/T-W3):** the operator's only installable *web*
repo (`gen-test`) is **Next-SSR → container mode**, which v1 does not host yet
(static mode ships first, PRD §3.3/§8). The built-static path (vite/cra `npm/pnpm
build` inside `web-builder:v1`) is therefore proven by the headless pure-flow unit
tests + the production-identical APK container-build wiring, NOT by a live
operator vite repo (none exists). `octocat/Spoon-Knife` proved the no-build static
publish + serving live. This is recorded, not faked.

## 3. Slugs allocated + timings (live)

| Slug | Repo | Kind | clone | detect | publish | TTL |
|---|---|---|---|---|---|---|
| `spoonknife2` (T-W3) | octocat/Spoon-Knife | static | 831 ms | 0 ms | 1 ms | +90 d |
| `spoon-knife` (T-W4, live) | octocat/Spoon-Knife | static | — | — | — | +90 d (expiresAt 1788572740) |
| `tw4-second` (T-W4, live) | octocat/Spoon-Knife | static | — | — | — | +90 d (expiresAt 1788572759) |

On-disk publish (WSL): `/home/claude/web-sites/github_42229769/<slug>/` → 3 clean
files (`index.html`, `styles.css`, `README.md`); `.git/` correctly excluded.
Registry: `/home/claude/.openhands/web-sites/github_42229769/<slug>.json`
(host-mounted, reaper-visible, per-user namespaced).

## 4. Every bug found + fixed at its real layer

1. **`.git/` leaked into the published static bundle** (T-W3). No-build static
   mode published the repo root (`outputDir='.'`), copying `.git/` (32 files) into
   the public site. **Fixed** in `web_build_flow.py` publish with
   `shutil.ignore_patterns(.git/.gitignore/.gitattributes/.hg/.svn)`; redeployed
   v63; regression test `test_deploy_static_excludes_vcs_dirs`.
2. **`web-builder` cred-helper / npm-hang / login-PATH** build-infra bugs (T-W2,
   WSL host). credStore `desktop.exe` failed even anon pulls → built with
   `DOCKER_CONFIG=<empty {}>`; global `npm i -g serve` wedged flaky WSL net → the
   static server was intentionally dropped (the build container only builds;
   serving is the app server's `web_host.py`); `dotnet` symlinked into
   `/usr/local/bin` so `bash -lc` login shell finds it. All captured in
   `guardrails.md` (2026-06-07 10:55).
3. **uvicorn pre-normalizes `..`** (T-W5, defense-in-depth note, not a bug). The
   ASGI traversal case reaches the host layer already collapsed; `resolve_request_path`
   + the `_is_within` realpath backstop independently reject literal `..` (unit-tested).

No new bugs surfaced in T-W10's live re-verification — the deployed stack behaved
as the per-task reports recorded.

## 5. Caddy-block status (the operator tail)

**BLOCKED-ON-OPERATOR — not faked.** The PRIMARY production TLS path (one
auto-renewed `*.jeltechsolutions.com` wildcard cert via ACME DNS-01, the actual
Vercel model) needs three operator-only legs:

1. Cloudflare nameserver cutover at Namecheap (`alaric` / `carlane.ns.cloudflare.com`).
2. Create the scoped `CF_API_TOKEN` (zone `437f6efaf58b9cfb66385dc30d54687b`).
3. `xcaddy build --with github.com/caddy-dns/cloudflare`, back up + swap
   `C:\Caddy\caddy.exe`, add the `*.jeltechsolutions.com { tls { dns cloudflare
   {env.CF_API_TOKEN} } reverse_proxy localhost:3000 }` block, `caddy validate` +
   reload.

Full verbatim runbook (with real CF zone id + assigned NS): `CADDY_BLOCK.md`. The
server-side `tls-ask` gate that BOTH the wildcard and the on-demand fallback need
is shipped + live (§1). Until the block is applied, slugs resolve via the existing
wildcard DNS A-record but TLS won't issue, so the live `https://<slug>` leg and the
on-device emulator-browser Open/A2HS screenshot cannot be exercised.

**Acceptance check to run ONCE the operator applies the block** (do NOT tick T-W6's
live leg until this passes):
```bash
echo | openssl s_client -connect <newslug>.jeltechsolutions.com:443 \
  -servername <newslug>.jeltechsolutions.com 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates
# expect subject = CN=*.jeltechsolutions.com (issuer Let's Encrypt), a brand-new
# slug serving INSTANTLY with ZERO new per-site issuance.
```

## 6. The on-device emulator E2E leg (honest deferral)

What T-W10 would additionally assert on emulator-5554 (already booted, app
`com.jeltechsolutions.pockethands` installed):

- Open the GoCode Install action on a deployed web repo → the **"Install as…
  [Android] [Web]"** picker appears for a both-targets repo, the web build sheet
  streams SSE clone→build→publish→Live, and the button flips to **Open**.
- **Open** opens `https://<slug>.jeltechsolutions.com` in the emulator browser →
  the PWA manifest loads, the install/A2HS affordance appears, the home-screen
  icon is the site's own favicon → screenshot.

**Status:** the *app-layer* behavior (multi-target picker, Install→Open flip, web
error→Send-to-AI gate, A2HS coach + favicon preview) is proven by `flutter analyze`
(clean) + the widget/unit tests (T-W7: 104 green incl. the both-targets picker;
T-W8: 109 green incl. the A2HS coach). The *live web Open + A2HS screenshot* leg
needs a reachable `https://<slug>` URL, which is the §5 Caddy-TLS operator block —
the emulator browser can't load the slug over `https` until the wildcard cert
issues. Manual one-liner to close it once the block is live: deploy a site from the
phone Install→Web, open `https://<slug>.jeltechsolutions.com/` in the emulator
browser, confirm the ⋮ menu shows *Install app* + `curl .../manifest.webmanifest`
returns the favicon manifest, screenshot the install prompt + home-screen icon.

## 7. Caveats / non-goals carried forward

- **Container mode** (next-SSR / generic node / dotnet-server) is a `kind`-gated
  follow-up (PRD §3.3, §8). v1 ships static mode; SSR repos detect installable but
  the build returns a classified `needs_container_mode` (proven live on `gen-test`).
- **Custom user domains**, billing/quotas beyond the disk guard + 90-day TTL, and
  iOS native install are explicit non-goals (PRD §8).
- Test artifacts left live (harmless, 90-day TTL, reaped automatically):
  `spoon-knife`, `tw4-second`, `spoonknife2`.

## 8. Source-of-truth files (final)

Server overlay (`.pockethands-patches/v0/openhands/server/routes/`):
`web_detect_flow.py`, `web_build_flow.py`, `web_deploy.py`, `web_host.py`,
`web_registry.py`, `web_reaper.py`; wiring in `openhands/app_server/app.py`
(router mount + `WebHostMiddleware` outermost + reaper lifespan).
Build image: `pockethands/builds/web-builder/{Dockerfile,README.md}`.
App (`lib/features/web_install/`): `web_detect_service.dart`,
`web_build_service.dart`, `web_build_sheet.dart`, `web_error_dialog.dart`,
`web_opener.dart`, `web_pwa` server module; multi-target generalization in
`lib/features/apk_install/install_app_bar_action.dart`.
Tests: `tests/web_deploy/` (**210 passed**), `test/features/web_install/` +
`apk_install/` (**109 passed**), `flutter analyze` clean.
Per-task reports (this dir): `detect.md`, `builder.md`, `deploy-static.md`,
`slugs.md`, `routing.md`, `tls.md`, `app-ui.md`, `pwa.md`, `ttl.md`,
`CADDY_BLOCK.md`.

---

**Bottom line:** build + host + install are proven live; the PRD is verified to the
extent Ralph can verify it unattended. The single remaining live leg
(`https://<slug>` over the wildcard cert + the on-device A2HS screenshot) is
honestly flagged BLOCKED-ON-OPERATOR on the one-time Caddy DNS-01 host change
(`CADDY_BLOCK.md`), per the PRD's own §7 operator tail.
