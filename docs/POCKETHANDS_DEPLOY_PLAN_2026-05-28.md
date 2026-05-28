# PocketHands — WSL Deploy Plan (2026-05-28 batch)

> **Audience:** The next AI session (Claude / Cursor / OpenHands agent) that picks up *after* the 7-PRD Ralph queue finishes.
> **Status:** Draft, written while PRD #7 (AUTH_LOGIN_WITH_EITHER) is still in flight (17/46 tasks done at 12:00 NZST 2026-05-28).
> **Goal:** Take everything Ralph shipped overnight (2026-05-27 → 2026-05-28) from "merged to dev branch" to "live on the WSL OpenHands server, smoke-tested, multi-tenant features dark-flag-gated as designed".
> **Author:** Claude (this Cursor session), drafted from the live overlay file list at `.pockethands-patches/v0/` + the per-feature deploy runbook at `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` + the master deploy runbook at `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md`.

> **Read these BEFORE doing anything:**
> 1. `/Users/bigsms/src/Projects/OpenHandApp/AGENTS.md` — the hard rules (especially rule 1: NEVER edit live `/openhands/...` Python on the Mac; rule 2: NEVER commit secrets; rule 3: per-user isolation is non-negotiable; rule 5: commit before any ralph operation).
> 2. `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md` — the canonical end-to-end runbook. This plan is a 7-PRD-batch-specific supplement, NOT a replacement.
> 3. `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` — the per-feature operator notes (currently has the Sentinel multi-tenant section).
> 4. `docs/POCKETHANDS_NAV_OVERHAUL_DONE.md` — the canonical "what done looks like" template Ralph uses.

---

## §0 — What you're deploying (the inventory)

Overnight 2026-05-27 → 2026-05-28 the queue completed **6 PRDs** and is closing on the **7th** (this PRD was drafted by Claude in the previous Cursor session; ETA finish ~15:30 NZST 2026-05-28):

| # | PRD | What it ships | Server overlay touches? | Flutter touches? |
|---|---|---|---|---|
| 1 | `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION` | Catalog UI privacy (scrub MVR/Hub2One names), Submit-New form, Marionette runbook, **per-user background reconciler** (`OH_PER_USER_RECONCILER_ENABLED` kill-switch), MCP catalog admin field stripping, cat-A/B deprecation | ✅ Heavy | ✅ Moderate |
| 2 | `POCKETHANDS_FIRST_RUN_AND_DISCOVERY` | Bootstrap-time JWT validation against `/api/v1/web-client/config`, Home empty-state CTA, Linked Providers "Sign in again" CTA, HTML-body re-classification as `reasonUnauthorized` | ✅ Small | ✅ Moderate |
| 3 | `POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED` | Deletes Community MCP Catalog (Flutter + server overlay), promotes McpGlobalScreen to "My MCP servers", wires dormant GlobalMcpsScreen as "Recommended MCPs" (flag-gated `kRecommendedMcpsEnabled=false`), renames McpCatalogScreen to "Server resources (admin)" | ✅ Deletions | ✅ Heavy |
| 4 | `POCKETHANDS_LLM_PROFILES_OVERHAUL` | First-class BYOK for Anthropic/OpenAI/Google/OpenRouter via provider-template tiles, `/v1/models` auto-discovery (native Anthropic + Google adapters), multi-select batch profile creation, Anthropic Console OAuth flag-gated `kAnthropicConsoleOauthEnabled=false` | ❌ Client-side only | ✅ Heavy |
| 5 | `POCKETHANDS_RALPH_MULTI_MODEL_RUNNER` | NEW `runner.kind='openhands-conversation'` runner script (`ralph_runner_openhands.sh`), "Default Ralph Wiggums Loop Model" picker in LLM Profiles, server-side `default_ralph_runner_profile` setting | ✅ Small (setting field) | ✅ Moderate |
| 6 | `POCKETHANDS_SENTINEL_MULTI_TENANT` | Per-user Sentinel sync overlay (`sentinel_sync/`), `kPocketHandsSentinelSyncEnabled` server flag, Sentinel JWT minting (RS256 30d aud=sentinel), sandbox env-var injection (SENTINEL_JWT + SENTINEL_BASE_URL), Flutter "Default Sentinel Review Model" tile + sync chip | ✅ Heavy (new module) | ✅ Moderate |
| 7 | `POCKETHANDS_AUTH_LOGIN_WITH_EITHER` ⏳ in flight | **Sign in with EITHER GitHub OR GitLab + identity-alias table** so linking both lets a user sign in with either provider next time. New `/auth/gitlab/login` + `/auth/github/login` symmetric callbacks, `identity_aliases.json` global table, orphan-account merge endpoint, isolation gate test | ✅ Heavy (alias-aware OAuth) | ✅ Moderate (onboarding 2-button) |

