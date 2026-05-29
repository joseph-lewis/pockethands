# 2026-05-28 — WSL deploy v22 — Joseph manual E2E smoke checklist

> **Status:** `[DEFERRED — Joseph runs E2E]` (per AGENTS.md rule 3 — only 1 GitHub
> allowlist entry, and on-device sign-in / multi-account isolation are human-only checks).
> **Context:** Ralph deployed `pockethands-openhands:e3d9abf-patches-v22` to the live WSL
> server `https://oh.jeltechsolutions.com` plus the shared `oh-sentinel-core` mode-1
> container. All server-side gates (build, in-container pytest, dark-flag smoke, flag
> flips, idle-stability, JWT wire-test) passed during the loop. This file is the
> remaining MANUAL checklist for Joseph to run on a real phone + a 2nd account.

Run AFTER Ralph closes this PRD; reads like a checklist.

## 1. App-side sanity (5 min)
- [ ] Open PocketHands on phone. Server URL: `https://oh.jeltechsolutions.com`.
- [ ] Sign in via GitHub → JWT minted → land on Home (or onboarding if cleared).
- [ ] Settings → Linked Providers → confirm GitHub row shows "Primary".
- [ ] Settings → Linked Providers → tap "Link GitLab" → complete OAuth → GitLab row appears.
- [ ] Sign out → choose **Sign in with GitLab** at onboarding → land back in the SAME account (proves identity alias works).

> Note (verified during deploy): GitLab is an account-**LINK** provider, not a login
> initiator — its routes are `/auth/gitlab/link/start` + `/auth/gitlab/link/callback`
> (JWT-gated). GitHub is the login provider (`/auth/github/login` → 302). So the
> "Link GitLab" tile in Settings is the correct entry point; there is no standalone
> "Sign in with GitLab" until you have already linked it to the account once.

## 2. LLM Profiles (5 min, PRD #4 + PRD #5 + PRD #6)
- [ ] Settings → LLM Profiles → see provider tiles for Anthropic/OpenAI/Google/OpenRouter/Other.
- [ ] Add an OpenAI profile with a valid key → models auto-discover.
- [ ] Set as active profile.
- [ ] Tap "Default Ralph Wiggums Loop Model" tile → select active profile.
- [ ] Tap "Default Sentinel Review Model" tile → select active profile.
- [ ] Watch the Sentinel Sync Chip go 🟢 within ~5s.

> Note (verified during deploy): the Sentinel-review **profile picker** is a CLIENT-side
> (Flutter) concern keyed off the per-user `default_sentinel_review_profile` setting —
> it is NOT a server `/api/v1/web-client/config` feature flag (the
> `POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER=1` env is set on the container but does not
> surface in config JSON). Confirm the picker tile renders in the app, not via curl.

## 3. Sentinel review end-to-end (10 min, PRD #6)
- [ ] In a chat, ask Ralph to make any small code change.
- [ ] After the change, ask Ralph to "have Sentinel review this".
- [ ] Sentinel run completes; review uses YOUR selected model (verify in Sentinel's web UI if accessible).

> Note (verified during deploy): the sentinel-sync admin router mounts only with
> `kPocketHandsSentinelSyncEnabled=1` (camelCase) set on the container. The live service
> binding (app.py:226-228) lands at integration milestone P1.9/I1, which is OUT OF SCOPE
> for this deploy PRD — until that ships, anon `/api/v1/admin/sentinel-sync/status` may
> return 500 (service unbound by design), not a clean 401. End-to-end review through the
> app is the real check here.

## 4. MCP per-user reconciler (5 min, PRD #1)
- [ ] Settings → My MCP servers → opt in to (e.g.) Marionette.
- [ ] Wait ≤60s → on WSL: `docker ps | grep oh-mcp-marionette-` → see a container named `oh-mcp-marionette-<your-safe-id>`.
- [ ] Opt out → container is removed (hard-delete, per category-C policy).

## 5. Multi-user gate (REQUIRES 2nd account — deferred)
- [ ] Add 2nd allowlisted GitHub login: `OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis,<2nd>` + restart.
- [ ] Sign in 2nd account on a different device.
- [ ] Verify both users see ONLY their own chats / settings / MCPs (T-D2 pattern).
- [ ] When green, narrow back to single login OR keep open per your call.
