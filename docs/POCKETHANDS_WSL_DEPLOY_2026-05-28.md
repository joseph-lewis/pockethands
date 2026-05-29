# PocketHands — WSL Deploy of 2026-05-27/28 Overnight Batch (image `:e3d9abf-patches-v22`) + Sentinel Core mode-1

> **Status**: Drafted 2026-05-28 22:30 NZST by Claude/Cursor for Ralph.
> **Predecessor PRDs (all shipped overnight 2026-05-27 → 2026-05-28, all green on Mac)**:
> 1. `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` (per-user reconciler + catalog admin field stripping + Marionette runbook)
> 2. `POCKETHANDS_FIRST_RUN_AND_DISCOVERY.md` (bootstrap JWT validation + Home empty-state CTA)
> 3. `POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED.md` (delete Community Catalog server router + Flutter promotion)
> 4. `POCKETHANDS_LLM_PROFILES_OVERHAUL.md` (BYOK provider tiles + auto-discovery)
> 5. `POCKETHANDS_RALPH_MULTI_MODEL_RUNNER.md` (`openhands-conversation` runner)
> 6. `POCKETHANDS_SENTINEL_MULTI_TENANT.md` (per-user `sentinel_sync/` overlay + Flutter chip + Sentinel Core mode-1)
> 7. `POCKETHANDS_AUTH_LOGIN_WITH_EITHER.md` (identity-alias + symmetric GitHub/GitLab login)
>
> **Companion deploy plan (read-this-first for context, NOT the source of truth)**: `docs/POCKETHANDS_DEPLOY_PLAN_2026-05-28.md` (drafted before this PRD was written; some details are stale — THIS PRD overrides where they conflict).
> **Master deploy runbook (authoritative for the build mechanism)**: `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 "Drop patches into `.pockethands-patches/v0/`, rebuild image, restart".
> **Sentinel Core mode-1 deploy doc**: `pockethands/sentinel-core/README.md`.
>
> **Scope**: ship every overlay file Ralph touched between 2026-05-27 17:00 and 2026-05-28 22:00 (78 overlay files + Flutter) to the live WSL OpenHands server at `https://oh.jeltechsolutions.com`. Build `pockethands-openhands:e3d9abf-patches-v22`. Deploy the new shared `oh-mcp-sentinel-core` mode-1 container. Wire all 7 PRDs' env vars into `/home/claude/openhands-app.env`. Restart via `systemctl --user restart openhands-app`. Smoke-test single-user (Joseph). Defer multi-user smoke to Joseph (rule 3 of AGENTS.md).
>
> **NOT in scope**:
>  - Multi-user smoke tests (require 2+ GitHub or GitLab accounts; AGENTS.md rule 3 blocks widening `OPENHANDS_ALLOWED_GITHUB_LOGINS` beyond `joseph-lewis` until T-D2 is empirically green; T-D2 needs 2 accounts ⇒ chicken-and-egg, deferred to Joseph)
>  - Rotation of leaked secrets (`GITHUB_OAUTH_CLIENT_SECRET`, `OPENHANDS_JWT_SECRET`) — Joseph will rotate post-deploy.
>  - Flutter release-APK build — Joseph will run `flutter build apk --release` from the Mac after server-side is green.
>  - GitLab OAuth app registration — already done 2026-05-25; credentials live at `~/.config/openhandapp/gitlab_oauth.env` on the Mac (chmod 600).
>  - Sentinel server-side schema migration / mode-1 routes — already shipped by Ralph in the Sentinel repo. This PRD only deploys the shared mode-1 core container that consumes those routes.
>
> **Working directories**:
>  - Mac repo root: `/Users/bigsms/src/Projects/OpenHandApp`
>  - Mac Sentinel monorepo (input to sentinel-core build): `/Users/bigsms/src/Personal/Sentinal/`
>  - WSL build dir: `/home/claude/openhands-build/current/`
>  - WSL MCP env dir: `/home/claude/openhands-mcp/`
>  - WSL OpenHands state: `/home/claude/.openhands/`
>
> **Hard rules from AGENTS.md (re-stated because they bite during deploys)**:
>  1. **Never edit backend Python on the Mac live tree.** Ralph already wrote them under `.pockethands-patches/v0/` — that overlay IS the source. This PRD rsyncs the overlay to WSL, never touches live paths.
>  2. **Never commit secrets.** `.env`, `*.jwt`, `*.key`, `*.pem`, `gitlab_oauth.env` are `.gitignore`d. When piping secrets to WSL, `cat ~/.config/openhandapp/<file> | sshpass -p "..." ssh ... 'wsl ... bash -c "cat > /home/claude/<file> && chmod 600 /home/claude/<file>"'` — never echo to shell.
>  3. **Per-user isolation is non-negotiable.** The mode-1 Sentinel core mints JWTs with `sub=github:<id>`; the `oh-mcp-sentinel-<user>` shim injects `SENTINEL_JWT` per-user via the `per_user_env` seam. Do NOT short-circuit this for "testing convenience". Do NOT widen `OPENHANDS_ALLOWED_GITHUB_LOGINS` past `joseph-lewis` until T-D2 is green.
>  5. **Commit before any branch op.** Ralph's loop already commits per-iter; on the WSL side every env-file write goes through a `.bak-pre-v22-<UTC-ts>` snapshot before mutation.
>  6. **Never hand-edit `.ralph/queue.json` status fields.** If this PRD needs a retry, give it a new id, don't reset status.
>
> **Test plan budget**: ≤25 small commits (≤150 lines of code each, except for the rsync + dockerfile which are one-shot atomic ops). The dockerfile + rebuild + restart are user_blocking ONLY when they FAIL (Ralph: keep retrying small fixes); the smoke-test sweep at the end is the closing user_blocking gate.

---

## §0 — Background & current state (recon — Ralph MUST read this section before any patch)

### §0.1 What's already on the Mac (source-of-truth)

Git `main` HEAD has the 7-PRD batch fully merged. Verify before touching anything:

```bash
cd /Users/bigsms/src/Projects/OpenHandApp
git log --oneline --since="2026-05-27 17:00" --name-only \
  | grep -E "^\.pockethands-patches" | sort -u | wc -l
# Expect: 78 unique overlay files touched.

git log --oneline -10
# Expect to see: T-LE-X2 close, T-SM-* sentinel_sync commits, T-RM-* runner commits, etc.
```

The full list of touched overlay files is in `docs/POCKETHANDS_DEPLOY_PLAN_2026-05-28.md` §7 Appendix. The full Flutter delta is in the same companion doc §0.

### §0.2 What's already on WSL (already verified by Claude 2026-05-28 21:50 NZST)

| Item | State |
|---|---|
| `openhands-app` container | Up 32 hours on `pockethands-openhands:e3d9abf-patches-v21` |
| `oh-mcp-{mempalace,dbmcp,obsidian,playwright,sentinel}` containers | All running, healthy |
| `oh-mcp-sentinel` (shared, pre-PRD-6) | RUNNING — this is the LEGACY shared shim; after v22 + Joseph opts in, it'll be replaced by `oh-mcp-sentinel-<safe-id>` per-user. v22 deploy does NOT auto-remove it (the reconciler manages catalog category C lifecycle). |
| `oh-mcp-sentinel-core` (new mode-1 shared core) | **NOT DEPLOYED** — Phase 3 of this PRD ships it |
| `oh-mcp` docker network | EXISTS (`b0acc742cddd`) |
| Systemd unit | `~/.config/systemd/user/openhands-app.service` (user-mode, **NOT** system unit). Pinned to `pockethands-openhands:e3d9abf` BUT overridden by `POCKETHANDS_IMAGE` env var in `/home/claude/openhands-app.env`. |
| OH env file | `/home/claude/openhands-app.env`, chmod 600, currently set to `POCKETHANDS_IMAGE=pockethands-openhands:e3d9abf-patches-v21`. 28 backups exist (`.bak-pre-v5` … `.bak-pre-v20-20260526T141747Z`). |
| MCP env file | `/home/claude/openhands-mcp/.env`, chmod 600, contains `DBMCP_TARGETS`, `OBSIDIAN_*`, `SENTINEL_API_TOKEN` (legacy). |
| Build dir layout | `/home/claude/openhands-build/current/{Dockerfile.v11..v21, patches/v0/, patches-part2/v0/, openhands-upstream/, secrets/, systemd/}`. The pattern is **one Dockerfile per version bump**; v22 will be a new `Dockerfile.v22` that `FROM`s `:e3d9abf-patches-v21` and `COPY`s the new subsystems. |
| Sentinel core RSA keypair | EXISTS on Mac at `~/.config/openhandapp/sentinel-jwt/{private.pem,public.pem}` (4096-bit RSA, chmod 600 private). Neither key is yet on WSL. |
| Sentinel core source bundle | EXISTS at `/Users/bigsms/src/Projects/OpenHandApp/pockethands/sentinel-core/sentinel-core-src.tgz` (579 KB, gitignored). Likely stale — Phase 3.1 regenerates it. |
| GitLab OAuth credentials | EXIST at `~/.config/openhandapp/gitlab_oauth.env` on Mac (chmod 600). Variables: `GITLAB_OAUTH_CLIENT_ID`, `GITLAB_OAUTH_CLIENT_SECRET`, `GITLAB_OAUTH_REDIRECT_URI`, `POCKETHANDS_GITLAB_BASE_URL`. Not yet pushed to WSL. |