**Server overlay net delta (since 2026-05-27 17:00):** ~30 new/modified Python files under `.pockethands-patches/v0/openhands/server/`. Full list at the end of this file (§7 Appendix).

**Flutter net delta:** numerous screen changes across `pockethands/lib/features/{onboarding, settings, projects}/`. Built with the existing release-APK pipeline — no new packages introduced.

---

## §1 — Pre-flight checks (do these FIRST, on the Mac, ~10 min)

### 1.1 Confirm Ralph is actually done

```bash
# State should show: status=completed, queue empty
cat /Users/bigsms/src/Projects/OpenHandApp/.ralph/state.json | jq '.status, .completed_tasks, .total_tasks'
bash ~/.cursor/skills/ralph/scripts/ralph_queue.sh list \
  --project-root /Users/bigsms/src/Projects/OpenHandApp

# Expect: 0 pending PRDs, no "[active]" entry
# If queue is empty AND state.status is "completed" → safe to proceed.
# If anything is still "active" or "running" → stop and check progress before deploying.
```

### 1.2 Confirm no uncommitted work on the Mac

```bash
cd /Users/bigsms/src/Projects/OpenHandApp
git status --porcelain
# Expect: empty. If anything shows up, look at it — Ralph's auto-sweep commits
# should have caught everything. Uncommitted state means a stash you'll need
# to reconcile (per AGENTS.md rule 5).
```

### 1.3 Identify the base + the tip

```bash
# The branch Ralph was last on (will be the LAST ralph/<ts> branch):
git branch --show-current

# What "main" or "dev" is — this is the merge target:
git log --oneline main..HEAD | wc -l    # how many ralph commits ahead of main
git log --oneline --graph --decorate -20 # visual sanity check
```

### 1.4 Run `flutter analyze` + `flutter test` from the Mac

```bash
cd /Users/bigsms/src/Projects/OpenHandApp/pockethands
flutter analyze 2>&1 | tail -20
# Expect: clean (4 pre-existing warnings on untouched files is fine — see NAV_OVERHAUL P1 baseline)

flutter test 2>&1 | tail -20
# Expect: all green
```

If either has new failures: **STOP**. Don't deploy. Investigate the failing iter in the corresponding `.ralph-<slug>/iterations/`. Run `/ralph-progress` from a fresh Cursor session to see the morning report including which iter failed.

### 1.5 Read each completed PRD's `*_DONE.md`

Each archived run should have produced a `docs/POCKETHANDS_<PRD>_DONE.md`. Skim each to confirm what shipped:

```bash
ls /Users/bigsms/src/Projects/OpenHandApp/docs/POCKETHANDS_*_DONE.md
# Should see: MCP_PRIVACY, FIRST_RUN_AND_DISCOVERY, REMOVE_COMMUNITY, LLM_PROFILES,
#             RALPH_MULTI_MODEL_RUNNER, SENTINEL_MULTI_TENANT, AUTH_LOGIN_WITH_EITHER
```

The DoD docs cite commit hashes per task — that's your audit trail for "what changed".

### 1.6 Confirm AGENTS.md rule 1 was respected

```bash
# Search for any accidental edits to /openhands/ paths OUTSIDE the overlay:
cd /Users/bigsms/src/Projects/OpenHandApp
find . -path ./.pockethands-patches -prune -o \
       -path ./.ralph-\* -prune -o \
       -name '*.py' -print | head -20

# All Python edits should be inside .pockethands-patches/v0/. Any .py at
# pockethands/ root or in lib/ (not Flutter — there shouldn't be ANY .py
# under pockethands/lib) is a rule-1 violation. Investigate before deploying.
```

---

## §2 — Push to dev + open a deploy branch (Mac, ~5 min)

### 2.1 Merge the final ralph branch into dev

> **Choice:** the project's stable branch is conventionally `main` or `dev`. Confirm with `git remote show origin | grep HEAD`. The example uses `main` — substitute as needed.

```bash
cd /Users/bigsms/src/Projects/OpenHandApp

# Get the last ralph branch name
LATEST_RALPH=$(git branch --show-current)
echo "Deploying from: $LATEST_RALPH"

# Fetch + fast-forward main if needed
git fetch origin
git checkout main
git pull --ff-only origin main

# Merge the ralph branch
git merge --no-ff "$LATEST_RALPH" -m "deploy: 2026-05-28 batch — 7 PRDs (MCP isolation, first-run, community removal, LLM profiles, Ralph multi-model, Sentinel multi-tenant, auth login-with-either)"

# Push to origin
git push origin main
```

