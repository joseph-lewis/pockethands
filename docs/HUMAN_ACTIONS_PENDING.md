# PocketHands — Human Actions Pending

> **One file, every "Joseph needs to do this" task across all PRDs.**
> When you complete one, flip the `[ ]` to `[x]` and move it to the
> "Done" section at the bottom so the audit trail stays intact.

**Last updated:** 2026-05-26 by ralph-recovery agent (post-OAuth-fix)

---

## ✅ Just fixed — `OpenHands OAuth backend route` (resolved 2026-05-26 ~17:55 NZST)

> The OAuth backend route `/auth/github/login` returned the React SPA's
> "404" page instead of redirecting to github.com — breaking sign-in.
> Root cause: `app.include_router(auth_router)` was MISSING from every
> patches image v14–v17 (the 4-day-old `pockethands-openhands:e3d9abf-patches-v17`).
> The OAuth handler code (`github_oauth_user_auth.py`) was always present
> in the image but never wired into the FastAPI app.

**Fixed via runbook §2.5:**

- Mac patch edit: `.pockethands-patches/v0/openhands/app_server/app.py` —
  added the missing `app.include_router(github_auth_router)` after the
  Part 2 admin_state_router include.
- WSL build: `Dockerfile.v18` (thin overlay on top of v17) →
  `pockethands-openhands:e3d9abf-patches-v18-oauth-fix`.
- Deploy: updated `POCKETHANDS_IMAGE` in `~/openhands-app.env` to point
  at v18 + restarted `openhands-app` systemd unit.
- Security hardening: `OPENHANDS_ALLOWED_GITHUB_LOGINS` flipped from `""`
  (open to ANY github account) → `joseph-lewis` (per AGENTS.md rule 3 —
  don't open the allow-list past `joseph-lewis` until T-D2 multi-user
  gate is empirically green).

**Verified live:**
```
curl -I 'https://oh.jeltechsolutions.com/auth/github/login?redirect=oh://auth/callback'
→ HTTP/2 302
→ location: https://github.com/login/oauth/authorize?client_id=Ov23liG3FTfnAi4Ni0kv
            &redirect_uri=https://oh.jeltechsolutions.com/auth/github/callback
            &scope=repo,read:org&state=...&allow_signup=false
```

**Backup files on WSL** (in case rollback needed):
- `~/.config/systemd/user/openhands-app.service.bak-pre-v18-20260526T054833Z`
- `~/openhands-app.env.bak-pre-v18-20260526T055026Z` (old POCKETHANDS_IMAGE)
- `~/openhands-app.env.bak-allowlist-20260526T055349Z` (empty allow-list)

**Rollback recipe** (one-liner if v18 misbehaves):
```bash
ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc \
  "sed -i s/v18-oauth-fix/v17/ ~/openhands-app.env && systemctl --user restart openhands-app"'
```

**Follow-up tasks (deferred):**

- [ ] **Sync the community-mcp router include into a future v19 build.**
      The Mac `patches/v0/app.py` has 2 extra `include_router` lines for
      `community_user_router` + `community_admin_router` (community MCP
      catalog PRD). The v18 deploy intentionally STRIPPED these because
      the `openhands.server.mcp_community` module isn't shipped in any
      WSL image yet. Next rebuild needs to also COPY the `mcp_community/`
      directory from Mac repo to WSL `patches-part2/v0/openhands/server/`.