### §0.3 SSH cheat-sheet (Ralph uses this for every WSL command)

```bash
# Mac → WSL bash as `claude`. The wsl_password file is chmod 600 on the Mac;
# read it without echoing.
PASS="$(cat ~/.config/openhandapp/wsl_password)"

# Single command pattern (preferred — keeps each step inspectable):
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "<cmd here>"'

# Multi-line script pattern (use for any script >5 lines; quoting through
# nested layers gets brittle otherwise):
cat <<'EOF' | sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cat > /tmp/<name>.sh && bash /tmp/<name>.sh"'
set -euo pipefail
echo "..."
EOF

# Rsync from Mac → WSL (for overlay + sentinel-core dir):
sshpass -p "$PASS" rsync -av --delete \
  -e "ssh -o StrictHostKeyChecking=no" \
  /Users/bigsms/src/Projects/OpenHandApp/.pockethands-patches/v0/ \
  "MVRAdmin@100.74.102.102:/home/claude/openhands-build/current/patches/v0/"
# NOTE: --delete is safe ONLY for the overlay tree (Ralph owns it end-to-end).
# Do NOT --delete on /home/claude/openhands-mcp/ or other state dirs.

# CRITICAL — when transmitting secrets (RSA private key, OAuth client secret,
# JWT secret), NEVER pass them as a command argument or echo them. Pipe from a
# chmod-600 file directly into a `cat > /home/claude/<file>` on the WSL side:
cat ~/.config/openhandapp/sentinel-jwt/private.pem | \
  sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cat > /home/claude/.openhands/sentinel_jwt_private.pem && chmod 600 /home/claude/.openhands/sentinel_jwt_private.pem"'
```

Always filter out the post-quantum warning when capturing output for review:
```bash
... 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

---

## §1 — Phases (high-level — full task tracker is in §10)

| Phase | Title | Iters | Risk | What ships at the end |
|---|---|---|---|---|
| 0 | Pre-flight on Mac (verify Ralph state + commit cleanliness + size analyze + flutter test) | 1 | LOW | "READY-TO-DEPLOY" marker file `.ralph/DEPLOY-READY-v22.txt` |
| 1 | Overlay rsync — Mac → WSL `patches/v0/` | 2 | LOW | All 78 overlay files staged on WSL |
| 2 | Build `pockethands-openhands:e3d9abf-patches-v22` from `Dockerfile.v22` | 3 | MEDIUM | Image present in `docker images`, ~2.2 GB |
| 3 | Sentinel Core mode-1 deploy (separate compose stack) | 5 | MEDIUM-HIGH | `oh-mcp-sentinel-core` container healthy on `oh-mcp` network |
| 4 | Env file updates (OH + MCP + secrets) | 4 | HIGH (mishandling here = sign-in breaks) | `/home/claude/openhands-app.env` has 7+ new vars, all secrets at chmod 600 |
| 5 | Restart `openhands-app` to v22 | 1 | MEDIUM (rollback path is `sed` back to v21 + restart) | systemd unit shows `active (running)`, journal clean |
| 6 | Server-side dark-flag smoke (flags OFF) | 4 | LOW | Sign-in works, MCP catalog admin stripping works, LLM Profiles tiles render, no Python tracebacks |
| 7 | Flip feature flags one at a time + per-flag smoke | 6 | MEDIUM | Reconciler ticking, Sentinel sync chip 🟢, GitLab login button live |
| 8 | Multi-tenant Sentinel single-user smoke (T-SM-Z1..Z4 from PRD #6 DoD) | 3 | LOW | Joseph's Sentinel review fires against his selected LLM profile end-to-end |
| 9 | Post-deploy follow-ups + DoD | 1 | LOW | `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28_DONE.md` + `docs/follow_ups.md` updated |

**Soft halts (Ralph: write a `[DEFERRED]` checklist for Joseph, do NOT raise `user_blocking`):**
 - **Multi-user smoke** (Phase 8): only 1 GitHub allowlist entry. Skip — Joseph runs with a 2nd account.
 - **Flutter release-APK build** (post-Phase 9): Joseph builds + installs.
 - **Anthropic Console OAuth client registration**: PRD #4 `kAnthropicConsoleOauthEnabled` flag stays OFF. No deploy action needed.
 - **Secret rotation** of leaked `GITHUB_OAUTH_CLIENT_SECRET` + `OPENHANDS_JWT_SECRET`: Joseph rotates post-deploy (he already accepted the leak in chat history).

**Hard halts (Ralph: raise `user_blocking` immediately, document in question file)**:
 - SSH/sshpass to WSL fails repeatedly after >2 attempts. (Means Tailscale or wsl_password file changed.)
 - `docker build` fails for a NON-Python reason (missing base image, disk full, OOM kill). Try once with `--no-cache`; if still failing, escalate.
 - `systemctl --user restart openhands-app` succeeds but `journalctl --user -u openhands-app` shows Python tracebacks AND `curl https://oh.jeltechsolutions.com/api/v1/web-client/config` returns 502 for >60 s. Roll back to v21 (Phase 5.5) and escalate.
 - Sentinel core's `/health` endpoint never comes up after `docker compose up`. Roll back, escalate.

---

## §2 — Phase 0: Mac-side pre-flight (1 iter, LOW risk)

### T-DV-P0 — Verify clean state + ralph-done before any deploy work

```bash
cd /Users/bigsms/src/Projects/OpenHandApp

# 1. Ralph is done
test "$(jq -r .status .ralph/state.json)" = "completed" \
  || { echo "RALPH STILL RUNNING — halt this deploy"; exit 1; }

# 2. Working tree clean
test -z "$(git status --porcelain)" \
  || { echo "UNCOMMITTED CHANGES — commit or stash first"; git status; exit 1; }

# 3. Overlay file count matches expectation (78 unique files touched since 2026-05-27 17:00)
N=$(git log --since="2026-05-27 17:00" --name-only --pretty=format: \
    | grep -E "^\.pockethands-patches" | sort -u | wc -l)
test "$N" -ge 70 \
  || { echo "Overlay count too low ($N) — partial deploy risk"; exit 1; }

# 4. Flutter analyze + test still green
cd pockethands
flutter analyze 2>&1 | tail -5 | grep -E "No issues found|info •" \
  || { echo "FLUTTER ANALYZE REGRESSION — investigate"; exit 1; }
flutter test 2>&1 | tail -3 | grep -E "All tests passed" \
  || { echo "FLUTTER TEST REGRESSION — investigate"; exit 1; }

# 5. Drop the marker file
cd ..
echo "READY-TO-DEPLOY at $(date -u +%Y-%m-%dT%H:%M:%SZ)" > .ralph/DEPLOY-READY-v22.txt
echo "Mac SHA: $(git rev-parse HEAD)" >> .ralph/DEPLOY-READY-v22.txt
echo "Overlay file count: $N" >> .ralph/DEPLOY-READY-v22.txt
```

**Acceptance**: `.ralph/DEPLOY-READY-v22.txt` exists and lists the Mac HEAD SHA + overlay count ≥70.

---

## §3 — Phase 1: Overlay rsync — Mac → WSL (2 iters, LOW risk)

### T-DV-P1A — Snapshot the current WSL overlay dir before mutation

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
TS=$(date -u +%Y%m%dT%H%M%SZ)

sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  "wsl -d Ubuntu-24.04 --user claude -- bash -lc \"
    set -e
    cp -a /home/claude/openhands-build/current/patches \
          /home/claude/openhands-build/current/patches.bak-pre-v22-${TS}
    cp -a /home/claude/openhands-build/current/patches-part2 \
          /home/claude/openhands-build/current/patches-part2.bak-pre-v22-${TS}
    ls -la /home/claude/openhands-build/current/ | grep -E 'patches.*bak-pre-v22'
  \"" 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: directory listing on WSL shows both `patches.bak-pre-v22-<TS>` and `patches-part2.bak-pre-v22-<TS>`.