### 2.2 If your CI runs (GitHub Actions / similar)

Wait for green before proceeding. The Flutter analyze + test job should pass cleanly. If anything fails, do NOT continue to the WSL rebuild.

---

## §3 — WSL OpenHands server rebuild (~25–40 min)

> **Connect to the WSL host as `claude` per AGENTS.md cheat-sheet:**
> ```bash
> sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh MVRAdmin@100.74.102.102 \
>   'wsl -d Ubuntu-24.04 --user claude -- bash -lc "<cmd>"'
> ```
> All commands in this section are intended to run **inside** that WSL shell. Re-use the cheat-sheet wrapper for each one, or open a tmux session and stay attached.

### 3.1 Pull the latest from main

```bash
cd /home/claude/openhands-build
git fetch origin
git checkout main
git pull --ff-only origin main

# Show the deploy commit you're about to build:
git log --oneline -1
```

### 3.2 Verify the overlay-patches directory matches the Mac

```bash
# The build flow rsync's .pockethands-patches/v0/ from the repo over the
# stock openhands tree before building the docker image.
ls -la .pockethands-patches/v0/openhands/server/ | head -30

# Expect to see all 13 directories from §0:
#   agent_config_import/ auth/ billing/ host_diagnostics/
#   knowledge_health/ mcp_catalog/ mcp_community/ mcp_opt_ins/
#   push/ routes/ sentinel_sync/ services/ settings/
# Plus app.py.patch
```

> If `sentinel_sync/` is missing, you're not on the right commit — go back to §3.1.

### 3.3 Pre-flight env-var inventory

Before rebuilding, check which **new** env vars this batch introduces vs what's currently in `/home/claude/openhands-app.env`:

```bash
# The current env file (chmod 600, never echo to shell):
ls -la /home/claude/openhands-app.env
# Expect: -rw------- claude:claude

# NEW env vars this batch may introduce (the deploy adds these ONLY if you
# want the features turned on at deploy time — most are dark-flag-gated, see §4):

cat <<'EOF'
# === Feature flags (server-side; all default to OFF) ===
OH_PER_USER_RECONCILER_ENABLED=0      # PRD #1 — per-user MCP reconciler background task
                                       #          Flip to 1 only AFTER smoke-testing in §5
KPOCKETHANDS_SENTINEL_SYNC_ENABLED=0  # PRD #6 — push each user's Sentinel review profile
                                       #          Requires SENTINEL_BASE_URL + Sentinel server up first

# === Multi-tenant Sentinel (PRD #6) — only if KPOCKETHANDS_SENTINEL_SYNC_ENABLED=1 ===
SENTINEL_BASE_URL=https://sentinel.jeltechsolutions.com   # The shared Sentinel server
# SENTINEL_JWT_PRIVATE_KEY                                 # Optional override; defaults to OPENHANDS_JWT_SECRET-derived key

# === GitLab OAuth (PRD #7) — required IF you want GitLab sign-in available ===
# Already in env per POCKETHANDS_GITLAB_OAUTH_PLAN.md §0.1 — verify these
# four are present:
#   GITLAB_OAUTH_CLIENT_ID
#   GITLAB_OAUTH_CLIENT_SECRET
#   GITLAB_OAUTH_REDIRECT_URI
#   POCKETHANDS_GITLAB_BASE_URL (default: https://gitlab.com)
EOF
```

**Decision point:** For this deploy, **leave all the new feature flags OFF** (default behaviour). Smoke-test the new code paths via the dark-by-default UI elements first (§5), then flip flags one at a time in subsequent restarts (§6).

### 3.4 Rebuild the image

```bash
cd /home/claude/openhands-build

# Tag the new image with the merge commit SHA for traceability
BUILD_SHA=$(git rev-parse --short HEAD)
echo "Building image: pockethands-openhands:${BUILD_SHA}"

# The build script handles the overlay rsync + docker build. Time: 15-25 min.
# Capture full log because Ralph's iter-022 (T-MP-22) deferred this to YOU.
./scripts/rebuild-pockethands-overlay.sh --tag "${BUILD_SHA}" 2>&1 \
  | tee /tmp/rebuild-${BUILD_SHA}.log

# Expect last line: "Image built: pockethands-openhands:${BUILD_SHA}"
# If the build fails, the systemd unit will NOT pick up the new image —
# the running container stays on the previous tag. Safe to investigate.
```

> **If the rebuild script is missing or has a different name** — recon first:
> ```bash
> ls /home/claude/openhands-build/scripts/ 2>/dev/null | grep -i rebuild
> # OR consult /Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md §6
> # for the actual rebuild command used by Joseph.
> ```