- [ ] **Sentinel review** of the OAuth fix patch (not done because Ralph
      isn't in a position to call Sentinel — the fix was applied directly).
      Suggest running `sentinel_review` in a future session with the
      `.pockethands-patches/v0/openhands/app_server/app.py` diff + the
      Dockerfile.v18 content.

---

## 🔴 Pending — `POCKETHANDS_COMMERCIAL_LAUNCH_SETUP.md` (deferred 2026-05-26)

**Why this is here:** Ralph hit `awaiting_human` after iter 2 because every
remaining task in this PRD requires a real human (you) for CAPTCHAs, credit
card entry, passport upload, or 2FA codes. Ralph correctly halted instead
of trying to spoof its way through Google's bot detection.

**What Ralph already did before halting:**
- ✅ §9 billing entitlements + Stripe webhook server-side code
  (commit `aa9f2bb` on branch `ralph/20260526-080625`)

**What you need to do — pick a path:**

### Path A — Manual account creation, then resume Ralph for the rest (RECOMMENDED)

Estimated time: ~1 hour for you, then Ralph finishes the rest unattended.

- [ ] **Create Gmail** for the business
  - Sign up with phone verification, set recovery email
  - **Capture into** `~/.config/openhandapp/business-credentials-staging.json`:
    - `.accounts_created.google.email`
    - `.accounts_created.google.recovery_email`
    - `.accounts_created.google.totp_secret` (from 2FA QR scan)

- [ ] **Create Cloudflare account** (uses Gmail above)
  - Add credit card
  - Register / transfer the production domain (or set `human-needed` flag if blocked)
  - Issue an API token with `Account: Cloudflare Pages: Edit` + `Zone: Email Routing: Edit` scopes
  - **Capture into** the same staging file:
    - `.accounts_created.cloudflare.account_id`
    - `.accounts_created.cloudflare.api_token`
    - `.accounts_created.cloudflare.zone_id` (if domain registered)

- [ ] **Create Stripe account** (uses Gmail above)
  - Provide real legal name + likely passport upload
  - Create the Product + 2 Prices per PRD §5
  - Register the webhook endpoint
  - Capture test-mode keys
  - **Capture into** the staging file:
    - `.accounts_created.stripe.publishable_key_test`
    - `.accounts_created.stripe.secret_key_test`
    - `.accounts_created.stripe.product_id`
    - `.accounts_created.stripe.price_id_monthly`
    - `.accounts_created.stripe.price_id_yearly`
    - `.accounts_created.stripe.webhook_secret`

- [ ] **Create GitHub org `pockethands`** (uses Gmail above)
  - Create the `landing` repo (empty, public OR private — PRD says public)
  - Generate a PAT with `repo` + `workflow` scopes for Cloudflare Pages deploy
  - **Capture into** the staging file:
    - `.accounts_created.github_org.org_login` (= "pockethands")
    - `.accounts_created.github_org.landing_repo_url`
    - `.accounts_created.github_org.deploy_pat`

- [ ] **Restart Ralph on this PRD** once the staging file is populated:
  ```bash
  cd ~/src/Projects/OpenHandApp
  bash ~/.cursor/skills/ralph/scripts/ralph_queue.sh add \
    ~/src/Projects/OpenHandApp/docs/POCKETHANDS_COMMERCIAL_LAUNCH_SETUP.md
  bash ~/.cursor/skills/ralph/scripts/ralph_run.sh \
    --project-root ~/src/Projects/OpenHandApp
  ```
  Ralph will autonomously complete:
  - §7 landing-page repo build + deploy via wrangler CLI (uses captured Cloudflare token, not dashboard click-ops)
  - §8 email routing setup via Cloudflare API
  - §10 final credentials consolidation → `~/.config/openhandapp/business-credentials.json` (mode 0600)
  - Sentinel review per phase
  - §15 PRD appendix — see note below; may need tracker rewrite

### Path B — Sit with Ralph in a supervised session

Estimated time: ~2-3 hours for you (attended).

### Optional follow-up — Path C (tracker rewrite for §15)

The current tracker bundles §15 ("update this PRD with implementation-notes
appendix") which Ralph cannot do because of the hard rule "may not edit
`.ralph/prd.md`". If you want §15 done by Ralph too, edit
`~/src/Projects/OpenHandApp/docs/POCKETHANDS_COMMERCIAL_LAUNCH_SETUP.md`
(the SOURCE PRD, not `.ralph/prd.md`) to either drop §15 entirely OR
redirect §15 to write notes into a separate file.

---

## 🟢 Other open PRDs in the queue

| PRD | Status | Needs you? |
|---|---|---|
| `POCKETHANDS_E2E_QA_SWEEP_MAC.md` | 🚀 Running (now that OAuth backend works) | No (unattended) |

---

## ✅ Done (audit trail)

- **2026-05-27 (ralph iter-013)** — OAuth hardening **v19 deploy**
  (`pockethands-openhands:e3d9abf-patches-v19-oauth-hardening`). Ships
  Fixes A (configurable 30-min state TTL), B (friendly retry HTML page —
  no more raw `{"detail":"Expired state"}` dead-end), C (refresh-token
  issuance + `/auth/github/refresh` + `/api/v1/auth/logout`), D
  (file-backed CSRF state store that survives container restart). Wired
  `OPENHANDS_OAUTH_STATE_DIR=/.openhands/oauth_state` (+ explicit TTL=1800)
  through `~/openhands-app.env` and the systemd unit's `-e` pass-throughs;
  backups at `*.bak-pre-v19-<ts>`. Live smoke 1/2/3 green; smoke 4
  (`&refresh=` in the redirect) verified at code-path + the live refresh/
  logout routes — full e2e is the next emulator login (auto-runs when the
  E2E PRD resumes). Two follow-ups logged on the OAuth-hardening tracker
  (in-container pytest CI; per-user dir `Path.home()`→`/root` ephemerality
  for refresh-token persistence). No human action required. Details:
  `.ralph/notes/T-OH-S9-deploy.md`. **Rollback:** see that note or §6 of
  the PRD.
- **2026-05-26 ~17:55 NZST** — OpenHands OAuth backend route fix (v18 deploy). See top section.

---

## How to add new "human needed" tasks to this file

Future Ralph runs that hit `awaiting_human` should append a new section
to this file (under 🔴 Pending) with the same shape:

- **PRD name + when deferred**
- **What Ralph already did**
- **Numbered checklist of what YOU need to do**
- **The exact command to resume Ralph once you're done**

That way this file is the one place to look on a Monday morning to see
"what's blocking me from making progress."
