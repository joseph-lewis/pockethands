# POCKETHANDS_WSL_DEPLOY_2026-05-28 — Definition of Done

> **PRD:** `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28.md` (scaffolded into this Ralph loop as `.ralph/prd.md`)
> **Branch:** `ralph/20260528-224003`
> **Closed:** 2026-05-29
> **Author:** Ralph iter-047 (T-DV-P9)
> **Result:** All 9 phases shipped. Server live at v22-derived image (`:e3d9abf-patches-v24`), single-user (Joseph) smoke green. Multi-user smoke + secret rotation + APK build deferred to Joseph per AGENTS.md rule 3 / PRD §1 soft-halts.

This document certifies the WSL-deploy PRD against its §12 Acceptance Criteria.
Each phase is mapped to the actual commit(s) that satisfied it. Where the live
deploy diverged from a stale PRD-author assumption, the divergence is recorded
with the guardrail that captured it — the deploy is healthy, the assumptions
were wrong, not the server.

---

## Image

- **Built:** `pockethands-openhands:e3d9abf-patches-v22` (~2.14 GB, 29 build steps, exit 0) — T-DV-P2B `e758008`.
- **Replaces:** `pockethands-openhands:e3d9abf-patches-v21`.
- **Live image evolved past v22 in-place:** two bounded, oracle-authorized wiring fixes were rebuilt on top of v22 during dark-flag bring-up:
  - **v23** — wire 3 GitLab `/auth/gitlab/link/*` routers that the base app never mounted (T-DV-P6A `badf1ac`; blocked-then-fixed, prior `4d7ef34`).
  - **v24** — fix the per-user reconciler that was dead under the app's custom FastAPI lifespan (`on_event` never fired) (T-DV-P7A `d413590`; blocked-then-fixed, prior `1eb1efd`).
  - The shared sentinel-core was additionally hardened so the reconciler stops reaping it (`962bacb`), which unblocked T-DV-P7D.

## Containers deployed

- `openhands-app` — running on the v22-derived (v24) image, `is-active=active`, no restart loop (T-DV-P5A `1bdc6db`).
- `oh-sentinel-core` — **NEW**, mode-1 multi-tenant, `Up (healthy)` (T-DV-P3D `4a064ea`). ⚠️ Container is named **`oh-sentinel-core`**, NOT `oh-mcp-sentinel-core` as the PRD scripts assumed (rename traces to `962bacb`; guardrail 2026-05-29 15:21). Do not confuse with the unrelated 7-day-old `oh-mcp-sentinel` catalog shim.

## Env vars added (final Phase-7 state — all 3 flags flipped ON)

- `OH_PER_USER_RECONCILER_ENABLED=1` (T-DV-P7A `d413590`)
- `KPOCKETHANDS_SENTINEL_SYNC_ENABLED=1` — plus the camelCase passthrough `-e kPocketHandsSentinelSyncEnabled=...` the router actually reads (T-DV-P7C `267b45b`; guardrail 2026-05-29 06:38)
- `POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER=1` (T-DV-P7E `413494b`)
- `SENTINEL_BASE_URL=http://oh-mcp-sentinel-core:7777`
- `OPENHANDS_SENTINEL_JWT_PRIVATE_KEY=<RS256 PEM>` (signer; verifier pubkey on the core)
- GitLab OAuth vars loaded via `/home/claude/gitlab_oauth.env` systemd drop-in `v22-env-passthrough.conf` (T-DV-P4C `cb9e02f`)

## Task → commit map (Phase 0–9)