### 3.5 Update the systemd unit to point at the new tag

```bash
# Find the env file the systemd unit reads:
sudo cat /etc/systemd/system/openhands-app.service | grep -E 'EnvironmentFile|Environment='

# The image tag is typically pinned via OPENHANDS_IMAGE_TAG in
# /home/claude/openhands-app.env. Update it:
sudo sed -i.bak "s/^OPENHANDS_IMAGE_TAG=.*/OPENHANDS_IMAGE_TAG=${BUILD_SHA}/" \
  /home/claude/openhands-app.env

# Verify:
sudo grep OPENHANDS_IMAGE_TAG /home/claude/openhands-app.env
```

### 3.6 Restart the service

```bash
sudo systemctl restart openhands-app
sleep 5

# Verify it came up clean:
sudo systemctl status openhands-app --no-pager | head -20
sudo journalctl -u openhands-app -n 100 --no-pager | tail -50

# Expect: "Uvicorn running on http://0.0.0.0:3000" and no Python tracebacks.
# Key startup lines to look for:
#   - "Per-user reconciler: DISABLED" (because OH_PER_USER_RECONCILER_ENABLED=0)
#   - "Sentinel sync: DISABLED"        (because KPOCKETHANDS_SENTINEL_SYNC_ENABLED=0)
#   - "Identity aliases store: opened ~/.openhands/identity_aliases.json"
#   - "GitLab OAuth: configured" OR "GitLab OAuth: not configured (login button hidden)"
```

### 3.7 Public-URL smoke

```bash
# From the Mac (or anywhere):
curl -sS https://oh.jeltechsolutions.com/api/v1/web-client/config | jq

# Expect a JSON response with at minimum:
#   - "available_providers" listing "github" (and "gitlab" if env is set)
#   - "features" object showing the feature flags
# If you get 502 or a long hang → systemd unit didn't come up; check journal.
```

---

## §4 — Server-side smoke tests (dark-flag state, ~15 min)

> All flags are OFF. Every NEW feature should be dormant; everything that worked before should still work. This is the "is the rebuild broken?" gate.

### 4.1 Sign in flow (the most fragile)

```bash
# Test as your own user (github:42229769). On phone or via curl:
# Open https://oh.jeltechsolutions.com/auth/github/login?redirect=oh://auth/callback
# in a browser → expect a normal GitHub OAuth redirect → callback minted JWT.

# Spot-check the JWT carries the canonical id (PRD #7's plumbing):
JWT=<paste from app>
echo "$JWT" | cut -d. -f2 | base64 -d 2>/dev/null | jq '.sub, .auth_provider, .auth_provider_id'

# Expect for existing user:
#   "sub":              "github:42229769"
#   "auth_provider":    "github"
#   "auth_provider_id": "github:42229769"
# (auth_provider == auth_provider_id == sub means alias resolution was a no-op,
#  which is correct for any user who has not yet linked a second provider)
```

If `sub` is missing or malformed → the alias-lookup logic in `_mint_jwt` regressed something. Roll back (§7) and report.

### 4.2 Linked Providers screen