### T-DV-P1B — Rsync the full Mac overlay → WSL `patches/v0/`

> **IMPORTANT — single source of truth**: the Mac side keeps all 78 overlay files under `.pockethands-patches/v0/`. The WSL side historically split into `patches/v0/` (most files) and `patches-part2/v0/` (the app_server-tree overlay layer). For v22 we **collapse to a single tree on WSL** under `patches/v0/` — `Dockerfile.v22` will COPY the new subsystems exactly once. The legacy `patches-part2/v0/` stays in place as a backup but is NOT referenced by `Dockerfile.v22`.

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"

# Rsync everything under .pockethands-patches/v0/ except the cache dirs
# (.pytest_cache, .ruff_cache, .hypothesis, __pycache__) which would just bloat
# the build context.
sshpass -p "$PASS" rsync -av \
  -e "ssh -o StrictHostKeyChecking=no" \
  --exclude='.pytest_cache' --exclude='.ruff_cache' --exclude='.hypothesis' \
  --exclude='__pycache__' --exclude='.coverage' --exclude='*.pyc' \
  /Users/bigsms/src/Projects/OpenHandApp/.pockethands-patches/v0/ \
  MVRAdmin@100.74.102.102:/home/claude/openhands-build/current/patches/v0/ \
  2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh" \
       | tail -30

# Verify file count post-rsync
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    cd /home/claude/openhands-build/current/patches/v0
    echo \"Total .py files: \$(find . -name \*.py -type f | wc -l)\"
    echo \"openhands/server subdirs:\"
    ls -d openhands/server/*/ | sort
    echo \"openhands/app_server files:\"
    ls openhands/app_server/*.py 2>/dev/null
    echo \"tests subdirs:\"
    ls -d tests/*/ | sort
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**:
 - `find . -name '*.py' -type f | wc -l` returns ≥80 (the 78 overlay files plus `__init__.py` shims).
 - `openhands/server/` contains: `agent_config_import`, `auth`, `host_diagnostics`, `knowledge_health`, `mcp_catalog`, `mcp_community`, `mcp_opt_ins`, `sentinel_sync`, `settings`.
 - `openhands/app_server/` contains: `app.py`, `ralph_runner_profile.py`, plus pre-existing `pending_messages/`, `app_conversation/`, `server_config/`, `user/`, `settings/`, `app_lifespan/`, `event_callback/`, `sandbox/`, `secrets/`.
 - `tests/` contains: `auth_aliases`, `mcp_catalog`, `mcp_opt_ins`, `oauth_hardening`, `sentinel_sync`, `settings`, `knowledge_health`, `scripts`, `unit`, `gitlab_oauth`, `ralph`, `push`, `mcp_community`, `billing`.

---

## §4 — Phase 2: Build `pockethands-openhands:e3d9abf-patches-v22` (3 iters, MEDIUM risk)

### T-DV-P2A — Write `Dockerfile.v22`