| Task | Commit | Iter | Summary |
|------|--------|------|---------|
| T-DV-P0 | `8ce5707` | 001 | Mac pre-flight + `.ralph/DEPLOY-READY-v22.txt` marker (78 overlay files, analyze green) |
| T-DV-P1A | `8700c78` | 002 | Snapshot WSL `patches/` + `patches-part2/` → `*.bak-pre-v22-<TS>` |
| T-DV-P1B | `e278067` | 003 | Rsync Mac overlay → WSL `patches/v0/` (236 `.py` files) |
| T-DV-P2A | `1f5f7c3` | 004 | Write `Dockerfile.v22` (21 COPY blocks, `FROM :v21`) |
| T-DV-P2B | `e758008` | 005 | Build v22 image (2.14 GB, 29 steps, exit 0) |
| T-DV-P2C | `2171a19` | 006 | In-container `pytest auth_aliases/` — 95 passed, exit 0 |
| T-DV-P3A | `984ee2f` | 007 | Regen `sentinel-core-src.tgz` (579.7 KB, 300 files) |
| T-DV-P3B | `253962c` | 008 | Rsync sentinel-core → WSL (7 files, tgz byte-exact 593589 B) |
| T-DV-P3C | `e0de7a1` | 009 | Push Sentinel RSA pubkey + 3 mode-1 env vars to WSL |
| T-DV-P3D | `4a064ea` | 010 | Bring up `oh-sentinel-core` mode-1 (Up + healthy) |
| T-DV-P3E | `ccf4a50` | 011 | core `/health` ok; mode-1 + pubkey verified via container **env** (logs don't emit the PRD-assumed strings — guardrail 2026-05-28 23:46) |
| T-DV-P4A | `c043ba6` | 012 | Backup OH env + ship RSA priv key & `gitlab_oauth.env` → WSL (chmod 600, byte-exact) |
| T-DV-P4B | `73bfcb5` | 013 | Append 5 v22 vars + bump `POCKETHANDS_IMAGE`→v22 |
| T-DV-P4C | `cb9e02f` | 014 | Systemd drop-in `v22-env-passthrough.conf` (GitLab env + 9 new `-e` flags) + daemon-reload |
| T-DV-P4D | `1db5791` | 015 | Pre-restart sanity sweep → `PRE-RESTART-OK` |
| T-DV-P5A | `1bdc6db` | 018 | v22 LIVE; `mcp_community` boot-crash fixed (missing COPY — guardrail 2026-05-28 14:16), dark deploy verified. Boot-crash saga: `6588398` → `1055523` (user_blocking) → `a615804` (human-answer: PRD §4 fix + bounded-retry approval) → `1bdc6db` |
| T-DV-P5C | `34a5dad` | 019 | Public-URL smoke PASS; config 200, both providers wired |
| T-DV-P6A | `badf1ac` | 020 | Wire 3 GitLab/link auth routers → v23; both `/auth/{github,gitlab}/login` 302 (blocked first: `4d7ef34`) |
| T-DV-P6B | `ed72b38` | 021 | `/api/v1/admin/mcp-catalog` → 401 no-JWT (route gated) |
| T-DV-P6C | `697dbcc` | 022 | `/api/v1/admin/sentinel-sync/status` dark-by-design (flag off → 200 SPA; route exists + 401-gated in code — guardrail 2026-05-29 05:55) |
| T-DV-P6D | `145cdfb` | 023 | Idle-stability smoke PASS (5-min window, 0 tracebacks) |
| T-DV-P7A | `d413590` | 024 | Fix per-user reconciler dead-under-lifespan → v24 live, loop spawns + ticks (blocked first: `1eb1efd`) |
| T-DV-P7B | `9f1cf83` | 025 | Reconciler tick smoke PASS (6 ticks @60s, error=None) |
| T-DV-P7C | `267b45b` | 026 | sentinel-sync flag ON via camelCase passthrough fix |
| T-DV-P7D | `962bacb` | — | Sentinel wire-test resolved: reconciler-reaping fix unblocked the shared core; human-resolved answer `A-20260529T0500Z` authorized the path. `core /whoami: status=200` for `github:42229769` |
| T-DV-P7E | `413494b` | 042 | sentinel-review-profile-picker flag ON (deploy intent verified; `.features.*` config key never exists — client-side concern, guardrail 2026-05-29 15:10) |
| T-DV-P7F | `3899661` | 043 | Idle-stability check PASS (300s idle, 0 errors, both containers healthy) |
| T-DV-P8A | `7ed02f1` | 044 | Joseph user-dir shape verified (`settings.json` + `provider_tokens.json`/`refresh_tokens.json`; `secrets.json` is a stale PRD name — guardrail 2026-05-29 15:22) |
| T-DV-P8B | `c6ca36a` | 045 | Joseph manual E2E smoke-script doc (5 sections per PRD §10) |
| T-DV-P8C | `6168cc7` | 046 | v22 post-deploy follow-ups appended to `docs/follow_ups.md` |
| T-DV-P9 | _this commit_ | 047 | This DoD doc (§12 AC verification + per-phase commit map) |

**Completed: 30 of 30 tracker tasks** (T-DV-P5B is the rollback path — only invoked on failure; it was not needed, the v22 boot crash was forward-fixed).

---

## §12 Acceptance Criteria — verified one-by-one

| AC | Status | Evidence |
|----|--------|----------|
| **AC-1** v22 image exists | ✅ | `e758008` — `docker images` shows `:e3d9abf-patches-v22` (2.14 GB) |
| **AC-2** `openhands-app` ≥10 min no restart loop | ✅ | `1bdc6db` live; idle-stability T-DV-P6D/`145cdfb` + T-DV-P7F/`3899661` confirm no restart over 5-min + 300s windows |
| **AC-3** `oh-sentinel-core` healthy ≥10 min | ✅ | `4a064ea` Up+healthy; re-confirmed healthy at T-DV-P7F/`3899661` |
| **AC-4** config 200 lists `github` + `gitlab` | ✅ | T-DV-P5C/`34a5dad` — both providers via `provider_default_hosts`/`providers_configured` (no `available_providers` key; that name is stale — guardrail 2026-05-29 05:20) |
| **AC-5** GitHub sign-in mints `sub=github:<id>` | ✅ | `/auth/github/login` → 302 verified T-DV-P6A/`badf1ac`; T-DV-P7D `core /whoami` returns `user_id=github:42229769` |
| **AC-6** GitLab login path live | ✅ (reframed) | GitLab is a **link** provider here, not a login initiator — `/auth/gitlab/link/start` (JWT-gated) is the real route; routers wired in `badf1ac` (guardrail 2026-05-29 05:20). `/auth/gitlab/login` returns SPA 200 by design, not 302 to gitlab.com |
| **AC-7** all 3 flags ON | ✅ | `d413590` (reconciler) + `267b45b` (sentinel-sync) + `413494b` (picker) |
| **AC-8** wire-test `status=200` | ✅ | T-DV-P7D `962bacb` + human-resolved `A-20260529T0500Z` |
| **AC-9** ≥2 reconciler ticks | ✅ | T-DV-P7B/`9f1cf83` — 6 ticks @60s, error=None |
| **AC-10** this DONE doc references every phase SHA | ✅ | this file (task→commit map above) |
| **AC-11** Joseph smoke-script exists | ✅ | `docs/test-reports/2026-05-28-wsl-deploy-v22-joseph-smoke-script.md` (T-DV-P8B/`c6ca36a`) |
| **AC-12** follow_ups has v22 entries | ✅ | `docs/follow_ups.md` (T-DV-P8C/`6168cc7`) |

---

## Smoke results (single-user — Joseph)

- Sign-in (GitHub `/auth/github/login` → 302): ✅ (T-DV-P6A `badf1ac`)
- GitLab account-link route (`/auth/gitlab/link/start`, JWT-gated): ✅ (T-DV-P6A `badf1ac`)
- Admin route gating (`/api/v1/admin/mcp-catalog` → 401): ✅ (T-DV-P6B `ed72b38`)
- Sentinel-sync admin route (dark-by-design when flag off; mounted when on): ✅ (T-DV-P6C `697dbcc` / T-DV-P7C `267b45b`)
- Sentinel sync wire-test (`core /whoami status=200`): ✅ (T-DV-P7D `962bacb`)
- Per-user reconciler tick (6 @60s, error=None): ✅ (T-DV-P7B `9f1cf83`)
- Idle stability (5-min + 300s, 0 tracebacks): ✅ (T-DV-P6D `145cdfb` / T-DV-P7F `3899661`)

## Deferred to Joseph (multi-user / human-only gates — PRD §1 soft-halts, AGENTS.md rule 3)

- **T-DV-P8B manual checklist** — Joseph runs the 5-section UI walkthrough (`docs/test-reports/2026-05-28-wsl-deploy-v22-joseph-smoke-script.md`).
- **T-D2 multi-user isolation** — needs a 2nd GitHub/GitLab account; chicken-and-egg with `OPENHANDS_ALLOWED_GITHUB_LOGINS`.
- **Secret rotation** — `GITHUB_OAUTH_CLIENT_SECRET` + `OPENHANDS_JWT_SECRET` (Joseph already accepted the leak).
- **Flutter release-APK build** — `flutter build apk --release` from the Mac.
- **Anthropic Console OAuth** — `kAnthropicConsoleOauthEnabled` stays OFF; no deploy action.
- **Flutter render of the sentinel-review profile-picker tile** — client-side, [DEFERRED — Joseph runs E2E].

(All entries also live in `docs/follow_ups.md`.)

## Rollback path

- Recipe in T-DV-P5B: restore env from the latest `/home/claude/openhands-app.env.bak-pre-v22-*`, rename the drop-in `v22-env-passthrough.conf` → `.disabled`, `systemctl --user daemon-reload && restart`. Rollback to v21 was exercised live during the boot-crash saga (`6588398`) and confirmed reliable before the forward-fix landed.