In the Flutter app → Settings → Linked Providers:
- GitHub row shows your username + "Primary"
- GitLab row shows either "Not linked" + Link button, OR (if you'd linked GitLab before this deploy) the linked username + Unlink button
- **No crash, no infinite spinner, no "Server response was not a JSON object" toast** (PRD #2's `reasonUnauthorized` fix should prevent this on stale JWTs)

### 4.3 Settings hub navigation

Tap each row of the Settings hub:
- Linked Providers, LLM Profiles, System Prompt, Rules-Global, MCP-Global, MCP Catalog, Agent Config Sync, Knowledge Store Health, Server & Appearance, Active Runs, About
- Every row pushes → back arrow returns to hub (PRD #1 nav work, but the Settings hub itself shipped earlier)
- About → "OpenHands Docs" row copies the URL on tap (PRD #1 T-MP-9 polish)

### 4.4 MCP catalog (admin field stripping)

```bash
# As a NON-admin user (use your brother's JWT or any non-allowlist account):
curl -sS https://oh.jeltechsolutions.com/api/v1/admin/mcp-catalog \
  -H "Authorization: Bearer $NON_ADMIN_JWT" | jq '.[0]'

# Expect: status_label="active" (not "Up 4 hours"), no port/image/errors/last_health fields.

# Same call as admin:
curl -sS https://oh.jeltechsolutions.com/api/v1/admin/mcp-catalog \
  -H "Authorization: Bearer $ADMIN_JWT" | jq '.[0]'

# Expect: ALL fields visible (port, image, raw status, etc.) — admin sees everything.
```

### 4.5 LLM Profiles BYOK (PRD #4)

In Flutter app → Settings → LLM Profiles:
- Tap "Add profile" → see provider tiles for Anthropic / OpenAI / Google / OpenRouter / Other
- Tap OpenAI → "Paste API key" flow works
- Anthropic tile shows "Paste API key" ONLY (the "Sign in with Anthropic Console" button is hidden — `kAnthropicConsoleOauthEnabled=false` is correct for v1)
- For any profile with a valid key → tap to fetch models → list populates from `/v1/models` auto-discovery

### 4.6 Default Ralph Wiggums Loop Model tile (PRD #5)

LLM Profiles screen → above the profile list, a tile labelled exactly **"Default Ralph Wiggums Loop Model"** with subtitle "Currently: \<profile-name\>" or "Not set — Ralph will use your active profile". Tap → bottom sheet picker. **Tile should be visible but the actual `openhands-conversation` runner kind requires the WSL-side ralph_supervisor.py to recognise it (PRD #5 shipped this; verify in §4.8 below).**

### 4.7 Default Sentinel Review Model tile (PRD #6)

LLM Profiles screen → BELOW the Ralph tile, a similar tile **"Default Sentinel Review Model"** (gated behind `feature.sentinel_review_profile_picker`). If the tile is missing entirely, the flag is correctly off in the deployed config. To make it visible for testing, you would flip the flag to `true` server-side — but do NOT do that until §6.

### 4.8 Ralph from the phone (PRD #5)

```bash
# Verify the openhands-conversation runner case arm is wired:
sshpass ... 'wsl ... bash -lc "
  cd /home/claude/openhands-build/.pockethands-patches/v0/openhands/server/services
  grep -n openhands-conversation ralph_supervisor.py | head -5
"'
# Expect: at least one line matching the new runner kind.
```

Then on the phone: open a chat, type `/ralph-status` → should return a "no active loop" response (200 OK), not a crash. (Don't actually start a Ralph loop from the phone yet — that requires a `default_ralph_runner_profile` set + a working LlmProfile.)

---

## §5 — Feature-flag flips (one at a time, ~30 min total)

> **Rule:** flip ONE flag, restart, smoke-test that one feature, then flip the next. NEVER flip all flags at once on a fresh deploy.

### 5.1 Flip `OH_PER_USER_RECONCILER_ENABLED=1` (PRD #1)

```bash
sshpass ... 'wsl ... bash -lc "
  sudo sed -i.bak \"s/^OH_PER_USER_RECONCILER_ENABLED=0/OH_PER_USER_RECONCILER_ENABLED=1/\" /home/claude/openhands-app.env
  sudo systemctl restart openhands-app
  sleep 5
  sudo journalctl -u openhands-app -n 50 --no-pager | grep -i reconciler
"'

# Expect new log lines:
#   "Per-user reconciler: ENABLED (60s tick)"
#   "Reconciler tick 1: 0 users processed (empty opt-in queue)"
# 60 seconds later:
#   "Reconciler tick 2: ..."
```

**Smoke:** opt into Marionette in the catalog UI (or some MCP via the Submit-New form), wait 60s, then check `~/.openhands/users/<your-id>/oh-mcp-marionette-<your-id>/` exists. If a container actually spawns for you per-user → reconciler is working.

**If something breaks:** flip it back to 0, restart, investigate. The reconciler is wrapped in `try/except` so it should never crash the server, only log errors.

### 5.2 (OPTIONAL — only if Sentinel-side PRD has shipped) Flip Sentinel sync

This requires the **Sentinel server** to have its sibling PRD (`SENTINEL_CORE_MULTI_TENANT.md` in the Sentinel repo) deployed first. If you haven't run the Ralph loop in that repo yet, **skip this — leave `KPOCKETHANDS_SENTINEL_SYNC_ENABLED=0`**.

If the Sentinel server IS ready:

```bash
sshpass ... 'wsl ... bash -lc "
  # 1. Add the Sentinel base URL to the env file
  echo 'SENTINEL_BASE_URL=https://sentinel.jeltechsolutions.com' | sudo tee -a /home/claude/openhands-app.env

  # 2. Export the overlay's RS256 public key + ship it to the Sentinel host
  #    (per pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md §'SENTINEL_JWT_PUBLIC_KEY distribution step')

  # 3. Flip the flag
  sudo sed -i.bak \"s/^KPOCKETHANDS_SENTINEL_SYNC_ENABLED=0/KPOCKETHANDS_SENTINEL_SYNC_ENABLED=1/\" /home/claude/openhands-app.env

  # 4. Restart
  sudo systemctl restart openhands-app
"'
```

Then on the phone: pick a Sentinel review profile in LLM Profiles → expect the sync chip to go 🟢 within a few seconds (the `SentinelSyncChip` widget polls server-side sync status). If it goes 🔴, tap to retry; if it stays 🔴, check the journal for `sentinel_sync` errors.

### 5.3 (OPTIONAL — when YOU register Anthropic Console OAuth client) `kAnthropicConsoleOauthEnabled`

This is a **client-side Dart flag**, not a server env var. To flip it on:

```bash
cd /Users/bigsms/src/Projects/OpenHandApp/pockethands
grep -rn "kAnthropicConsoleOauthEnabled" lib/
# Find the const file, flip to true:
# (DO NOT do this until you've registered an OAuth app at console.anthropic.com
#  per PRD #4 §3.5 — see docs/test-reports/<date>-llm-profiles-joseph-e2e-script.md)
```

Rebuild the app → release-APK → install on phone. The "Sign in with Anthropic Console" button will then appear on the Anthropic tile.

### 5.4 (OPTIONAL — Phase 4 of PRD #3 must have shipped) `kRecommendedMcpsEnabled`

Same as 5.3 — a Dart flag. Flip in source, rebuild, release.

### 5.5 (OPTIONAL — when you have a 2nd test account) `feature.sentinel_review_profile_picker`

This is the server-side flag for showing the Sentinel review tile. If you want to start testing the tile, flip it to `true` in the server config and restart. It will show up in LLM Profiles on next app open.

---

## §6 — Joseph's manual E2E smoke checklists (DEFERRED items)

> Every PRD that touched something Ralph can't test (emulator screenshots, multi-account flows, live OAuth) wrote a checklist for you. Run through these in order; tick each off in the corresponding doc.

```bash
# Find all Joseph-E2E scripts shipped this batch:
ls /Users/bigsms/src/Projects/OpenHandApp/docs/test-reports/*joseph-e2e-script.md \
    /Users/bigsms/src/Projects/OpenHandApp/docs/test-reports/*-smoke-script.md \
    /Users/bigsms/src/Projects/OpenHandApp/docs/test-reports/*-joseph-smoke-*.md \
    2>/dev/null
```

Each is a step-by-step checklist with checkboxes. The big ones for this batch:

- **MCP_PRIVACY_AND_ISOLATION** — Marionette deploy runbook (`docs/MARIONETTE_DEPLOY_RUNBOOK.md`) + per-user reconciler smoke
- **FIRST_RUN_AND_DISCOVERY** — `adb shell pm clear` test (stale-JWT → `/onboarding`)
- **REMOVE_COMMUNITY_AND_RECOMMENDED** — WSL-side router deletion for `mcp_community/router.py`
- **LLM_PROFILES_OVERHAUL** — Anthropic Console OAuth client registration at `console.anthropic.com`
- **RALPH_MULTI_MODEL_RUNNER** — Live OH-conversation Ralph loop test against a real LLM
- **SENTINEL_MULTI_TENANT** — M1/M2/M3/M4 + admin route smoke
- **AUTH_LOGIN_WITH_EITHER** — sign-up-with-GitHub-link-GitLab-then-sign-in-with-GitLab full cycle (THE acceptance test for the PRD I drafted last night)

> **Pair the AUTH_LOGIN_WITH_EITHER smoke with T-D2** (the multi-user gate in `POCKETHANDS_REMAINING_WORK_PLAN.md`) — both need a 2nd GitHub account + a 2nd GitLab account anyway, natural pairing.

---

## §7 — Rollback (if anything breaks at §5)

### 7.1 Roll back a feature flag

The fastest rollback for any flag-gated change:

```bash
sshpass ... 'wsl ... bash -lc "
  sudo sed -i.bak \"s/^OH_PER_USER_RECONCILER_ENABLED=1/OH_PER_USER_RECONCILER_ENABLED=0/\" /home/claude/openhands-app.env
  # OR
  sudo sed -i.bak \"s/^KPOCKETHANDS_SENTINEL_SYNC_ENABLED=1/KPOCKETHANDS_SENTINEL_SYNC_ENABLED=0/\" /home/claude/openhands-app.env

  sudo systemctl restart openhands-app
"'
```

User-facing impact: the feature goes dark; no data loss; the saved field on user settings remains untouched (it's just not synced/used).

### 7.2 Roll back the entire image

If the rebuild broke something the flag flips can't fix (e.g. a startup crash):

```bash
sshpass ... 'wsl ... bash -lc "
  # The previous tag was saved in .bak when you ran sed earlier
  PREV_TAG=\$(grep OPENHANDS_IMAGE_TAG /home/claude/openhands-app.env.bak | cut -d= -f2)
  echo \"Rolling back to: \${PREV_TAG}\"

  sudo cp /home/claude/openhands-app.env.bak /home/claude/openhands-app.env
  sudo systemctl restart openhands-app
"'
```

### 7.3 Roll back the git merge

If you need to undo the main-branch merge (rare):

```bash
cd /Users/bigsms/src/Projects/OpenHandApp
git checkout main
git reset --hard origin/main~1   # before the deploy merge
git push --force-with-lease origin main
```

> **Warning:** force-push to main violates AGENTS.md if anyone else has already branched from the new HEAD. Coordinate first.

### 7.4 Identity-alias table recovery

If the `identity_aliases.json` table gets corrupted (Sentinel review check at PRD #7 T-LE-S20 catches this with a 503):

```bash
sshpass ... 'wsl ... bash -lc "
  ls -la /home/claude/.openhands/identity_aliases.json* 
  # Backups are .bak.<unix-ts> (10 most recent kept per PRD #7 §2.4)
  # Restore the most recent good one:
  sudo cp /home/claude/.openhands/identity_aliases.json.bak.<ts> /home/claude/.openhands/identity_aliases.json
  sudo chmod 600 /home/claude/.openhands/identity_aliases.json
  sudo chown claude:claude /home/claude/.openhands/identity_aliases.json
"'
```

No restart needed — the store re-reads on every sign-in callback.

---

## §8 — Flutter app release-APK rebuild (Mac, ~10 min)

Once the server is happily running the new image + smoke-tested, build a fresh APK so the phone picks up all the new UI:

```bash
cd /Users/bigsms/src/Projects/OpenHandApp/pockethands

# Bump version (manually — there's no auto-bumper)
# Edit pubspec.yaml: version: <semver>+<build-number>
# e.g. 0.6.0+12 → 0.6.1+13

flutter clean
flutter pub get
flutter build apk --release --split-per-abi 2>&1 | tee /tmp/apk-build.log

# Output: build/app/outputs/flutter-apk/app-arm64-v8a-release.apk (and others)
ls -la build/app/outputs/flutter-apk/*.apk
```

Install on phone via `adb install -r build/app/outputs/flutter-apk/app-arm64-v8a-release.apk` (USB) or transfer + tap.

> The release-APK has all the new UI gated behind both server-side flags + the Dart `kAnthropicConsoleOauthEnabled` / `kRecommendedMcpsEnabled` Dart consts. The phone is safe to upgrade BEFORE you flip server flags — UI just stays dark until the server says go.

---

## §9 — Post-deploy follow-ups (append to `docs/follow_ups.md`)

After the deploy is green, append a section to `docs/follow_ups.md` documenting what's still pending:

1. **T-NV-T1 emulator smoke** — already documented from yesterday, just re-confirm it's still open
2. **T-D2 multi-user isolation gate** — requires 2 GitHub accounts + 2 GitLab accounts (after PRD #7) — pair this with §6 manual smoke
3. **Anthropic Console OAuth client registration** — when Joseph has 15 minutes free, register at `console.anthropic.com`, then flip `kAnthropicConsoleOauthEnabled=true` in source + rebuild
4. **Sentinel-side multi-tenant PRD** — won't be done until you run a Ralph loop in the Sentinel repo. Until then, leave `KPOCKETHANDS_SENTINEL_SYNC_ENABLED=0`.
5. **`OPENHANDS_ALLOWED_GITHUB_LOGINS` widen** — only AFTER T-D2 is empirically green. Currently restricted to `joseph-lewis` (per AGENTS.md rule 3).

---

## §10 — Verification of done

You can declare this deploy successful when ALL of these are true:

- [ ] `systemctl status openhands-app` shows `active (running)` for ≥10 min with no restart loop
- [ ] `curl https://oh.jeltechsolutions.com/api/v1/web-client/config` returns 200 JSON
- [ ] Phone app opens, navigates Settings hub without crashing
- [ ] Sign in with GitHub still works (existing user, JWT minted with correct `sub`)
- [ ] LLM Profiles screen shows the new BYOK tiles + Ralph runner tile
- [ ] If you flipped flag in §5.1: reconciler logs every 60s with no errors
- [ ] No new Python tracebacks in `journalctl -u openhands-app --since "10 min ago"`
- [ ] Manual smoke scripts from §6 either all green, or open items appended to `docs/follow_ups.md`

---

## §7 Appendix — Full overlay file delta (2026-05-27 17:00 → 2026-05-28)

Generated from:
```bash
git log --oneline --since="2026-05-27 17:00" --name-only \
  | grep -E "^\.pockethands-patches" | sort -u
```

### Server overlay (`.pockethands-patches/v0/openhands/`)

**`app_server/`** — server bootstrap
- `app.py` — wire-in for new routers
- `ralph_runner_profile.py` — NEW (PRD #5) — `default_ralph_runner_profile` setting helper

**`server/auth/`** — auth + identity aliasing (PRD #7)
- `github_link.py` — NEW — link-GitHub-to-existing-GitLab-canonical flow (T-LE-S17)
- `github_oauth_user_auth.py` — alias resolution in GitHub OAuth callback (T-LE-S9)
- `gitlab_oauth.py` — NEW `/auth/gitlab/login` + callback + symmetric link flow (T-LE-S10..S16)
- `identity_aliases.py` — NEW — `identity_aliases.json` store + `resolve_canonical()` (T-LE-S2..S7)

**`server/mcp_catalog/`** — PRD #1 catalog isolation + reconciler
- `background_reconciler.py` — NEW — per-user MCP reconciler (60s tick, flag-gated)
- `opt_in_queue.py` — NEW — per-user opt-in queue
- `per_user_category_a_actions.py` — NEW — category-A (community/recommended) per-user actions
- `per_user_category_b_actions.py` — NEW — category-B (admin-curated) per-user actions
- `per_user_category_c_actions.py` — NEW — category-C (user-submitted) per-user actions
- `reconciler_metrics.py` — NEW — observability counters
- `router.py` — admin-field stripping for non-admin callers (T-MP-30..32)

**`server/mcp_opt_ins/`** — PRD #1
- `router.py` — opt-in endpoint changes

**`server/sentinel_sync/`** — PRD #6 multi-tenant Sentinel (entirely new module)
- `__init__.py`
- `admin_routes.py` — `POST /api/v1/admin/sentinel-sync/run-for/{user_id}`, `GET /status`
- `client.py` — HTTP client to push profile to Sentinel server
- `hooks.py` — settings-save hook wired to fire sync
- `jwt.py` — RS256 30d aud="sentinel" minting
- `models.py` — pydantic models
- `service.py` — orchestration
- `wiring.py` — FastAPI/DI wiring

**`server/settings/`** — PRD #5 + PRD #6
- `__init__.py` — new setting field exports
- `schema.py` — `default_ralph_runner_profile` + `default_sentinel_review_profile` fields

### Tests (`.pockethands-patches/v0/tests/`)

- `auth_aliases/` — 8 new test files covering identity-alias store + login/link callbacks (PRD #7)
- `mcp_catalog/` — 13 new/modified test files (reconciler, two-users, admin fields, etc.)
- `sentinel_sync/` — 9 new test files (admin routes, client, hooks, JWT, service, wiring, integration I1)
- `mcp_opt_ins/test_dbmcp_projects_router.py`
- `oauth_hardening/test_refresh_endpoint.py`
- `settings/test_default_ralph_runner_profile_setting.py`
- `settings/test_sentinel_review_settings_schema.py`

### Patches

- `app.py.patch` — likely modified by `app_server/app.py` overlay; verify only one source-of-truth.

---

## §Final word to the next AI

The "happy path" of this deploy is: **rebuild → restart → smoke (§4) → done**. All the feature flags STAY OFF on initial deploy. Only flip them (§5) once §4 is clean and you can attribute any new issue to a specific flag.

If something feels wrong at any step → consult `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md` (the master runbook) and the per-PRD `*_DONE.md` for the specific commit history. Joseph's standing E2E policy (`.ralph/guardrails.md`) means EVERY emulator/multi-user/OAuth test deferred to him by Ralph is logged in `docs/test-reports/*-joseph-e2e-script.md` — those are his checklists, not yours.

**You are NOT authorised to:**
- Edit any `.py` file under live `/openhands/` on WSL — AGENTS.md rule 1, no exceptions
- Commit any secret (env file, JWT, OAuth client secret) — AGENTS.md rule 2
- Widen `OPENHANDS_ALLOWED_GITHUB_LOGINS` past `joseph-lewis` — AGENTS.md rule 3, until T-D2 multi-user gate is empirically green

**You ARE authorised to:**
- Run any read-only host diagnostic via `GET /api/v1/admin/host-diagnostics/run?command=<id>` (AGENTS.md "Host diagnostics (read-only)")
- Restart the openhands-app systemd unit
- Flip any feature flag in `/home/claude/openhands-app.env`
- Roll back per §7

Good luck. — Claude (Cursor session, 2026-05-28 NZST)