Follow the v21 pattern exactly (it's a thin layer over the previous version). The v22 Dockerfile is THICKER because it adds many subsystems at once — but it's still a single `FROM` plus a list of `COPY ... && find ... __pycache__ ... rm` per subsystem.

Write the following to `/home/claude/openhands-build/current/Dockerfile.v22` on WSL:

```Dockerfile
# PocketHands v22 — 2026-05-28 overnight batch (7 PRDs):
#   1. POCKETHANDS_MCP_PRIVACY_AND_ISOLATION  (per-user reconciler + catalog admin stripping)
#   2. POCKETHANDS_FIRST_RUN_AND_DISCOVERY    (JWT bootstrap validation)
#   3. POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED (drop public community router,
#      keep admin/submission surface — app.py still imports admin_router + user_router
#      from openhands.server.mcp_community, so the module is shipped, NOT deleted)
#   4. POCKETHANDS_LLM_PROFILES_OVERHAUL      (BYOK templates + auto-discovery — Flutter-side)
#   5. POCKETHANDS_RALPH_MULTI_MODEL_RUNNER   (openhands-conversation runner + setting field)
#   6. POCKETHANDS_SENTINEL_MULTI_TENANT      (sentinel_sync overlay + per-user JWT injection)
#   7. POCKETHANDS_AUTH_LOGIN_WITH_EITHER     (identity-alias + symmetric GitHub/GitLab login)
#
# Strategy: thin layer FROM :e3d9abf-patches-v21 — each modified subsystem is
# COPYed twice (once to /app/openhands/ for runtime; once to /app/.pockethands-patches/v0/
# for in-image inspection by the host_diagnostics router), then __pycache__ is
# stripped to avoid Python preferring stale .pyc over fresh .py.
#
# See pockethands-patches/v0/NOTICE.md for the file-level provenance.
FROM pockethands-openhands:e3d9abf-patches-v21

# ============================================================================
# A. openhands/server/auth/ — PRD #7 (identity aliases + symmetric login)
# ============================================================================
COPY patches/v0/openhands/server/auth/ /app/openhands/server/auth/
COPY patches/v0/openhands/server/auth/ /app/.pockethands-patches/v0/openhands/server/auth/
RUN find /app/openhands/server/auth -name '__pycache__' -type d -prune -exec rm -rf {} + || true

# ============================================================================
# B. openhands/server/mcp_catalog/ — PRD #1 (per-user reconciler + admin stripping)
# ============================================================================
COPY patches/v0/openhands/server/mcp_catalog/ /app/openhands/server/mcp_catalog/
COPY patches/v0/openhands/server/mcp_catalog/ /app/.pockethands-patches/v0/openhands/server/mcp_catalog/
RUN find /app/openhands/server/mcp_catalog -name '__pycache__' -type d -prune -exec rm -rf {} + || true

# ============================================================================
# B2. openhands/server/mcp_community/ — PRD #4 (admin/submission router retained)
#     CRITICAL: PRD #4 did NOT delete this module. It only removed the PUBLIC
#     community router. app.py still does `from openhands.server.mcp_community
#     import admin_router as community_admin_router` (line ~138). Skipping this
#     COPY block was the v22-attempt-1 crash bug — ModuleNotFoundError at boot.
#     See .ralph/questions/answered/Q-20260528T142743Z-iter17-T-DV-P5A-v22-boot-crash-USER-BLOCKING.md
# ============================================================================
COPY patches/v0/openhands/server/mcp_community/ /app/openhands/server/mcp_community/
COPY patches/v0/openhands/server/mcp_community/ /app/.pockethands-patches/v0/openhands/server/mcp_community/
RUN find /app/openhands/server/mcp_community -name '__pycache__' -type d -prune -exec rm -rf {} + || true

# ============================================================================
# C. openhands/server/mcp_opt_ins/ — PRD #1 (opt-in router updates)
# ============================================================================
COPY patches/v0/openhands/server/mcp_opt_ins/ /app/openhands/server/mcp_opt_ins/
COPY patches/v0/openhands/server/mcp_opt_ins/ /app/.pockethands-patches/v0/openhands/server/mcp_opt_ins/
RUN find /app/openhands/server/mcp_opt_ins -name '__pycache__' -type d -prune -exec rm -rf {} + || true

# ============================================================================
# D. openhands/server/sentinel_sync/ — PRD #6 (entire new module)
# ============================================================================
COPY patches/v0/openhands/server/sentinel_sync/ /app/openhands/server/sentinel_sync/
COPY patches/v0/openhands/server/sentinel_sync/ /app/.pockethands-patches/v0/openhands/server/sentinel_sync/
RUN find /app/openhands/server/sentinel_sync -name '__pycache__' -type d -prune -exec rm -rf {} + || true

# ============================================================================
# E. openhands/server/settings/ — PRD #5 + PRD #6 (new setting fields)
# ============================================================================
COPY patches/v0/openhands/server/settings/ /app/openhands/server/settings/
COPY patches/v0/openhands/server/settings/ /app/.pockethands-patches/v0/openhands/server/settings/
RUN find /app/openhands/server/settings -name '__pycache__' -type d -prune -exec rm -rf {} + || true

# ============================================================================
# F. openhands/app_server/app.py + ralph_runner_profile.py — PRD #5/6/7 wiring
# ============================================================================
COPY patches/v0/openhands/app_server/app.py /app/openhands/app_server/app.py
COPY patches/v0/openhands/app_server/app.py /app/.pockethands-patches/v0/openhands/app_server/app.py
COPY patches/v0/openhands/app_server/ralph_runner_profile.py /app/openhands/app_server/ralph_runner_profile.py
COPY patches/v0/openhands/app_server/ralph_runner_profile.py /app/.pockethands-patches/v0/openhands/app_server/ralph_runner_profile.py
RUN find /app/openhands/app_server -name '__pycache__' -type d -prune -exec rm -rf {} + || true

# ============================================================================
# G. tests/ — bring everything new along so in-container pytest can verify
# ============================================================================
COPY patches/v0/tests/auth_aliases/ /app/.pockethands-patches/v0/tests/auth_aliases/
COPY patches/v0/tests/mcp_catalog/  /app/.pockethands-patches/v0/tests/mcp_catalog/
COPY patches/v0/tests/mcp_opt_ins/  /app/.pockethands-patches/v0/tests/mcp_opt_ins/
COPY patches/v0/tests/oauth_hardening/ /app/.pockethands-patches/v0/tests/oauth_hardening/
COPY patches/v0/tests/sentinel_sync/ /app/.pockethands-patches/v0/tests/sentinel_sync/
COPY patches/v0/tests/settings/      /app/.pockethands-patches/v0/tests/settings/
RUN find /app/.pockethands-patches/v0/tests -name '__pycache__' -type d -prune -exec rm -rf {} + || true

# ============================================================================
# H. NOTICE.md — keeps in-image provenance discoverable
# ============================================================================
COPY patches/v0/NOTICE.md /app/.pockethands-patches/v0/NOTICE.md

LABEL pockethands.deploy.version="e3d9abf-patches-v22"
LABEL pockethands.deploy.date="2026-05-28"
LABEL pockethands.deploy.batch="7-PRD overnight (MCP_PRIVACY + FIRST_RUN + REMOVE_COMMUNITY + LLM_PROFILES + RALPH_MULTI_MODEL_RUNNER + SENTINEL_MULTI_TENANT + AUTH_LOGIN_WITH_EITHER)"
```

**Acceptance**: file written, `grep -c '^COPY' Dockerfile.v22` returns ≥16 (was ≥14 in spec-v1; bumped to ≥16 in spec-v2 after the v22-attempt-1 crash added the `mcp_community/` COPY block — see B2 above).

### T-DV-P2B — docker build

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    set -e
    cd /home/claude/openhands-build/current
    echo \"=== build start \$(date -u) ===\"
    docker build -f Dockerfile.v22 -t pockethands-openhands:e3d9abf-patches-v22 . \
      2>&1 | tee /tmp/v22-build.log | tail -40
    echo \"=== build end \$(date -u) ===\"
    docker images pockethands-openhands:e3d9abf-patches-v22 --format \"table {{.Repository}}:{{.Tag}}\t{{.Size}}\t{{.CreatedAt}}\"
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: `docker images` output contains a line with `pockethands-openhands:e3d9abf-patches-v22` and size ~2.2 GB. Build log tail shows no Python `ImportError`, no `COPY failed`. If build fails:
 - **Python ImportError on COPY**: the rsync was incomplete — re-run T-DV-P1B with `-v` flag to spot which files are missing.
 - **`COPY failed: file does not exist`**: the source path doesn't exist in `patches/v0/`. Check the file count from T-DV-P1B's acceptance — if low, re-rsync.
 - **`failed to compute cache key`**: stale Docker buildkit cache. Retry with `--no-cache` once.
 - **OOM kill**: try with `--memory=4g` (WSL has 8+ GB normally).

### T-DV-P2C — In-container quick verify (pytest smoke on a fast subset)

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    set -e
    # Spin a throwaway container off the new image and run the auth_aliases
    # tests (fastest, most contained — proves the new module is importable).
    docker run --rm \
      -v /home/claude/openhands-build/current/patches/v0/tests:/tests:ro \
      pockethands-openhands:e3d9abf-patches-v22 \
      python -m pytest /tests/auth_aliases/ -x --tb=short 2>&1 | tail -30
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: pytest reports `passed` count > 0 and exit code 0. If tests fail in-container but passed on Mac, the most likely cause is filesystem differences (case sensitivity, line endings). Investigate the failing test; this is BLOCKING — do not proceed to Phase 3 until in-container tests pass for at least `auth_aliases/`.

---

## §5 — Phase 3: Sentinel Core mode-1 deploy (5 iters, MEDIUM-HIGH risk)

> Per `pockethands/sentinel-core/README.md`. The shared mode-1 core is a SEPARATE compose stack from the OpenHands app + per-user shims. It holds the multi-tenant Sentinel DB, verifies per-user JWTs against the RSA public key, and serves `/v1/me/*` routes the per-user `oh-mcp-sentinel-<user>` shims point at via `SENTINEL_CORE_URL=http://oh-mcp-sentinel-core:7777`.

### T-DV-P3A — Regenerate `sentinel-core-src.tgz` from latest Sentinel master

```bash
cd /Users/bigsms/src/Projects/OpenHandApp/pockethands/sentinel-core
# Confirm the Sentinel monorepo is at the commit you want shipped:
( cd /Users/bigsms/src/Personal/Sentinal && git log --oneline -1 )
# Regenerate the source bundle (excludes node_modules, dist, GUI, docs, git):
./regen-src.sh
ls -la sentinel-core-src.tgz   # expect ~600 KB
```

**Acceptance**: `sentinel-core-src.tgz` mtime is within the last minute; size between 500 KB and 5 MB.

### T-DV-P3B — Rsync `sentinel-core/` dir to WSL

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" rsync -av \
  -e "ssh -o StrictHostKeyChecking=no" \
  --exclude='.git' --exclude='node_modules' --exclude='dist' \
  /Users/bigsms/src/Projects/OpenHandApp/pockethands/sentinel-core/ \
  MVRAdmin@100.74.102.102:/home/claude/openhands-mcp/sentinel-core/ \
  2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh" \
       | tail -20

# Verify
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    ls -la /home/claude/openhands-mcp/sentinel-core/
    ls -la /home/claude/openhands-mcp/sentinel-core/sentinel-core-src.tgz
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: WSL listing shows `Dockerfile`, `compose.yml`, `README.md`, `regen-src.sh`, `sentinel-core-src.tgz`.

### T-DV-P3C — Push RSA public key + write Sentinel env vars to WSL MCP env

> RSA public key is non-secret (it's the verifier — anyone can have it). Push as a regular file.
> RSA private key is the SIGNER and goes ONLY into the OpenHands app env (Phase 4, not here).

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"

# 1. Push the public key file
cat ~/.config/openhandapp/sentinel-jwt/public.pem | \
  sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cat > /home/claude/.openhands/sentinel_jwt_public.pem && chmod 644 /home/claude/.openhands/sentinel_jwt_public.pem && ls -la /home/claude/.openhands/sentinel_jwt_public.pem"'

# 2. Generate SENTINEL_SECRET_KEY (vault encryption — 32 random bytes hex)
#    Generate locally so it's reproducible (write to disk, then ship by file pipe).
SENT_SECRET=$(openssl rand -hex 32)
echo "$SENT_SECRET" > ~/.config/openhandapp/sentinel_secret_key
chmod 600 ~/.config/openhandapp/sentinel_secret_key

# 3. Backup the WSL MCP env file before edit
TS=$(date -u +%Y%m%dT%H%M%SZ)
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  "wsl -d Ubuntu-24.04 --user claude -- bash -lc \"cp /home/claude/openhands-mcp/.env /home/claude/openhands-mcp/.env.bak-pre-v22-${TS}\""

# 4. Append Sentinel mode-1 vars to WSL MCP env (idempotent — strip first if present)
#    The public key is multi-line PEM; we embed it with literal \n escapes for env compatibility.
SENT_PUBKEY_ESCAPED=$(awk '{printf "%s\\n", $0}' ~/.config/openhandapp/sentinel-jwt/public.pem)

# Write a temp file on WSL with the new lines (filtering existing entries first):
cat <<EOF | sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cat > /tmp/sentinel_env_append.sh && bash /tmp/sentinel_env_append.sh"'
set -e
# Strip any pre-existing SENTINEL_SECRET_KEY/SENTINEL_JWT_PUBLIC_KEY/SENTINEL_JWT_AUDIENCE lines:
sed -i.bak '/^SENTINEL_SECRET_KEY=/d; /^SENTINEL_JWT_PUBLIC_KEY=/d; /^SENTINEL_JWT_AUDIENCE=/d' \
  /home/claude/openhands-mcp/.env

cat >> /home/claude/openhands-mcp/.env <<'EVARS'
# --- Sentinel Core mode-1 (added 2026-05-28 by WSL deploy v22) ---
SENTINEL_SECRET_KEY=${SENT_SECRET}
SENTINEL_JWT_PUBLIC_KEY="${SENT_PUBKEY_ESCAPED}"
SENTINEL_JWT_AUDIENCE=sentinel
EVARS

chmod 600 /home/claude/openhands-mcp/.env
echo "Sentinel env vars appended."
grep -E '^SENTINEL_' /home/claude/openhands-mcp/.env | cut -d= -f1 | sort -u
EOF
```

**Acceptance**: final `grep -E '^SENTINEL_'` lists `SENTINEL_API_TOKEN`, `SENTINEL_SECRET_KEY`, `SENTINEL_JWT_PUBLIC_KEY`, `SENTINEL_JWT_AUDIENCE`.

### T-DV-P3D — `docker compose up -d --build` the shared core

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    set -e
    cd /home/claude/openhands-mcp
    # Sanity: oh-mcp network must exist
    docker network inspect oh-mcp >/dev/null 2>&1 || docker network create --driver bridge oh-mcp
    # Build + up the shared mode-1 core
    docker compose -f sentinel-core/compose.yml --env-file .env up -d --build 2>&1 | tail -30
    sleep 10
    docker ps --filter name=oh-mcp-sentinel-core --format \"table {{.Names}}\t{{.Status}}\"
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: container `oh-mcp-sentinel-core` is `Up` and (within ~30s) reports `(healthy)`.

### T-DV-P3E — `/health` smoke from inside the network

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    docker exec oh-mcp-sentinel-core curl -fsS http://127.0.0.1:7777/health && echo
    docker logs --tail=20 oh-mcp-sentinel-core
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: curl returns a JSON `{"status":"ok"}` (or similar) and logs show `Mode: 1 (multi-tenant)` plus `JWT public key loaded`. If health is 404, the route module didn't load — fall back to `docker logs oh-mcp-sentinel-core` and escalate.

---

## §6 — Phase 4: OpenHands env file updates (4 iters, HIGH risk)

> **Risk source**: mishandling the OH env file = sign-in breaks for every existing user (= Joseph). Every mutation goes through a timestamped backup + post-check that the file still parses + a service restart in the same iter so misconfig surfaces immediately.

### T-DV-P4A — Backup OH env + add the 7 new feature-flag/Sentinel/GitLab vars

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
TS=$(date -u +%Y%m%dT%H%M%SZ)

# 1. Backup
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  "wsl -d Ubuntu-24.04 --user claude -- bash -lc \"
    cp /home/claude/openhands-app.env /home/claude/openhands-app.env.bak-pre-v22-${TS}
    ls -la /home/claude/openhands-app.env.bak-pre-v22-${TS}
  \"" 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"

# 2. Ship the RSA PRIVATE key (signer) via secure file pipe.
#    This goes ONTO the OpenHands app side — the app mints per-user JWTs with it,
#    and the Sentinel core verifies them with the matching public key (already shipped Phase 3.C).
cat ~/.config/openhandapp/sentinel-jwt/private.pem | \
  sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cat > /home/claude/.openhands/sentinel_jwt_private.pem && chmod 600 /home/claude/.openhands/sentinel_jwt_private.pem"'

# 3. Source the GitLab OAuth credentials (already at ~/.config/openhandapp/gitlab_oauth.env, chmod 600)
#    Ship them as a file the systemd unit can EnvironmentFile= from.
cat ~/.config/openhandapp/gitlab_oauth.env | \
  sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cat > /home/claude/gitlab_oauth.env && chmod 600 /home/claude/gitlab_oauth.env"'
```

**Acceptance**: backup exists, RSA private key at `/home/claude/.openhands/sentinel_jwt_private.pem` (mode 600), GitLab env at `/home/claude/gitlab_oauth.env` (mode 600).

### T-DV-P4B — Append new vars to OH env file

> **Defaults policy**: every new feature flag goes in **OFF**. Phase 7 flips them one at a time with smoke between each flip.

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"

# Compute the RSA-private-key escaped-multi-line form for env-var embedding.
# (Same trick as Phase 3.C used for the public key.)
PRIV_ESCAPED=$(awk '{printf "%s\\n", $0}' ~/.config/openhandapp/sentinel-jwt/private.pem)

cat <<EOF | sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cat > /tmp/oh_env_append.sh && bash /tmp/oh_env_append.sh"'
set -e

# Strip any pre-existing v22 vars (idempotent):
sed -i.bak '/^OH_PER_USER_RECONCILER_ENABLED=/d; /^KPOCKETHANDS_SENTINEL_SYNC_ENABLED=/d; /^SENTINEL_BASE_URL=/d; /^OPENHANDS_SENTINEL_JWT_PRIVATE_KEY=/d; /^DEFAULT_RALPH_RUNNER_PROFILE_OVERRIDE=/d; /^POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER=/d' \
  /home/claude/openhands-app.env

cat >> /home/claude/openhands-app.env <<'EVARS'
# --- v22 feature flags (added 2026-05-28; all DEFAULT OFF; Phase 7 flips selectively) ---
OH_PER_USER_RECONCILER_ENABLED=0
KPOCKETHANDS_SENTINEL_SYNC_ENABLED=0
POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER=0

# --- v22 Sentinel multi-tenant wiring (only matters when sync flag flips to 1) ---
SENTINEL_BASE_URL=http://oh-mcp-sentinel-core:7777
OPENHANDS_SENTINEL_JWT_PRIVATE_KEY="${PRIV_ESCAPED}"

# --- v22 image pin ---
EVARS

# Atomic image-tag swap (sed -i, preserving the rest of the file):
sed -i 's|^POCKETHANDS_IMAGE=.*|POCKETHANDS_IMAGE=pockethands-openhands:e3d9abf-patches-v22|' \
  /home/claude/openhands-app.env

chmod 600 /home/claude/openhands-app.env
echo 'Result (vars only, names only):'
grep -E '^[A-Z]' /home/claude/openhands-app.env | cut -d= -f1 | sort -u
EOF
```

**Acceptance**: post-append output lists at minimum: `POCKETHANDS_IMAGE` (= v22), `OH_PER_USER_RECONCILER_ENABLED`, `KPOCKETHANDS_SENTINEL_SYNC_ENABLED`, `POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER`, `SENTINEL_BASE_URL`, `OPENHANDS_SENTINEL_JWT_PRIVATE_KEY`, plus all pre-existing entries.

### T-DV-P4C — Drop-in systemd unit to load GitLab env + pass v22 vars

The pre-existing `openhands-app.service` already does `EnvironmentFile=-/home/claude/openhands-app.env`. We add a **drop-in** that ALSO loads `/home/claude/gitlab_oauth.env` (it's a separate file deliberately, matching the GitLab OAuth runbook §0 pattern), and passes the new v22 env vars through to docker via `-e`.

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"

cat <<'EOF' | sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cat > /tmp/dropin.sh && bash /tmp/dropin.sh"'
set -e

# Create the drop-in dir + file. Drop-ins are merged with the main unit by systemd.
mkdir -p /home/claude/.config/systemd/user/openhands-app.service.d
cat > /home/claude/.config/systemd/user/openhands-app.service.d/v22-env-passthrough.conf <<'DROPIN'
[Service]
# Load GitLab OAuth credentials from a separate file (per
# POCKETHANDS_GITLAB_OAUTH_RUNBOOK.md §0).
EnvironmentFile=-/home/claude/gitlab_oauth.env

# v22 env vars not in the main ExecStart line — append them via ExecStartPre
# rewriting? No — simpler: redefine ExecStart with the additions.
# (systemd: setting ExecStart= once empties + replaces, so we redefine in full.)
ExecStart=
ExecStart=/usr/bin/docker run --rm --name openhands-app \
  -e LOG_ALL_EVENTS=true \
  -e SERVE_FRONTEND=true \
  -e SANDBOX_RUNTIME_CONTAINER_IMAGE=ghcr.io/openhands/agent-server:1.19.1-python \
  -e OPENHANDS_AUTH_STRATEGY=${OPENHANDS_AUTH_STRATEGY} \
  -e OPENHANDS_JWT_SECRET=${OPENHANDS_JWT_SECRET} \
  -e OPENHANDS_ALLOWED_GITHUB_LOGINS=${OPENHANDS_ALLOWED_GITHUB_LOGINS} \
  -e GITHUB_OAUTH_CLIENT_ID=${GITHUB_OAUTH_CLIENT_ID} \
  -e GITHUB_OAUTH_CLIENT_SECRET=${GITHUB_OAUTH_CLIENT_SECRET} \
  -e OPENHANDS_PUBLIC_BASE_URL=${OPENHANDS_PUBLIC_BASE_URL} \
  -e OPENHANDS_OAUTH_REDIRECT_ALLOWED_SCHEMES=${OPENHANDS_OAUTH_REDIRECT_ALLOWED_SCHEMES} \
  -e OPENHANDS_OAUTH_STATE_DIR=${OPENHANDS_OAUTH_STATE_DIR} \
  -e OPENHANDS_OAUTH_STATE_TTL_SECONDS=${OPENHANDS_OAUTH_STATE_TTL_SECONDS} \
  -e OPENHANDS_USERS_DIR=${OPENHANDS_USERS_DIR} \
  -e GITLAB_OAUTH_CLIENT_ID=${GITLAB_OAUTH_CLIENT_ID} \
  -e GITLAB_OAUTH_CLIENT_SECRET=${GITLAB_OAUTH_CLIENT_SECRET} \
  -e GITLAB_OAUTH_REDIRECT_URI=${GITLAB_OAUTH_REDIRECT_URI} \
  -e POCKETHANDS_GITLAB_BASE_URL=${POCKETHANDS_GITLAB_BASE_URL} \
  -e OH_PER_USER_RECONCILER_ENABLED=${OH_PER_USER_RECONCILER_ENABLED} \
  -e KPOCKETHANDS_SENTINEL_SYNC_ENABLED=${KPOCKETHANDS_SENTINEL_SYNC_ENABLED} \
  -e POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER=${POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER} \
  -e SENTINEL_BASE_URL=${SENTINEL_BASE_URL} \
  -e OPENHANDS_SENTINEL_JWT_PRIVATE_KEY=${OPENHANDS_SENTINEL_JWT_PRIVATE_KEY} \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v ${POCKETHANDS_STATE_DIR}:/.openhands \
  -v /home/claude/mac-repos-mirror/OpenHandApp/pockethands/mcp-catalog:/workspace/pockethands/mcp-catalog:ro \
  -v /home/claude/openhands-mcp:/home/claude/openhands-mcp:rw \
  -v /home/claude/openhands-build-contexts:/home/claude/openhands-build-contexts:rw \
  -p 0.0.0.0:3000:3000 \
  --add-host host.docker.internal:host-gateway \
  ${POCKETHANDS_IMAGE}
DROPIN

systemctl --user daemon-reload
echo "Drop-in active. systemctl --user cat openhands-app | tail -50:"
systemctl --user cat openhands-app | tail -50
EOF
```

**Acceptance**: `systemctl --user cat openhands-app` shows BOTH the main unit AND the drop-in, with the new `-e` flags listed.

### T-DV-P4D — Pre-restart sanity sweep

Before flipping to v22, validate that:
 1. Both env files parse (no unterminated quotes).
 2. The new image exists.
 3. The Sentinel core network membership exists.

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    set -e
    # 1. Env file parses
    bash -n /home/claude/openhands-app.env || { echo OH_ENV_BAD; exit 1; }
    bash -n /home/claude/gitlab_oauth.env || { echo GITLAB_ENV_BAD; exit 1; }
    # 2. Image exists
    docker image inspect pockethands-openhands:e3d9abf-patches-v22 >/dev/null || { echo IMG_MISSING; exit 1; }
    # 3. Sentinel core network ok
    docker network inspect oh-mcp --format '\''{{range .Containers}}{{.Name}} {{end}}'\'' | grep -q oh-mcp-sentinel-core || { echo CORE_NOT_ON_NETWORK; exit 1; }
    echo PRE-RESTART-OK
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: output ends with `PRE-RESTART-OK`.

---

## §7 — Phase 5: Restart `openhands-app` (1 iter, MEDIUM risk)

### T-DV-P5A — `systemctl --user restart openhands-app` + verify

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    set -e
    echo \"=== Before restart ===\"
    docker ps --format \"{{.Names}}\t{{.Image}}\" | grep openhands-app
    systemctl --user restart openhands-app
    echo \"=== Restart issued, waiting 15s for boot ===\"
    sleep 15
    systemctl --user is-active openhands-app
    docker ps --format \"{{.Names}}\t{{.Image}}\" | grep openhands-app
    echo \"=== Last 60 log lines ===\"
    journalctl --user -u openhands-app -n 60 --no-pager | tail -60
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**:
 - `is-active` returns `active`
 - `docker ps` shows `openhands-app` running with image `pockethands-openhands:e3d9abf-patches-v22`
 - Journal tail shows `Uvicorn running on http://0.0.0.0:3000` AND **no Python tracebacks**
 - Key startup lines visible: `Identity aliases store: opened`, `Sentinel sync: DISABLED` (flag is 0), `Per-user reconciler: DISABLED` (flag is 0), `GitLab OAuth: configured`

If the journal shows a traceback or `is-active` returns anything other than `active` → **PROCEED TO T-DV-P5B (rollback)**.

### T-DV-P5B — Rollback path (if T-DV-P5A failed)

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    set -e
    # Restore the env file
    PREV=\$(ls -1t /home/claude/openhands-app.env.bak-pre-v22-* | head -1)
    cp \"\$PREV\" /home/claude/openhands-app.env
    chmod 600 /home/claude/openhands-app.env
    # Disable the v22 drop-in (rename so systemd ignores it)
    mv /home/claude/.config/systemd/user/openhands-app.service.d/v22-env-passthrough.conf{,.disabled} 2>/dev/null || true
    systemctl --user daemon-reload
    systemctl --user restart openhands-app
    sleep 10
    systemctl --user is-active openhands-app
    docker ps --format \"{{.Names}}\t{{.Image}}\" | grep openhands-app
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

If rollback succeeds and container is back on v21 → write a `user_blocking` question to `.ralph/questions/pending/` with the v22 startup traceback verbatim and HALT the deploy. Do NOT re-attempt v22 without human input.

### T-DV-P5C — Public-URL smoke

```bash
curl -sS https://oh.jeltechsolutions.com/api/v1/web-client/config | jq .
```

**Acceptance**: returns HTTP 200 JSON. Body lists at minimum:
 - `available_providers` includes both `"github"` and `"gitlab"`
 - `features` object includes the new flag names (values may be `false`)

If 502 → wait 30 s, retry. If still 502 → roll back per T-DV-P5B.

---

## §8 — Phase 6: Dark-flag server-side smoke (4 iters, LOW risk)

> All flags are OFF. Goal: prove nothing that worked before regressed AND prove the new code paths exist but stay dormant.

### T-DV-P6A — Sign-in still works (Joseph's existing account)

Cannot fully automate (OAuth needs a browser), but Ralph can verify the endpoint shape:

```bash
# Login redirect endpoint should still 302 to GitHub
curl -sSI "https://oh.jeltechsolutions.com/auth/github/login?redirect=oh%3A%2F%2Fauth%2Fcallback" \
  | head -5
# Expect: HTTP/2 302 + location: https://github.com/login/oauth/authorize?...

# NEW endpoint for GitLab login (PRD #7)
curl -sSI "https://oh.jeltechsolutions.com/auth/gitlab/login?redirect=oh%3A%2F%2Fauth%2Fcallback" \
  | head -5
# Expect: HTTP/2 302 + location: https://gitlab.com/oauth/authorize?...
```

**Acceptance**: both return HTTP/2 302 with provider-specific `location:` headers. If GitLab login returns 503 → `GITLAB_OAUTH_*` vars didn't propagate; verify `docker inspect openhands-app --format '{{range .Config.Env}}{{println .}}{{end}}' | grep GITLAB_` shows them set.

### T-DV-P6B — MCP catalog admin field stripping (PRD #1)

Confirm non-admin callers do NOT see internal fields:

```bash
# Need a JWT. Use the in-container test-user mint endpoint if available, else
# skip this and DEFER to Joseph's manual smoke.
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    docker exec openhands-app curl -fsS http://127.0.0.1:3000/api/v1/admin/mcp-catalog 2>&1 | head -5
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
# 401 expected without JWT — this just proves the route exists.
```

**Acceptance**: 401 (route exists, gating works). DEFER full admin-vs-user field check to Joseph (needs 2 JWTs).

### T-DV-P6C — Sentinel sync admin route exists but no-ops (PRD #6, flag still off)

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    docker exec openhands-app curl -fsS http://127.0.0.1:3000/api/v1/admin/sentinel-sync/status 2>&1 | head -3
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: 401 (route exists). The endpoint will return `{"counts":{}, "feature_flag":"disabled"}` once Joseph hits it with an admin JWT — that's Phase 8.

### T-DV-P6D — No new tracebacks in 5 minutes of idle

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sleep 60   # let v22 settle
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    journalctl --user -u openhands-app --since \"5 minutes ago\" --no-pager | grep -iE \"traceback|error|exception\" | head -20
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: empty output (no tracebacks). Log lines matching "error" that are clearly benign (e.g. `error_handler installed`) don't count — Ralph should grep `^.+ERROR ` or `^Traceback` specifically.

---

## §9 — Phase 7: Flip feature flags one at a time (6 iters, MEDIUM risk)

> Flip ONE flag, restart, smoke that one feature. NEVER all at once. Each iter ends with a small dedicated commit + smoke result.

### T-DV-P7A — Flip `OH_PER_USER_RECONCILER_ENABLED=1`

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    sed -i \"s/^OH_PER_USER_RECONCILER_ENABLED=.*/OH_PER_USER_RECONCILER_ENABLED=1/\" /home/claude/openhands-app.env
    systemctl --user restart openhands-app
    sleep 15
    journalctl --user -u openhands-app -n 50 --no-pager | grep -i reconciler
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: log shows `Per-user reconciler: ENABLED (60s tick)` and a follow-up `Reconciler tick 1: 0 users processed (empty opt-in queue)` within 60s.

### T-DV-P7B — Reconciler smoke (single-user, single-tick)

Wait 90s, then inspect. The reconciler should have processed 0 users (Joseph hasn't opted in to anything new yet).

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sleep 90
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    journalctl --user -u openhands-app --since \"2 minutes ago\" --no-pager | grep -iE \"reconciler|tick\" | tail -10
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: ≥2 `Reconciler tick` lines visible, no errors.

### T-DV-P7C — Flip `KPOCKETHANDS_SENTINEL_SYNC_ENABLED=1`

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    sed -i \"s/^KPOCKETHANDS_SENTINEL_SYNC_ENABLED=.*/KPOCKETHANDS_SENTINEL_SYNC_ENABLED=1/\" /home/claude/openhands-app.env
    systemctl --user restart openhands-app
    sleep 15
    journalctl --user -u openhands-app -n 50 --no-pager | grep -i sentinel
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: log shows `Sentinel sync: ENABLED` AND `Sentinel JWT signer loaded (RS256)` AND `Sentinel base URL: http://oh-mcp-sentinel-core:7777`.

### T-DV-P7D — Sentinel sync wire-test (server → core auth)

The OH server should be able to mint a JWT and the core should verify it. The cleanest way to prove this WITHOUT user interaction is a synthetic in-container call.

> **2026-05-29 correction (verified live).** The original sketch here had two
> wrong assumptions: (1) the mint function is `mint_sentinel_jwt`, NOT
> `mint_for_user` (which does not exist); and (2) the mode-1 core exposes NO
> `/v1/me/whoami` route — the authenticated, tenant-scoped endpoints are
> `GET /v1/me/providers` and `GET /v1/me/settings` (see
> `apps/core/src/http/routes/me.ts` in the Sentinel repo). A `200` on either
> (vs `401` unauthenticated) is the real proof of server→core JWT auth. Inject
> the canonical PEM via base64 to dodge nested-quote breakage:

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
read -r -d '' PY <<'PYEOF'
import urllib.request, urllib.error
from openhands.server.sentinel_sync.jwt import mint_sentinel_jwt
with open("/tmp/pk.pem") as f:
    pem = f.read()
tok = mint_sentinel_jwt("github:42229769", "joseph-lewis", private_key_pem=pem)
print("MINT_OK length=%d" % len(tok))
def call(path, tok=None):
    h = {"Authorization": "Bearer " + tok} if tok else {}
    req = urllib.request.Request("http://oh-mcp-sentinel-core:7777" + path, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=6) as r:
            return r.status, r.read().decode()[:200]
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:200]
print("AUTHED /v1/me/providers ->", call("/v1/me/providers", tok))
print("NOAUTH /v1/me/providers ->", call("/v1/me/providers"))
PYEOF
PYB64="$(printf '%s' "$PY" | base64 | tr -d '\n')"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  "wsl -d Ubuntu-24.04 --user claude -- bash -lc \"PEMB64=\\\$(base64 -w0 /home/claude/.openhands/sentinel_jwt_private.pem); docker exec -e PEMB64=\\\$PEMB64 -e PYB64=${PYB64} openhands-app sh -c 'echo \\\$PEMB64 | base64 -d > /tmp/pk.pem; echo \\\$PYB64 | base64 -d | python -; rm -f /tmp/pk.pem'\"" \
  2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: prints `MINT_OK length=...`, then `AUTHED /v1/me/providers -> (200, '[]')` and `NOAUTH /v1/me/providers -> (401, ...)`. A `200` on the authed call proves the key pairing + tenant scoping; the `401` proves auth is enforced. If the authed call returns 401, the public key didn't match the private key — check `openssl rsa -in private.pem -pubout` matches the public key shipped in Phase 3.C.

> **2026-05-29 deploy blocker fixed (reconciler reaping).** The shared core
> was being deleted on every per-user-reconciler tick: the reconciler's
> cold-boot scan (`per_user_category_c_actions.inspect_existing_state`)
> back-parses any `oh-mcp-sentinel-<x>` container as the per-user Sentinel shim
> for `user_safe_id=<x>` and removes it when no such user is desired — so a
> container literally named `oh-mcp-sentinel-core` was read as user `core` and
> reaped. Fix: the shared core's `compose.yml` now names the container
> `oh-sentinel-core` and exposes the canonical `oh-mcp-sentinel-core` DNS name
> via an `oh-mcp` network alias, so nothing dialing the core changes. Verified:
> container survives reconciler ticks (`no_actions`) and P7D passes.

### T-DV-P7E — Flip `POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER=1`

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    sed -i \"s/^POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER=.*/POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER=1/\" /home/claude/openhands-app.env
    systemctl --user restart openhands-app
    sleep 10
    curl -fsS https://oh.jeltechsolutions.com/api/v1/web-client/config | jq '.features.sentinel_review_profile_picker'
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: returns `true`. The Flutter app will now render the Sentinel review picker tile on next open.

### T-DV-P7F — Idle stability check (5 minutes after all flags on)

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sleep 300
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    echo \"=== container status ===\"
    docker ps --format \"{{.Names}}\t{{.Status}}\" | grep -E \"openhands-app|sentinel-core\"
    echo \"=== last 100 OH log lines (filtered for errors) ===\"
    journalctl --user -u openhands-app --since \"5 minutes ago\" --no-pager | grep -E \"ERROR|Traceback|Exception\" | head -20 || echo \"(no errors)\"
    echo \"=== last 50 Sentinel core lines (filtered for errors) ===\"
    docker logs oh-mcp-sentinel-core --since 5m 2>&1 | grep -iE \"error|exception\" | head -20 || echo \"(no errors)\"
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: containers running, no error/traceback output.

---

## §10 — Phase 8: Multi-tenant Sentinel single-user smoke (3 iters, LOW risk)

> Full multi-user smoke is DEFERRED to Joseph (rule 3 — only 1 GitHub allowlist entry). What Ralph CAN do: prove Joseph's path end-to-end works.

### T-DV-P8A — Joseph's user dir has the right shape

```bash
PASS="$(cat ~/.config/openhandapp/wsl_password)"
sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    ls -la /home/claude/.openhands/users/github:42229769/ 2>&1 | head -20
    test -f /home/claude/.openhands/identity_aliases.json && echo \"alias file exists (size=\$(stat -c%s /home/claude/.openhands/identity_aliases.json))\" || echo \"alias file MISSING — first sign-in will create\"
  "' 2>&1 | grep -vE "WARNING.*post-quantum|store now|server may need|See https://openssh"
```

**Acceptance**: user dir exists with `settings.json` + `secrets.json` (legacy); alias file existence is informational only.

### T-DV-P8B — Document the Joseph-side manual smoke checklist

Write a `[DEFERRED — Joseph runs E2E]` script. Do NOT halt on this; Ralph just writes the checklist and moves on.

Create `docs/test-reports/2026-05-28-wsl-deploy-v22-joseph-smoke-script.md` with the following template:

```markdown
# 2026-05-28 — WSL deploy v22 — Joseph manual E2E smoke checklist

Run AFTER Ralph closes this PRD; reads like a checklist.

## 1. App-side sanity (5 min)
- [ ] Open PocketHands on phone. Server URL: `https://oh.jeltechsolutions.com`.
- [ ] Sign in via GitHub → JWT minted → land on Home (or onboarding if cleared).
- [ ] Settings → Linked Providers → confirm GitHub row shows "Primary".
- [ ] Settings → Linked Providers → tap "Link GitLab" → complete OAuth → GitLab row appears.
- [ ] Sign out → choose **Sign in with GitLab** at onboarding → land back in the SAME account (proves identity alias works).

## 2. LLM Profiles (5 min, PRD #4 + PRD #5 + PRD #6)
- [ ] Settings → LLM Profiles → see provider tiles for Anthropic/OpenAI/Google/OpenRouter/Other.
- [ ] Add an OpenAI profile with a valid key → models auto-discover.
- [ ] Set as active profile.
- [ ] Tap "Default Ralph Wiggums Loop Model" tile → select active profile.
- [ ] Tap "Default Sentinel Review Model" tile → select active profile.
- [ ] Watch the Sentinel Sync Chip go 🟢 within ~5s.

## 3. Sentinel review end-to-end (10 min, PRD #6)
- [ ] In a chat, ask Ralph to make any small code change.
- [ ] After the change, ask Ralph to "have Sentinel review this".
- [ ] Sentinel run completes; review uses YOUR selected model (verify in Sentinel's web UI if accessible).

## 4. MCP per-user reconciler (5 min, PRD #1)
- [ ] Settings → My MCP servers → opt in to (e.g.) Marionette.
- [ ] Wait ≤60s → on WSL: `docker ps | grep oh-mcp-marionette-` → see a container named `oh-mcp-marionette-<your-safe-id>`.
- [ ] Opt out → container is removed (hard-delete, per category-C policy).

## 5. Multi-user gate (REQUIRES 2nd account — deferred)
- [ ] Add 2nd allowlisted GitHub login: `OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis,<2nd>` + restart.
- [ ] Sign in 2nd account on a different device.
- [ ] Verify both users see ONLY their own chats / settings / MCPs (T-D2 pattern).
- [ ] When green, narrow back to single login OR keep open per your call.
```

**Acceptance**: file exists and has all 5 sections. Commit and move on.

### T-DV-P8C — Append v22 entries to `docs/follow_ups.md`

```markdown
### 2026-05-28 — WSL deploy v22 follow-ups (post-deploy)

- [ ] **Rotate `GITHUB_OAUTH_CLIENT_SECRET`** — leaked during a Cursor session inventory probe (Claude's mistake — should have filtered `cut -d= -f1`). Regenerate at https://github.com/settings/applications → paste into `/home/claude/openhands-app.env` → `systemctl --user restart openhands-app`.
- [ ] **Rotate `OPENHANDS_JWT_SECRET`** — leaked same incident. `openssl rand -hex 64` → paste → restart. All users re-sign-in.
- [ ] **Run T-DV-P8B checklist** at `docs/test-reports/2026-05-28-wsl-deploy-v22-joseph-smoke-script.md`.
- [ ] **Build + install Flutter release-APK** — `cd pockethands && flutter build apk --release --split-per-abi`. Bump `version: 0.x.y+(N+1)` in `pubspec.yaml` first.
- [ ] **Multi-user gate T-D2** (per `POCKETHANDS_REMAINING_WORK_PLAN.md`) — requires 2 accounts; pair with the §5 multi-user step in T-DV-P8B.
- [ ] **Anthropic Console OAuth client registration** — when ready, register at https://console.anthropic.com, set `kAnthropicConsoleOauthEnabled=true` in the Flutter source, rebuild APK.
```

**Acceptance**: file appended; lines tagged with the v22 date.

---

## §11 — Phase 9: DoD & wrap (1 iter, LOW risk)

### T-DV-P9 — Write `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28_DONE.md`

Follow the `POCKETHANDS_NAV_OVERHAUL_DONE.md` template:

```markdown
# POCKETHANDS_WSL_DEPLOY_2026-05-28 — Definition of Done

> **PRD:** `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28.md`
> **Branch:** `ralph/<your-ts>`
> **Closed:** 2026-05-<day>
> **Result:** All 9 phases shipped. Server live at v22.

## Image
- Built: `pockethands-openhands:e3d9abf-patches-v22` (~2.2 GB)
- Replaces: `pockethands-openhands:e3d9abf-patches-v21`

## Containers deployed
- `openhands-app` on v22
- `oh-mcp-sentinel-core` (NEW, mode-1 multi-tenant)

## Env vars added
- `OH_PER_USER_RECONCILER_ENABLED=1`
- `KPOCKETHANDS_SENTINEL_SYNC_ENABLED=1`
- `POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER=1`
- `SENTINEL_BASE_URL=http://oh-mcp-sentinel-core:7777`
- `OPENHANDS_SENTINEL_JWT_PRIVATE_KEY=<RS256 PEM>`
- GitLab OAuth vars loaded via `/home/claude/gitlab_oauth.env` drop-in

## Smoke results (single-user)
- Sign-in (GitHub): ✅
- Sign-in (GitLab): ✅
- Linked Providers (both): ✅
- LLM Profiles tiles: ✅
- Sentinel sync wire-test: ✅
- Per-user reconciler tick: ✅

## Deferred to Joseph (multi-user gates)
- T-DV-P8B checklist
- T-D2 multi-user isolation
- Secret rotation

## Rollback path
- Recipe in T-DV-P5B (restore env from `.bak-pre-v22-*`, disable drop-in, restart). Tested in dry-run during Phase 4.
```

**Acceptance**: file exists and references the actual commit SHAs from each phase.

---

## §12 — Acceptance Criteria (closing gate for the PRD)

This PRD is DONE when ALL of these are true:

1. **AC-1**: `pockethands-openhands:e3d9abf-patches-v22` image exists in `docker images` on WSL.
2. **AC-2**: `openhands-app` container is running on that image for ≥10 minutes with no restart loop.
3. **AC-3**: `oh-mcp-sentinel-core` is running and reports `(healthy)` for ≥10 minutes.
4. **AC-4**: `curl https://oh.jeltechsolutions.com/api/v1/web-client/config` returns 200 with `available_providers` listing both `github` AND `gitlab`.
5. **AC-5**: GitHub sign-in still mints a JWT with `sub=github:<id>` (no regression on existing users).
6. **AC-6**: `/auth/gitlab/login` returns a 302 to `gitlab.com/oauth/authorize` (new path live).
7. **AC-7**: All 3 server-side feature flags are ON in `/home/claude/openhands-app.env`.
8. **AC-8**: Sentinel sync wire-test (T-DV-P7D) prints `core /whoami: status=200`.
9. **AC-9**: Per-user reconciler logs ≥2 ticks visible in journal.
10. **AC-10**: `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28_DONE.md` exists and references every phase's commit SHA.
11. **AC-11**: `docs/test-reports/2026-05-28-wsl-deploy-v22-joseph-smoke-script.md` exists with Joseph's manual checklist.
12. **AC-12**: `docs/follow_ups.md` has the v22 post-deploy entries.

## §13 — Failure modes & escalations

| Symptom | Likely cause | Recovery |
|---|---|---|
| `docker build` fails on COPY | Rsync was incomplete | Re-run T-DV-P1B with `-v`; verify file count post-rsync |
| Container starts but `is-active` shows `failed` within seconds | Env file syntax error | Restore from `.bak-pre-v22-*` via T-DV-P5B |
| `journalctl` shows `ImportError: No module named 'openhands.server.sentinel_sync'` | Dockerfile.v22 missing `COPY` for that subsystem | Add the missing COPY block, rebuild, re-restart |
| Sentinel core health = 503 | Public key didn't load (wrong escaping) | Verify `docker exec oh-mcp-sentinel-core env | grep SENTINEL_JWT_PUBLIC_KEY` shows the literal multi-line PEM with `\n` escapes, NOT actual newlines |
| Sentinel sync wire-test returns 401 from core | Private/public key mismatch | `openssl rsa -in private.pem -pubout` MUST equal the pubkey on Sentinel side; re-derive + re-push if not |
| GitLab login 503 `gitlab_oauth_not_configured` | `gitlab_oauth.env` not loaded | `docker exec openhands-app env | grep GITLAB_` — if empty, the drop-in didn't take; `systemctl --user daemon-reload && restart` |
| Public URL 502 for >60s after restart | Container booting OR network issue | `docker logs openhands-app --since 1m`; if booting, wait; if stuck, restart |
| Reconciler runs but never picks up Joseph's opt-ins | `/home/claude/.openhands` not bind-mounted | Verify `docker inspect openhands-app --format '{{range .Mounts}}{{.Source}} -> {{.Destination}} {{end}}'` includes `/home/claude/.openhands -> /.openhands` |

## §14 — Standing E2E policy (re-stated, per `.ralph/guardrails.md`)

Ralph: this PRD is **mostly automatable**. The ONLY tasks here that should ever raise `user_blocking` are:
 - SSH/sshpass auth failures (= Tailscale or password file changed)
 - Container build/runtime failures that resist 2 retries
 - Smoke tests that prove the deploy is broken AND rollback also fails

Everything else — including multi-user smoke, APK rebuild, secret rotation, Anthropic OAuth setup — gets `[DEFERRED — Joseph runs E2E]` plus a one-line entry appended to `docs/test-reports/2026-05-28-wsl-deploy-v22-joseph-smoke-script.md`. Do NOT halt for any test you cannot run yourself.

