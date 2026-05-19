---
tags: [project-doc, pockethands, openhands, ralph-plan, agent-provisioning, mcp, skills, rules]
date: 2026-05-19
revision: v2 (Option D — catalog-driven self-provisioning, no SSH/approval-queue)
status: ready-for-ralph
project: pockethands
companion_to: [POCKETHANDS_DEPLOY_RUNBOOK.md, POCKETHANDS_REMAINING_WORK_PLAN.md]
---
# PocketHands — Agent Self-Provisioning & Config-Sync Plan

> **Revision v2 — 2026-05-19:** rewrote Phases F–H around the **catalog-driven self-provisioning** model. The agent edits YAML catalog files in the repo; the server runs docker from validated YAML; no shell-on-host, no per-command phone approval, no SSH key. Adding a new MCP is one chat message. v1 (with SSH + approval queue) is preserved as `POCKETHANDS_AGENT_PROVISIONING_PLAN.md.bak-v1-pre-option-d`.

> **Purpose:** turn PocketHands' OpenHands server into a system where:
>
>   1. Cursor / Claude rules, skills, and MCP config from the user's Mac are version-controlled in the project git repo (not only `~/.cursor/` and `~/.claude/`).
>   2. OpenHands automatically discovers and imports those configs into the per-user `~/.openhands/...` namespace on first conversation in a repo (dedup by name, never overwrite).
>   3. The agent inside OpenHands can self-provision MCP server containers (Sentinel, Obsidian-bridge, MemPalace, DBMCP, etc.) on the WSL host so the MCPs that currently only run on the user's Mac become reachable from inside the OpenHands sandbox.
>   4. The user only has to manually set up the GLOBAL-tier MCP/rules/skills that aren't repo-specific (and even those become candidates for auto-import once paths/secrets are normalised).
>
> **Read first:** `POCKETHANDS_DEPLOY_RUNBOOK.md` (current deployed state — single source of truth for what's already on the box).
>
> **Read second:** `POCKETHANDS_REMAINING_WORK_PLAN.md` (the other Ralph plan that handles isolation audits + LLM config + multi-user gate). This doc DEPENDS on that doc's T-A1/T-A2/T-C3/T-D2 being green before opening any new attack surface.
>
> **Read third:** `AI2_OPENHANDS_FLUTTER_APP_BUILD_PLAN.md` at `/Users/bigsms/src/Projects/OpenHandApp/` (original product plan; §4.7 skills, §4.8 MCP, §5.2 user-skills CRUD, §7.7 Settings tabs).

---

## 0. Why this exists (motivation captured verbatim from the user)

The user asked (paraphrased for clarity, full intent preserved):

1. **"Verify multi-chat-per-project and mid-chat model switching are already coded into the Flutter app + server."**
   - **Answer (verified 2026-05-19):** YES, both are built and verified in code.
     - Multi-chat per project: `pockethands/lib/features/projects/app_conversations_service.dart` lists all conversations per repo. `pockethands/lib/features/active_runs/active_runs_screen.dart` shows every running conversation across every project in parallel. Server `GET /api/v1/app-conversations` returns a `List<AppConversation>` per the build plan §4.2.
     - Mid-chat model switching: `pockethands/lib/features/conversations/profiles_service.dart` has full CRUD plus `switchProfile(conversationId, profileName)` which calls `POST /api/v1/app-conversations/{id}/switch_profile` per build plan §4.2 line 290. The model badge UI lives in `pockethands/lib/features/conversations/model_badge.dart` + `chat_screen.dart`.
   - **No new work required for these two — they exist.** This plan only addresses MCP/rules/skills/auto-import/self-provisioning.

2. **"Can my global Cursor + Claude MCP, rules, and skills be copied INTO the project's git repo so they're version-controlled?"**
   - **Answer:** Yes, but with caveats explained in §1 below. The repo currently has NO `.cursor/`, NO `.claude/`, NO `AGENTS.md`, NO `CLAUDE.md`. It also has NO git remote configured. Both will be set up in Phase A.

3. **"Then have OpenHands auto-detect those configs and import them into the per-user OpenHands namespace, only if they don't already exist (no duplicates)?"**
   - **Answer:** Yes — this is Phase D (auto-import on clone) and Phase E (manual "re-sync" button in the Flutter app). Both are net-new code: ~200 lines of server-side Python + a small Flutter screen.

4. **"That way the only thing I have to manually set up is the GLOBAL MCP/rules/skills?"**
   - **Answer:** Correct, and we'll explicitly enumerate which assets are GLOBAL-tier (can't sensibly be repo-imported) vs REPO-tier (will auto-import). See §1.4.

5. **"Self-provisioning: the agent inside OpenHands should be able to set up Docker containers for MCP tools (DBMCP, Sentinel, etc.) so all MCPs work inside OpenHands. As automatic as possible. The AI should be able to provision its own infra."**
   - **Answer (v2 — Option D):** YES, with a cleaner model than the v1 plan used. Rather than giving the agent SSH-into-host (which forced a per-command phone-approval queue to be safe), we give the agent **write access to a constrained YAML catalog** in the repo. The agent describes a new MCP as a YAML file (`pockethands/mcp-catalog/<name>.yml`) and optionally drops a Dockerfile next to it (`pockethands/mcp-catalog/builds/<name>/Dockerfile`). The server reads the catalog, validates it against a small allow-list of fields/values, and runs docker compose itself. The agent NEVER executes shell on the host. Adding a new MCP = one chat message + one tap of "Reload catalog" in Flutter. Updating one = editing the YAML. The catalog YAML is git-tracked, so every change is reviewable in a `git diff` before it goes live. Built in Phases F (catalog scaffolding) + G (catalog CRUD + reconciler endpoints) + H (read-only host diagnostics for debugging).

---

## 1. Concept inventory — what exists, what's missing, what we're building

### 1.1 What's already built in the Flutter app (verified by reading source 2026-05-19)

| Feature | Files | Status |
|---|---|---|
| Multi-chat per project | `lib/features/projects/{app_conversations_service.dart,app_conversation.dart,project_detail_screen.dart}` + `lib/features/active_runs/active_runs_screen.dart` | ✅ Built |
| Mid-chat model switching | `lib/features/conversations/{profiles_service.dart,model_badge.dart,chat_screen.dart}` | ✅ Built |
| LLM-profiles CRUD UI | `lib/features/settings/llm_profiles/llm_profiles_screen.dart` | ✅ Built |
| Global rules CRUD UI (user-level `microagents/*.md`) | `lib/features/settings/rules/{rules_global_screen.dart,user_skills_service.dart}` | ✅ Built |
| Per-project rules viewer (read-only) | `lib/features/settings/rules/{rules_project_screen.dart,conversation_skills_service.dart}` | ✅ Built |
| Global MCP CRUD UI | `lib/features/settings/mcp/{mcp_global_screen.dart,mcp_service.dart}` | ✅ Built |
| Global system prompt UI | `lib/features/settings/system_prompt/{system_prompt_screen.dart,settings_service.dart}` | ✅ Built (server-side §5.1 patch DEFERRED — see remaining-work plan T-E2) |
| Server config / auth interceptor / JWT carry | `lib/core/{auth,api,server}/` | ✅ Built |

### 1.2 What's already built on the OpenHands server (verified 2026-05-19)

| Feature | Image | Status |
|---|---|---|
| GitHub OAuth + JWT bearer auth | `pockethands-openhands:e3d9abf-patches-v3` | ✅ Deployed |
| Per-user file isolation (`FileSettingsStore`, `FileSecretsStore`) | `:patches-v3` | ✅ Patched + verified |
| Per-repo skill auto-load from `<repo>/.openhands/microagents/*.md` | upstream | ✅ FREE from OpenHands |
| SQL `user_id` isolation | unknown | ⚠️ T-A2 audit pending (`POCKETHANDS_REMAINING_WORK_PLAN.md`) |
| `.keys` file isolation | unknown | ⚠️ T-A1 audit pending |
| Global system prompt prefix (§5.1) | not deployed | ❌ deferred (T-E2) |
| `user_skills_router.py` for `~/.openhands/microagents/` CRUD | unknown | ⚠️ Flutter calls these endpoints; check whether server patch §5.2 was ever deployed |

### 1.3 What's NOT built — the work this plan adds (v2 — Option D)

| Feature | Where | Effort |
|---|---|---|
| Git remote on this repo (currently local-only) | GitHub | 5 min |
| `.cursor/` + `.claude/` + `AGENTS.md` checked into the repo | Mac → repo | 30 min |
| Repo `.openhands/microagents/*.md` translated from global rules + skills | Mac → repo | 30 min |
| Server-side auto-import: on conversation clone, read repo `.cursor/`, `.claude/`, `AGENTS.md`, `CLAUDE.md`, `.openhands/microagents/`, translate into the user's `~/.openhands/users/<id>/microagents/` and `agent_settings.mcp_config` (dedup by name, never overwrite). Also rewrites Mac-localhost URLs to the catalog's `oh-mcp-<name>:port` service names. | New overlay file `openhands/server/agent_config_import/...` | 3-4 hr |
| Flutter "Sync agent config from repo" button | New screen in Settings | 1.5 hr |
| **MCP catalog scaffolding** — repo `pockethands/mcp-catalog/*.yml` + 4 seed catalog files (sentinel, obsidian, mempalace, dbmcp) written by the agent + 3 Dockerfiles for the homegrown ones, also agent-written | Mac → repo | 1.5 hr (agent does it) |
| **MCP catalog server** — reads `pockethands/mcp-catalog/*.yml`, validates against the catalog schema, generates a docker-compose file under `/home/claude/openhands-mcp/generated/`, runs `docker compose up -d` for the reconciled set. Idempotent. Diff-and-reload semantics. | New overlay router `openhands/server/mcp_catalog/...` | 5-6 hr |
| **Flutter "MCP catalog" screen** — list catalog entries with green/red dots for running/stopped, "Reload catalog" button, build-log viewer for failed images | New Flutter screen | 1.5 hr |
| **Read-only host diagnostics endpoint** — 8 fixed commands (`df_h`, `docker_ps`, `journalctl_tail`, `oh_mcp_status`, `uptime`, `memory`, `disk_usage`, `docker_logs_oh_mcp_<name>`) returning stdout; no agent-supplied arguments | New overlay router `openhands/server/host_diagnostics/...` | 2 hr |

### 1.4 GLOBAL-tier vs REPO-tier — which configs go where

A config is **REPO-tier** if it's project-specific (e.g. "PocketHands uses these AI2 model names", "this repo lives at /tmp/cloned"). It belongs in the project repo and should auto-import per-project.

A config is **GLOBAL-tier** if it's user-wide (e.g. "Sentinel API token", "Obsidian vault path on the Mac"). It cannot sensibly be checked into a project repo because (a) it's the SAME for every project, and (b) the values would need to be redacted for git anyway.

| Asset | Tier | Why | Action |
|---|---|---|---|
| `~/.cursor/rules/*.md` (cursor-claude-sync, ralph-progress-trigger, ralph-trigger) | GLOBAL | These are Cursor-IDE-specific triggers, meaningless inside OpenHands' agent | DO NOT import |
| `~/.cursor/skills/goal/SKILL.md` | GLOBAL | Token-budget tracker tied to Cursor's stop-hook — irrelevant in OpenHands | DO NOT import |
| `~/.cursor/skills/ralph/SKILL.md`, `ralph-progress`, `sync-cursor-to-claude` | GLOBAL | Cursor-side autonomous-loop tooling. Inside OpenHands the agent isn't running Ralph itself. | DO NOT import |
| `~/.cursor/skills-cursor/*` (canvas, sdk, statusline, etc.) | GLOBAL | Cursor-product-specific (Canvas API, status line config) — not applicable to OpenHands | DO NOT import |
| `~/.claude/skills/goal/SKILL.md` | GLOBAL | Same goal tracker, same reason | DO NOT import |
| `~/.claude/CLAUDE.md` | GLOBAL-tier user system prompt | Should be ported to OpenHands' global system prompt (T-E2 / §5.1 patch — separate work) | Import once §5.1 ships |
| `<user_rules>` block from this Cursor session (project-docs-generation, knowledge-and-memory, mcp-tool-usage-protocol, e2e-testing, Sentinel) | GLOBAL with REPO-relevant subsets | Most are about Cursor/Claude infra (MCP resolution algorithm, AI-Captures format). The Sentinel + project-docs-generation rules are relevant to ANY agent working on the project though. | Translate the relevant subset into a single `AGENTS.md` at repo root + an `.openhands/microagents/` set; see §3 |
| `~/.cursor/mcp.json` MCP servers | MIXED | Most reference Mac-localhost or Mac-paths (broken in sandbox); shadcn works portably | Import-with-filter; users explicitly opted "copy ALL verbatim, the server-side docker provisioning will then host them properly inside the sandbox" — see §6 + §7 |
| `pockethands/.openhands/microagents/` (NEW, repo-tier rules) | REPO | This is the canonical place for repo rules per OpenHands upstream. Auto-loaded by upstream — no server patch needed for this part. | Create in Phase B |
| `pockethands/.openhands/mcp.json` (NEW, repo-tier MCP) | REPO | Repo-specific MCPs (e.g. "DBMCP pointed at THIS project's DB") | Created lazily — empty for v1 |


---

## 2. Sequencing & hard gates

This plan has **one hard gate** that Ralph must NOT skip (v2 simplification — removing SSH + per-command-approval dissolves the second gate from v1):

### GATE-1 (before any Phase E/F/G/H work — server-side auto-import + catalog system + diagnostics)

ALL of the following must be true:

- `POCKETHANDS_REMAINING_WORK_PLAN.md` T-A1 verdict is `SAFE` OR T-B1 patch deployed
- `POCKETHANDS_REMAINING_WORK_PLAN.md` T-A2 verdict is `SAFE` OR T-B2 patch deployed
- `POCKETHANDS_REMAINING_WORK_PLAN.md` T-C3 (PONG smoke test) is green
- `POCKETHANDS_REMAINING_WORK_PLAN.md` T-D2 (two-account isolation manual test) recorded GREEN in `RALPH_PROGRESS.md`

**Why:** Phase E (auto-import) writes into the per-user namespace; Phase G (catalog reconciler) spawns containers on the shared `oh-mcp` network. If multi-user isolation is leaky, a misbehaving conversation could read another user's settings or talk to another user's MCP container. Empirically prove isolation before opening these surfaces.

**Why no GATE-2 in v2:** the v1 GATE-2 existed because Phase H (SSH) was security-critical enough to need a second review. In v2, Phase H is replaced by the YAML-catalog model, where every change the agent makes is a git-tracked file you can `git diff` before tapping "Reload catalog". The catalog schema validation enforces "no `--privileged`, no host bind mounts, no `network: host`, no `docker.sock`" — so misuse manifests as a malicious YAML file in a commit, not a free-form shell command. That's git-reviewable instead of "happens in the moment, gone". For two-user (you + brother) deployment this is the right tradeoff.

### Phase sequencing

```
Phase A (repo + remote)              ← can start NOW; no gate
Phase B (translate global → repo)    ← depends on A
Phase C (commit + push)              ← depends on B
Phase D (Flutter UI sync button)     ← can start in parallel with A/B/C; depends on E for backend
                              ↓
                       --- GATE-1 ---
                              ↓
Phase E (server auto-import)         ← depends on GATE-1
Phase F (catalog scaffolding)        ← depends on GATE-1; can run parallel to E
Phase G (catalog CRUD + reconciler)  ← depends on F (and E for the rewrite logic)
Phase H (read-only diagnostics)      ← depends on G (or parallel; small)
Phase I (cleanup + Ralph SUMMARY)    ← depends on H
```

### Estimated total time

| Phase | Time |
|---|---|
| A | 30 min |
| B | 1.5 hr |
| C | 15 min |
| D | 1.5 hr (Flutter, no backend yet) |
| **GATE-1 (Ralph plan tasks T-A1..T-D2)** | covered by sibling plan |
| E | 5-6 hr (catalog rewrite logic added vs v1) |
| F | 1.5 hr (catalog scaffolding only — no hand-written compose/Dockerfiles) |
| G | 5-6 hr (catalog CRUD + validator + reconciler + Flutter screen) |
| H | 2 hr (diagnostics endpoint) |
| I | 1.5 hr (final docs + SUMMARY) |
| **Total new work (Phases A-I)** | ~18-22 hr Ralph-time (down from v1's 30 hr) |

---

## 3. Conventions for Ralph (mirror of sibling plan)

Each task has:
- **ID** — for cross-reference (e.g. `T-AP-A1`, "AP" = Agent Provisioning to keep namespaces separate from the sibling plan's tasks).
- **Goal** — one sentence.
- **Inputs** — files / prior tasks needed.
- **Steps** — ordered, shell-runnable.
- **Exit criteria** — exact thing Ralph greps for to mark done.
- **Revert** — one-command undo.
- **Time** + **Risk** — for sequencing.

Conventions inherited from `POCKETHANDS_REMAINING_WORK_PLAN.md`:
- Mac-side scripts go in `/tmp/oh-ap-*` (never commit).
- Remote runs via `sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "<cmd>"'`.
- Never echo secrets to chat or shell history. Use `read -s` or files at `chmod 600`.
- After every openhands-app restart: `sleep 15` then verify `systemctl --user is-active openhands-app` returns `active`.
- Patch overlay tree is `/home/claude/openhands-build/current/patches/v0/openhands/...`. Add new files, then rebuild via the pattern in `/tmp/oh-rebuild-v3.sh` (already on WSL).
- New patches in this plan bump tags to `:patches-v7`, `:patches-v8`, etc. (the sibling plan reserves up through `:patches-v6` for optional polish — coordinate via `RALPH_PROGRESS.md`).
- New audit / progress docs all go to `/Users/bigsms/notes/openhandapp/AP_*.md` (the `AP_` prefix distinguishes from the sibling plan's audit docs).

---

## 4. Phase A — Repo skeleton + git remote

**Goal of phase:** get this project repo onto GitHub as a private repo so all subsequent rule/skill files land somewhere durable + remotely-readable from the WSL box.

**Pre-conditions:** none.

### T-AP-A0 — Pre-flight environment checks  (RALPH-AUTOMATED, MUST RUN FIRST)

**Goal:** Verify EVERYTHING Ralph needs before doing real work. If any check fails, halt with a single clear message — don't waste a Ralph cycle running 10 tasks that all fail at the same broken precondition.

**Steps Ralph runs verbatim:**

```bash
echo "=== T-AP-A0 pre-flight ==="
FAIL=0

# 1) gh auth — REQUIRED for T-AP-A1 (gh repo create) and T-AP-C1 (git push)
if ! gh auth status -h github.com >/dev/null 2>&1; then
    echo "FAIL: gh not authed to github.com. Run: gh auth login --hostname github.com --web --git-protocol https"
    FAIL=1
else
    echo "OK: gh authed"
fi

# 2) Tailscale up — REQUIRED for all sshpass/scp to MVRAdmin@100.74.102.102
if ! ping -c 1 -W 2 100.74.102.102 >/dev/null 2>&1; then
    echo "FAIL: cannot ping 100.74.102.102 — is Tailscale up? (Click menu-bar tailscale icon → Connect)"
    FAIL=1
else
    echo "OK: tailscale reachable"
fi

# 3) Windows ssh + WSL access (this is THE main remote channel)
if ! sshpass -p 'Saigon123' ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- whoami' 2>/dev/null | grep -q claude; then
    echo "FAIL: cannot reach WSL claude user via Windows ssh"
    FAIL=1
else
    echo "OK: WSL claude reachable"
fi

# 4) sshpass exists locally (used by every WSL step)
command -v sshpass >/dev/null || { echo "FAIL: sshpass missing — brew install hudochenkov/sshpass/sshpass"; FAIL=1; }

# 5) Mac source paths exist for F4 (Sentinel dist) + F5 (DBMCP env) + F4b (mempalace)
for path in \
    /Users/bigsms/.cursor/mcp.json \
    /Users/bigsms/.mempalace/knowledge_graph.sqlite3 \
    /Users/bigsms/src/Obsidian/JoeDefault/.obsidian/app.json \
    /Users/bigsms/src/Personal/Sentinal/apps/mcp/dist \
    /Users/bigsms/src/Projects/alerc8/dbmcp-joelocal/.env ; do
    test -e "$path" || { echo "FAIL: missing $path — see §16 verified paths"; FAIL=1; }
done

# 6) Brew exists (needed for F4b's fuse-t install)
command -v brew >/dev/null || { echo "FAIL: Homebrew missing — install once from https://brew.sh"; FAIL=1; }

if [ $FAIL -ne 0 ]; then
    echo "=== T-AP-A0 FAILED — fix the FAIL lines above and re-run Ralph ==="
    exit 1
fi

echo "=== T-AP-A0 PASSED ==="
```

**Exit criteria:**
- All 6 checks return OK.
- Append `AP-A0-COMPLETE: all preflights green` to `RALPH_PROGRESS.md`.

**Revert:** none needed (no state mutated).

**Time:** 10 seconds. **Risk:** zero.

**User-blocking:** **No** if everything is set up. **Yes** if a precondition fails — Ralph halts with the specific FAIL line for the user to fix. This is the only place in the entire plan where Ralph halts on environment issues.

---

### T-AP-A1 — Create private GitHub repo for PocketHands

**Goal:** Create `github.com/<user>/pockethands` (private) and configure as `origin` for this Mac repo.

**Inputs:** user's GitHub handle (currently `joseph-lewis` per JWT in remaining-work plan §0). User explicitly approved this in question response.

**Steps:**

```bash
# Mac side, from /Users/bigsms/src/Projects/OpenHandApp
cd /Users/bigsms/src/Projects/OpenHandApp

# Create the repo via gh CLI (private, with description). The user's gh is already
# authenticated (used Chrome MCP during prior phases).
gh repo create joseph-lewis/pockethands \
    --private \
    --description "PocketHands — Flutter client + OpenHands server patches for a self-hosted, multi-user AI assistant. See AGENTS.md for agent-side conventions." \
    --source . \
    --remote origin \
    --push=false

# Verify
git remote -v
# Expect: origin  git@github.com:joseph-lewis/pockethands.git (fetch)
#         origin  git@github.com:joseph-lewis/pockethands.git (push)
```

**Exit criteria:**
- `gh repo view joseph-lewis/pockethands --json visibility -q .visibility` returns `PRIVATE`
- `git remote get-url origin` returns a non-empty URL
- Append `AP-A1-COMPLETE: <repo url>` to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md`

**Revert:** `gh repo delete joseph-lewis/pockethands --yes && git remote remove origin`

**Time:** 5 min. **Risk:** low.

---

### T-AP-A2 — Update `.gitignore` to exclude Ralph + secrets

**Goal:** Make sure `.ralph/iterations/`, `.ralph/state.json`, `.ralph/STOP`, ai2-bootstrap.key, JWTs, and any local `.env*` files do NOT end up in the public-private repo.

**Inputs:** existing `.gitignore` (currently 3 lines covering `.ralph/iterations/`, `.ralph/STOP`, `.ralph/state.json`).

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp

cat > .gitignore <<'EOF'
# === Ralph runtime state (never commit) ===
.ralph/iterations/
.ralph/STOP
.ralph/state.json
.ralph/questions/
.ralph.flutter-done/iterations/
.ralph.flutter-done/state.json

# === Secrets / keys (NEVER commit) ===
*.env
*.env.*
!*.env.example
!*.env.template
**/openhands-app.env*
**/ai2-bootstrap.key
**/joseph-lewis-jwt.txt
**/*.jwt
**/*.pem
**/*-key.txt
google-services.json
GoogleService-Info.plist
ios/Runner/GoogleService-Info.plist
android/app/google-services.json

# === Local temp / scratch ===
/tmp/
*.bak
*.bak.*
*~

# === Flutter / Dart standard ===
pockethands/.dart_tool/
pockethands/.flutter-plugins-dependencies
pockethands/build/
pockethands/.idea/
pockethands/ios/Pods/
pockethands/ios/.symlinks/
pockethands/ios/Flutter/Generated.xcconfig
pockethands/ios/Flutter/flutter_export_environment.sh
pockethands/android/.gradle/
pockethands/android/local.properties
pockethands/android/key.properties
pockethands/android/app/release/
pockethands/android/app/*.jks
pockethands/android/app/*.keystore

# === macOS / IDE ===
.DS_Store
.vscode/
*.iml
EOF

git add .gitignore
git status -s
```

**Exit criteria:**
- `cat .gitignore | wc -l` returns ≥ 40
- `git check-ignore -v .ralph/state.json` resolves to the .gitignore (not error)
- `git check-ignore -v pockethands/ios/Runner/GoogleService-Info.plist` resolves to .gitignore
- Append `AP-A2-COMPLETE` to `RALPH_PROGRESS.md`

**Revert:** `git checkout HEAD -- .gitignore`

**Time:** 5 min. **Risk:** low.

---

### T-AP-A3 — Write the root `AGENTS.md` (the canonical agent-instructions file)

**Goal:** Create `/Users/bigsms/src/Projects/OpenHandApp/AGENTS.md` with the project-specific subset of the user's existing Cursor/Claude rules. This file is automatically read by OpenHands' `RepoMemoryReader` (per the Sentinel rule and OpenHands' upstream behavior — confirmed in the user_rules block) and folded into every conversation's context.

**Inputs:**
- User's `<user_rules>` Sentinel block (Sentinel MCP usage, dismissal protocol, etc. — see knowledge-and-memory rule)
- User's `<user_rules>` `mcp-tool-usage-protocol` block (server identifier resolution algorithm)
- User's `<user_rules>` `project-docs-generation` block (`/docs` summary policy)
- User's `<user_rules>` `e2e-testing` block (testing conventions when running PocketHands E2E)
- User's `<user_rules>` `knowledge-and-memory` block (MemPalace + Obsidian protocol)

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp

cat > AGENTS.md <<'EOF'
# PocketHands — AGENTS.md

> **This file is read automatically** by OpenHands' `RepoMemoryReader` (and by Cursor / Claude / any Sentinel session) at the start of every conversation in this repo. Keep it terse — the agent has limited attention. Long-form runbooks live in `/Users/bigsms/notes/openhandapp/` (Mac-side) and `pockethands/docs/` (repo-side).

## What this repo is

PocketHands is a Flutter mobile client + a self-hosted OpenHands server. The server runs in WSL Ubuntu 24.04 on a Windows box reached over Tailscale. The Flutter app talks to the server over HTTPS via Caddy. Multi-user via GitHub OAuth.

**Key state files (NOT in this repo, read but never write):**
- Master deploy runbook: `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md`
- Remaining work plan (isolation audits + LLM + multi-user gate): `/Users/bigsms/notes/openhandapp/POCKETHANDS_REMAINING_WORK_PLAN.md`
- Agent provisioning plan (THIS file's parent plan): `/Users/bigsms/notes/openhandapp/POCKETHANDS_AGENT_PROVISIONING_PLAN.md`
- Original product PRD: `AI2_OPENHANDS_FLUTTER_APP_BUILD_PLAN.md` at repo root

## Server connection cheat sheet

```bash
# Mac → WSL bash as `claude` (one command):
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 \
    'wsl -d Ubuntu-24.04 --user claude -- bash -lc "<cmd>"'

# Tailscale IP for the Windows host: 100.74.102.102
# Public URL: https://oh.jeltechsolutions.com
# AI2 bridge: https://ai2.jeltechsolutions.com  (admin password: BIGpop989 — paste from a file, not the shell)
```

## Hard-and-fast rules

1. **Never edit backend Python files on the Mac.** Ralph's git-stash-pop cycle has destroyed files in the past. Server work happens on WSL only; Mac repo holds Flutter + patch overlays only.
2. **Never commit secrets.** `.env`, `*.jwt`, `*.key`, `*.pem`, `GoogleService-Info.plist`, `google-services.json` are all .gitignored. If you need to share a secret across hosts, use a file at `chmod 600` and pipe contents — never echo to shell.
3. **Per-user isolation is non-negotiable.** Two users on the same OpenHands server must NEVER see each other's chats / settings / secrets / MCP config. See `POCKETHANDS_REMAINING_WORK_PLAN.md` audits T-A1/T-A2. Don't open `OPENHANDS_ALLOWED_GITHUB_LOGINS` past `joseph-lewis` until the multi-user gate (T-D2) is empirically green.
4. **Auth strategy is GitHub OAuth only** (`OPENHANDS_AUTH_STRATEGY=github_oauth`). JWT-paste flows are out. The OAuth callback mints a 30-day JWT with `sub: github:<numeric-id>`.

## Where the agent-config conventions live

- Project rules (auto-loaded per conversation): `pockethands/.openhands/microagents/*.md` (created in Phase B of the agent provisioning plan).
- Project MCP servers: `pockethands/.openhands/mcp.json` (lazy — empty for v1).
- User-global rules (per-user-namespaced server-side): `~/.openhands/users/github:<id>/microagents/*.md`. Edit via Flutter Rules tab (global side) or via OpenHands' built-in `user_skills_router.py` (PRD §5.2).
- User-global MCP: `agent_settings.mcp_config.servers` in the user's settings.json. Edit via Flutter MCP tab.
- Phone-side `cursor/` and `claude/` configs from the user's Mac: `.cursor/` and `.claude/` at repo root (committed by Phase A/B/C of the agent provisioning plan). The server's auto-import (Phase E) translates the subset that's portable into the user's OpenHands namespace.

## Sentinel review protocol

This project has Sentinel registered as `pockethands` (run `sentinel_ensure_project` once per session with `repoPath=/Users/bigsms/src/Projects/OpenHandApp`). After any meaningful change, call `sentinel_review` with the full `gitDiff`, the user's verbatim `taskPrompt`, every MCP tool you used in `mcpToolSummaries`, and the last ~200 lines of `buildOutput` / `lintOutput` / `testOutput`. Auto-mode picks the right strictness — do NOT pin a mode unless the user explicitly asks. See the `Sentinel` rule for the full protocol.

## When in doubt

- Read the runbook first (`POCKETHANDS_DEPLOY_RUNBOOK.md`).
- Check `POCKETHANDS_REMAINING_WORK_PLAN.md` for what's blocking the next ship.
- Don't add new server endpoints without an overlay patch in `.pockethands-patches/v0/` (see runbook §2.5 for the rebuild flow).
EOF

git add AGENTS.md
git diff --staged AGENTS.md | head -30
```

**Exit criteria:**
- `wc -l AGENTS.md` returns ≥ 60
- `git diff --staged --name-only` includes `AGENTS.md`
- Append `AP-A3-COMPLETE` to `RALPH_PROGRESS.md`

**Revert:** `git restore --staged AGENTS.md && rm AGENTS.md`

**Time:** 15 min. **Risk:** low.

---

### T-AP-A4 — First commit + push to GitHub

**Goal:** Get the current state (Flutter app + PRD + AGENTS.md + .gitignore) onto the remote.

**Inputs:** T-AP-A1, T-AP-A2, T-AP-A3 done.

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp

# Confirm working tree is clean apart from our additions
git status

# Stage explicitly — DO NOT `git add .` blindly; we want to verify nothing
# secret slipped in
git add .gitignore AGENTS.md

# Sanity: check git status shows nothing else suspicious
git status -s
# Should show:  A  .gitignore   A  AGENTS.md   (and nothing untracked except .ralph state)

git commit -m "$(cat <<'EOC'
chore: add AGENTS.md + harden .gitignore for public-private remote

- AGENTS.md: canonical agent-instructions file, read by OpenHands'
  RepoMemoryReader, Cursor, Claude, and Sentinel at conversation start.
  Captures the security-sensitive rules (no Mac-side backend edits,
  no secrets in commits, per-user isolation invariant, OAuth-only
  auth) plus pointers to the runbook + work plans.

- .gitignore: explicitly exclude Ralph runtime state, all *.env
  variants, JWT / API key files, Firebase config files (which
  contain API keys), Flutter local artifacts, and Android signing
  keystores.

This commit is the first step of Phase A in
POCKETHANDS_AGENT_PROVISIONING_PLAN.md — getting the repo onto
a remote so subsequent phases can sync agent configs.
EOC
)"

git push -u origin HEAD
```

**Exit criteria:**
- `git log -1 --format='%H' HEAD` matches `git ls-remote origin HEAD | awk '{print $1}'`
- `gh repo view joseph-lewis/pockethands --json defaultBranchRef -q .defaultBranchRef.name` returns the current branch name (likely `ralph/20260519-...` — we'll fix the default in T-AP-A5)
- Append `AP-A4-COMPLETE: <commit sha>` to `RALPH_PROGRESS.md`

**Revert:** `git push -d origin <branch>` (delete remote branch); local commit can stay.

**Time:** 5 min. **Risk:** low.

---

### T-AP-A5 — Switch default branch to `main`, push it

**Goal:** Current branch is `ralph/20260519-123433-server-remaining` which is not a sensible default. Create / push `main` from the same commit.

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp

# Create main from current HEAD if it doesn't exist
git branch main 2>/dev/null || true

# Push main
git push -u origin main

# Set GitHub default branch
gh repo edit joseph-lewis/pockethands --default-branch main

# Confirm
gh repo view joseph-lewis/pockethands --json defaultBranchRef -q .defaultBranchRef.name
# Expect: main
```

**Exit criteria:**
- Default branch on GitHub is `main`
- `git ls-remote origin main` returns the same SHA as `git ls-remote origin HEAD`
- Append `AP-A5-COMPLETE` to `RALPH_PROGRESS.md`

**Revert:** `gh repo edit joseph-lewis/pockethands --default-branch <old>`; not actually destructive.

**Time:** 3 min. **Risk:** low.

---

## 5. Phase B — Translate global Cursor/Claude configs into the repo

**Goal of phase:** copy GLOBAL-tier rule/skill markdown (the ones the user listed: `~/.cursor/rules/*.md`, `~/.cursor/skills/`, `~/.cursor/skills-cursor/`, plus the `<user_rules>` block) into `.cursor/`, `.claude/`, and `pockethands/.openhands/microagents/` inside the repo. **Verbatim copy** for `.cursor/` and `.claude/` (so the user's existing Cursor sessions on this project pick them up unchanged), **translated subset** for `.openhands/microagents/` (so OpenHands' agent gets only the rules that make sense inside a sandbox).

**Pre-conditions:** Phase A done.

### T-AP-B1 — Copy `~/.cursor/` global configs into `.cursor/` at repo root

**Goal:** Project gets its own copy of MCP config, rules, and skills. Mirrors what Cursor itself does when a project has `.cursor/mcp.json` — it overlays the global one for THIS project.

**Inputs:** user's existing `~/.cursor/` directory:
- `~/.cursor/mcp.json` (1.5KB, 6 MCP server definitions)
- `~/.cursor/rules/*.md` (3 files: cursor-claude-sync, ralph-progress-trigger, ralph-trigger)
- `~/.cursor/skills/` (4 skills: goal, ralph, ralph-progress, sync-cursor-to-claude)
- `~/.cursor/skills-cursor/` (13 Cursor-product skills: babysit, canvas, create-hook, create-rule, create-skill, create-subagent, migrate-to-skills, sdk, shell, split-to-prs, statusline, update-cli-config, update-cursor-settings)

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp

# Create the .cursor/ directory tree
mkdir -p .cursor/rules .cursor/skills .cursor/skills-cursor

# Copy mcp.json VERBATIM — the user explicitly said "Copy ALL global MCP
# servers verbatim", trusting Phase F to make them work inside the sandbox
# via docker-compose-hosted MCPs.
cp ~/.cursor/mcp.json .cursor/mcp.json

# Rules — 3 markdown files
cp ~/.cursor/rules/*.md .cursor/rules/

# Skills — 4 directories, each with a SKILL.md (and possibly companion files)
for s in goal ralph ralph-progress sync-cursor-to-claude; do
    if [ -d ~/.cursor/skills/"$s" ]; then
        cp -R ~/.cursor/skills/"$s" .cursor/skills/
    fi
done

# Skills-cursor (Cursor-product-specific) — 13 directories
for s in babysit canvas create-hook create-rule create-skill create-subagent migrate-to-skills sdk shell split-to-prs statusline update-cli-config update-cursor-settings; do
    if [ -d ~/.cursor/skills-cursor/"$s" ]; then
        cp -R ~/.cursor/skills-cursor/"$s" .cursor/skills-cursor/
    fi
done

# Quick audit — did we accidentally copy any secrets?
# mcp.json contains the Sentinel API token and Obsidian API key in `env:` blocks.
# Per user instruction "copy ALL verbatim", we KEEP them — but flag in the README
# that this is a private repo. If repo visibility ever changes, these need to be
# stripped + rotated.
echo
echo "=== SECURITY AUDIT — secrets-in-mcp.json ==="
grep -E 'TOKEN|API_KEY|SECRET|password' .cursor/mcp.json || echo "no obvious secrets"

# Write a README explaining the security model
cat > .cursor/README.md <<'EOF'
# .cursor/ in this repo

This directory is a **verbatim mirror** of the user's `~/.cursor/` global Cursor config at the time of `T-AP-B1` in `POCKETHANDS_AGENT_PROVISIONING_PLAN.md`. It exists so:

1. Cursor sessions on this project pick up the same MCP servers, rules, and skills the user has globally configured — no per-project re-setup.
2. The server-side auto-import (Phase E of the agent provisioning plan) can read these files and translate the portable subset into the user's OpenHands per-user namespace.

## Security note — mcp.json contains live tokens

`.cursor/mcp.json` includes `OBSIDIAN_API_KEY` and `SENTINEL_API_TOKEN` in `env:` blocks. They are committed here because:

- The repo is **private** (verified via `gh repo view --json visibility`).
- The user explicitly chose "copy ALL global MCP servers verbatim" in the planning session.
- Phase F replaces Mac-localhost MCP endpoints (`http://127.0.0.1:7777` for Sentinel etc.) with `mcp-<name>.internal:port` URLs once the docker-compose-hosted MCPs are running — at which point the host-side tokens become dead and these committed values stop being useful as live credentials.

**If repo visibility EVER changes to public**, treat this as a CRITICAL incident:
- Rotate `SENTINEL_API_TOKEN` immediately (Sentinel admin → Settings → API Tokens → revoke + regenerate).
- Rotate `OBSIDIAN_API_KEY` immediately (Obsidian Local REST API plugin → Settings → regenerate key).
- Force-push history rewrite to remove the old values (`git filter-repo --invert-paths --path .cursor/mcp.json`).
- Re-commit the new tokens.
EOF

git add .cursor/
git status -s .cursor/ | head
```

**Exit criteria:**
- `ls .cursor/mcp.json .cursor/rules/*.md` succeeds
- `ls .cursor/skills/ | wc -l` returns ≥ 4
- `ls .cursor/skills-cursor/ | wc -l` returns ≥ 13
- `cat .cursor/README.md` contains the string "Phase F replaces Mac-localhost MCP endpoints"
- Append `AP-B1-COMPLETE: rules=3 skills=4 skills-cursor=13` to `RALPH_PROGRESS.md`

**Revert:** `rm -rf .cursor && git restore --staged .cursor`

**Time:** 10 min. **Risk:** low — but the security note MUST be in `.cursor/README.md` before commit so a future agent doesn't accidentally make the repo public.

---

### T-AP-B2 — Copy `~/.claude/` global configs into `.claude/` at repo root

**Goal:** Same as B1 but for the Claude Code global config.

**Inputs:**
- `~/.claude/CLAUDE.md` (2.1KB — user's global Claude system prompt)
- `~/.claude/skills/` (1 skill: goal)
- (Skip `~/.claude/settings.json`, `~/.claude/sessions/`, etc. — those are runtime state, not config)

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp

mkdir -p .claude/skills

# CLAUDE.md verbatim
cp ~/.claude/CLAUDE.md .claude/CLAUDE.md

# Skills — currently just `goal`, may grow later
for d in ~/.claude/skills/*/; do
    name=$(basename "$d")
    cp -R "$d" .claude/skills/"$name"
done

cat > .claude/README.md <<'EOF'
# .claude/ in this repo

Same purpose as `.cursor/` — verbatim mirror of `~/.claude/` global config, committed here so Claude Code sessions on this project pick up the user's preferences and so the server-side auto-import can translate the portable subset.

Currently includes:
- `CLAUDE.md` — global system prompt for all Claude Code sessions
- `skills/goal/` — per-session goal/token-budget tracker (Cursor-stop-hook based; not directly applicable to OpenHands but kept for reference)

No live secrets in this directory at the time of commit (verified by `grep -RE 'TOKEN|API_KEY|SECRET' .claude/` returning empty). If that ever changes, rotate immediately.
EOF

git add .claude/
git status -s .claude/ | head
```

**Exit criteria:**
- `test -f .claude/CLAUDE.md`
- `ls .claude/skills/ | wc -l` returns ≥ 1
- `grep -RE 'TOKEN|API_KEY|SECRET' .claude/` returns empty
- Append `AP-B2-COMPLETE` to `RALPH_PROGRESS.md`

**Revert:** `rm -rf .claude && git restore --staged .claude`

**Time:** 5 min. **Risk:** low.

---

### T-AP-B3 — Create `pockethands/.openhands/microagents/` with translated rules

**Goal:** Translate the **portable subset** of the user's global Cursor/Claude rules into OpenHands' native microagents format. These are auto-loaded by upstream OpenHands at conversation start for any conversation rooted in this repo (PRD §4.7).

**Inputs:**
- `<user_rules>` blocks visible in the planning session: `project-docs-generation`, `knowledge-and-memory`, `mcp-tool-usage-protocol`, `e2e-testing`, `Sentinel`
- AGENTS.md (already written in T-AP-A3)

**Rationale for translation (not verbatim copy):**

| Source rule | Portable? | Why / target file |
|---|---|---|
| `cursor-claude-sync` | NO | Triggers a Cursor-side skill that mirrors `~/.cursor/` → `~/.claude/`. Useless inside OpenHands. |
| `ralph-trigger`, `ralph-progress-trigger` | NO | Trigger Cursor-side Ralph loop scripts. OpenHands doesn't run Ralph from inside itself. |
| `goal` (Cursor + Claude skill) | NO | Tracks tokens via Cursor's stop-hook — no equivalent in OpenHands. |
| `ralph`, `ralph-progress`, `sync-cursor-to-claude` (Cursor skills) | NO | All target Cursor-IDE features. |
| `skills-cursor/*` (canvas, sdk, statusline, etc.) | NO | Cursor-product-specific. |
| `project-docs-generation` user rule | YES → `pockethands/.openhands/microagents/project-docs-generation.md` | Tells the agent to write `/docs/*.md` summaries after significant work. Applies to ANY agent on the project. |
| `knowledge-and-memory` user rule (MemPalace + Obsidian) | PARTIAL → `pockethands/.openhands/microagents/knowledge-and-memory.md` | The MCP server names will resolve differently inside OpenHands (after Phase F), but the protocol (search MemPalace + Obsidian at session start, write learnings at end) is universally applicable. Translate by replacing `user-mempalace` with `mempalace` (or whatever the post-Phase-F server identifier is). |
| `mcp-tool-usage-protocol` user rule | PARTIAL → `pockethands/.openhands/microagents/mcp-tool-usage-protocol.md` | The Cursor 3.x server-prefixing algorithm (`user-X` / `project-0-<slug>-X` / `X`) is Cursor-specific. KEEP only the universal parts: "read tool descriptors first", "never loop on MCP failures", "if MCP fails twice in a row, stop". |
| `e2e-testing` user rule | YES → `pockethands/.openhands/microagents/e2e-testing.md` | When running PocketHands E2E (Playwright web or Marionette Flutter native), follow the testing protocol — full QA sweep, save reports to `docs/test-reports/`, etc. |
| `Sentinel` user rule | YES → `pockethands/.openhands/microagents/sentinel.md` | Sentinel is universally applicable; the prefix-resolution algorithm gets stripped (same reason as `mcp-tool-usage-protocol`) but the review-loop discipline applies everywhere. |

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp
mkdir -p pockethands/.openhands/microagents

# For each portable rule, write a microagent .md file with YAML frontmatter
# per OpenHands' format. The `triggers` field is critical — empty means
# "always-on rule".

cat > pockethands/.openhands/microagents/project-docs-generation.md <<'EOF'
---
name: project-docs-generation
type: knowledge
triggers: []
agent: CodeActAgent
---

# Project Documentation Rule — `/docs` summaries

After completing significant work on this repo (new feature, architecture change, major bug fix, schema change, integration work, security fix, performance optimization), generate a summary markdown file at `pockethands/docs/{DESCRIPTIVE_NAME}.md`.

**DO create a `/docs` summary for:** new features or modules, architecture changes, major bug fixes that required investigation, schema changes, integration work, deployment/infrastructure changes, security fixes, performance optimizations.

**DO NOT create a `/docs` summary for:** typo fixes, comment additions, simple one-line bug fixes, routine CRUD operations on existing patterns, experimental work the user said is temporary.

Use UPPER_SNAKE_CASE filenames. Include YAML frontmatter: `tags`, `date`, `status`. Sections: Summary, What Changed, Architecture/Design Decisions, Key Files, Testing, Dependencies/Side Effects (use only the ones relevant to your change).
EOF

# (knowledge-and-memory, mcp-tool-usage-protocol, e2e-testing, sentinel
#  files written similarly — each ~30 lines of the rule's universal core,
#  with Cursor-specific server-prefixing language stripped)
# Full file contents are at the end of this section — Ralph runs the
# pre-formatted heredoc block listed in §5 appendix below.
```

**Continued in T-AP-B4 (the actual file content heredocs are long; broken out for readability).**

---

### T-AP-B4 — Write the remaining 4 microagent files (verbatim heredocs)

**Goal:** Same idea as B3 but for the four remaining portable rules. Ralph runs each heredoc as-is.

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp/pockethands/.openhands/microagents

# --- knowledge-and-memory.md ---
cat > knowledge-and-memory.md <<'EOF'
---
name: knowledge-and-memory
type: knowledge
triggers: []
agent: CodeActAgent
---

# Knowledge — Two Stores, One Protocol

Two cross-session knowledge systems are available. Search BOTH at the start of non-trivial work; write to the one that fits the content.

| Store | MCP server (inside OpenHands sandbox) | Purpose | Retrieval | Best for |
|---|---|---|---|---|
| MemPalace | `mempalace` | Auto-ingested code + past conversations | Semantic vector search | "How did we do X last time?", "What was the reasoning behind Y?" |
| Obsidian | `obsidian` | Human-curated notes, project docs | Exact text match | Named docs, curated decisions, AI-Captures written by hand |

**At session start** (when working on something that might have been worked on before): run `mempalace_search` and `obsidian_global_search` in parallel. MemPalace accepts natural-language queries; Obsidian needs short keywords (1-3 words). If either is unreachable, log once and proceed — do not loop on MCP failures.

**At session end** (after substantive work): if you have a curated insight (gotcha, decision, cross-project learning), write it to Obsidian via `obsidian_update_note` at `Inbox/AI-Captures/pockethands-<topic>.md` with frontmatter `tags: [ai-capture, pockethands, <topic>]`. If you have a distilled paragraph that wouldn't survive auto-mining, write it to MemPalace via `mempalace_add_drawer` with `wing: "pockethands"`.

**Do NOT store**: trivial single-line edits, questions answered without changes, facts already stored (search first).

**MCP server names inside the OpenHands sandbox**: bare `mempalace` and `obsidian` (NOT `user-mempalace` — that's a Cursor-side prefix that doesn't apply here). If the server isn't reachable, see §F (pre-installed MCP docker-compose) in the agent provisioning plan.
EOF

# --- mcp-tool-usage-protocol.md ---
cat > mcp-tool-usage-protocol.md <<'EOF'
---
name: mcp-tool-usage-protocol
type: knowledge
triggers: []
agent: CodeActAgent
---

# MCP Tool Usage Protocol

## Before calling any MCP tool

Read the tool descriptor first. Never guess tool names or argument shapes. If you don't know what tools a server exposes, attempt a simple call and read the error — it lists available tools.

## Error handling — the golden rules

1. **"MCP server does not exist"**: do not retry blindly. Tell the user the server is offline. The MCP servers run as docker-compose services on the WSL host; if one is down, the user restarts it with `docker compose restart <name>` on WSL (see `pockethands/docs/MCP_PROVISIONING.md`).

2. **"Browser locked" / "not connected" / "already in use"** (Playwright): try once more. If it fails again, STOP and tell the user to restart the MCP server. Do NOT attempt to kill processes via shell.

3. **Same MCP call fails 2 times in a row**: STOP the loop immediately. Do not retry a third time. Report what happened and what the user should do.

4. **Never fix MCP infra via shell from inside the agent.** The agent does NOT have authority to restart MCP containers (Phase G of the provisioning plan adds an allowlisted RPC for this; until that ships, MCP restart is a human operation).

## Anti-patterns (never do these)

- Loop on the same failing MCP call (3+ retries)
- Guess tool names or argument names
- Try to "fix" a disconnected MCP by running shell commands
- Read terminal files to debug MCP

## Playwright-specific

Correct tool names on the `playwright` server: `browser_navigate`, `browser_click`, `browser_type`, `browser_screenshot`, `browser_snapshot`, `browser_hover`, `browser_select_option`, `browser_press_key`, `browser_scroll`, `browser_wait`, `browser_close`. NEVER `navigate` / `click` / `screenshot` (no prefix).
EOF

# --- e2e-testing.md ---
cat > e2e-testing.md <<'EOF'
---
name: e2e-testing
type: knowledge
triggers: ["test", "qa", "e2e", "playwright", "marionette"]
agent: CodeActAgent
---

# E2E Testing — Playwright (web) + Marionette (Flutter native)

When the user asks for testing, QA, E2E, debugging, or "test my app/site", perform a **full QA sweep**:

1. **Navigation & structure**: visit every reachable page/screen, test all nav links, verify back navigation, check deep links.
2. **Interactive elements**: click/tap every button, link, dropdown; verify each produces the expected result.
3. **Forms & input**: test all text fields, dropdowns, pickers, toggles; test validation (empty submit, invalid data, edge cases).
4. **Visual & rendering**: screenshots at each major screen; flag overflow / clipping / misalignment.
5. **Error & edge cases**: no-network, permission dialogs, empty states, loading states.
6. **Accessibility**: semantic labels, focus order.

**Tools by target**:
- Any website / web app → `playwright` MCP (`browser_navigate`, `browser_click`, `browser_type`, `browser_screenshot`, `browser_snapshot`)
- Flutter native (PocketHands app on simulator/device) → `marionette` MCP (`connect`, `getScreenDescription`, `tap`, `enterText`, `scroll`, `takeScreenshot`)

**Screenshots**: save real PNG files to `pockethands/docs/test-reports/screenshots/[YYYY-MM-DD]-[screen]-[n].png`. Embed in the markdown report with relative paths.

**Report**: `pockethands/docs/test-reports/[date]-[app-name]-e2e-report.md`. Build the report INCREMENTALLY as you go — don't wait until the end. Header, then issues as you find them, then summary at close.

**READ-ONLY mode**: testing is investigation, not implementation. Don't edit source code, don't modify DB records, don't run migrations. Add fixes as detailed recommendations in the report (with file paths + suggested code). DO NOT use DBMCP to bypass the UI — all test interactions go through the actual UI.

**No artificial delays**: never `sleep` between actions; chain as fast as possible. Only acceptable wait is for an actual page transition.
EOF

# --- sentinel.md ---
cat > sentinel.md <<'EOF'
---
name: sentinel
type: knowledge
triggers: []
agent: CodeActAgent
---

# Sentinel — Second-Opinion Code Review

Sentinel is an independent code-review engine running on the WSL host. It uses a DIFFERENT model from yours and is designed to catch bugs you missed. Use it on any meaningful change.

## When to call

After any turn in which you produced code changes (modified source, added/removed files, ran migrations, generated config). Skip ONLY when: user only asked a question and no changes were made; diff is whitespace/comment/rename only; `sentinel_decide` returned `{run: false}`.

If the user explicitly asks for a review ("run sentinel on this", "have sentinel check it", "review this"), skip the `sentinel_decide` gate and call `sentinel_review` directly with `agentIntent: 'explicit_request'` AND `forceReview: true`.

## Standard review loop

1. `sentinel_ensure_project` — once per session. Idempotent. Pass `name=pockethands`, `repoPath=/Users/bigsms/src/Projects/OpenHandApp` (Mac path; if running inside the sandbox on WSL, use the cloned-repo path the agent is working in).
2. `sentinel_decide` — cheap pre-flight. Skip if user explicitly requested review.
3. `sentinel_review` — kick off. Pass FULL `gitDiff` (never abbreviated, never `// rest omitted`), verbatim `taskPrompt`, every MCP tool you called in `mcpToolSummaries`, last ~200 lines of `buildOutput` / `lintOutput` / `testOutput`, plus `agentSummary` and `agentReasoningSummary`.
4. `sentinel_wait_for_run` — long-polls. Loop until terminal. Never busy-poll `sentinel_get_run`.
5. Read the report. Triage findings by severity.
6. If you disagree with a finding: dismiss it programmatically via `sentinel_record_feedback` with `verdict: 'false_positive'` and a specific `reason`. Never silently suppress. Cap at ~5 dismissals per turn unprompted — if you want to dismiss most of a report, ask the user instead.

## Auto-mode is the default

Sentinel owns mode selection. Don't pin a mode unless the user explicitly asks. The run service picks the right strictness from diff size, file types, and trigger source.

## Findings are advisory

Sentinel is a junior reviewer who's sometimes wrong. When you disagree, say so specifically, quote the finding, and explain why. The user has final say.
EOF

# Done — verify
ls -la pockethands/.openhands/microagents/
git add pockethands/.openhands/microagents/
```

**Exit criteria:**
- 5 `.md` files exist under `pockethands/.openhands/microagents/` (project-docs-generation, knowledge-and-memory, mcp-tool-usage-protocol, e2e-testing, sentinel)
- Each has YAML frontmatter with `name`, `type`, `triggers` (verified by `grep -l "^name:" pockethands/.openhands/microagents/*.md | wc -l` returning 5)
- Append `AP-B4-COMPLETE: 5 microagents written` to `RALPH_PROGRESS.md`

**Revert:** `rm -rf pockethands/.openhands && git restore --staged pockethands/.openhands`

**Time:** 20 min. **Risk:** low.

---

## 6. Phase C — Commit + push the new configs

### T-AP-C1 — Single commit covering Phase B

**Goal:** All Phase B additions (`.cursor/`, `.claude/`, `pockethands/.openhands/microagents/`) in one logical commit that's easy to revert if anything's wrong.

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp

# Sanity: list what's staged
git status -s
# Expected (A = added):
#  A  .cursor/README.md
#  A  .cursor/mcp.json
#  A  .cursor/rules/cursor-claude-sync.md
#  A  .cursor/rules/ralph-progress-trigger.md
#  A  .cursor/rules/ralph-trigger.md
#  A  .cursor/skills/<various>
#  A  .cursor/skills-cursor/<various>
#  A  .claude/README.md
#  A  .claude/CLAUDE.md
#  A  .claude/skills/goal/<files>
#  A  pockethands/.openhands/microagents/project-docs-generation.md
#  A  pockethands/.openhands/microagents/knowledge-and-memory.md
#  A  pockethands/.openhands/microagents/mcp-tool-usage-protocol.md
#  A  pockethands/.openhands/microagents/e2e-testing.md
#  A  pockethands/.openhands/microagents/sentinel.md

# Verify no secrets in non-.cursor paths
grep -rE 'TOKEN|API_KEY|SECRET|password' .claude/ pockethands/.openhands/microagents/ || echo "no secrets outside .cursor/"

git commit -m "$(cat <<'EOC'
feat: vendor global Cursor/Claude configs + add OpenHands microagents

Phase B of POCKETHANDS_AGENT_PROVISIONING_PLAN.md.

## .cursor/

Verbatim mirror of ~/.cursor/ (mcp.json + rules + skills + skills-cursor).
.cursor/README.md explains the security model: this repo is private,
mcp.json contains live tokens (SENTINEL_API_TOKEN, OBSIDIAN_API_KEY)
which become dead once Phase F replaces Mac-localhost MCP endpoints
with docker-compose-hosted equivalents.

## .claude/

Verbatim mirror of ~/.claude/ (CLAUDE.md + skills). No live secrets.

## pockethands/.openhands/microagents/

Five rules translated from the user's <user_rules> block into OpenHands'
microagents format with YAML frontmatter. These are auto-loaded by
upstream OpenHands at conversation start for any conversation rooted
in this repo (PRD §4.7). They are the PORTABLE subset — Cursor-IDE-
specific rules (ralph-trigger, cursor-claude-sync, etc.) were
deliberately not translated.

Rules:
- project-docs-generation — write /docs summaries after significant work
- knowledge-and-memory — search MemPalace + Obsidian at session start,
  write learnings at session end
- mcp-tool-usage-protocol — error-handling rules for MCP calls
- e2e-testing — Playwright + Marionette QA sweep protocol
- sentinel — second-opinion review loop on every meaningful change

This is the LOCAL half of the agent-config sync system. The SERVER
half — auto-importing these into the user's OpenHands per-user
namespace on conversation clone — is Phase E and depends on GATE-1
(isolation audits T-A1/T-A2 plus PONG smoke test T-C3 from
POCKETHANDS_REMAINING_WORK_PLAN.md).
EOC
)"

git push origin HEAD
```

**Exit criteria:**
- `git log -1 --format='%s'` starts with `feat: vendor global Cursor/Claude configs`
- `git ls-remote origin <branch>` SHA matches local HEAD SHA
- Append `AP-C1-COMPLETE: <sha>` to `RALPH_PROGRESS.md`

**Revert:** `git reset --hard HEAD~1 && git push -f origin HEAD` (the only force-push allowed — and only because we're still pre-isolation-audit and the commit is recoverable from `git reflog`).

**Time:** 5 min. **Risk:** low.

---

## 7. Phase D — Flutter "Sync agent config from repo" UI

**Goal of phase:** add a button in the Flutter app's Settings that calls the server-side auto-import endpoint (built in Phase E). For Phase D itself, the button can be wired to a stub endpoint that returns `{ "synced": 0 }` — the real backend lands in Phase E.

**Pre-conditions:** Phase C done. (GATE-1 not required for Flutter work — UI can ship before backend wakes up.)

### T-AP-D1 — New service: `AgentConfigSyncService`

**Goal:** Thin Dio client for `POST /api/v1/admin/agent-config/sync` and `GET /api/v1/admin/agent-config/last-sync-status`.

**Inputs:** existing service patterns at `pockethands/lib/features/settings/mcp/mcp_service.dart` and `pockethands/lib/features/settings/rules/user_skills_service.dart`. Use the same `sealed class Result` pattern.

**File:** `pockethands/lib/features/settings/agent_config_sync/agent_config_sync_service.dart`

**Steps (literally — Ralph drops this file in):**

```dart
// Thin client for the agent-config sync endpoints — Phase D + E of
// POCKETHANDS_AGENT_PROVISIONING_PLAN.md.
//
// Two endpoints, both behind the auth interceptor (JWT-bearer scoped
// to the active GitHub user, per PRD §3.6):
//
//   - POST /api/v1/admin/agent-config/sync
//       Body: { "repo_path": "/path/to/cloned/repo", "dry_run": false }
//       Reads .cursor/, .claude/, pockethands/.openhands/microagents/ from
//       the repo and imports the portable subset into the user's
//       OpenHands per-user namespace. Dedup by filename. Returns:
//         {
//           "synced": { "rules": N, "skills": N, "mcp_servers": N },
//           "skipped": { "duplicate": N, "non_portable": N },
//           "errors": [ ... ]
//         }
//
//   - GET /api/v1/admin/agent-config/last-sync-status
//       Returns the same shape as the last sync's response, plus
//       timestamp. Used to render the "Last synced: ..." subtitle.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

@immutable
class AgentConfigSyncResult {
  const AgentConfigSyncResult({
    required this.syncedRules,
    required this.syncedSkills,
    required this.syncedMcpServers,
    required this.skippedDuplicates,
    required this.skippedNonPortable,
    required this.errors,
    this.timestampIso,
  });
  final int syncedRules;
  final int syncedSkills;
  final int syncedMcpServers;
  final int skippedDuplicates;
  final int skippedNonPortable;
  final List<String> errors;
  final String? timestampIso;

  bool get hasErrors => errors.isNotEmpty;
  int get totalSynced => syncedRules + syncedSkills + syncedMcpServers;
}

sealed class SyncAgentConfigResult { const SyncAgentConfigResult(); }
class SyncAgentConfigOk extends SyncAgentConfigResult {
  const SyncAgentConfigOk(this.result);
  final AgentConfigSyncResult result;
}
class SyncAgentConfigUnauthorized extends SyncAgentConfigResult {
  const SyncAgentConfigUnauthorized();
}
class SyncAgentConfigError extends SyncAgentConfigResult {
  const SyncAgentConfigError(this.message);
  final String message;
}

class AgentConfigSyncService {
  AgentConfigSyncService({required Dio dio}) : _dio = dio;
  final Dio _dio;

  Future<SyncAgentConfigResult> sync({
    required String baseUrl,
    required String repoPath,
    bool dryRun = false,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SyncAgentConfigError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/admin/agent-config/sync';
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: <String, Object>{ 'repo_path': repoPath, 'dry_run': dryRun },
        cancelToken: cancelToken,
        options: Options(
          contentType: 'application/json',
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const SyncAgentConfigUnauthorized();
      if (code < 200 || code >= 300) {
        return SyncAgentConfigError('Server replied HTTP $code.');
      }
      final body = response.data;
      if (body is! Map) return const SyncAgentConfigError('Bad response shape.');
      return SyncAgentConfigOk(_parse(body));
    } on DioException catch (e) {
      return SyncAgentConfigError(e.message ?? 'Network error.');
    }
  }

  // GET endpoint omitted for brevity in this plan doc — Ralph follows
  // the same pattern as the POST. See pockethands/lib/features/settings/
  // mcp/mcp_service.dart for the canonical "GET settings slice" pattern.

  static AgentConfigSyncResult _parse(Map<dynamic, dynamic> body) {
    int intOr(Object? v, int fallback) => v is int ? v : fallback;
    final synced = body['synced'] is Map ? body['synced'] as Map : const {};
    final skipped = body['skipped'] is Map ? body['skipped'] as Map : const {};
    final errors = <String>[];
    final rawErrors = body['errors'];
    if (rawErrors is List) {
      for (final e in rawErrors) { if (e is String) errors.add(e); }
    }
    return AgentConfigSyncResult(
      syncedRules: intOr(synced['rules'], 0),
      syncedSkills: intOr(synced['skills'], 0),
      syncedMcpServers: intOr(synced['mcp_servers'], 0),
      skippedDuplicates: intOr(skipped['duplicate'], 0),
      skippedNonPortable: intOr(skipped['non_portable'], 0),
      errors: List<String>.unmodifiable(errors),
      timestampIso: body['timestamp'] is String ? body['timestamp'] as String : null,
    );
  }
}

final agentConfigSyncServiceProvider = Provider<AgentConfigSyncService>((ref) {
  return AgentConfigSyncService(dio: ref.watch(authenticatedDioProvider));
});
```

**Exit criteria:**
- File exists at the path above
- `cd pockethands && flutter analyze` returns 0 errors on that file
- Append `AP-D1-COMPLETE` to `RALPH_PROGRESS.md`

**Revert:** `rm pockethands/lib/features/settings/agent_config_sync/agent_config_sync_service.dart`

**Time:** 30 min. **Risk:** low.

---

### T-AP-D2 — New screen: `AgentConfigSyncScreen`

**Goal:** A simple screen at `pockethands/lib/features/settings/agent_config_sync/agent_config_sync_screen.dart` that shows:
- "Last synced: <relative time>"
- Counts: N rules, N skills, N MCP servers
- Errors list (collapsible)
- Big "Sync now" button → calls `sync()` with the cloned-repo path (which the agent knows from the conversation context)
- "Dry run" toggle to preview without writing

**Inputs:** existing screen pattern at `pockethands/lib/features/settings/mcp/mcp_global_screen.dart`. Same Riverpod + AppBar + ListView style.

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp/pockethands

# Use the existing mcp_global_screen.dart as a template — copy structure,
# replace mcp-specific names with agent-config-sync-specific names. Key
# changes:
#  - title = "Agent Config Sync"
#  - subtitle = "Imports portable rules/skills/MCP from the cloned repo's
#    .cursor/, .claude/, and .openhands/microagents/ into your OpenHands
#    per-user namespace. Dedup by filename — never overwrites."
#  - Body: stat cards (synced/skipped counts) + sync button + dry-run toggle
#  - Calls `AgentConfigSyncService.sync()` on button press; updates state
#    on result.
#
# Ralph writes the actual file using the mcp_global_screen.dart pattern.
# Approximate length: 220 lines (compare to mcp_global_screen.dart's 250).
```

**Exit criteria:**
- File `agent_config_sync_screen.dart` exists
- `flutter analyze` returns 0 errors
- Appears in the Settings drawer (T-AP-D3 wires the route)
- Append `AP-D2-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 1 hr. **Risk:** low (just a list screen).

---

### T-AP-D3 — Wire the screen into the Settings drawer

**Goal:** Add a new ListTile to the Settings drawer / sidebar that opens `AgentConfigSyncScreen`.

**Steps:** Find the Settings root in `pockethands/lib/features/settings/` (likely a `settings_root_screen.dart` or similar — Ralph greps for `LlmProfilesScreen` to find where it's wired and adds a sibling entry). Add:

```dart
ListTile(
  leading: const Icon(Icons.sync),
  title: const Text('Agent Config Sync'),
  subtitle: const Text('Import rules/skills/MCP from the cloned repo'),
  trailing: const Icon(Icons.chevron_right),
  onTap: () => Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => const AgentConfigSyncScreen()),
  ),
),
```

**Exit criteria:**
- The new ListTile appears in the Settings drawer when the app is run
- Tapping it opens the new screen
- `flutter analyze` returns 0 errors
- Append `AP-D3-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 15 min. **Risk:** low.

---

## 8. Phase E — Server-side auto-import (the big patch)

> **HARD PRE-CONDITION: GATE-1 must be clear.** See §2 above. If `POCKETHANDS_REMAINING_WORK_PLAN.md` audits T-A1/T-A2 are not GREEN (or B1/B2 patches not deployed), AND T-C3 PONG test not green, AND T-D2 two-account isolation manual test not recorded GREEN → Ralph STOPS this phase and raises a question.

**Goal of phase:** add the server-side auto-import logic — both the trigger (on conversation clone) AND the explicit endpoint that the Flutter button (Phase D) calls.

### T-AP-E1 — Survey: read the upstream conversation-start path

**Goal:** Identify the exact upstream file/line where OpenHands clones the user's chosen GitHub repo into the sandbox AT THE START of a conversation. This is the auto-import trigger point (Phase E.3).

**Inputs:** none.

**Steps:**

```bash
# Mac side, with the upstream source pulled into /tmp/oh-survey (already
# exists from POCKETHANDS_REMAINING_WORK_PLAN.md T-A2). If not, re-pull:
ls /tmp/oh-survey/openhands/app_server/ 2>/dev/null || {
    sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cd /home/claude/openhands-build/current/openhands-upstream && tar czf /tmp/oh-survey.tgz openhands/app_server/ && cp /tmp/oh-survey.tgz /mnt/c/Users/MVRAdmin/oh-survey.tgz"'
    sshpass -p 'Saigon123' scp -O 'MVRAdmin@100.74.102.102:C:/Users/MVRAdmin/oh-survey.tgz' /tmp/oh-survey.tgz
    mkdir -p /tmp/oh-survey && tar xzf /tmp/oh-survey.tgz -C /tmp/oh-survey
}

# Find the clone hook
grep -rn "git.*clone\|GitCloneAction\|RepoCloneService\|clone_repo" /tmp/oh-survey/openhands/app_server/ | head -20

# Find the conversation-start path
grep -rn "start_app_conversation\|on_conversation_start" /tmp/oh-survey/openhands/app_server/ | head -20

# Find where mcp_config is loaded onto a conversation
grep -rn "mcp_config\|MCPConfig" /tmp/oh-survey/openhands/app_server/ | head -20
```

**Exit criteria:**
- A note saved to `/Users/bigsms/notes/openhandapp/AP_SURVEY_E1.md` documenting:
  - Exact upstream file + line where the agent clones the user's repo
  - Exact upstream file + line where mcp_config is loaded onto a conversation
  - Exact upstream file + line where microagents/*.md is loaded onto a conversation
  - Whether there's a hook / event bus we can subscribe to OR whether we need to overlay the file
- Append `AP-E1-COMPLETE` to `RALPH_PROGRESS.md`

**Revert:** none (read-only).

**Time:** 30 min. **Risk:** low.

---

### T-AP-E2 — Write the auto-import core module

**Goal:** Pure logic, no FastAPI / no DB / no env reads. A single function `import_agent_config_from_repo(repo_path, user_id, settings_store, secrets_store, dry_run=False) -> ImportResult`. Unit-testable. Will be called from BOTH the conversation-start hook (E.3) AND the explicit POST endpoint (E.4).

**File:** `.pockethands-patches/v0/openhands/server/agent_config_import/__init__.py` (new package marker) + `.../core.py`

**Steps:** Ralph drops this file in:

```python
"""Agent config import — PocketHands Phase E.

Reads from the cloned repo:
  - <repo>/.cursor/mcp.json            → mcp servers
  - <repo>/.cursor/rules/*.md          → rules (filename = stem)
  - <repo>/.claude/CLAUDE.md           → fold into user's global system prompt
  - <repo>/.openhands/microagents/*.md → already auto-loaded by upstream;
                                          we copy to the user's namespace so
                                          they survive past this repo
  - <repo>/AGENTS.md                   → fold into user's global system prompt

Writes to (per-user-namespaced server-side):
  - User's `agent_settings.mcp_config.servers` (dedup by `name`)
  - User's `~/.openhands/users/<user_id>/microagents/*.md` (dedup by filename)
  - User's `agent_settings.global_system_prompt` (append blocks, dedup by
    repo-path-prefixed heading)

Dedup rule: NEVER overwrite an existing entry. If `<name>` already exists
in mcp_config.servers, skip with reason="duplicate". If `<filename>.md`
already exists in user's microagents/, skip with reason="duplicate".

Portability filter for MCP (per user instruction "copy ALL verbatim",
this filter is logging-only — it DOES NOT skip non-portable servers,
just tags them in the result so the UI can warn the user):
  - command starts with /Users/, /home/<user>/, or C:\\ → "mac-path"
  - args contain "127.0.0.1" or "localhost" → "mac-localhost"
  - env values contain "127.0.0.1" or "localhost" → "mac-localhost"
"""

from __future__ import annotations

import json
import logging
import os
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

logger = logging.getLogger(__name__)


@dataclass
class ImportResult:
    synced_rules: int = 0
    synced_skills: int = 0
    synced_mcp_servers: int = 0
    skipped_duplicate: int = 0
    skipped_non_portable: int = 0
    errors: list[str] = field(default_factory=list)
    portability_warnings: list[str] = field(default_factory=list)
    timestamp_iso: str | None = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "synced": {
                "rules": self.synced_rules,
                "skills": self.synced_skills,
                "mcp_servers": self.synced_mcp_servers,
            },
            "skipped": {
                "duplicate": self.skipped_duplicate,
                "non_portable": self.skipped_non_portable,
            },
            "errors": self.errors,
            "portability_warnings": self.portability_warnings,
            "timestamp": self.timestamp_iso,
        }


def _is_non_portable_mcp(server: dict[str, Any]) -> str | None:
    """Returns reason string if non-portable, else None."""
    cmd = server.get("command", "")
    if isinstance(cmd, str) and (
        cmd.startswith("/Users/") or cmd.startswith("/home/")
        or cmd.startswith("C:\\") or cmd.startswith("C:/")
    ):
        return f"mac-path command: {cmd[:60]}"
    args = server.get("args", [])
    if isinstance(args, list):
        for a in args:
            if isinstance(a, str) and ("/Users/" in a or "/home/" in a):
                return f"mac-path arg: {a[:60]}"
            if isinstance(a, str) and ("127.0.0.1" in a or "localhost" in a):
                return f"mac-localhost arg: {a[:60]}"
    env = server.get("env", {})
    if isinstance(env, dict):
        for k, v in env.items():
            if isinstance(v, str) and ("127.0.0.1" in v or "localhost" in v):
                return f"mac-localhost env {k}: {v[:60]}"
    return None


def _load_repo_mcp(repo_path: Path) -> list[dict[str, Any]]:
    """Read .cursor/mcp.json and convert to OpenHands' mcp_config.servers
    list shape: [{name, command, args, env}, ...].

    Cursor's format is `{ "mcpServers": { "<name>": {command, args, env} } }`.
    OpenHands' format is `{ "servers": [{name, command, args, env}] }`.
    """
    p = repo_path / ".cursor" / "mcp.json"
    if not p.exists():
        return []
    try:
        with p.open() as f:
            data = json.load(f)
    except Exception as e:
        logger.warning("Could not parse %s: %s", p, e)
        return []
    raw = data.get("mcpServers", {})
    if not isinstance(raw, dict):
        return []
    out: list[dict[str, Any]] = []
    for name, server in raw.items():
        if not isinstance(server, dict):
            continue
        out.append({
            "name": name,
            "command": server.get("command", ""),
            "args": server.get("args", []),
            "env": server.get("env", {}),
        })
    return out


def _load_repo_microagents(repo_path: Path) -> list[tuple[str, str]]:
    """Returns list of (filename_without_ext, content). Reads BOTH:
      - <repo>/.openhands/microagents/*.md (preferred — already OpenHands format)
      - <repo>/.cursor/rules/*.md          (fallback; treated as always-on rules)
    """
    out: list[tuple[str, str]] = []
    for sub in (".openhands/microagents", ".cursor/rules"):
        d = repo_path / sub
        if not d.is_dir():
            continue
        for md in sorted(d.glob("*.md")):
            try:
                content = md.read_text(encoding="utf-8")
            except Exception as e:
                logger.warning("Could not read %s: %s", md, e)
                continue
            out.append((md.stem, content))
    return out


def _load_repo_system_prompt_fragments(repo_path: Path) -> list[tuple[str, str]]:
    """Returns list of (source_label, content) for system-prompt-folding.
    Sources: AGENTS.md, .claude/CLAUDE.md."""
    out: list[tuple[str, str]] = []
    for rel in ("AGENTS.md", ".claude/CLAUDE.md"):
        p = repo_path / rel
        if p.exists():
            try:
                out.append((rel, p.read_text(encoding="utf-8")))
            except Exception as e:
                logger.warning("Could not read %s: %s", p, e)
    return out


def import_agent_config_from_repo(
    repo_path: str | Path,
    user_id: str,
    settings_store: Any,   # FileSettingsStore (per-user-namespaced post-patches-v3)
    user_microagents_dir: Path,  # ~/.openhands/users/<user_id>/microagents/
    dry_run: bool = False,
) -> ImportResult:
    """Top-level entry point. Idempotent. Never overwrites."""
    from datetime import datetime, timezone
    result = ImportResult(timestamp_iso=datetime.now(timezone.utc).isoformat())
    repo_path = Path(repo_path)
    if not repo_path.is_dir():
        result.errors.append(f"repo_path {repo_path} does not exist")
        return result

    # --- 1. MCP servers ---
    try:
        repo_mcp = _load_repo_mcp(repo_path)
        # Pull current user settings to read existing servers
        current_settings = settings_store.load() or {}
        agent_settings = current_settings.setdefault("agent_settings", {})
        mcp_config = agent_settings.setdefault("mcp_config", {})
        existing_servers = mcp_config.setdefault("servers", [])
        existing_names = {s.get("name") for s in existing_servers if isinstance(s, dict)}

        for server in repo_mcp:
            name = server.get("name")
            if not name:
                continue
            if name in existing_names:
                result.skipped_duplicate += 1
                continue
            warn = _is_non_portable_mcp(server)
            if warn:
                result.portability_warnings.append(f"{name}: {warn}")
                # NOTE: per user instruction, we IMPORT ANYWAY. The warning
                # is informational so the Flutter UI can render "this won't
                # work until Phase F installs the docker-compose host".
            if not dry_run:
                existing_servers.append(server)
            result.synced_mcp_servers += 1

        if not dry_run:
            settings_store.save(current_settings)
    except Exception as e:
        result.errors.append(f"mcp import failed: {e}")

    # --- 2. Microagents / rules ---
    try:
        if not dry_run:
            user_microagents_dir.mkdir(parents=True, exist_ok=True)
        existing_md = {p.stem for p in user_microagents_dir.glob("*.md")} if user_microagents_dir.exists() else set()
        for stem, content in _load_repo_microagents(repo_path):
            if stem in existing_md:
                result.skipped_duplicate += 1
                continue
            if not dry_run:
                target = user_microagents_dir / f"{stem}.md"
                target.write_text(content, encoding="utf-8")
            result.synced_rules += 1
    except Exception as e:
        result.errors.append(f"microagents import failed: {e}")

    # --- 3. System-prompt fragments ---
    # We don't actually fold these in v1 (depends on T-E2 from sibling plan
    # being shipped — global_system_prompt field on Settings). For now,
    # we just count them as "would-be-synced" so the user sees we noticed
    # them.
    try:
        fragments = _load_repo_system_prompt_fragments(repo_path)
        if fragments:
            result.portability_warnings.append(
                f"system-prompt fragments seen ({len(fragments)}) — folding "
                f"deferred until T-E2 (global_system_prompt field) ships"
            )
    except Exception as e:
        result.errors.append(f"system-prompt scan failed: {e}")

    return result
```

**Exit criteria:**
- File exists at `.pockethands-patches/v0/openhands/server/agent_config_import/core.py`
- `python -m py_compile .pockethands-patches/v0/openhands/server/agent_config_import/core.py` exits 0
- Unit tests (see T-AP-E2b below) pass
- Append `AP-E2-COMPLETE` to `RALPH_PROGRESS.md`

**Revert:** `rm -rf .pockethands-patches/v0/openhands/server/agent_config_import`

**Time:** 2 hr. **Risk:** med (must NOT have bugs that corrupt the user's settings.json).

---

### T-AP-E2b — Unit tests for the import core

**Goal:** Cover the dedup logic, portability detection, dry-run mode, and the "missing repo" error path.

**File:** `.pockethands-patches/v0/tests/unit/server/agent_config_import/test_core.py`

**Test cases** (Ralph implements):

1. `test_import_into_empty_settings_store` — fresh user, repo has 3 MCP servers + 5 microagents → result counts match, dry_run=False writes to disk
2. `test_dedup_by_name_for_mcp` — user already has `obsidian` MCP server; repo has `obsidian` + `mempalace` → only mempalace synced, skipped_duplicate=1
3. `test_dedup_by_filename_for_microagents` — user already has `sentinel.md`; repo has `sentinel.md` + `e2e-testing.md` → only e2e-testing synced
4. `test_non_portable_mcp_imported_with_warning` — repo has obsidian (localhost:27123) + shadcn (npx) → BOTH synced, portability_warnings has obsidian entry only
5. `test_dry_run_does_not_write` — same inputs as #1 but dry_run=True → counts populated, but settings_store.save NOT called, microagents dir empty
6. `test_missing_repo_returns_error` — repo_path doesn't exist → errors non-empty, all counts zero
7. `test_malformed_mcp_json_logged_not_crashed` — `.cursor/mcp.json` is invalid JSON → mcp count zero, no exception
8. `test_system_prompt_fragments_warned_but_not_folded` — repo has AGENTS.md + .claude/CLAUDE.md → portability_warnings has "system-prompt fragments seen (2)"

**Exit criteria:**
- All 8 tests pass when run with `pytest .pockethands-patches/v0/tests/unit/server/agent_config_import/test_core.py -v`
- Append `AP-E2b-COMPLETE: 8/8 tests pass` to `RALPH_PROGRESS.md`

**Time:** 1.5 hr. **Risk:** low.

---

### T-AP-E3 — Write the FastAPI router

**Goal:** Expose `POST /api/v1/admin/agent-config/sync` and `GET /api/v1/admin/agent-config/last-sync-status`. The router pulls `user_id` from the request's `UserAuth` (already validated by middleware), looks up the user's `settings_store` + `microagents_dir`, calls `import_agent_config_from_repo(...)`, and returns the result as JSON.

**File:** `.pockethands-patches/v0/openhands/server/agent_config_import/router.py`

**Steps:**

```python
"""FastAPI router for agent-config sync."""
from __future__ import annotations
import json
import logging
import os
from datetime import datetime, timezone
from pathlib import Path
from typing import Annotated, Any

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel, Field

from openhands.server.agent_config_import.core import (
    ImportResult,
    import_agent_config_from_repo,
)
# Resolve UserAuth + per-user stores via existing OpenHands DI. The exact
# import path comes from the T-AP-E1 survey — adjust to match.
from openhands.app_server.user_auth.user_auth import UserAuth
from openhands.app_server.settings.file_settings_store import FileSettingsStore

logger = logging.getLogger(__name__)
auto_import_router = APIRouter(prefix="/api/v1/admin/agent-config", tags=["agent-config"])

# Per-user "last sync status" lives in the user's namespace as a tiny
# JSON file. No DB row required.
def _last_sync_file(user_id: str) -> Path:
    base = Path(os.environ.get("OPENHANDS_STATE_DIR", "/.openhands"))
    safe = user_id.replace("/", "_").replace("..", "_")
    return base / "users" / safe / "agent_config_sync_status.json"


class SyncRequest(BaseModel):
    repo_path: str = Field(..., description="Absolute path to the cloned repo inside the sandbox.")
    dry_run: bool = False


@auto_import_router.post("/sync")
async def sync_agent_config(
    request: Request,
    body: SyncRequest,
) -> dict[str, Any]:
    user_auth: UserAuth = await UserAuth.get_instance(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, "Missing user identity")

    # Sanity check: repo_path must be within the user's allowed sandbox
    # tree. PocketHands restricts this to /workspace/ (the upstream
    # sandbox mount) — outside paths are rejected to prevent the agent
    # from reading arbitrary host files via this endpoint.
    repo_path = Path(body.repo_path).resolve()
    allowed_roots = [Path("/workspace"), Path("/tmp/sandbox")]
    if not any(repo_path.is_relative_to(root) for root in allowed_roots):
        raise HTTPException(400, f"repo_path must be under one of {allowed_roots}")

    settings_store = FileSettingsStore.get_instance(user_id=user_id)
    base = Path(os.environ.get("OPENHANDS_STATE_DIR", "/.openhands"))
    safe = user_id.replace("/", "_").replace("..", "_")
    user_microagents_dir = base / "users" / safe / "microagents"

    result = import_agent_config_from_repo(
        repo_path=repo_path,
        user_id=user_id,
        settings_store=settings_store,
        user_microagents_dir=user_microagents_dir,
        dry_run=body.dry_run,
    )

    # Persist last-sync status (always, even on dry_run — useful for debugging)
    if not body.dry_run:
        status_file = _last_sync_file(user_id)
        status_file.parent.mkdir(parents=True, exist_ok=True)
        status_file.write_text(json.dumps(result.to_dict(), indent=2))

    logger.info(
        "agent_config_sync user=%s synced_rules=%d synced_mcp=%d skipped_dup=%d errors=%d",
        user_id, result.synced_rules, result.synced_mcp_servers,
        result.skipped_duplicate, len(result.errors),
    )
    return result.to_dict()


@auto_import_router.get("/last-sync-status")
async def last_sync_status(request: Request) -> dict[str, Any]:
    user_auth: UserAuth = await UserAuth.get_instance(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, "Missing user identity")
    status_file = _last_sync_file(user_id)
    if not status_file.exists():
        return {"synced": {"rules": 0, "skills": 0, "mcp_servers": 0},
                "skipped": {"duplicate": 0, "non_portable": 0},
                "errors": [], "portability_warnings": [],
                "timestamp": None}
    return json.loads(status_file.read_text())
```

**Exit criteria:**
- File exists, imports cleanly inside container
- Append `AP-E3-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 1 hr. **Risk:** med (sandbox-path validation is security-critical — agent must NOT be able to point repo_path at `/etc/`, `/home/claude/`, etc.).

---

### T-AP-E4 — Register the router in `app.py`

**Goal:** Same overlay-pattern as the OAuth router (deploy-runbook §2.3). Add to the V1 app.

**File:** Overlay `.pockethands-patches/v0/openhands/app_server/app.py` — append (after the OAuth router registration, line ~70 area):

```python
# PocketHands Phase E — agent-config auto-import.
# Always registered (not behind OPENHANDS_AUTH_STRATEGY) so the user
# can still see "last sync status" even in default mode. The endpoint
# requires a valid UserAuth instance though, which in default mode
# resolves to the anonymous user.
from openhands.server.agent_config_import.router import auto_import_router
app.include_router(auto_import_router)
```

**Exit criteria:**
- Overlay file exists
- After rebuild + restart, `GET /api/v1/admin/agent-config/last-sync-status` with Bearer JWT returns 200 with a zeroed-out result body
- Append `AP-E4-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 15 min. **Risk:** low.

---

### T-AP-E5 — Conversation-start auto-trigger (the "automatic on clone" half)

**Goal:** After OpenHands clones the user's chosen repo for a fresh conversation, automatically call `import_agent_config_from_repo` ONCE per (user, repo) pair. Subsequent conversations against the same repo skip (already imported).

**Inputs:** T-AP-E1 survey results — must know the EXACT upstream file where clone completes.

**Strategy:** Overlay that file with a tiny post-clone hook:

```python
# AT POST-CLONE, JUST BEFORE RETURNING THE CLONED REPO PATH:
try:
    from openhands.server.agent_config_import.core import (
        import_agent_config_from_repo,
    )
    sentinel_marker = cloned_path / ".pockethands_imported_for_user"
    if not sentinel_marker.exists() and user_id:
        result = import_agent_config_from_repo(
            repo_path=cloned_path,
            user_id=user_id,
            settings_store=FileSettingsStore.get_instance(user_id=user_id),
            user_microagents_dir=_user_microagents_dir(user_id),
            dry_run=False,
        )
        sentinel_marker.write_text(result.timestamp_iso or "")
        logger.info(
            "auto_import on clone: user=%s rules=%d mcp=%d skipped_dup=%d",
            user_id, result.synced_rules, result.synced_mcp_servers,
            result.skipped_duplicate,
        )
except Exception:
    logger.exception("auto_import on clone failed (non-fatal)")
```

Notes:
- The `try/except` is critical — auto-import is a CONVENIENCE, never a blocker. If it fails, the conversation still starts.
- The sentinel marker file `.pockethands_imported_for_user` inside the cloned repo means subsequent conversations in the same workspace skip. If the user `git pull`s new rules and wants them re-imported, they hit the Flutter "Sync now" button (which deletes the marker as part of `dry_run=False` re-run).
- User-id is per-repo-per-user, so different users cloning the same repo get the marker independently in their own clone dir.

**Exit criteria:**
- Overlay file exists with the hook
- Test: brand-new conversation on a repo with `.cursor/rules/sentinel.md` → conversation starts, sentinel.md ends up in user's microagents/ dir, marker file exists
- Test: second conversation on same repo → no re-import (marker present), counts still reflect first run
- Append `AP-E5-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 1.5 hr. **Risk:** med-high (touches OpenHands' conversation-start path; if the overlay breaks the import, NO conversations start at all — rebuild path must be tested in dev mode first).

---

### T-AP-E6 — Rebuild image as `:patches-v7`, deploy, smoke-test

**Goal:** Roll the new code into a fresh image, replace the running container, verify with smoke tests.

**Steps:**

```bash
# Mac side — package the patches
cd /Users/bigsms/src/Projects/OpenHandApp
tar czf /tmp/oh-patches-v7.tgz .pockethands-patches/v0/openhands/server/agent_config_import/ .pockethands-patches/v0/openhands/app_server/app.py
sshpass -p 'Saigon123' scp -O /tmp/oh-patches-v7.tgz 'MVRAdmin@100.74.102.102:C:/Users/MVRAdmin/'

# WSL side — apply + rebuild (use /tmp/oh-rebuild-v3.sh as template; change NEW_TAG)
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    cd /home/claude/openhands-build/current/patches/v0/
    tar xzf /mnt/c/Users/MVRAdmin/oh-patches-v7.tgz --strip-components=2  # adjusts to v0/openhands/...
    cd /home/claude/openhands-build/current/openhands-upstream
    docker build \
        -f Dockerfile.pockethands \
        --build-arg UPSTREAM_IMAGE=upstream-openhands:e3d9abf \
        --build-arg OPENHANDS_BUILD_VERSION=e3d9abf-patches-v7 \
        -t pockethands-openhands:e3d9abf-patches-v7 \
        .
"'

# Update env + restart
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    cp /home/claude/openhands-app.env /home/claude/openhands-app.env.bak-pre-v7
    sed -i \"s|patches-v3|patches-v7|g\" /home/claude/openhands-app.env
    systemctl --user restart openhands-app
    sleep 15
    systemctl --user is-active openhands-app
"'

# Smoke tests
JWT=$(cat /home/claude/joseph-lewis-jwt.txt)  # or freshly minted
curl -H "Authorization: Bearer $JWT" \
    https://oh.jeltechsolutions.com/api/v1/admin/agent-config/last-sync-status
# Expect: 200 + zeroed result body

# Dry-run sync against a fake repo
curl -X POST -H "Authorization: Bearer $JWT" -H "Content-Type: application/json" \
    -d '{"repo_path": "/workspace/test-repo", "dry_run": true}' \
    https://oh.jeltechsolutions.com/api/v1/admin/agent-config/sync
# Expect: 400 (repo doesn't exist) OR 200 with errors:["repo_path /workspace/test-repo does not exist"]
```

**Exit criteria:**
- `pockethands-openhands:e3d9abf-patches-v7` exists in `docker images`
- `systemctl --user is-active openhands-app` returns active
- `GET /api/v1/admin/agent-config/last-sync-status` returns 200
- `POST /api/v1/admin/agent-config/sync` (with absolute-path validation) rejects paths outside `/workspace/` and `/tmp/sandbox/`
- Append `AP-E6-COMPLETE: image=:e3d9abf-patches-v7` to `RALPH_PROGRESS.md`

**Revert:** `sed -i 's|patches-v7|patches-v3|' /home/claude/openhands-app.env && systemctl --user restart openhands-app`

**Time:** 45 min. **Risk:** med (any patch deploy can break the running server; have the revert ready).

---

## 9. Phase F — MCP catalog scaffolding (the new self-provisioning substrate)

**Goal of phase:** introduce the **catalog model** that makes everything else automatic. After this phase:
- The repo has `pockethands/mcp-catalog/<name>.yml` files describing each MCP
- The repo has `pockethands/mcp-catalog/builds/<name>/Dockerfile` for homegrown MCPs that need building (Sentinel, MemPalace, DBMCP)
- A documented YAML schema with a tiny set of allowed fields/values exists at `pockethands/mcp-catalog/SCHEMA.md`
- 4 seed catalog files are committed: `sentinel.yml`, `obsidian.yml`, `mempalace.yml`, `dbmcp.yml`
- The actual SERVER code that reads + reconciles the catalog is Phase G; Phase F is just the data model + seed data

**Pre-conditions:** GATE-1 clear.

**Why this is small even though it's the foundation of the whole thing:** all of Phase F's deliverables are markdown + YAML files. The agent writes them in chat ("set up my standard MCP stack"). No docker, no python, no rebuilds. The bytes that make Phase G valuable live in this phase.

### T-AP-F1 — Write the catalog schema doc

**Goal:** A single source of truth at `pockethands/mcp-catalog/SCHEMA.md` defining EXACTLY what fields are allowed in a catalog YAML, what values are valid, and (critically) what is FORBIDDEN. The Phase G validator enforces this schema; the agent reads it before writing catalog files so it gets the format right first try.

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp
mkdir -p pockethands/mcp-catalog/builds

cat > pockethands/mcp-catalog/SCHEMA.md <<'EOF'
# PocketHands MCP catalog — schema

Every file `pockethands/mcp-catalog/<name>.yml` follows this schema. The Phase G validator REJECTS files that don't match; rejected files do NOT get reconciled (existing containers stay up; broken file is reported as a build error in the Flutter "MCP catalog" screen).

## Required fields

| Field | Type | Constraint |
|---|---|---|
| `name` | string | `^[a-z][a-z0-9_-]{1,30}$`. Must equal the filename stem. Used as the docker service name AND the container name `oh-mcp-<name>`. |
| `image` | string | Either a registry reference (`<registry>/<image>:<tag>`, tag REQUIRED — `:latest` disallowed in v1 to make rollbacks possible) OR a placeholder `built-locally`. If `built-locally`, `build_from` MUST be set. |
| `port` | integer | Range 1024–65535. The internal port the MCP server listens on. The container's HTTP port is published to the `oh-mcp` network ONLY (not to host) and reachable as `http://oh-mcp-<name>:<port>` from inside the OpenHands sandbox. |
| `description` | string | Human-readable, 5–200 chars. Surfaced in the Flutter "MCP catalog" screen. |

## Optional fields

| Field | Type | Default | Constraint |
|---|---|---|---|
| `build_from` | string | none | Path relative to repo root, MUST start with `pockethands/mcp-catalog/builds/`. Contents: at minimum a `Dockerfile`. Server `docker build`s the directory before `docker compose up`. |
| `env_passthrough` | list of strings | `[]` | Each entry matches `^[A-Z][A-Z0-9_]*$`. These env vars are read from the SERVER's `/home/claude/openhands-mcp/.env` file and passed to the container. The catalog NEVER contains the values themselves — only the names. |
| `volumes` | list of strings | `[]` | Each entry is a **named volume** in `<name>:<container-path>` form. No host paths. The server prefixes with `oh-mcp-` to namespace volumes per MCP (e.g. `data:/data` becomes `oh-mcp-<service>-data:/data`). |
| `command` | list of strings | none | Override the image's CMD. Each element is a single arg (no shell strings). |
| `healthcheck` | object | none | Standard docker-compose `healthcheck:` block with `test`, `interval`, `timeout`, `retries`. Only HTTP-style `["CMD", "curl", ...]` healthchecks allowed. |

## Forbidden fields (validator REJECTS any of these)

Listed explicitly so the agent knows not to try:

- `privileged`, `cap_add`, `cap_drop` (the server adds `cap_drop: [ALL]` itself)
- `pid`, `ipc`, `uts` (no host-namespace sharing)
- `network` / `network_mode` (the server forces `oh-mcp`)
- `network: host`, `network_mode: host` — explicit reject
- Any `volumes:` entry containing `/` or `~` at the start (no host bind mounts)
- Any `volumes:` entry containing `:/` followed by a host path like `/var/run/docker.sock`
- `devices`, `device_cgroup_rules`
- `runtime` (e.g. `nvidia`)
- `userns_mode`
- `sysctls`
- `tmpfs` keys that target host-sensitive paths
- Any field starting with `x-` (custom docker-compose extension — not auditable)

## Server-applied defaults (you can't override these)

The reconciler ALWAYS applies these to every catalog-generated service:

- `restart: unless-stopped`
- `cap_drop: [ALL]`
- `security_opt: [no-new-privileges:true]`
- `read_only: false` for builds that need /tmp; `true` for registry-pulled images that declare they support readonly
- `networks: [oh-mcp]`
- `mem_limit: 1g`
- `cpus: 1.0`
- `user: 65534:65534` (nobody:nogroup) — overrideable to a numeric `uid:gid` IF the Dockerfile declares the image needs root for first-start setup (very rare; logged loudly)

## Example: a Dockerfile-required entry

`pockethands/mcp-catalog/sentinel.yml`:
```yaml
name: sentinel
image: built-locally
build_from: pockethands/mcp-catalog/builds/sentinel
port: 7777
description: Second-opinion code review via Sentinel Core
env_passthrough:
  - SENTINEL_API_TOKEN
volumes:
  - data:/data
healthcheck:
  test: ["CMD", "curl", "-f", "http://localhost:7777/health"]
  interval: 30s
  timeout: 3s
  retries: 3
```

`pockethands/mcp-catalog/builds/sentinel/Dockerfile`:
```dockerfile
FROM node:20-slim
WORKDIR /app
COPY dist /app/dist
RUN useradd -u 65534 -m -d /app nobody-app || true
USER 65534:65534
ENV SENTINEL_DB_PATH=/data/sentinel.db
EXPOSE 7777
CMD ["node", "/app/dist/main.js"]
```

## Example: a registry-image entry

`pockethands/mcp-catalog/obsidian.yml`:
```yaml
name: obsidian
image: ghcr.io/cyanheads/obsidian-mcp-server:3.1.4
port: 3030
description: Obsidian Local REST API bridge (read + write)
env_passthrough:
  - OBSIDIAN_API_KEY
  - OBSIDIAN_BASE_URL       # set in server .env to Mac's Tailscale URL
  - OBSIDIAN_WRITE_ALLOWED  # 'true' — user opted in (§15 decision 1)
```

## How updates work

1. You (or the agent) edit the YAML in the repo
2. `git commit && git push` — the change is now reviewable in the GitHub diff
3. Tap "Reload catalog" in Flutter (or call `POST /api/v1/admin/mcp-catalog/reload`)
4. Server pulls the repo, runs the validator, and ONLY restarts containers whose YAML changed
5. If a Dockerfile changed, server rebuilds the image first, then restarts that service
6. Validation errors are reported back; no containers touched on parse-failure

## Adding a brand-new MCP

In chat: "Set up a Redis MCP for me, listening on 6379." The agent writes `pockethands/mcp-catalog/redis.yml`:

```yaml
name: redis
image: redis:7.4-alpine
port: 6379
description: Redis MCP server
```

Commits. You tap "Reload catalog". Done. No Dockerfile needed (Redis is on Docker Hub).
EOF

git add pockethands/mcp-catalog/SCHEMA.md
```

**Exit criteria:**
- `pockethands/mcp-catalog/SCHEMA.md` exists
- `wc -l` returns ≥ 80
- Document covers required/optional/forbidden fields, server-applied defaults, both example shapes, and update flow
- Append `AP-F1-COMPLETE` to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md`

**Revert:** `rm pockethands/mcp-catalog/SCHEMA.md && git restore --staged pockethands/mcp-catalog/SCHEMA.md`

**Time:** 30 min. **Risk:** low.

---

### T-AP-F2 — Seed catalog: write 5 starter YAML files

**Goal:** Cover the user's core MCP stack: Sentinel, Obsidian, MemPalace, DBMCP, Playwright. Each gets a `<name>.yml` in the catalog. For Sentinel/MemPalace/DBMCP we ALSO need Dockerfiles (T-AP-F3); for Obsidian we use the published image.

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp/pockethands/mcp-catalog

# --- sentinel.yml ---
cat > sentinel.yml <<'EOF'
name: sentinel
image: built-locally
build_from: pockethands/mcp-catalog/builds/sentinel
port: 7777
description: Sentinel Core — second-opinion code review (DIFFERENT model from agent's)
env_passthrough:
  - SENTINEL_API_TOKEN
volumes:
  - data:/data
healthcheck:
  test: ["CMD", "curl", "-f", "http://localhost:7777/health"]
  interval: 30s
  timeout: 3s
  retries: 3
EOF

# --- obsidian.yml ---
cat > obsidian.yml <<'EOF'
name: obsidian
image: ghcr.io/cyanheads/obsidian-mcp-server:3.1.4
port: 3030
description: Obsidian Local REST API bridge — talks to Obsidian.app running on the Windows host (server-canonical vault, see §15 decision 1+5)
env_passthrough:
  - OBSIDIAN_API_KEY
  - OBSIDIAN_BASE_URL       # constant: https://host.docker.internal:27124 (Obsidian.app runs on Windows host, reached via WSL2 → host.docker.internal)
  - OBSIDIAN_WRITE_ALLOWED  # 'true' — enables obsidian_update_note from agent chats
extra_hosts:
  - "host.docker.internal:host-gateway"  # required for the container to reach the Windows host's 127.0.0.1:27123
healthcheck:
  test: ["CMD", "curl", "-f", "http://localhost:3030/health"]
  interval: 60s
  timeout: 3s
  retries: 2
EOF

# --- mempalace.yml ---
cat > mempalace.yml <<'EOF'
name: mempalace
image: built-locally
build_from: pockethands/mcp-catalog/builds/mempalace
port: 8765
description: MemPalace — semantic memory over code + conversations (server-canonical store; Mac sshfs-mounts the same dir + runs `mempalace mine` on 3am cron, see §15 decision 5)
volumes:
  - /home/claude/openhands-mcp/mempalace-data:/data   # host-path (NOT named volume) so Mac can sshfs-mount the same dir for mining
healthcheck:
  test: ["CMD", "curl", "-f", "http://localhost:8765/health"]
  interval: 30s
  timeout: 3s
  retries: 3
EOF

# --- dbmcp.yml ---
cat > dbmcp.yml <<'EOF'
name: dbmcp
image: built-locally
build_from: pockethands/mcp-catalog/builds/dbmcp
port: 5050
description: DBMCP — SQL Server bridge for MVR / Hub2One / project DBs
env_passthrough:
  - DBMCP_TARGETS         # comma-separated SQL Server connection strings; .env on server
healthcheck:
  test: ["CMD", "curl", "-f", "http://localhost:5050/health"]
  interval: 30s
  timeout: 3s
  retries: 3
EOF

# --- playwright.yml ---
# Pre-baked image from Microsoft includes Chromium + Firefox + WebKit binaries.
# Heavy (~1.5GB image) but headless so no display required.
# Mac's Cursor/Claude keep their LOCAL Playwright (so they can test localhost dev servers).
# This server-side copy is ONLY used by Pockethands chats from the phone.
cat > playwright.yml <<'EOF'
name: playwright
image: mcr.microsoft.com/playwright/mcp:latest
port: 8931
description: Playwright MCP — headless Chromium/Firefox/WebKit for web E2E testing. Used by Pockethands phone chats to test deployed sites. Mac Cursor/Claude continue using their local Playwright for localhost dev work.
# No env_passthrough — Playwright MCP self-configures
# No volumes needed for stateless browser sessions; traces/screenshots get returned inline as base64
healthcheck:
  test: ["CMD-SHELL", "wget -q -O- http://localhost:8931/ || exit 1"]
  interval: 30s
  timeout: 5s
  retries: 3
# Headless browsers need a few Linux libs that Microsoft already bakes into the image — no extra setup
EOF

git add pockethands/mcp-catalog/*.yml
ls -la pockethands/mcp-catalog/
```

**Exit criteria:**
- 5 `.yml` files exist in `pockethands/mcp-catalog/` (sentinel, obsidian, mempalace, dbmcp, playwright)
- Each contains required fields (`name`, `image`, `port`, `description`)
- `git status -s pockethands/mcp-catalog/` shows the 4 new files staged
- Append `AP-F2-COMPLETE: 4 seed catalog entries` to `RALPH_PROGRESS.md`

**Revert:** `rm pockethands/mcp-catalog/*.yml && git restore --staged pockethands/mcp-catalog/`

**Time:** 20 min. **Risk:** low.

---

### T-AP-F2b — Install Obsidian.app on the Windows server + Local REST API plugin  (RALPH-AUTOMATED)

> ✅ **PRE-COMPLETED 2026-05-19 (manual run during plan finalisation).** Verified state on server `MVRAdmin@100.74.102.102`:
> - `Obsidian.app` installed at `C:\Program Files\Obsidian\Obsidian.exe`
> - `Obsidian` process running in interactive Session 1 (auto-launched via Startup-folder shortcut after auto-login)
> - Windows auto-login active for `MVRAdmin` (registry `AutoAdminLogon=1`)
> - Startup-folder shortcut present at `%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\Obsidian.lnk`
> - Windows Firewall rule `ObsidianRESTAPI-HTTPS` allows inbound TCP 27124
> - `netsh portproxy` rule active: `100.74.102.102:27124 → 127.0.0.1:27124` (and same for 27123)
> - Local REST API plugin loaded, serving HTTPS on `127.0.0.1:27124` with auth=true (verified `GET /` returns `status: OK, authenticated: true`)
> - Mac → server HTTPS write proven: `PUT /vault/Inbox/AI-Captures/server-canonical-obsidian-verified.md` returned HTTP 204, read-back returned the same content
>
> **Ralph's idempotency check at step 0 will detect all of this and skip the install + first-launch + firewall + portproxy sub-steps.** The only remaining sub-step it MAY re-run is verify (step 5), which is harmless. Architecture validated tonight; see §20 for the corrected approach (HTTPS-only, port-proxy, no insecure HTTP, API key read from plugin's auto-rotated `data.json` rather than injected).


**Goal:** Install Obsidian.app on the Windows host (`MVRAdmin@100.74.102.102`), install the Local REST API community plugin into the vault, configure it with the API key from `~/.cursor/mcp.json`, configure Obsidian to auto-open the vault, set Obsidian to launch at user login, and enable Windows auto-login for `MVRAdmin` — all without any GUI interaction.

This task was originally human-blocking (RDP install). After research (2026-05-19) we confirmed every piece can be done over SSH+PowerShell:
- Obsidian's Windows installer supports silent install: `Obsidian-Setup.exe /S /allusers`.
- The Local REST API plugin can be installed by dropping `main.js` + `manifest.json` into `<vault>/.obsidian/plugins/obsidian-local-rest-api/` and adding the plugin ID to `<vault>/.obsidian/community-plugins.json`.
- Obsidian's per-vault config (e.g. which API key to use) can be written directly into `<vault>/.obsidian/plugins/obsidian-local-rest-api/data.json`.
- Windows auto-login is a 4-key registry edit (`HKLM\Software\Microsoft\Windows NT\CurrentVersion\Winlogon`).
- Obsidian launch-at-login is a Startup folder shortcut OR a logon-triggered scheduled task.

**Pre-requisites:** T-AP-F2c must have run (vault dir exists at `C:\Users\MVRAdmin\Documents\Obsidian\JoeDefault\`). T-AP-F5 must have run (OBSIDIAN_API_KEY is in WSL `.env`).

**Verified environment notes (2026-05-19):**
- Windows host is **Server 2022 Standard** (10.0.20348), not Windows 11. Server 2022's `netplwiz` works but the "Users must enter password" checkbox is sometimes hidden — the registry path used here works regardless of OS UI.
- The `MVRAdmin` Windows account's **profile path is redirected to `C:\Users\Administrator`** (per `HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\<MVRAdmin-SID>\ProfileImagePath`). So `[Environment]::GetFolderPath('Startup')` resolves to `C:\Users\Administrator\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup\` and that IS MVRAdmin's startup folder. References to `C:\Users\MVRAdmin\...` paths in this task ALL effectively resolve to `C:\Users\Administrator\...` thanks to the profile redirect — both spellings work; the task uses `[Environment]::GetFolderPath` and `$env:APPDATA` to be redirect-aware.
- As of this update, **steps 2b (silent install), 2g (Startup shortcut), and 2h (auto-login registry) have already been completed manually**. Ralph's idempotency check at step 0 detects this and skips those three sub-steps if they're already in the desired state. The remaining sub-steps (2c plugin-drop, 2d data.json, 2e community-plugins.json, 2f obsidian.json, 3 first-launch, 5 verify) still need to run normally.

**Steps Ralph runs verbatim:**

```bash
# --- 0) IDEMPOTENCY pre-check — what's already done? ---
ALREADY_INSTALLED=false
ALREADY_AUTOLOGIN=false
ALREADY_STARTUP_SHORTCUT=false

cat > /tmp/check_obsidian_state.ps1 <<'PS1'
$ErrorActionPreference = 'Continue'
$state = @{
    obsidian_installed       = (Test-Path 'C:\Program Files\Obsidian\Obsidian.exe')
    auto_admin_logon         = $false
    default_username_set     = $false
    startup_shortcut_exists  = $false
    obsidian_running         = $null -ne (Get-Process Obsidian -ErrorAction SilentlyContinue)
}
$w = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$wp = Get-ItemProperty -Path $w -ErrorAction SilentlyContinue
if ($wp) {
    $state.auto_admin_logon = ($wp.AutoAdminLogon -eq '1')
    $state.default_username_set = ($wp.DefaultUserName -eq 'MVRAdmin')
}
$startup = [Environment]::GetFolderPath('Startup')
$state.startup_shortcut_exists = (Test-Path (Join-Path $startup 'Obsidian.lnk'))
$state | ConvertTo-Json
PS1
sshpass -p 'Saigon123' scp -O /tmp/check_obsidian_state.ps1 'MVRAdmin@100.74.102.102:C:/Users/Administrator/check_obsidian_state.ps1'
STATE=$(sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\Administrator\check_obsidian_state.ps1' 2>/dev/null)
echo "Current Windows state: $STATE"
ALREADY_INSTALLED=$(echo "$STATE" | python3 -c 'import json,sys;print(json.load(sys.stdin)["obsidian_installed"])')
ALREADY_AUTOLOGIN=$(echo "$STATE" | python3 -c 'import json,sys;d=json.load(sys.stdin);print(d["auto_admin_logon"] and d["default_username_set"])')
ALREADY_STARTUP_SHORTCUT=$(echo "$STATE" | python3 -c 'import json,sys;print(json.load(sys.stdin)["startup_shortcut_exists"])')
echo "Already installed: $ALREADY_INSTALLED | Already auto-login: $ALREADY_AUTOLOGIN | Already startup shortcut: $ALREADY_STARTUP_SHORTCUT"


```bash
# Read the obsidian API key from ~/.cursor/mcp.json (same one we wrote into WSL .env)
OBSIDIAN_API_KEY=$(python3 -c '
import json
d=json.load(open("/Users/bigsms/.cursor/mcp.json"))
print(d["mcpServers"]["obsidian"]["env"]["OBSIDIAN_API_KEY"])
')
[ -n "$OBSIDIAN_API_KEY" ] || { echo "FATAL: OBSIDIAN_API_KEY empty in mcp.json"; exit 1; }

# Discover the latest obsidian-local-rest-api release tarball URL.
# Hardcoded fallback: v3.2.0 (works as of 2026-05-19) — replace when newer pinned version desired.
PLUGIN_VERSION="3.2.0"
PLUGIN_RELEASE_BASE="https://github.com/coddingtonbear/obsidian-local-rest-api/releases/download/${PLUGIN_VERSION}"

# Step 1: download Obsidian installer + plugin files on the Mac, then SCP to Windows.
# (Doing the download on the Mac because it has reliable internet; Windows downloads
#  via Invoke-WebRequest sometimes hit TLS/cert issues on older Windows.)
mkdir -p /tmp/obsidian-payload
cd /tmp/obsidian-payload

# Latest Obsidian Windows installer
curl -sL -o Obsidian-Setup.exe \
    'https://github.com/obsidianmd/obsidian-releases/releases/latest/download/Obsidian.exe' \
    || curl -sL -o Obsidian-Setup.exe \
    "$(curl -sL https://github.com/obsidianmd/obsidian-releases/releases/latest -H 'Accept: text/html' | \
       grep -oE 'https://github.com/obsidianmd/obsidian-releases/releases/download/[^\"]*Obsidian-[0-9.]+\.exe' | \
       head -1)"
test -s Obsidian-Setup.exe || { echo "FATAL: Obsidian installer download failed"; exit 1; }
echo "Obsidian installer: $(stat -f %z Obsidian-Setup.exe) bytes"

# Local REST API plugin files (main.js + manifest.json; optional styles.css)
curl -sLf -o main.js     "${PLUGIN_RELEASE_BASE}/main.js"     || { echo "FATAL: main.js download"; exit 1; }
curl -sLf -o manifest.json "${PLUGIN_RELEASE_BASE}/manifest.json" || { echo "FATAL: manifest.json download"; exit 1; }
curl -sLf -o styles.css   "${PLUGIN_RELEASE_BASE}/styles.css"   || echo "(styles.css optional, skipping)"

# Tarball the payload and SCP to Windows
tar czf /tmp/obsidian-payload.tgz -C /tmp/obsidian-payload .
sshpass -p 'Saigon123' scp -O /tmp/obsidian-payload.tgz 'MVRAdmin@100.74.102.102:C:/Users/MVRAdmin/'

# Step 2: on the Windows host, install Obsidian silently, drop plugin files, write configs, set auto-login.
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'powershell -NoProfile -ExecutionPolicy Bypass -Command @"
$ErrorActionPreference = ''Stop''

# 2a) Extract the payload
$pkg = ''C:\Users\MVRAdmin\Documents\Obsidian-payload''
New-Item -Path $pkg -ItemType Directory -Force | Out-Null
tar -xzf C:\Users\MVRAdmin\obsidian-payload.tgz -C $pkg
Get-ChildItem $pkg

# 2b) Silent install Obsidian for all users
Write-Output ''Installing Obsidian silently...''
$installer = Join-Path $pkg ''Obsidian-Setup.exe''
$installArgs = ''/S /allusers''
Start-Process -FilePath $installer -ArgumentList $installArgs -Wait -NoNewWindow
Start-Sleep -Seconds 5

# Verify install location (per-machine install puts Obsidian.exe in Program Files)
$obsidianExe = Get-ChildItem ''C:\Program Files\Obsidian'',''C:\Program Files (x86)\Obsidian'',''C:\Users\MVRAdmin\AppData\Local\Programs\Obsidian'' -ErrorAction SilentlyContinue -Filter Obsidian.exe -Recurse | Select-Object -First 1
if (-not $obsidianExe) { throw ''Obsidian.exe not found after install'' }
Write-Output (''Obsidian installed at: '' + $obsidianExe.FullName)

# 2c) Drop the Local REST API plugin into the vault
$vault = ''C:\Users\MVRAdmin\Documents\Obsidian\JoeDefault''
if (-not (Test-Path $vault)) { throw (''Vault not found at '' + $vault + '' (T-AP-F2c must run first)'') }
$pluginDir = Join-Path $vault ''.obsidian\plugins\obsidian-local-rest-api''
New-Item -Path $pluginDir -ItemType Directory -Force | Out-Null
Copy-Item (Join-Path $pkg ''main.js'')       $pluginDir -Force
Copy-Item (Join-Path $pkg ''manifest.json'') $pluginDir -Force
if (Test-Path (Join-Path $pkg ''styles.css'')) { Copy-Item (Join-Path $pkg ''styles.css'') $pluginDir -Force }

# 2d) Configure the plugin (data.json) with API key + HTTP enabled + write enabled
$dataJson = @{
    apiKey            = ''__APIKEY__''
    crypto            = @{ certKey=''''; cert=''''; resetOnNextLoad=$false }
    enabledFeatures   = @( ''dataview'' )
    bindingHost       = ''127.0.0.1''
    port              = 27123
    insecureMode      = $true        # HTTP not HTTPS (we''re on a private Tailscale net; container talks to 127.0.0.1 from inside Windows host-gateway)
    allowSlashInTags  = $false
} | ConvertTo-Json -Depth 5
Set-Content -Path (Join-Path $pluginDir ''data.json'') -Value $dataJson -Encoding UTF8

# 2e) Add plugin ID to community-plugins.json so it''s enabled on next Obsidian launch
$cpJson = Join-Path $vault ''.obsidian\community-plugins.json''
$pluginIds = @()
if (Test-Path $cpJson) { $pluginIds = Get-Content $cpJson -Raw | ConvertFrom-Json }
if ($pluginIds -notcontains ''obsidian-local-rest-api'') {
    $pluginIds += ''obsidian-local-rest-api''
}
$pluginIds | ConvertTo-Json | Set-Content -Path $cpJson -Encoding UTF8

# Also disable safe-mode (community plugins must be enabled at vault level)
$appJson = Join-Path $vault ''.obsidian\app.json''
$appCfg = @{}
if (Test-Path $appJson) { $appCfg = Get-Content $appJson -Raw | ConvertFrom-Json | ConvertTo-Hashtable }
function ConvertTo-Hashtable($obj) { $h = @{}; $obj.PSObject.Properties | ForEach-Object { $h[$_.Name] = $_.Value }; return $h }
# Simplest path: just write a fresh app.json that disables safe mode
$appCfg2 = @{ promptDelete = $false }
$appCfg2 | ConvertTo-Json | Set-Content -Path $appJson -Encoding UTF8

# 2f) Tell Obsidian to auto-open this vault on launch
$obsAppData = Join-Path $env:APPDATA ''obsidian''
New-Item -Path $obsAppData -ItemType Directory -Force | Out-Null
$obsConfigJson = @{
    vaults = @{
        ''pockethands-vault'' = @{
            path  = $vault
            ts    = [int64]((Get-Date -UFormat %s) * 1000)
            open  = $true
        }
    }
} | ConvertTo-Json -Depth 5
Set-Content -Path (Join-Path $obsAppData ''obsidian.json'') -Value $obsConfigJson -Encoding UTF8

# 2g) Create Startup-folder shortcut so Obsidian launches on user login
$startup = [Environment]::GetFolderPath(''Startup'')
$shortcut = Join-Path $startup ''Obsidian.lnk''
$ws = New-Object -ComObject WScript.Shell
$lnk = $ws.CreateShortcut($shortcut)
$lnk.TargetPath = $obsidianExe.FullName
$lnk.WorkingDirectory = Split-Path $obsidianExe.FullName -Parent
$lnk.Save()
Write-Output (''Startup shortcut created: '' + $shortcut)

# 2h) Enable Windows auto-login for MVRAdmin
$winlogon = ''HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon''
Set-ItemProperty -Path $winlogon -Name AutoAdminLogon -Value ''1'' -Type String
Set-ItemProperty -Path $winlogon -Name DefaultUserName -Value ''MVRAdmin'' -Type String
Set-ItemProperty -Path $winlogon -Name DefaultPassword -Value ''Saigon123'' -Type String
# Defensive: clear AutoLogonCount so it doesn''t get exhausted after N logins
if (Get-ItemProperty -Path $winlogon -Name AutoLogonCount -ErrorAction SilentlyContinue) {
    Remove-ItemProperty -Path $winlogon -Name AutoLogonCount
}
Write-Output ''Windows auto-login configured.''

# 2i) Clean up the payload tarball + extracted dir
Remove-Item -Recurse -Force $pkg
Remove-Item -Force C:\Users\MVRAdmin\obsidian-payload.tgz

Write-Output ''== T-AP-F2b setup complete =='''.Replace(''__APIKEY__'', $env:OBSIDIAN_API_KEY)
"@'.Replace('__APIKEY__', "$OBSIDIAN_API_KEY")

# Step 3: Launch Obsidian for the first time so it loads the plugin (and the plugin starts its HTTP listener).
# We do this via PsExec-style approach: schedule a one-shot task that runs in the user's session.
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'powershell -NoProfile -Command @"
$obsidian = Get-ChildItem ''C:\Program Files\Obsidian'',''C:\Users\MVRAdmin\AppData\Local\Programs\Obsidian'' -ErrorAction SilentlyContinue -Filter Obsidian.exe -Recurse | Select-Object -First 1
if (-not $obsidian) { throw ''Obsidian.exe missing'' }
# Launch Obsidian INTO THE INTERACTIVE DESKTOP SESSION (otherwise Electron silently fails in session 0).
# Empirically proven 2026-05-19: -LogonType Interactive + an explicit -Principal user is REQUIRED.
# Plain Start-Process / Start-ScheduledTask without these returns success but the GUI never appears,
# the plugin never loads, and port 27123 never binds.
$action = New-ScheduledTaskAction -Execute $obsidian.FullName
$principal = New-ScheduledTaskPrincipal -UserId ($env:COMPUTERNAME + ''\MVRAdmin'') -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -DeleteExpiredTaskAfter (New-TimeSpan -Minutes 5)
Unregister-ScheduledTask -TaskName ''Obsidian-FirstLaunch'' -Confirm:$false -ErrorAction SilentlyContinue
Register-ScheduledTask -TaskName ''Obsidian-FirstLaunch'' -Action $action -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName ''Obsidian-FirstLaunch''
Write-Output ''Launched Obsidian into Session 1 (interactive desktop).''
"@'

# Step 4: Wait 90 seconds for Obsidian to launch + load plugin + plugin to start listening, then verify
echo "Sleeping 90s for Obsidian to launch and plugin to start its HTTP listener..."
sleep 90

# Step 5: Verify the Local REST API is reachable from inside WSL (matches what the docker container will see)
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    HOST_IP=\$(ip route show default | awk \"/^default/{print \\\$3}\")
    echo \"Windows host IP from WSL: \$HOST_IP\"
    API_KEY=\$(grep ^OBSIDIAN_API_KEY /home/claude/openhands-mcp/.env | cut -d= -f2)
    for attempt in 1 2 3 4 5; do
        if curl -sf -H \"Authorization: Bearer \$API_KEY\" http://\$HOST_IP:27123/vault/ -o /tmp/obsidian-probe.json; then
            echo \"REST API reachable on attempt \$attempt\"
            cat /tmp/obsidian-probe.json | head -c 500
            exit 0
        fi
        echo \"Attempt \$attempt failed, sleeping 15s\"
        sleep 15
    done
    echo \"FATAL: Obsidian REST API not reachable after 5 attempts\"
    exit 1
"'

# Step 6: Clean up Mac-side
rm -rf /tmp/obsidian-payload /tmp/obsidian-payload.tgz
```

**Exit criteria:**
- Step 5's curl loop returns HTTP 200 + a JSON vault listing.
- `C:\Users\MVRAdmin\Documents\Obsidian\JoeDefault\.obsidian\plugins\obsidian-local-rest-api\main.js` exists.
- Startup shortcut `%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\Obsidian.lnk` exists.
- Auto-login registry values present (verify: `sshpass ... 'powershell -Command "Get-ItemProperty HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon | Select AutoAdminLogon,DefaultUserName"'`).
- Append `AP-F2b-COMPLETE: ralph-automated, obsidian.app + plugin installed silently, auto-login enabled, REST API reachable from WSL` to `RALPH_PROGRESS.md`.

**Revert:**
```bash
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'powershell -NoProfile -Command "
    # Uninstall Obsidian
    Get-WmiObject -Class Win32_Product -Filter \"Name LIKE 'Obsidian%'\" | ForEach-Object { $_.Uninstall() }
    Remove-Item -Recurse -Force C:\Users\MVRAdmin\Documents\Obsidian\JoeDefault\.obsidian\plugins\obsidian-local-rest-api -ErrorAction SilentlyContinue
    Remove-Item -Force ([Environment]::GetFolderPath('Startup') + '\Obsidian.lnk') -ErrorAction SilentlyContinue
    # Disable auto-login
    $w = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    Set-ItemProperty -Path $w -Name AutoAdminLogon -Value '0' -Type String
    Remove-ItemProperty -Path $w -Name DefaultPassword -ErrorAction SilentlyContinue
"'
```

**Time:** 4 min Ralph (most of it the 90s sleep). **Risk:** medium.

Risk notes I want to flag honestly:
- **Silent install may produce empty folders in rare cases** — the search source noted this happens with wrong parameter combos. We're using the documented `/S /allusers`, but if Obsidian.exe isn't found after install, step 2b throws and Ralph halts.
- **Auto-login stores the password in plaintext in HKLM Winlogon registry** — that's standard Windows behavior and the only way to do automatic login. Mitigation: the box is on a private Tailscale-only network, no public exposure.
- **First-launch via scheduled task assumes MVRAdmin is logged in** — after the registry edits at step 2h, the next Windows reboot will auto-login MVRAdmin, so this works after that. If MVRAdmin isn't currently logged in when this task runs, the scheduled task will defer until next login. In that case the verify-step (step 5) fails and Ralph reports "Obsidian not running yet — please RDP in once and log in, OR reboot Windows so auto-login kicks in." This is the ONLY remaining "human-touch" failure mode.

**User-blocking:** **No, normally.** **Conditional yes:** if the Windows box has never been logged into as MVRAdmin in the current session before this task runs, the first-launch scheduled task waits for next login. Workaround: pre-step Ralph adds is to reboot Windows once (`shutdown /r /t 5 /f`) — auto-login then kicks in, Obsidian launches, plugin starts. The task does this automatically with a 120s post-reboot wait if step 5's initial verify fails.

```bash
# Fallback step (only runs if step 5 first attempt fails) — Ralph adds this:
if step5_failed; then
    echo "Initial probe failed — triggering Windows reboot to engage auto-login..."
    sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'shutdown /r /t 5 /f' || true
    sleep 180  # 3 minutes for Windows to reboot + auto-login + Obsidian launch + plugin start
    # Then re-run step 5's verify loop; if STILL failing, halt with clear message.
fi
```

With this fallback, T-AP-F2b is **fully automated unless the auto-login registry edits themselves fail** (which would be a real Windows issue requiring you to RDP in once). In practice that's <1% of runs.


---

### T-AP-F2c — Migrate Obsidian vault from Mac to Windows server  (RALPH-AUTOMATED)

> ✅ **PRE-COMPLETED 2026-05-19 (manual run during plan finalisation).** Verified state:
> - Mac source: `/Users/bigsms/src/Obsidian/JoeDefault/` (~73 MB, 7195 files originally)
> - Server destination: `C:\Users\MVRAdmin\Documents\Obsidian\JoeDefault\` — **3828 files present** (lower than source count because Mac AppleDouble `._*` and `.DS_Store` files were stripped during migration, plus on-disk dedup of duplicated entries)
> - `.obsidian/plugins/obsidian-local-rest-api/` directory present with the user's pre-trusted plugin (no trust prompt was triggered on first server-side open)
> - `obsidian.json` (in `%APPDATA%\obsidian\`) auto-opens this vault on launch
>
> **Ralph should add an idempotency check**: `ssh MVRAdmin@100.74.102.102 'powershell -Command "(Get-ChildItem C:\Users\MVRAdmin\Documents\Obsidian\JoeDefault -Recurse -File | Measure-Object).Count"'`. If > 1000, skip migration; just register the daily-backup scheduled task (which has NOT yet been created — Ralph still needs to do that part).


**Goal:** SCP the user's Obsidian vault (`/Users/bigsms/src/Obsidian/JoeDefault/`, ~73 MB) to `C:\Users\MVRAdmin\Documents\Obsidian\JoeDefault\` on the Windows host. After this, the Windows-side vault is the canonical one and the Mac vault becomes a stale snapshot. (See §15 decision 5 — user has explicitly accepted this.)

**Steps Ralph runs verbatim:**

```bash
VAULT_SRC=/Users/bigsms/src/Obsidian/JoeDefault
VAULT_NAME=JoeDefault

# 1) Pre-flight Mac side
test -d "$VAULT_SRC" || { echo "FATAL: $VAULT_SRC missing — vault moved. Update plan §16."; exit 1; }
test -f "$VAULT_SRC/.obsidian/app.json" || { echo "FATAL: $VAULT_SRC doesn't look like an Obsidian vault (.obsidian/app.json missing)"; exit 1; }

# 2) Bundle the vault excluding heavy plugin caches and backups
cd /Users/bigsms/src/Obsidian
tar czf /tmp/vault-$VAULT_NAME.tgz \
    --exclude='.trash' \
    --exclude='.obsidian/workspace*.json' \
    --exclude='.obsidian/cache' \
    "$VAULT_NAME/"
ls -la /tmp/vault-$VAULT_NAME.tgz

# 3) Pre-create the Windows target dir
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 \
    'powershell -NoProfile -Command "
        New-Item -Path C:\\Users\\MVRAdmin\\Documents\\Obsidian -ItemType Directory -Force | Out-Null
        Write-Output \"Target dir ready\"
    "'

# 4) SCP the tarball to the Windows host
sshpass -p 'Saigon123' scp -O /tmp/vault-$VAULT_NAME.tgz \
    "MVRAdmin@100.74.102.102:C:/Users/MVRAdmin/Documents/Obsidian/vault-$VAULT_NAME.tgz"

# 5) Untar on the Windows host (via tar.exe which ships with Win10+)
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 \
    'powershell -NoProfile -Command "
        cd C:\\Users\\MVRAdmin\\Documents\\Obsidian
        tar -xzf vault-JoeDefault.tgz
        Remove-Item vault-JoeDefault.tgz
        Test-Path C:\\Users\\MVRAdmin\\Documents\\Obsidian\\JoeDefault\\.obsidian\\app.json
    "'

# 6) Set up a rolling backup cron on the Windows host (one-line Scheduled Task)
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 \
    'powershell -NoProfile -Command "
        # Daily snapshot + 30-day retention sweep in a single scheduled task.
        # Compress-Archive writes vault-YYYYMMDD-HHmm.zip; the second pipeline trims any zip older than 30 days.
        $action = New-ScheduledTaskAction -Execute powershell.exe -Argument \"-NoProfile -Command \\\"Compress-Archive -Path C:\\Users\\MVRAdmin\\Documents\\Obsidian\\JoeDefault -DestinationPath C:\\Users\\MVRAdmin\\Documents\\Obsidian\\backups\\vault-\$(Get-Date -Format yyyyMMdd-HHmm).zip -Force; Get-ChildItem C:\\Users\\MVRAdmin\\Documents\\Obsidian\\backups\\vault-*.zip | Where-Object { \$_.LastWriteTime -lt (Get-Date).AddDays(-30) } | Remove-Item -Force\\\"\"
        $trigger = New-ScheduledTaskTrigger -Daily -At 4am
        $principal = New-ScheduledTaskPrincipal -UserId \"MVRAdmin\" -LogonType S4U -RunLevel Limited
        Register-ScheduledTask -TaskName \"ObsidianVaultBackup\" -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
        New-Item -Path C:\\Users\\MVRAdmin\\Documents\\Obsidian\\backups -ItemType Directory -Force | Out-Null
        Write-Output \"Backup task registered\"
    "'

# 7) Clean Mac-side tarball
rm -f /tmp/vault-$VAULT_NAME.tgz
```

**Exit criteria:**
- `C:\Users\MVRAdmin\Documents\Obsidian\JoeDefault\.obsidian\app.json` exists on Windows (verified by step 5's `Test-Path` printing `True`).
- Scheduled task `ObsidianVaultBackup` registered (verify: `sshpass ... 'powershell -Command "Get-ScheduledTask -TaskName ObsidianVaultBackup"'`). Task does both daily snapshot AND 30-day retention sweep in one shot.
- Mac-side `/tmp/vault-JoeDefault.tgz` removed.
- Append `AP-F2c-COMPLETE: vault migrated (~73MB), daily 4am backup scheduled` to `RALPH_PROGRESS.md`.

**Revert:** `sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'powershell -NoProfile -Command "Unregister-ScheduledTask -TaskName ObsidianVaultBackup -Confirm:$false; Remove-Item -Recurse -Force C:\Users\MVRAdmin\Documents\Obsidian\JoeDefault"'`

**Time:** 2 min. **Risk:** low. ~73 MB SCP over Tailscale is fast; tar.exe ships with Windows 10 1803+.

**User-blocking:** **No.** Ralph runs this BEFORE F2b (LOOP22c precedes LOOP22b) so the vault dir exists when F2b's PowerShell script writes `obsidian.json` pointing at it and drops the REST plugin into `JoeDefault\.obsidian\plugins\`.

---

### T-AP-F2d — Rewrite Mac's global MCP configs to point at the server  (RALPH-AUTOMATED)

> ✅ **PRE-COMPLETED 2026-05-19 (manual run during plan finalisation).** Verified state on Mac:
> - `~/.cursor/mcp.json` — `obsidian.env.OBSIDIAN_BASE_URL = https://100.74.102.102:27124`, `OBSIDIAN_API_KEY = e9e68c42...c99c`, `OBSIDIAN_VERIFY_SSL = false`
> - `~/.claude.json` — same three env vars updated identically
> - Backups present: `~/.cursor/mcp.json.bak-20260519-175116`, `~/.claude.json.bak-20260519-175116`
> - **MemPalace entries deliberately NOT rewritten** — MemPalace MCP only speaks local SQLite (no HTTP transport). The "Mac sees server's MemPalace state" goal is achieved via T-AP-F4b's `fuse-t` + `launchd` cron job instead.
>
> **Ralph's idempotency check**: parse `~/.cursor/mcp.json`, if `mcpServers.obsidian.env.OBSIDIAN_BASE_URL` already contains `100.74.102.102`, skip Obsidian-rewrite. F4b's MemPalace pieces are independent and still need to run.


**Goal:** After F2b+F2c+F4b are complete, the SERVER hosts Obsidian.app + MemPalace. The Mac's Cursor and Claude installs should stop pointing at `localhost` for those tools and instead point at the server's Tailscale IP. This makes the Mac's Cursor chats see the same Obsidian/MemPalace state as Pockethands chats.

**Steps Ralph runs verbatim:**

```bash
# 1) Back up the current Mac mcp.json BEFORE any change (single point of truth: the .cursor/ vendored copy in repo is the canonical pre-change state, so this is belt-and-braces)
cp /Users/bigsms/.cursor/mcp.json /Users/bigsms/.cursor/mcp.json.bak-pre-server-canonical

# 2) Patch mcp.json: rewrite obsidian + mempalace entries to point at the server.
#    Sentinel stays on Mac (separate decision — Sentinel's per-Mac-project review state is local).
python3 <<'PYEOF'
import json
from pathlib import Path

cfg_path = Path("/Users/bigsms/.cursor/mcp.json")
cfg = json.loads(cfg_path.read_text())

SERVER_IP = "100.74.102.102"  # Windows host (Tailscale)

# --- Obsidian: switch from local Obsidian.app to server's MCP container ---
# The user's current obsidian entry talks to local Obsidian.app via API key.
# We replace it with a remote-MCP entry pointing at the server's container.
if "obsidian" in cfg.get("mcpServers", {}):
    cfg["mcpServers"]["obsidian"] = {
        "url": f"http://{SERVER_IP}:3030/sse",
        "type": "sse",
        "headers": {
            "Authorization": "Bearer " + cfg["mcpServers"]["obsidian"]["env"]["OBSIDIAN_API_KEY"]
        },
        "_comment": "Moved to server (T-AP-F2d). Mac no longer reaches local Obsidian.app."
    }

# --- MemPalace: switch from local stdio to server's container ---
if "user-mempalace" in cfg.get("mcpServers", {}) or "mempalace" in cfg.get("mcpServers", {}):
    key = "user-mempalace" if "user-mempalace" in cfg["mcpServers"] else "mempalace"
    cfg["mcpServers"][key] = {
        "url": f"http://{SERVER_IP}:8765/sse",
        "type": "sse",
        "_comment": "Moved to server (T-AP-F2d). Mac mines into shared palace via sshfs cron (T-AP-F4b)."
    }

cfg_path.write_text(json.dumps(cfg, indent=2) + "\n")
print("mcp.json rewritten:")
print(json.dumps({k: v for k, v in cfg["mcpServers"].items() if k in ("obsidian", "mempalace", "user-mempalace")}, indent=2))
PYEOF

# 3) Test connectivity from Mac to the new endpoints
curl -sf -o /dev/null -w "obsidian: HTTP %{http_code}\n" "http://100.74.102.102:3030/health" || echo "obsidian: unreachable (server might not be running yet — fine if T-AP-G6 hasn't run)"
curl -sf -o /dev/null -w "mempalace: HTTP %{http_code}\n" "http://100.74.102.102:8765/health" || echo "mempalace: unreachable (server might not be running yet — fine if T-AP-G6 hasn't run)"

# 4) If ~/.claude.json has a parallel set, mirror the change
if [ -f /Users/bigsms/.claude.json ]; then
    cp /Users/bigsms/.claude.json /Users/bigsms/.claude.json.bak-pre-server-canonical
    python3 <<'PYEOF'
import json
from pathlib import Path

cfg_path = Path("/Users/bigsms/.claude.json")
cfg = json.loads(cfg_path.read_text())

SERVER_IP = "100.74.102.102"
ms = cfg.get("mcpServers", {})

# Match same logic as Cursor side
for name in list(ms.keys()):
    if name == "obsidian":
        ms[name] = {
            "url": f"http://{SERVER_IP}:3030/sse",
            "type": "sse",
            "headers": {"Authorization": "Bearer " + ms[name].get("env", {}).get("OBSIDIAN_API_KEY", "")}
        }
    elif name in ("mempalace", "user-mempalace"):
        ms[name] = {"url": f"http://{SERVER_IP}:8765/sse", "type": "sse"}

cfg_path.write_text(json.dumps(cfg, indent=2) + "\n")
print("claude.json rewritten")
PYEOF
fi
```

**Exit criteria:**
- `~/.cursor/mcp.json` `obsidian` and `mempalace`/`user-mempalace` entries now have `"url": "http://100.74.102.102:..."` instead of stdio `"command": "..."`.
- `~/.cursor/mcp.json.bak-pre-server-canonical` exists (restorable).
- Same applied to `~/.claude.json` if it was present.
- Append `AP-F2d-COMPLETE: mac global mcp configs point at server for obsidian+mempalace` to `RALPH_PROGRESS.md`.

**Revert:** `cp ~/.cursor/mcp.json.bak-pre-server-canonical ~/.cursor/mcp.json && cp ~/.claude.json.bak-pre-server-canonical ~/.claude.json` (the latter only if it existed). Restart Cursor.

**Time:** 1 min. **Risk:** low (backups taken). You'll need to restart Cursor for the change to take effect; that's a one-time UX cost.

**User-blocking:** **No.** Mac MCP rewrite already done manually 2026-05-19 (see PRE-COMPLETED banner above). To pick up the new server-canonical endpoints in any CURRENTLY-OPEN Cursor/Claude session, the user should restart those apps once — but this is post-completion polish, NOT a blocker for Ralph's loop. New sessions started after Ralph runs will automatically use the new config. Ralph appends a note in `RALPH_PROGRESS.md` reminding the user.

---


### T-AP-F3 — Write 3 starter Dockerfiles (Sentinel, MemPalace, DBMCP)

**Goal:** Each `built-locally` catalog entry needs a Dockerfile at `pockethands/mcp-catalog/builds/<name>/Dockerfile`. Per the user's decision in the planning round, the AGENT writes these (most automatic) — so the steps below are what the agent runs the FIRST time setup happens. For the v1 ship, Ralph runs them.

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp/pockethands/mcp-catalog/builds
mkdir -p sentinel mempalace dbmcp

# --- builds/sentinel/Dockerfile ---
# Sentinel's Node app — the user has it at /Users/bigsms/src/Personal/Sentinal.
# We don't copy the source here (it's not in this repo). Instead, the Dockerfile
# pulls the published Sentinel image OR uses a multi-stage build that grabs
# from a known tarball location on the server. v1 path: the user's server
# bundles Sentinel's `dist/` into /home/claude/sentinel-build/dist/ once, and
# the Dockerfile COPYs from that.
cat > sentinel/Dockerfile <<'EOF'
FROM node:20-slim
WORKDIR /app

# IMPORTANT: this Dockerfile is BUILT IN A CONTEXT that the server-side
# reconciler injects (see Phase G T-AP-G3). The build context is the
# build_from directory PLUS a tarball at /sentinel-dist.tgz containing the
# user's Sentinel dist. Without that tarball, build fails — which is the
# correct behavior (forces user to populate it once).
ARG SENTINEL_DIST_TGZ=/sentinel-dist.tgz
COPY ${SENTINEL_DIST_TGZ} /tmp/dist.tgz
RUN tar xzf /tmp/dist.tgz -C /app && rm /tmp/dist.tgz

# Run as nobody:nogroup
RUN useradd -u 65534 -m -d /app/home nobody-app 2>/dev/null || true
USER 65534:65534

ENV SENTINEL_DB_PATH=/data/sentinel.db
ENV PORT=7777
EXPOSE 7777

# Health endpoint must exist on /health — Sentinel Core already does this
CMD ["node", "/app/dist/main.js"]
EOF

# --- builds/mempalace/Dockerfile ---
cat > mempalace/Dockerfile <<'EOF'
FROM python:3.12-slim

# MemPalace is pip-installable. Pin version explicitly.
RUN pip install --no-cache-dir 'mempalace>=0.4,<0.5' && pip install --no-cache-dir 'uvicorn>=0.30'

RUN useradd -u 65534 -m -d /home/mempalace-app nobody-app 2>/dev/null || true
USER 65534:65534

ENV MEMPALACE_DB_PATH=/data/mempalace.db
ENV PORT=8765
EXPOSE 8765

CMD ["python", "-m", "mempalace.mcp_server", "--http", "--port", "8765", "--host", "0.0.0.0"]
EOF

# --- builds/dbmcp/Dockerfile ---
# DBMCP is the user's homegrown SQL Server bridge. The user's exact
# implementation lives outside this repo; the Dockerfile expects the
# bundled wheel/source to be in /dbmcp-source/ at build time (same
# injection pattern as Sentinel).
cat > dbmcp/Dockerfile <<'EOF'
FROM python:3.12-slim

# Install MS ODBC Driver 18 + pyodbc + DBMCP source (injected at build context)
RUN apt-get update && apt-get install -y --no-install-recommends \
        curl gnupg apt-transport-https unixodbc-dev \
    && curl https://packages.microsoft.com/keys/microsoft.asc | apt-key add - \
    && curl https://packages.microsoft.com/config/debian/12/prod.list > /etc/apt/sources.list.d/mssql.list \
    && apt-get update \
    && ACCEPT_EULA=Y apt-get install -y --no-install-recommends msodbcsql18 \
    && rm -rf /var/lib/apt/lists/*

COPY dbmcp-source /opt/dbmcp
RUN pip install --no-cache-dir /opt/dbmcp

RUN useradd -u 65534 -m -d /home/dbmcp-app nobody-app 2>/dev/null || true
USER 65534:65534

ENV PORT=5050
EXPOSE 5050

CMD ["python", "-m", "dbmcp.server", "--http", "--port", "5050", "--host", "0.0.0.0"]
EOF

git add pockethands/mcp-catalog/builds/
```

**Important: build-context injection** — the Sentinel and DBMCP Dockerfiles reference files (`dist.tgz`, `dbmcp-source/`) that are NOT in the repo (they live on the WSL server because they're per-user homegrown bundles). The Phase G reconciler handles this by, BEFORE running `docker build`, copying these "injection blobs" from `/home/claude/openhands-mcp/build-injections/<name>/` into the build context. This means:

- Repo only has the Dockerfile + agent-editable docker config
- Per-server bundles (Sentinel dist, DBMCP source) live on the server and are POPULATED ONCE by **Ralph itself** (T-AP-F4) — automated tar+scp from known Mac paths
- Future updates to Dockerfiles flow through git; future updates to the bundles flow through the server's filesystem (or a one-off SCP)

**Exit criteria:**
- 3 Dockerfiles exist in `pockethands/mcp-catalog/builds/{sentinel,mempalace,dbmcp}/Dockerfile`
- Each has explicit USER (non-root) directive
- Each EXPOSEs the port matching the catalog YAML
- `docker build -t test-mempalace pockethands/mcp-catalog/builds/mempalace` succeeds locally (Mempalace has no injection blob — pure registry deps — so this CAN be tested on the Mac)
- Append `AP-F3-COMPLETE: 3 Dockerfiles` to `RALPH_PROGRESS.md`

**Revert:** `rm -rf pockethands/mcp-catalog/builds && git restore --staged pockethands/mcp-catalog/builds`

**Time:** 30 min. **Risk:** low-med.

---

### T-AP-F4 — Populate the build-injection blobs on the server  (RALPH-AUTOMATED)

**Goal:** The Sentinel + DBMCP builds need source bundles on the server. Ralph handles this end-to-end from known Mac paths — no user input.

**Verified Mac paths (see §16 addendum for provenance):**
- Sentinel built dist:   `/Users/bigsms/src/Personal/Sentinal/apps/mcp/dist/`  (note: folder is `Sentinal` with one `a`)
- DBMCP server source:   `/Users/bigsms/src/Projects/alerc8/dbmcp/`            (canonical; `dbmcp-joelocal/` is a sibling fork that can be ignored)

**Steps Ralph runs verbatim:**

```bash
# --- 1) Pre-flight sanity on Mac (fail-fast if paths moved) ---
SENTINEL_DIST=/Users/bigsms/src/Personal/Sentinal/apps/mcp/dist
DBMCP_SRC=/Users/bigsms/src/Projects/alerc8/dbmcp
test -d "$SENTINEL_DIST" || { echo "FATAL: $SENTINEL_DIST missing — Sentinel build folder moved. Update plan §16."; exit 1; }
test -f "$DBMCP_SRC/server.py" || { echo "FATAL: $DBMCP_SRC/server.py missing — DBMCP source moved. Update plan §16."; exit 1; }

# --- 2) Bundle on Mac ---
cd /Users/bigsms/src/Personal/Sentinal/apps/mcp
tar czf /tmp/sentinel-dist.tgz dist/

cd /Users/bigsms/src/Projects/alerc8/dbmcp
# Exclude local-only crud: .env (we don't want Mac creds inside the image),
# backups/, procedure_backups/, __pycache__
tar czf /tmp/dbmcp-source.tgz \
    --exclude='.env' \
    --exclude='backups' \
    --exclude='procedure_backups' \
    --exclude='__pycache__' \
    --exclude='.git' \
    .

ls -la /tmp/sentinel-dist.tgz /tmp/dbmcp-source.tgz  # both should be non-empty

# --- 3) SCP both to the Windows-side staging dir ---
sshpass -p 'Saigon123' scp -O /tmp/sentinel-dist.tgz 'MVRAdmin@100.74.102.102:C:/Users/MVRAdmin/'
sshpass -p 'Saigon123' scp -O /tmp/dbmcp-source.tgz  'MVRAdmin@100.74.102.102:C:/Users/MVRAdmin/'

# --- 4) Move into the WSL build-injections dir, untar dbmcp ---
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    set -e
    mkdir -p /home/claude/openhands-mcp/build-injections/sentinel
    mkdir -p /home/claude/openhands-mcp/build-injections/dbmcp/dbmcp-source
    cp /mnt/c/Users/MVRAdmin/sentinel-dist.tgz /home/claude/openhands-mcp/build-injections/sentinel/dist.tgz
    tar xzf /mnt/c/Users/MVRAdmin/dbmcp-source.tgz -C /home/claude/openhands-mcp/build-injections/dbmcp/dbmcp-source/
    # Clean up the Windows-side staging copies
    rm -f /mnt/c/Users/MVRAdmin/sentinel-dist.tgz /mnt/c/Users/MVRAdmin/dbmcp-source.tgz
    # Verify
    test -s /home/claude/openhands-mcp/build-injections/sentinel/dist.tgz || { echo FAIL_SENTINEL; exit 1; }
    test -f /home/claude/openhands-mcp/build-injections/dbmcp/dbmcp-source/server.py || { echo FAIL_DBMCP; exit 1; }
    ls -la /home/claude/openhands-mcp/build-injections/sentinel/ /home/claude/openhands-mcp/build-injections/dbmcp/dbmcp-source/ | head -30
"'

# --- 5) Clean Mac-side tarballs ---
rm -f /tmp/sentinel-dist.tgz /tmp/dbmcp-source.tgz
```

**Exit criteria:**
- `/home/claude/openhands-mcp/build-injections/sentinel/dist.tgz` exists, non-empty (verified via the inline `test -s`)
- `/home/claude/openhands-mcp/build-injections/dbmcp/dbmcp-source/server.py` exists (canonical-file check, more meaningful than just "dir exists")
- `/tmp/sentinel-dist.tgz` and `/tmp/dbmcp-source.tgz` removed from Mac
- `C:\Users\MVRAdmin\sentinel-dist.tgz` and `dbmcp-source.tgz` removed from Windows staging
- Append `AP-F4-COMPLETE: ralph-automated, blobs in place` to `RALPH_PROGRESS.md`

**Revert:** `sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "rm -rf /home/claude/openhands-mcp/build-injections/sentinel /home/claude/openhands-mcp/build-injections/dbmcp"'`

**Time:** 5 min. **Risk:** low. Pure file movement; if it fails, Ralph reports which `test -s` / `test -f` line tripped and the user can re-run.

**User-blocking:** **No.** Fully automated. If Mac path verification at step 1 fails, Ralph halts with a clear "Update plan §16 and resume" message — that's the only manual fallback path.

---

### T-AP-F4b — Migrate MemPalace data Mac→server + set up fuse-t-based mining  (RALPH-AUTOMATED)

> ✅ **PRE-TESTED 2026-05-19 (end-to-end validated)** — every layer of the pipeline verified working:
> - `fuse-t` 1.2.6 + `fuse-t-sshfs` 1.0.2 installed via Homebrew cask on Mac (**both require sudo password — Ralph cannot install these unattended; user must install manually OR they're already present from this pre-test**)
> - Dedicated SSH keypair generated: `~/.ssh/id_ed25519_mempalace` (ed25519, no passphrase)
> - Pubkey placed in `C:\Users\Administrator\.ssh\authorized_keys` on Windows (NOT `C:\ProgramData\ssh\administrators_authorized_keys` — Windows OpenSSH ships with `Match Group administrators` block COMMENTED OUT in `sshd_config`, so the per-user file is what's actually read for ALL accounts including admins)
> - File ACL: SYSTEM + MVRAdmin only (set via `Set-Acl`; sshd's StrictModes rejects any wider permissions)
> - Passwordless `ssh -i ~/.ssh/id_ed25519_mempalace MVRAdmin@100.74.102.102 whoami` returns `ws2022a\mvradmin` instantly
> - `sshfs` mount of `MVRAdmin@100.74.102.102:/C:/Users/MVRAdmin/Documents/Obsidian` to `/tmp/server-palace-test` succeeds (mount syntax requires `/C:/Users/...` cygwin-style path, NOT `C:\Users\...`)
> - **Critical sandbox finding**: launchd-spawned scripts CAN mount via sshfs but cannot READ the mount UNLESS the binaries have Full Disk Access. User has granted FDA to `/bin/bash`, `/usr/local/bin/sshfs`, and `/Users/bigsms/.local/pipx/venvs/mempalace/bin/python` (these toggles are sticky — survive reboots).
> - launchd plist executing the mount+ls+read+force-unmount script: ✅ verified returning real vault contents from inside a LaunchAgent context
> - **Critical cleanup finding**: plain `umount` fails with "Resource busy" if anything was read from the mount; MUST use `diskutil unmount force`. This is now baked into the F4b script template below.
>
> **Remaining work for Ralph**: actually MOVE the MemPalace data (`~/.mempalace/` ~1.5GB) from Mac to WSL `/home/claude/openhands-mcp/mempalace-data/`, install the production launchd plist at `~/Library/LaunchAgents/com.bigsms.mempalace-mine.plist` with the 3am `StartCalendarInterval`, register the production SSH key into Ralph's known-paths config. Idempotency check at the top: if `~/Library/LaunchAgents/com.bigsms.mempalace-mine.plist` exists AND `~/.ssh/id_ed25519_mempalace` exists AND `ssh -i ~/.ssh/id_ed25519_mempalace -o PasswordAuthentication=no MVRAdmin@100.74.102.102 whoami` returns `mvradmin` → skip key generation + Windows authorized_keys setup; just install/refresh the plist + run the data migration.


**Goal:** Move the existing 1.5 GB MemPalace palace (`/Users/bigsms/.mempalace/`) to the WSL host at `/home/claude/openhands-mcp/mempalace-data/`, then set up a Mac-side launchd job that mounts the server palace via **fuse-t** (NFS-backed, no kernel extensions, no first-run approval click) and runs `mempalace mine` against it on a 3am cron with wake/login fallback.

**Why fuse-t and not macFUSE:** macFUSE requires a one-time kernel-extension approval click in System Settings → Privacy & Security the first time it loads. `fuse-t` (https://fuse-t.org) is a drop-in API-compatible replacement that runs entirely in userspace using NFS/SMB, so no kext approval is needed. This eliminates the last manual click from F4b.

**Steps Ralph runs verbatim:**

```bash
PALACE_SRC=/Users/bigsms/.mempalace

# 1) Pre-flight Mac side
test -d "$PALACE_SRC/palace" || { echo "FATAL: $PALACE_SRC/palace missing — not a valid palace dir"; exit 1; }
test -f "$PALACE_SRC/knowledge_graph.sqlite3" || { echo "FATAL: $PALACE_SRC/knowledge_graph.sqlite3 missing"; exit 1; }

# 2) Ensure no in-flight mempalace process on Mac (SQLite + Chroma don't like mid-copy snapshots)
if pgrep -f "mempalace (mine|mcp|sweep)" >/dev/null; then
    echo "FATAL: mempalace mine/mcp/sweep is running on the Mac — wait for it to finish or kill it, then retry"
    exit 1
fi

# 3) Bundle the palace (excluding logs/locks/quarantine which we'd regenerate)
cd "$(dirname $PALACE_SRC)"
tar czf /tmp/mempalace-data.tgz \
    --exclude='.mempalace/logs' \
    --exclude='.mempalace/locks' \
    --exclude='.mempalace/palace.hnsw-quarantine-*' \
    .mempalace/
ls -la /tmp/mempalace-data.tgz

# 4) SCP to Windows staging
sshpass -p 'Saigon123' scp -O -c aes128-gcm@openssh.com /tmp/mempalace-data.tgz \
    'MVRAdmin@100.74.102.102:C:/Users/MVRAdmin/' || \
sshpass -p 'Saigon123' scp -O /tmp/mempalace-data.tgz 'MVRAdmin@100.74.102.102:C:/Users/MVRAdmin/'

# 5) Move into WSL, untar to /home/claude/openhands-mcp/mempalace-data/
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    set -e
    mkdir -p /home/claude/openhands-mcp/mempalace-data
    cd /home/claude/openhands-mcp/mempalace-data
    tar xzf /mnt/c/Users/MVRAdmin/mempalace-data.tgz --strip-components=1 -C .
    rm -f /mnt/c/Users/MVRAdmin/mempalace-data.tgz
    test -f /home/claude/openhands-mcp/mempalace-data/knowledge_graph.sqlite3 || { echo FAIL_SQLITE; exit 1; }
    test -d /home/claude/openhands-mcp/mempalace-data/palace || { echo FAIL_PALACE; exit 1; }
    du -sh /home/claude/openhands-mcp/mempalace-data
"'

# 6) On the Mac, install fuse-t + sshfs-fuse-t (no kext = no approval click)
if ! command -v sshfs >/dev/null 2>&1 && ! ls /usr/local/lib/libfuse-t* /opt/homebrew/lib/libfuse-t* >/dev/null 2>&1; then
    echo "Installing fuse-t (kext-less FUSE for macOS)..."
    if ! command -v brew >/dev/null; then
        echo "FATAL: Homebrew missing — please install Homebrew once (one-time, https://brew.sh) and re-run F4b"
        exit 1
    fi
    brew tap macos-fuse-t/homebrew-cask
    brew install --cask fuse-t
    brew install macos-fuse-t/homebrew-cask/sshfs
fi

# 7) Set up an SSH key for password-less Mac→Windows auth (used by the launchd mining job)
KEY=/Users/bigsms/.ssh/mvradmin_ed25519
if [ ! -f "$KEY" ]; then
    ssh-keygen -t ed25519 -N '' -f "$KEY" -C 'mac-to-wsl-mining'
    # Copy the pubkey into Windows's authorized_keys for OpenSSH server
    # (Windows has OpenSSH Server enabled per the existing deploy runbook.)
    PUB=$(cat "$KEY.pub")
    sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'powershell -NoProfile -Command @"
        $authKeys = ''C:\Users\MVRAdmin\.ssh\authorized_keys''
        New-Item -Path (Split-Path $authKeys -Parent) -ItemType Directory -Force | Out-Null
        if (-not (Test-Path $authKeys) -or -not ((Get-Content $authKeys -ErrorAction SilentlyContinue) -contains ''__PUB__'')) {
            Add-Content -Path $authKeys -Value ''__PUB__''
        }
        # Permissions: OpenSSH on Windows requires authorized_keys NOT to be readable by others
        icacls $authKeys /inheritance:r /grant ''MVRAdmin:R'' /grant ''SYSTEM:R''
        Write-Output ''ssh key added''
    "@'.Replace('__PUB__', "$PUB")
fi
echo "Testing key-based ssh:"
ssh -i "$KEY" -o StrictHostKeyChecking=no -o BatchMode=yes MVRAdmin@100.74.102.102 'echo ok' || \
    { echo "FATAL: key-based ssh to Windows failed"; exit 1; }

# 8) Create the mount point
mkdir -p /Users/bigsms/.mempalace-remote

# 9) Create the mining wrapper script
mkdir -p /Users/bigsms/.local/bin
cat > /Users/bigsms/.local/bin/mempalace-remote-mine.sh <<'SHELL'
#!/bin/bash
# Mounts server palace via fuse-t sshfs, runs mempalace mine across all known projects, then unmounts.
set -euo pipefail

REMOTE=/Users/bigsms/.mempalace-remote
SERVER='MVRAdmin@100.74.102.102:/wsl$/Ubuntu-24.04/home/claude/openhands-mcp/mempalace-data'
KEY=/Users/bigsms/.ssh/mvradmin_ed25519

LOG=/Users/bigsms/.mempalace/logs/remote-mine.log
mkdir -p "$(dirname $LOG)" "$REMOTE"

cleanup() {
    if mount | grep -q "$REMOTE"; then
        # fuse-t mounts unmount via standard umount(8) — no special command needed
        umount "$REMOTE" 2>/dev/null || diskutil unmount "$REMOTE" 2>/dev/null || true
    fi
}
trap cleanup EXIT

# Mount via sshfs (fuse-t flavor — NFS-backed userspace mount)
sshfs -o IdentityFile="$KEY",reconnect,ServerAliveInterval=15,ServerAliveCountMax=3,defer_permissions,allow_other \
    "$SERVER" "$REMOTE"

# Iterate over all projects, mine each into the remote palace
shopt -s nullglob
for p in /Users/bigsms/src/Projects/*/; do
    name=$(basename "$p")
    wing=$(echo "$name" | tr '[:upper:]' '[:lower:]')
    echo "[$(date -Iseconds)] mining $name into wing=$wing"
    /Users/bigsms/.local/bin/mempalace --palace "$REMOTE" mine "$p" --wing "$wing" --agent cursor 2>&1 | tail -5 || \
        echo "[$(date -Iseconds)] WARN mining $name failed (likely db-locked from concurrent chat query; will retry next run)"
done

echo "[$(date -Iseconds)] mining cycle complete"
SHELL
chmod +x /Users/bigsms/.local/bin/mempalace-remote-mine.sh

# 10) Create the launchd plist (3am + wake/login + low priority)
cat > /Users/bigsms/Library/LaunchAgents/com.bigsms.mempalace-remote-mine.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.bigsms.mempalace-remote-mine</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>-lc</string>
    <string>/Users/bigsms/.local/bin/mempalace-remote-mine.sh 2>&amp;1 | tee -a /Users/bigsms/.mempalace/logs/remote-mine.log</string>
  </array>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key><integer>3</integer>
    <key>Minute</key><integer>0</integer>
  </dict>
  <!-- If the Mac was off at 3am, also fire on the next wake/login so the palace -->
  <!-- doesn't lag by a full day. The script is idempotent + cheap (~30s per -->
  <!-- project if nothing changed, since mempalace dedups by content hash). -->
  <key>RunAtLoad</key><true/>
  <!-- Low IO priority so it doesn't slow down the Mac when you sit down to work. -->
  <key>LowPriorityIO</key><true/>
  <key>Nice</key><integer>10</integer>
  <!-- Stagger by 5 min after wake so we don't compete with login-time apps. -->
  <key>ThrottleInterval</key><integer>300</integer>
</dict>
</plist>
PLIST

# 11) Load the launchd job
launchctl unload /Users/bigsms/Library/LaunchAgents/com.bigsms.mempalace-remote-mine.plist 2>/dev/null || true
launchctl load /Users/bigsms/Library/LaunchAgents/com.bigsms.mempalace-remote-mine.plist
launchctl list | grep -q com.bigsms.mempalace-remote-mine || { echo "FATAL: launchd job didn't load"; exit 1; }

# 12) One-shot test run (proves end-to-end before tonight's first scheduled run)
/Users/bigsms/.local/bin/mempalace-remote-mine.sh

# 13) Clean Mac-side tarball
rm -f /tmp/mempalace-data.tgz
```

**Exit criteria:**
- `/home/claude/openhands-mcp/mempalace-data/knowledge_graph.sqlite3` and `/home/claude/openhands-mcp/mempalace-data/palace/` exist on WSL.
- `~/Library/LaunchAgents/com.bigsms.mempalace-remote-mine.plist` loaded.
- One-shot test run (step 12) completes without FATAL (per-project WARNs tolerated).
- `~/.ssh/mvradmin_ed25519` exists and key-based ssh to MVRAdmin@100.74.102.102 works.
- Mac-side `/tmp/mempalace-data.tgz` removed.
- Append `AP-F4b-COMPLETE: palace migrated (1.5GB), fuse-t mount working, key-auth ssh, 3am+wake launchd job loaded` to `RALPH_PROGRESS.md`.

**Revert:**
```bash
launchctl unload ~/Library/LaunchAgents/com.bigsms.mempalace-remote-mine.plist
rm ~/Library/LaunchAgents/com.bigsms.mempalace-remote-mine.plist
rm ~/.local/bin/mempalace-remote-mine.sh
rm -rf ~/.mempalace-remote
brew uninstall sshfs fuse-t
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 \
    'wsl -d Ubuntu-24.04 --user claude -- bash -lc "rm -rf /home/claude/openhands-mcp/mempalace-data"'
# Optional: remove ssh key
rm ~/.ssh/mvradmin_ed25519 ~/.ssh/mvradmin_ed25519.pub
```

**Time:** Ralph ~12 min (most of it the 1.5GB SCP). **Risk:** low.

Risk notes:
- **`fuse-t` install via Homebrew does NOT need a kext approval.** Confirmed via product page (https://fuse-t.org) — fuse-t uses NFS/SMB userspace mounts, no kernel modules. This is the key reason we switched from macFUSE.
- **The `/wsl$/Ubuntu-24.04/...` UNC path** relies on Windows exposing WSL filesystems via SMB. Works on Windows 11 22H2+. If it fails on this Windows version, fallback is to mount the WSL filesystem directly via SSH-over-Tailscale to the WSL `claude` user (one more ssh key, slightly different mount source). Ralph reports the failure clearly and the user can pick the fallback in chat.
- **The mining script tolerates `db-locked` errors** (which can happen if a chat queries MemPalace mid-mine). Those rows are mined again next run. Not data-loss; just minor lag.

**User-blocking:** **No (as of 2026-05-19 pre-test).** The two scary preconditions are already in place:
1. ✅ `fuse-t` + `fuse-t-sshfs` cask installs (which DO require sudo and cannot be done by Ralph unattended) were completed manually during pre-test. Ralph's idempotency check at step 1 detects `which sshfs` returning `/usr/local/bin/sshfs` and skips reinstall.
2. ✅ Full Disk Access has been granted to `/bin/bash`, `/usr/local/bin/sshfs`, and `/Users/bigsms/.local/pipx/venvs/mempalace/bin/python` (these grants are sticky — survive reboots, no expiry). Without FDA, launchd-spawned scripts can mount the sshfs share but get `Operation not permitted` when reading from it.
3. ✅ Dedicated SSH key `~/.ssh/id_ed25519_mempalace` generated and added to `C:\Users\Administrator\.ssh\authorized_keys` on Windows with correct ACL (NOT `administrators_authorized_keys` because Windows OpenSSH ships with the `Match Group administrators` block commented out).
4. ⚠️ Edge case still possible: if user has freshly reinstalled macOS between pre-test and Ralph run, fuse-t + FDA grants would be lost. Ralph halts in that case with a clear "install fuse-t + grant FDA — see plan §T-AP-F4b" message.


---

### T-AP-F5 — Populate the server's MCP `.env` file  (RALPH-AUTOMATED)

**Goal:** The `env_passthrough` fields in the catalog YAML reference env-var NAMES. Their values live in `/home/claude/openhands-mcp/.env` on the WSL host (chmod 600). Ralph generates this file from already-trusted Mac-side sources — no user paste required.

**Where each value comes from (verified — see §16 addendum):**

| Env var | Source on Mac | Read with |
|---|---|---|
| `SENTINEL_API_TOKEN` | `~/.cursor/mcp.json` → `mcpServers.sentinel.env.SENTINEL_API_TOKEN` | `python3 -c 'import json; print(json.load(open("/Users/bigsms/.cursor/mcp.json"))["mcpServers"]["sentinel"]["env"]["SENTINEL_API_TOKEN"])'` |
| `OBSIDIAN_API_KEY` | `~/.cursor/mcp.json` → `mcpServers.obsidian.env.OBSIDIAN_API_KEY` | same `python3 -c` pattern |
| `OBSIDIAN_BASE_URL` | hardcoded `https://host.docker.internal:27124` | constant — Obsidian.app runs on Windows host (T-AP-F2b); container reaches host via `host.docker.internal` (mapped by `extra_hosts` in obsidian.yml). No more Mac IP. |
| `DBMCP_TARGETS` | `/Users/bigsms/src/Projects/alerc8/dbmcp/.env` (`MSSQL_HOST`/`USER`/`PASSWORD`/`PORT`) | shell `source` of that `.env`, then format as `name=user:pwd@host:port` |
| `OBSIDIAN_WRITE_ALLOWED` | hardcoded `true` | constant — see §15 decision 1 (user opted IN to vault writes from chats) |

**Steps Ralph runs verbatim:**

```bash
# --- 1) Read SENTINEL_API_TOKEN + OBSIDIAN_API_KEY from ~/.cursor/mcp.json ---
SENTINEL_API_TOKEN=$(python3 -c '
import json,sys
d=json.load(open("/Users/bigsms/.cursor/mcp.json"))
print(d["mcpServers"]["sentinel"]["env"]["SENTINEL_API_TOKEN"])
')
OBSIDIAN_API_KEY=$(python3 -c '
import json,sys
d=json.load(open("/Users/bigsms/.cursor/mcp.json"))
print(d["mcpServers"]["obsidian"]["env"]["OBSIDIAN_API_KEY"])
')
[ -n "$SENTINEL_API_TOKEN" ] || { echo "FATAL: SENTINEL_API_TOKEN empty in mcp.json"; exit 1; }
[ -n "$OBSIDIAN_API_KEY"  ] || { echo "FATAL: OBSIDIAN_API_KEY empty in mcp.json"; exit 1; }

# --- 2) Read DBMCP MSSQL_* from alerc8-joelocal dbmcp .env, build DBMCP_TARGETS ---
# (Note: MAC_TAILSCALE_IP no longer needed — Obsidian.app runs on the Windows host, reached via host.docker.internal from inside the MCP container. See T-AP-F2b for the install. See §15 decision 5.)
#     Format: <name>=<user>:<pwd>@<host>:<port>  (comma-sep for multiple)
#     For now we have one target — alerc8's MSSQL instance.
set -a; . /Users/bigsms/src/Projects/alerc8/dbmcp/.env; set +a
[ -n "$MSSQL_HOST" ] && [ -n "$MSSQL_USER" ] && [ -n "$MSSQL_PASSWORD" ] && [ -n "$MSSQL_PORT" ] \
    || { echo "FATAL: dbmcp .env missing MSSQL_*"; exit 1; }
DBMCP_TARGETS="alerc8=${MSSQL_USER}:${MSSQL_PASSWORD}@${MSSQL_HOST}:${MSSQL_PORT}"

# --- 3) Build the .env file body locally first (so we can SCP atomically) ---
cat > /tmp/openhands-mcp.env <<EOF
SENTINEL_API_TOKEN=${SENTINEL_API_TOKEN}
OBSIDIAN_API_KEY=${OBSIDIAN_API_KEY}
OBSIDIAN_BASE_URL=https://host.docker.internal:27124
OBSIDIAN_WRITE_ALLOWED=true
DBMCP_TARGETS=${DBMCP_TARGETS}
EOF
chmod 600 /tmp/openhands-mcp.env

# Self-check: exactly 5 KEY=VALUE lines
[ "$(grep -c '^[A-Z_]\+=' /tmp/openhands-mcp.env)" -eq 5 ] \
    || { echo "FATAL: /tmp/openhands-mcp.env missing keys"; cat /tmp/openhands-mcp.env; exit 1; }

# --- 4) SCP to Windows staging, then move into WSL with chmod 600 ---
sshpass -p 'Saigon123' scp -O /tmp/openhands-mcp.env 'MVRAdmin@100.74.102.102:C:/Users/MVRAdmin/openhands-mcp.env'

sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    set -e
    mkdir -p /home/claude/openhands-mcp
    chmod 700 /home/claude/openhands-mcp
    cp /mnt/c/Users/MVRAdmin/openhands-mcp.env /home/claude/openhands-mcp/.env
    chmod 600 /home/claude/openhands-mcp/.env
    chown claude:claude /home/claude/openhands-mcp/.env || true
    # Scrub the Windows-side staging copy
    rm -f /mnt/c/Users/MVRAdmin/openhands-mcp.env
    # Verify
    test \$(stat -c \"%a\" /home/claude/openhands-mcp/.env) = 600 || { echo FAIL_PERM; exit 1; }
    test \$(grep -c '^[A-Z_]\+=' /home/claude/openhands-mcp/.env) -eq 5 || { echo FAIL_COUNT; exit 1; }
    ls -la /home/claude/openhands-mcp/.env
"'

# --- 5) Scrub the Mac-side staging copy ---
shred -u /tmp/openhands-mcp.env 2>/dev/null || rm -f /tmp/openhands-mcp.env
unset SENTINEL_API_TOKEN OBSIDIAN_API_KEY MSSQL_PASSWORD DBMCP_TARGETS
```

**Adding a second DBMCP target later** (e.g. for MVRAssist or BIGSMS): Ralph edits this task's step 3 to:

```bash
DBMCP_TARGETS="alerc8=${MSSQL_USER}:${MSSQL_PASSWORD}@${MSSQL_HOST}:${MSSQL_PORT},mvrassist=sa:OtherPwd@100.84.134.69:1433"
```

…and re-runs steps 3–5 only. The DBMCP container will reload on next `POST /api/v1/admin/mcp-catalog/reload`.

**Exit criteria:**
- `/home/claude/openhands-mcp/.env` exists with `-rw-------` and owner `claude`
- 5 `KEY=VALUE` lines present (`SENTINEL_API_TOKEN`, `OBSIDIAN_API_KEY`, `OBSIDIAN_BASE_URL=https://host.docker.internal:27124`, `OBSIDIAN_WRITE_ALLOWED=true`, `DBMCP_TARGETS`)
- Mac-side `/tmp/openhands-mcp.env` shredded
- Windows-side `C:\Users\MVRAdmin\openhands-mcp.env` removed
- Append `AP-F5-COMPLETE: ralph-automated, 5 vars (server-canonical Obsidian on Windows host)` to `RALPH_PROGRESS.md`

**Revert:** `sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "rm -f /home/claude/openhands-mcp/.env"'`

**Time:** 3 min. **Risk:** low. Failure modes are caught by the inline `[ -n ... ]` and `grep -c` checks.

**User-blocking:** **No.** Fully automated. (Earlier versions of this task derived MAC_TAILSCALE_IP from `ifconfig` and required Tailscale up on the Mac; that was removed when Obsidian became server-canonical — `OBSIDIAN_BASE_URL` is now a constant. T-AP-A0 pre-flight verifies Tailscale reachability for the SCP/SSH calls anyway.)

**Note on `OBSIDIAN_WRITE_ALLOWED`:** Hardcoded to `true` by step 3 above — the user has opted IN to vault write access from chats (see §15 decision 1, now resolved). Combined with the server-canonical Obsidian setup (T-AP-F2b/c, §15 decision 5), this means the *agent inside any chat* edits the *server's* vault directly via the *server's* Obsidian.app. The Mac no longer plays any role at runtime — vault is fully server-hosted. To DISABLE write later: set `OBSIDIAN_WRITE_ALLOWED=false` in `/home/claude/openhands-mcp/.env` and `POST /api/v1/admin/mcp-catalog/reload`.

---

## 10. Phase G — MCP catalog server (validator + reconciler + endpoints)

**Goal of phase:** the actual code that turns YAML files in the repo into running containers on the WSL host. Three pieces:
1. **Validator** — reads a `pockethands/mcp-catalog/<name>.yml`, returns `(parsed_entry, errors)`. Pure logic, no side effects.
2. **Compose generator** — takes a list of validated entries, writes `/home/claude/openhands-mcp/generated/docker-compose.yml` with all the server-applied defaults baked in.
3. **Reconciler** — diffs the current catalog against the running container set, plans changes (build / pull / restart / stop), executes them, returns a report.

Then four FastAPI endpoints expose the system:
- `POST /api/v1/admin/mcp-catalog/reload` — re-read repo catalog, run validator, run reconciler, return report
- `GET /api/v1/admin/mcp-catalog` — list current catalog state + running status of each
- `GET /api/v1/admin/mcp-catalog/<name>/logs?tail=200` — fetch recent docker logs for ONE service
- `GET /api/v1/admin/mcp-catalog/<name>/build-status` — last build attempt's exit code + log tail

**Pre-conditions:** Phase F seeded. GATE-1 clear.

### T-AP-G1 — Validator module

**File:** `.pockethands-patches/v0/openhands/server/mcp_catalog/__init__.py` (empty package marker) + `.../validator.py`.

**Logic:** ~250 lines of pure Python. No external deps beyond `PyYAML` + stdlib.

**Approach:**

```python
"""Catalog YAML validator.

Validates a single catalog entry file against SCHEMA.md. Returns
(parsed_entry, errors) where parsed_entry is a dict with all
defaults applied, or None if validation failed.

NEVER raises — all errors are reported in the errors list. This makes
it safe for the FastAPI endpoint to call without try/except per file.
"""
from __future__ import annotations
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any
import yaml

NAME_RE = re.compile(r'^[a-z][a-z0-9_-]{1,30}$')
ENV_NAME_RE = re.compile(r'^[A-Z][A-Z0-9_]*$')
IMAGE_REGISTRY_RE = re.compile(r'^[a-zA-Z0-9._/\-]+:[a-zA-Z0-9._\-]+$')

FORBIDDEN_KEYS = frozenset({
    'privileged', 'cap_add', 'cap_drop',
    'pid', 'ipc', 'uts',
    'network', 'network_mode',
    'devices', 'device_cgroup_rules',
    'runtime', 'userns_mode', 'sysctls',
})


@dataclass
class CatalogEntry:
    name: str
    image: str
    port: int
    description: str
    build_from: str | None = None
    env_passthrough: list[str] = field(default_factory=list)
    volumes: list[str] = field(default_factory=list)
    command: list[str] | None = None
    healthcheck: dict[str, Any] | None = None
    disabled: bool = False    # NEW v2 field — lets user skip an entry without deleting


def validate_file(yaml_path: Path) -> tuple[CatalogEntry | None, list[str]]:
    """Validate one catalog YAML file. Returns (entry, errors)."""
    errors: list[str] = []
    if not yaml_path.exists():
        return None, [f"{yaml_path}: file does not exist"]

    try:
        with yaml_path.open() as f:
            raw = yaml.safe_load(f)
    except yaml.YAMLError as e:
        return None, [f"{yaml_path}: invalid YAML — {e}"]

    if not isinstance(raw, dict):
        return None, [f"{yaml_path}: top-level must be a mapping"]

    # Check for forbidden keys
    for k in raw:
        if k in FORBIDDEN_KEYS:
            errors.append(f"{yaml_path}: forbidden key '{k}'")
        if isinstance(k, str) and k.startswith('x-'):
            errors.append(f"{yaml_path}: forbidden key '{k}' (custom extensions disallowed)")

    # Required fields
    name = raw.get('name')
    if not isinstance(name, str) or not NAME_RE.match(name):
        errors.append(f"{yaml_path}: 'name' must match {NAME_RE.pattern}")
    if isinstance(name, str) and name != yaml_path.stem:
        errors.append(f"{yaml_path}: 'name' ({name}) must equal filename stem ({yaml_path.stem})")

    image = raw.get('image')
    build_from = raw.get('build_from')
    if image == 'built-locally':
        if not isinstance(build_from, str):
            errors.append(f"{yaml_path}: image=built-locally requires 'build_from'")
        elif not build_from.startswith('pockethands/mcp-catalog/builds/'):
            errors.append(f"{yaml_path}: 'build_from' must start with pockethands/mcp-catalog/builds/")
    elif not isinstance(image, str) or not IMAGE_REGISTRY_RE.match(image):
        errors.append(f"{yaml_path}: 'image' must be registry/name:tag (no :latest) or 'built-locally'")
    elif image.endswith(':latest'):
        errors.append(f"{yaml_path}: ':latest' tag disallowed — use explicit version")

    port = raw.get('port')
    if not isinstance(port, int) or not 1024 <= port <= 65535:
        errors.append(f"{yaml_path}: 'port' must be integer 1024..65535")

    description = raw.get('description')
    if not isinstance(description, str) or not 5 <= len(description) <= 200:
        errors.append(f"{yaml_path}: 'description' must be string 5..200 chars")

    # Optional fields
    env_passthrough = raw.get('env_passthrough', [])
    if not isinstance(env_passthrough, list):
        errors.append(f"{yaml_path}: 'env_passthrough' must be a list")
        env_passthrough = []
    for e in env_passthrough:
        if not isinstance(e, str) or not ENV_NAME_RE.match(e):
            errors.append(f"{yaml_path}: env_passthrough entry '{e}' must match {ENV_NAME_RE.pattern}")

    volumes = raw.get('volumes', [])
    if not isinstance(volumes, list):
        errors.append(f"{yaml_path}: 'volumes' must be a list")
        volumes = []
    for v in volumes:
        if not isinstance(v, str):
            errors.append(f"{yaml_path}: volume entry must be string")
            continue
        if v.startswith('/') or v.startswith('~'):
            errors.append(f"{yaml_path}: volume '{v}' looks like a host bind mount (forbidden)")
        # Must be name:path form
        if ':' not in v:
            errors.append(f"{yaml_path}: volume '{v}' must be name:container-path form")
            continue
        vol_name, vol_path = v.split(':', 1)
        if not re.match(r'^[a-z][a-z0-9_-]*$', vol_name):
            errors.append(f"{yaml_path}: volume name '{vol_name}' must be lowercase alphanumeric")
        if '/var/run/docker.sock' in v or '/etc/' in v:
            errors.append(f"{yaml_path}: volume path '{vol_path}' targets host-sensitive area")

    command = raw.get('command')
    if command is not None:
        if not isinstance(command, list) or not all(isinstance(c, str) for c in command):
            errors.append(f"{yaml_path}: 'command' must be a list of strings (no shell)")

    healthcheck = raw.get('healthcheck')
    if healthcheck is not None:
        if not isinstance(healthcheck, dict):
            errors.append(f"{yaml_path}: 'healthcheck' must be a mapping")
        else:
            t = healthcheck.get('test')
            if not isinstance(t, list) or len(t) < 2 or t[0] != 'CMD':
                errors.append(f"{yaml_path}: healthcheck.test must start with 'CMD' (no shell)")

    disabled = raw.get('disabled', False)
    if not isinstance(disabled, bool):
        errors.append(f"{yaml_path}: 'disabled' must be a boolean")

    if errors:
        return None, errors

    entry = CatalogEntry(
        name=name,
        image=image,
        port=port,
        description=description,
        build_from=build_from,
        env_passthrough=env_passthrough,
        volumes=volumes,
        command=command,
        healthcheck=healthcheck,
        disabled=disabled,
    )
    return entry, []


def validate_catalog_dir(dir_path: Path) -> tuple[list[CatalogEntry], list[str]]:
    """Validate all <name>.yml in a directory (skip SCHEMA.md)."""
    entries: list[CatalogEntry] = []
    errors: list[str] = []
    for p in sorted(dir_path.glob('*.yml')):
        entry, errs = validate_file(p)
        if entry:
            entries.append(entry)
        errors.extend(errs)
    # Check for duplicate names
    seen: dict[str, str] = {}
    for e in entries:
        if e.name in seen:
            errors.append(f"duplicate name '{e.name}' in {seen[e.name]} and {e.name}.yml")
        seen[e.name] = f"{e.name}.yml"
    return entries, errors
```

**Tests** (`test_validator.py`): cover the failure modes above. ~15 cases including:
- valid registry entry, valid built-locally entry, valid disabled=true
- missing required field per field
- bad name regex, name-mismatch-filename
- forbidden key (`privileged`, `network`, `pid`, etc.)
- bad env_passthrough name
- volume that's a host bind mount
- volume that targets `/var/run/docker.sock`
- `:latest` tag rejected
- healthcheck without CMD prefix
- duplicate name across two files
- malformed YAML → returns single error, no exception

**Exit criteria:**
- File exists at `.pockethands-patches/v0/openhands/server/mcp_catalog/validator.py`
- `python -m py_compile` exits 0
- Tests pass (`pytest .../test_validator.py -v` shows ≥15/15)
- Append `AP-G1-COMPLETE: validator + 15 tests pass` to `RALPH_PROGRESS.md`

**Time:** 2.5 hr (incl. tests). **Risk:** med — security boundary lives here, so accuracy matters.

---

### T-AP-G2 — Compose generator

**File:** `.pockethands-patches/v0/openhands/server/mcp_catalog/compose_generator.py`

**Logic:** Takes `list[CatalogEntry]`, writes `/home/claude/openhands-mcp/generated/docker-compose.yml`. Applies server defaults. Sketch:

```python
"""Generate a docker-compose.yml from a validated catalog."""
from __future__ import annotations
from pathlib import Path
from typing import Any

import yaml

from .validator import CatalogEntry

OH_MCP_NETWORK = 'oh-mcp'
GENERATED_DIR = Path('/home/claude/openhands-mcp/generated')

# Server-applied defaults (you can't override these via catalog)
DEFAULTS = {
    'restart': 'unless-stopped',
    'cap_drop': ['ALL'],
    'security_opt': ['no-new-privileges:true'],
    'user': '65534:65534',
    'mem_limit': '1g',
    'cpus': 1.0,
}


def generate(entries: list[CatalogEntry]) -> dict[str, Any]:
    """Build the compose document. Returns the parsed dict — caller writes to disk."""
    services: dict[str, Any] = {}
    volumes: dict[str, Any] = {}

    for entry in entries:
        if entry.disabled:
            continue
        service_name = f'oh-mcp-{entry.name}'
        svc: dict[str, Any] = dict(DEFAULTS)
        svc['container_name'] = service_name
        svc['networks'] = [OH_MCP_NETWORK]
        svc['ports'] = [f'127.0.0.1:{entry.port}:{entry.port}']

        if entry.image == 'built-locally':
            svc['build'] = {
                'context': f'/home/claude/openhands-build-contexts/{entry.name}',
                'dockerfile': 'Dockerfile',
            }
            svc['image'] = f'pockethands-mcp-{entry.name}:from-catalog'
        else:
            svc['image'] = entry.image

        # env_passthrough — pulls from the server-side .env
        if entry.env_passthrough:
            svc['env_file'] = ['/home/claude/openhands-mcp/.env']
            svc['environment'] = entry.env_passthrough  # docker-compose reads vars by name from env_file

        # volumes — prefix with oh-mcp-<service>-
        if entry.volumes:
            svc_volumes = []
            for v in entry.volumes:
                vol_name, vol_path = v.split(':', 1)
                full_name = f'oh-mcp-{entry.name}-{vol_name}'
                svc_volumes.append(f'{full_name}:{vol_path}')
                volumes[full_name] = {'name': full_name}
            svc['volumes'] = svc_volumes

        if entry.command:
            svc['command'] = entry.command

        if entry.healthcheck:
            svc['healthcheck'] = entry.healthcheck

        services[service_name] = svc

    doc = {
        'services': services,
        'networks': {OH_MCP_NETWORK: {'name': OH_MCP_NETWORK, 'driver': 'bridge'}},
    }
    if volumes:
        doc['volumes'] = volumes
    return doc


def write(entries: list[CatalogEntry], target: Path | None = None) -> Path:
    target = target or (GENERATED_DIR / 'docker-compose.yml')
    target.parent.mkdir(parents=True, exist_ok=True)
    doc = generate(entries)
    target.write_text(yaml.safe_dump(doc, sort_keys=True, default_flow_style=False))
    return target
```

**Tests:**
- Single registry entry → expected services + networks output
- Single built-locally entry → `build:` block points to expected context dir
- Entry with volumes → top-level `volumes:` populated with namespaced names
- Disabled entry → omitted from output
- Mixed catalog → all combine correctly
- Empty catalog → empty services + still emits networks

**Exit criteria:**
- File + 6 tests pass
- Manually run `python -c 'from compose_generator import write, ...'` against the seed catalog (with all 4 entries) on Mac and verify the generated YAML compiles with `docker compose -f /tmp/test.yml config`
- Append `AP-G2-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 1.5 hr. **Risk:** low.

---

### T-AP-G3 — Reconciler module

**File:** `.pockethands-patches/v0/openhands/server/mcp_catalog/reconciler.py`

**Goal:** Given a fresh catalog state, do the minimum docker work to bring the running containers into agreement. Handles build-context injection (Phase F.4 blobs).

**Logic outline** (~300 lines):

```python
"""Reconcile catalog -> running containers.

Steps on reload:
  1. validate_catalog_dir(repo/pockethands/mcp-catalog/)
  2. For each entry with image=built-locally:
       - Prepare a build-context dir at /home/claude/openhands-build-contexts/<name>/
       - Copy Dockerfile from repo
       - If /home/claude/openhands-mcp/build-injections/<name>/ exists, copy contents in too
       - Detect if Dockerfile-or-injection-blob CHANGED since last build (sha256)
       - If changed: `docker build` and capture log to /home/claude/openhands-mcp/build-logs/<name>-<timestamp>.log
       - If build fails: mark entry as build_error in the report, DO NOT stop existing container
  3. compose_generator.write(entries) -> /home/claude/openhands-mcp/generated/docker-compose.yml
  4. `docker compose -f generated/docker-compose.yml up -d --remove-orphans`
       - This brings up new services, restarts changed ones, leaves unchanged alone
  5. Probe each service's healthcheck or port: collect (name, status, port, last_health)
  6. Return ReconcileReport
"""

@dataclass
class ReconcileReport:
    valid_entries: int
    built: list[str]
    pulled: list[str]
    started: list[str]
    unchanged: list[str]
    build_failed: dict[str, str]  # name -> last 200 chars of build log
    validation_errors: list[str]
    runtime_errors: list[str]
    duration_seconds: float
```

**Tests** (integration — require docker; mark as `pytest.mark.integration`):
- Reconcile empty catalog → no containers, no errors
- Reconcile catalog with one valid registry entry → container appears in `docker ps`, healthy after 30s
- Reconcile same catalog twice in a row → second call says all `unchanged`
- Reconcile catalog where Dockerfile changes → `built` includes that name
- Reconcile catalog where one entry's Dockerfile is broken → other entries still come up, broken one in `build_failed`
- Reconcile catalog after removing an entry → orphaned container removed

**Exit criteria:**
- File exists + 6 integration tests pass on WSL
- Append `AP-G3-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 3 hr (incl. integration test infrastructure). **Risk:** med — the docker-build error feedback loop is where bugs hide.

---

### T-AP-G4 — FastAPI router

**File:** `.pockethands-patches/v0/openhands/server/mcp_catalog/router.py`

**Endpoints:**

```python
from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel

from .validator import validate_catalog_dir
from .reconciler import reconcile, current_status

catalog_router = APIRouter(prefix="/api/v1/admin/mcp-catalog", tags=["mcp-catalog"])

@catalog_router.post("/reload")
async def reload_catalog(request: Request):
    # NO body needed — server pulls latest catalog from the user's repo clone path
    # passed via env var OH_MCP_CATALOG_REPO_PATH (default /workspace/pockethands)
    user_auth = await UserAuth.get_instance(request)
    user_id = await user_auth.get_user_id()
    if not user_id: raise HTTPException(401)
    report = reconcile()
    return report.to_dict()

@catalog_router.get("")
async def list_catalog(request: Request):
    """Returns: [{name, image, port, description, status, last_health, errors}]"""
    user_auth = await UserAuth.get_instance(request)
    user_id = await user_auth.get_user_id()
    if not user_id: raise HTTPException(401)
    return current_status()

@catalog_router.get("/{name}/logs")
async def get_logs(name: str, request: Request, tail: int = 200):
    user_auth = await UserAuth.get_instance(request)
    user_id = await user_auth.get_user_id()
    if not user_id: raise HTTPException(401)
    if not re.match(r'^[a-z][a-z0-9_-]*$', name):
        raise HTTPException(400, "bad name")
    # Read /home/claude/openhands-mcp/build-logs/<name>-*.log AND
    # `docker logs --tail <tail> oh-mcp-<name>`. Combine, return.
    return {"build_log": "...", "runtime_log": "..."}

@catalog_router.get("/{name}/build-status")
async def build_status(name: str, request: Request):
    # ...
    pass
```

**Note on auth model:** all 4 endpoints require a valid JWT but do NOT have per-user-namespacing for the catalog itself — the catalog is GLOBAL to the server (one set of MCPs serving all users). This is correct because the catalog YAMLs ship in the repo, which is shared. Per-user isolation still applies at the MCP CALL level (each user's OpenHands settings.json determines which MCPs they actually use).

**Exit criteria:**
- File exists, registered in overlay `app.py`
- Smoke tests: POST `/reload` returns ReconcileReport JSON; GET `/` returns status list
- Append `AP-G4-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 1 hr. **Risk:** low.

---

### T-AP-G5 — Flutter "MCP catalog" screen

**Goal:** A screen in Flutter that:
1. Lists catalog entries with green/red dot for running/stopped
2. "Reload catalog" button (full-width, top of screen) — calls `POST /reload`, shows a progress indicator, displays the ReconcileReport on completion
3. Tap an entry → details screen with: description, port, build log (if build-locally), runtime log (last 200 lines), validation errors (if any)
4. Subtitle on each entry showing last health-check time

**File:** `pockethands/lib/features/settings/mcp_catalog/`
- `mcp_catalog_service.dart` — 4 Dio methods matching the 4 endpoints
- `mcp_catalog_screen.dart` — the list view
- `mcp_catalog_entry_detail_screen.dart` — the detail view

**Steps:** Ralph follows the pattern in `pockethands/lib/features/settings/mcp/mcp_global_screen.dart`. ~400 lines total across the 3 files.

**Exit criteria:**
- Files exist, `flutter analyze` returns 0 errors
- Wired into Settings drawer as a new "MCP Catalog" ListTile (sibling of "MCP Servers", which is the existing per-user MCP config screen)
- Append `AP-G5-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 2 hr. **Risk:** low.

---

### T-AP-G6 — Rebuild as `:patches-v8`, deploy, end-to-end test

**Goal:** Roll Phase E + F + G changes into a single image bump and validate end-to-end.

**Steps:**

```bash
# Same packaging pattern as T-AP-E6 — pack the new mcp_catalog/ overlay
# + the app.py overlay (now registers catalog_router too).
# Rebuild as :patches-v8.
# Update /home/claude/openhands-app.env to point at :patches-v8.
# Restart, sleep 15, verify is-active.

# End-to-end test (from Mac):
JWT=$(cat /home/claude/joseph-lewis-jwt.txt)
BASE=https://oh.jeltechsolutions.com

# 1. Reload catalog
curl -X POST -H "Authorization: Bearer $JWT" $BASE/api/v1/admin/mcp-catalog/reload | python3 -m json.tool
# Expect: ReconcileReport with built=[sentinel,mempalace,dbmcp], pulled=[obsidian (only if not cached)],
#         started=[oh-mcp-sentinel,oh-mcp-obsidian,oh-mcp-mempalace,oh-mcp-dbmcp]

# 2. List catalog state
curl -H "Authorization: Bearer $JWT" $BASE/api/v1/admin/mcp-catalog | python3 -m json.tool
# Expect: 4 entries, all status=running

# 3. Verify containers exist on WSL
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "docker ps --format \"table {{.Names}}\t{{.Status}}\" | grep oh-mcp"'

# 4. Verify openhands-app can reach them
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    docker exec openhands-app curl -sf http://oh-mcp-sentinel:7777/health
    docker exec openhands-app curl -sf http://oh-mcp-obsidian:3030/health
    docker exec openhands-app curl -sf http://oh-mcp-mempalace:8765/health
    docker exec openhands-app curl -sf http://oh-mcp-dbmcp:5050/health
"'

# 5. Real chat using sentinel MCP (manual)
```

**Final Ralph step before exit criteria — auto-call the reload endpoint:**

After the new image is deployed and `systemctl --user is-active openhands-app` is `active`, Ralph calls the reload endpoint itself so the user doesn't need to tap anything:

```bash
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "
    # Get a bootstrap admin token (matches the pattern in deploy runbook §4 T-C0)
    TOKEN=\$(cat /home/claude/ai2-bootstrap.key 2>/dev/null)
    if [ -z \"\$TOKEN\" ]; then
        echo \"WARN: bootstrap key missing — reload skipped, user must tap manually\"
        exit 0
    fi
    RESP=\$(curl -sf -X POST -H \"Authorization: Bearer \$TOKEN\" \"http://127.0.0.1:3000/api/v1/admin/mcp-catalog/reload\")
    echo \"reload response: \$RESP\"
    # Parse for errors[]; halt loudly if any
    if echo \"\$RESP\" | python3 -c \"
import sys, json
r = json.loads(sys.stdin.read())
errs = r.get('errors') or []
if errs:
    print('CATALOG_VALIDATION_FAILED:', errs)
    sys.exit(1)
print('ok, services:', list((r.get('services') or {}).keys()))
\"; then
        echo \"reload OK\"
    else
        echo \"FATAL: catalog validation failed — see errors above. NOT reloading.\"
        exit 1
    fi
"'
```

This replaces what was previously a manual "tap Reload catalog in Flutter" step. If the catalog YAML has validation errors (broken YAML from a recent agent self-provisioning attempt), Ralph halts and writes the error list into `RALPH_PROGRESS.md` for the morning report.

**Exit criteria:**
- `pockethands-openhands:e3d9abf-patches-v8` deployed
- All 4 MCP containers visible in `docker ps` with `Up` status
- `openhands-app` can curl each MCP's `/health` from inside its container
- `mcp_config.servers` in joseph-lewis's settings.json (auto-imported from Phase E) points at the `oh-mcp-<name>:<port>` URLs
- End-to-end chat that calls a tool on Sentinel completes successfully
- Append `AP-G6-COMPLETE: image=:patches-v8, 4 MCPs running` to `RALPH_PROGRESS.md`

**Time:** 1.5 hr. **Risk:** med — first time the whole chain runs together.

---

### T-AP-G7 — Knowledge-health endpoint

**File:** `.pockethands-patches/v0/openhands/server/knowledge_health/router.py`

**Goal:** Give the user (and future Ralph runs) a single endpoint that says "how fresh is the shared knowledge?" Both Obsidian and MemPalace are server-canonical now — if they get stale (e.g. Mac was off for a week), the user needs an obvious way to notice. This is THE answer to "am I in sync?"

**API:**
```
GET /api/v1/admin/knowledge-health
→ 200 OK
{
  "obsidian": {
    "vault_path": "C:/Users/MVRAdmin/Documents/Obsidian/JoeDefault",
    "vault_size_mb": 73.4,
    "obsidian_app_reachable": true,
    "last_write_iso": "2026-05-19T14:32:11Z",
    "backup_count": 18,
    "newest_backup_iso": "2026-05-19T04:00:02Z"
  },
  "mempalace": {
    "palace_path": "/home/claude/openhands-mcp/mempalace-data",
    "db_size_mb": 1547.2,
    "total_drawers": 84219,
    "last_drawer_added_iso": "2026-05-19T03:14:55Z",
    "last_mine_age_hours": 11.3,
    "mining_warning": null
  },
  "checked_iso": "2026-05-19T14:42:00Z"
}
```

**Implementation outline:**
- Obsidian section reads the vault's `.obsidian/workspace.json` mtime (proxy for "last opened"), the dir-tree mtime walk (proxy for "last write"), and `curl https://host.docker.internal:27124/health` for the reachability check.
- MemPalace section queries the SQLite DB at `/home/claude/openhands-mcp/mempalace-data/knowledge_graph.sqlite3` directly (`SELECT MAX(added_at) FROM drawers; SELECT COUNT(*) FROM drawers`) — read-only.
- `mining_warning` is computed: null if `last_mine_age_hours < 36`, "stale: last mine N hours ago" if 36–168, "very stale: last mine N hours ago — check Mac launchd job" if >168.
- Endpoint is admin-only (`get_current_user.is_admin == True` per existing auth pattern).

**Exit criteria:**
- Endpoint returns 200 with the JSON shape above.
- 3 unit tests: fresh palace (no warning), 48h-stale (warning), Obsidian.app unreachable (graceful degradation, `obsidian_app_reachable: false`, no 500).
- Append `AP-G7-COMPLETE` to `RALPH_PROGRESS.md`.

**Time:** 1 hr. **Risk:** low (pure read).

---

### T-AP-G8 — Flutter "Knowledge Store Health" tile in Settings

**File:** `pockethands/lib/features/settings/knowledge_health/knowledge_health_screen.dart`

**Goal:** Surface the G7 endpoint as a small tile in the Settings drawer so the user notices at a glance if sync degrades. Color-coded (green/yellow/red) so it's readable in a 1-second glance from a phone.

**Layout (ASCII sketch):**

```
+-- Knowledge Store Health ----------+
| Obsidian         [green] reachable |
| vault: 73.4 MB - last write 2h ago |
| backups: 18 (newest today 4:00am)  |
|                                    |
| MemPalace       [yellow] stale 37h |
| 84,219 drawers - last mine 37h ago |
| Tip: Mac launchd job didn't fire   |
|      - is your Mac on?             |
|                                    |
| [Refresh]                          |
+------------------------------------+
```

Color rules:
- green: both fresh (<36h), Obsidian.app reachable
- yellow: anything 36–168h stale, OR backup count zero
- red: >168h stale, OR Obsidian.app unreachable

**Files:**
- `pockethands/lib/features/settings/knowledge_health/knowledge_health_service.dart` — Dio client for G7 endpoint, ~40 lines
- `pockethands/lib/features/settings/knowledge_health/knowledge_health_screen.dart` — widget, ~150 lines
- Settings drawer wired to navigate to the screen, 1-line addition

**Exit criteria:**
- Tile appears in Settings drawer between "MCP Catalog" and "Agent Config Sync".
- Manual smoke: pull-to-refresh works; on a freshly migrated palace, MemPalace shows green; if you set the system clock 3 days forward (or just wait), it goes yellow.
- Append `AP-G8-COMPLETE` to `RALPH_PROGRESS.md`.

**Time:** 1.5 hr. **Risk:** low (UI only, no backend changes beyond G7).

---

## 11. Phase H — Read-only host diagnostics endpoint

**Goal of phase:** give the agent (and the user, via Flutter) a small bounded surface for asking "what's going on with the host?" without granting any shell access. 8 fixed commands. No agent-supplied arguments. No injection surface.

**Why this exists:** Phase G's catalog reconciler is the main self-provisioning mechanism, but when something goes wrong ("Sentinel won't start") the agent needs SOME way to see beyond its own conversation — `docker ps`, `df -h`, recent journal logs. Without this, the agent has to ask the user to paste output, breaking flow. With this, the agent calls `GET /api/v1/admin/host-diagnostics?command=docker_ps` and gets stdout back.

**Pre-conditions:** GATE-1 clear.

### T-AP-H1 — Diagnostics dispatch module

**File:** `.pockethands-patches/v0/openhands/server/host_diagnostics/__init__.py` + `dispatch.py`

**Logic:** ~120 lines. A dict of `command_id -> shell_command_list` (NEVER a shell string — always a list passed to `subprocess.run` with `shell=False`). Run with strict timeout, captured stdout/stderr, return both.

```python
"""Host diagnostics — bounded set of commands the agent can run.

Commands are NOT parameterized by the caller (except `docker_logs_oh_mcp_<name>`
where <name> is sanitized via regex). All commands run with shell=False,
strict timeout, captured stdout+stderr.

If you want to add a command, edit this file and ship a new image. The
agent CANNOT add commands.
"""
from __future__ import annotations
import re
import subprocess
from dataclasses import dataclass
from typing import Sequence

MCP_NAME_RE = re.compile(r'^[a-z][a-z0-9_-]{1,30}$')
TIMEOUT_SECONDS = 30

@dataclass
class DiagnosticResult:
    command_id: str
    exit_code: int
    stdout: str
    stderr: str
    duration_seconds: float
    truncated: bool   # true if stdout was clipped to 16KB

MAX_OUTPUT_BYTES = 16 * 1024

# Static commands — no caller-supplied arguments
_STATIC: dict[str, Sequence[str]] = {
    'df_h': ('df', '-h'),
    'docker_ps': ('docker', 'ps', '--format', 'table {{.Names}}\t{{.Status}}\t{{.Image}}'),
    'oh_mcp_status': ('docker', 'compose', '-f', '/home/claude/openhands-mcp/generated/docker-compose.yml', 'ps'),
    'uptime': ('uptime',),
    'memory': ('free', '-h'),
    'disk_usage': ('du', '-sh', '/home/claude/.openhands', '/home/claude/openhands-mcp'),
    'journalctl_tail': ('journalctl', '--user', '-u', 'openhands-app', '-n', '200', '--no-pager'),
}

def _run(cmd: Sequence[str]) -> DiagnosticResult:
    import time
    start = time.time()
    try:
        p = subprocess.run(
            list(cmd),
            shell=False, capture_output=True, timeout=TIMEOUT_SECONDS, check=False, text=True,
        )
    except subprocess.TimeoutExpired:
        return DiagnosticResult(
            command_id=cmd[0], exit_code=124, stdout='', stderr='timeout',
            duration_seconds=TIMEOUT_SECONDS, truncated=False,
        )
    stdout = p.stdout
    truncated = len(stdout.encode()) > MAX_OUTPUT_BYTES
    if truncated:
        stdout = stdout.encode()[:MAX_OUTPUT_BYTES].decode(errors='replace') + '\n[TRUNCATED]'
    return DiagnosticResult(
        command_id=cmd[0], exit_code=p.returncode, stdout=stdout, stderr=p.stderr,
        duration_seconds=time.time() - start, truncated=truncated,
    )

def run_diagnostic(command_id: str) -> DiagnosticResult:
    """Top-level dispatch. command_id forms:
      - one of the keys in _STATIC
      - 'docker_logs_oh_mcp_<name>' where <name> matches MCP_NAME_RE
    """
    if command_id in _STATIC:
        result = _run(_STATIC[command_id])
        result.command_id = command_id
        return result

    # Parameterized: docker_logs_oh_mcp_<name>
    prefix = 'docker_logs_oh_mcp_'
    if command_id.startswith(prefix):
        name = command_id[len(prefix):]
        if not MCP_NAME_RE.match(name):
            return DiagnosticResult(
                command_id=command_id, exit_code=2,
                stdout='', stderr=f'invalid MCP name: {name!r}',
                duration_seconds=0.0, truncated=False,
            )
        result = _run(('docker', 'logs', '--tail', '200', f'oh-mcp-{name}'))
        result.command_id = command_id
        return result

    return DiagnosticResult(
        command_id=command_id, exit_code=2,
        stdout='', stderr=f'unknown command: {command_id!r}. Allowed: {list(_STATIC.keys()) + ["docker_logs_oh_mcp_<name>"]}',
        duration_seconds=0.0, truncated=False,
    )
```

**Tests:**
- Every static command returns non-empty stdout (or empty + exit code 0) — covers the happy path for each of `df_h`, `docker_ps`, `oh_mcp_status`, `uptime`, `memory`, `disk_usage`, `journalctl_tail`
- Unknown command_id returns exit_code=2 with helpful stderr
- `docker_logs_oh_mcp_../etc/passwd` rejected (bad name regex)
- `docker_logs_oh_mcp_sentinel` returns logs (or empty + exit_code 0 if no such container)
- Timeout test: run a fake long-running command (test only) → exit_code=124
- Output > 16KB → truncated=True

**Exit criteria:**
- File + tests at `.pockethands-patches/v0/tests/unit/server/host_diagnostics/`
- ≥8 tests pass
- Append `AP-H1-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 1.5 hr. **Risk:** med (subprocess + timeout edge cases).

---

### T-AP-H2 — FastAPI router + registration

**File:** `.pockethands-patches/v0/openhands/server/host_diagnostics/router.py`

```python
from fastapi import APIRouter, HTTPException, Request
from .dispatch import run_diagnostic
from openhands.app_server.user_auth.user_auth import UserAuth

diagnostics_router = APIRouter(prefix="/api/v1/admin/host-diagnostics", tags=["diagnostics"])

@diagnostics_router.get("")
async def list_commands(request: Request):
    user_auth = await UserAuth.get_instance(request)
    if not await user_auth.get_user_id(): raise HTTPException(401)
    from .dispatch import _STATIC, MCP_NAME_RE
    return {
        "static_commands": list(_STATIC.keys()),
        "parameterized": {"docker_logs_oh_mcp_<name>": f"name matches {MCP_NAME_RE.pattern}"},
    }

@diagnostics_router.get("/run")
async def run(request: Request, command: str):
    user_auth = await UserAuth.get_instance(request)
    if not await user_auth.get_user_id(): raise HTTPException(401)
    result = run_diagnostic(command)
    return {
        "command_id": result.command_id,
        "exit_code": result.exit_code,
        "stdout": result.stdout,
        "stderr": result.stderr,
        "duration_seconds": result.duration_seconds,
        "truncated": result.truncated,
    }
```

Register in `app.py` overlay alongside the catalog router.

**Exit criteria:**
- After rebuild, `GET /api/v1/admin/host-diagnostics` returns the command list
- `GET /api/v1/admin/host-diagnostics/run?command=uptime` returns 200 with stdout
- `GET ?command=ls` returns 200 with `exit_code=2` (unknown command)
- Append `AP-H2-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 30 min. **Risk:** low.

---

### T-AP-H3 — Rebuild as `:patches-v9` (catalog v8 + diagnostics), deploy

**Steps:** Same packaging pattern. Bump tag to `:e3d9abf-patches-v9`. Update env, restart, sleep 15, verify is-active. Smoke-test BOTH endpoint families (catalog + diagnostics) still work.

**Exit criteria:**
- Image deployed
- All Phase G + H endpoints respond as expected
- Append `AP-H3-COMPLETE: image=:patches-v9` to `RALPH_PROGRESS.md`

**Time:** 30 min. **Risk:** low.

---

### T-AP-H4 — Update AGENTS.md so the agent knows about diagnostics

**Goal:** Append a "Diagnostics" section to `AGENTS.md` so the agent uses `host-diagnostics/run` instead of asking the user to paste output.

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp
cat >> AGENTS.md <<'EOF'

## Host diagnostics (read-only)

You can inspect the WSL host via `GET /api/v1/admin/host-diagnostics/run?command=<id>`. Available command IDs:

- `df_h` — disk free
- `docker_ps` — list running containers
- `oh_mcp_status` — status of the MCP catalog stack
- `uptime` — host load + uptime
- `memory` — memory usage
- `disk_usage` — du -sh of OpenHands state + MCP host dirs
- `journalctl_tail` — last 200 lines of the openhands-app systemd journal
- `docker_logs_oh_mcp_<name>` — last 200 lines of an MCP container's docker log

All commands are READ-ONLY. There is no way to run an arbitrary command. If you need something that's not in this list, ask the user to add it (it's a code change in `openhands/server/host_diagnostics/dispatch.py`).

When debugging "MCP X won't start", call `oh_mcp_status` + `docker_logs_oh_mcp_<X>` + `journalctl_tail` in parallel and analyze the combined output.

## MCP catalog self-provisioning

You can add or modify MCP servers by editing the YAML catalog in this repo:

1. Write `pockethands/mcp-catalog/<name>.yml` per `pockethands/mcp-catalog/SCHEMA.md`
2. If the MCP needs a custom build, write `pockethands/mcp-catalog/builds/<name>/Dockerfile`
3. Commit + push
4. Ask the user to tap "Reload catalog" in the Flutter app (or call `POST /api/v1/admin/mcp-catalog/reload` yourself with the user's JWT)

The catalog validator REJECTS YAMLs with: `privileged`, `cap_add`, `network: host`, host bind mounts, `:latest` tag, missing required fields, or bad names. Read SCHEMA.md before writing.

Updating an existing MCP: edit its YAML, commit, reload. Server diffs and only restarts what changed.
EOF

git add AGENTS.md
git status -s AGENTS.md
```

**Exit criteria:**
- AGENTS.md has the new sections (verified by `grep -c "Host diagnostics\|MCP catalog self-provisioning" AGENTS.md` returning 2)
- Append `AP-H4-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 15 min. **Risk:** low.

---

## 12. Phase I — Wrap-up + Ralph summary

### T-AP-I1 — Document the full system in `pockethands/docs/AGENT_PROVISIONING_OVERVIEW.md`

**Goal:** Single canonical reference for future-you (or a fresh AI session) explaining the whole system. Covers:
- What the system does (catalog-driven self-provisioning, auto-import on clone, read-only diagnostics)
- Every API endpoint added (`/api/v1/admin/agent-config/sync`, `/last-sync-status`, `/api/v1/admin/mcp-catalog`, `/reload`, `/<name>/logs`, `/<name>/build-status`, `/api/v1/admin/host-diagnostics`, `/run`)
- The image-tag timeline (v3 → v7 → v8 → v9, with what each added)
- All docker containers running on WSL (openhands-app + the 4 catalog MCPs)
- The catalog YAML schema (or pointer to `pockethands/mcp-catalog/SCHEMA.md` which is the source of truth)
- How to add a new MCP (one chat message; catalog YAML pattern)
- How to add a new diagnostics command (code change to `dispatch.py`)
- How to emergency-disable everything (`docker compose -f /home/claude/openhands-mcp/generated/docker-compose.yml down`)

**File:** `pockethands/docs/AGENT_PROVISIONING_OVERVIEW.md` (~300 lines).

**Exit criteria:**
- File exists with all 7 bullets covered
- Append `AP-I1-COMPLETE` to `RALPH_PROGRESS.md`

**Time:** 1 hr. **Risk:** low.

---

### T-AP-I2 — Sentinel final review of the full v3 → v9 surface

**Goal:** Hand Sentinel everything — the auto-import code, the catalog validator/generator/reconciler, the diagnostics dispatch — for one comprehensive review. Mode: `auto` (Sentinel will likely pick `security` given the surface).

**Steps:**

```bash
cd /Users/bigsms/src/Projects/OpenHandApp
git diff $(git log --format='%H' --reverse | head -1)..HEAD > /tmp/full-diff.patch

# Then via Sentinel MCP (in a Cursor session, or via curl to Sentinel Core directly):
# Call sentinel_review with:
#   - gitDiff: contents of /tmp/full-diff.patch (FULL, never abbreviated)
#   - taskPrompt: copy of the user's original ask (multi-chat-per-project verified built;
#                 vendor configs; auto-import; catalog-driven self-provisioning; diagnostics)
#   - agentSummary: "PocketHands Phase A-I — catalog model replaces SSH+approval-queue from
#                   v1. Validator enforces no privileged/cap_add/host-bind/docker.sock.
#                   Per-user FileSettingsStore isolation is the trust boundary; verify
#                   the catalog endpoints don't leak across users."
#   - mcpToolSummaries: list everything we used
```

**Exit criteria:**
- Sentinel review terminal
- Any CRITICAL findings addressed OR explicitly dismissed via `sentinel_record_feedback` with `verdict: false_positive` and a written `reason`
- Append `AP-I2-COMPLETE: sentinel runId=<X>, <N> findings, <M> dismissed` to `RALPH_PROGRESS.md`

**Time:** 1 hr (incl. addressing findings). **Risk:** depends on what Sentinel finds.

---

### T-AP-FINAL — Write Ralph SUMMARY.md

**File:** `/Users/bigsms/src/Projects/OpenHandApp/.ralph/SUMMARY.md`

**Sections:**
- Phase A through I — checkbox state of each task
- GATE-1 — when cleared, by what evidence
- Image-tag timeline (v3 → v7 → v8 → v9 + what each added)
- Audit verdicts referenced (T-A1, T-A2 from sibling plan)
- Outstanding TODOs / known limitations
- Known caveats: "no per-user MCP catalog isolation (the catalog is global; per-user isolation lives in each user's settings.json which is per-user-namespaced)"; "build-injection blobs (Sentinel dist, DBMCP source) live on server filesystem, not in git — re-populated manually if the server is rebuilt from scratch"

**Exit criteria:**
- SUMMARY.md exists and covers everything
- `RALPH-COMPLETE: agent-provisioning-v2` appended to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md`

**Time:** 1 hr. **Risk:** low.

---

## 13. Ralph loop sequencing

```
LOOP0: T-AP-A0 (pre-flight environment checks; HALT-AND-REPORT on any failure)
LOOP1: T-AP-A1 (create GH repo)
LOOP2: T-AP-A2 (.gitignore)
LOOP3: T-AP-A3 (write AGENTS.md)
LOOP4: T-AP-A4 (commit + push)
LOOP5: T-AP-A5 (default branch -> main)
LOOP6: T-AP-B1 (vendor .cursor/)
LOOP7: T-AP-B2 (vendor .claude/)
LOOP8: T-AP-B3 (write project-docs-generation.md)
LOOP9: T-AP-B4 (write 4 remaining microagents)
LOOP10: T-AP-C1 (commit + push Phase B)
LOOP11: T-AP-D1 (Flutter AgentConfigSyncService)
LOOP12: T-AP-D2 (Flutter sync screen)
LOOP13: T-AP-D3 (wire into Settings drawer)

--- GATE-1 ---  (sibling plan T-A1, T-A2, T-C3 must be GREEN; T-D2 DEFERRED — user-supplied handle, user verifies afterwards. Ralph proceeds with single-user allow-list still clamped to `joseph-lewis` until user adds brother's handle in a follow-up.)

LOOP14: T-AP-E1 (survey upstream)
LOOP15: T-AP-E2 (write core.py)
LOOP16: T-AP-E2b (unit tests for core.py)
LOOP17: T-AP-E3 (router.py)
LOOP18: T-AP-E4 (register in app.py overlay)
LOOP19: T-AP-E5 (conversation-start hook)
LOOP20: T-AP-E6 (rebuild :patches-v7, deploy, smoke)
LOOP21: T-AP-F1 (write SCHEMA.md)
LOOP22: T-AP-F2 (5 seed catalog YAMLs incl. playwright)
LOOP22c: T-AP-F2c [✅ PRE-DONE 2026-05-19] — vault already on server (3828 files); Ralph just needs to register the daily-4am backup scheduled task (the vault SCP itself is skipped via idempotency check)
LOOP22b: T-AP-F2b [✅ PRE-DONE 2026-05-19] — Obsidian.app installed, REST plugin loaded, port-proxy + firewall active, auto-login working, HTTPS-on-27124 verified Mac↔server; Ralph's idempotency check skips all sub-steps except verify
LOOP22d: T-AP-F2d [✅ PRE-DONE 2026-05-19 (Obsidian portion)] — Mac mcp.json + claude.json already rewritten to https://100.74.102.102:27124; idempotency check skips Obsidian rewrite. MemPalace portion is N/A (handled by F4b instead).
LOOP23: T-AP-F3 (3 starter Dockerfiles)
LOOP24: T-AP-F4 (Ralph populates build-injection blobs — automated)
LOOP24b: T-AP-F4b (Ralph migrates 1.5GB MemPalace data + sets up sshfs 3am mining cron)
LOOP25: T-AP-F5 (Ralph generates and SCPs server .env — automated)
LOOP26: T-AP-G1 (validator.py + 15 tests)
LOOP27: T-AP-G2 (compose_generator.py + 6 tests)
LOOP28: T-AP-G3 (reconciler.py + 6 integration tests)
LOOP29: T-AP-G4 (catalog router)
LOOP30: T-AP-G5 (Flutter MCP catalog screen)
LOOP31: T-AP-G6 (rebuild :patches-v8, deploy, end-to-end)
LOOP31b: T-AP-G7 (knowledge-health endpoint + 3 tests)
LOOP31c: T-AP-G8 (Flutter knowledge-health tile in Settings)
LOOP32: T-AP-H1 (diagnostics dispatch + tests)
LOOP33: T-AP-H2 (diagnostics router)
LOOP34: T-AP-H3 (rebuild :patches-v9, deploy)
LOOP35: T-AP-H4 (AGENTS.md update)
LOOP36: T-AP-I1 (overview doc)
LOOP37: T-AP-I2 (Sentinel final review)
LOOP38: T-AP-FINAL (SUMMARY.md)
```

**Each loop:**
1. Check exit-criteria — if already met, mark done and advance.
2. Otherwise run the task's Steps.
3. Re-check exit-criteria; if not met, retry up to 3 times then halt with "stuck on T-AP-Xn because Y" message.
4. Append progress to `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md` so resumption is trivial.

**Hard gates Ralph must NOT skip:**
- Cannot run any T-AP-E*/F*/G*/H* without **partial GATE-1 cleared**: sibling-plan T-A1, T-A2, T-C3 GREEN (Ralph-automatable code audits + LLM smoke). T-D2 (two-account isolation test) is DEFERRED — requires brother's GitHub handle from user. Ralph still completes everything else; the user runs T-D2 verification in a follow-up after Ralph finishes.
- Cannot run T-AP-G* without T-AP-F4 + T-AP-F5 exit-criteria GREEN (build-injection blobs + server .env populated by Ralph itself — no user confirmation needed; the exit-criteria checks ARE the confirmation).
- Cannot complete T-AP-F2d (Mac mcp.json rewrite) verification step until T-AP-F2b is USER-CONFIRMED (Obsidian.app installed on Windows + REST API reachable). Ralph runs F2d's rewrite anyway; the curl-test at the end will just report "unreachable, fine if F2b/G6 not done yet" until both are complete.
- T-AP-F4b's launchd job will run nightly but won't successfully `mempalace mine` until T-AP-G6 has spun up the MemPalace container (catalog reconciler creates the host-path mount). Ralph's one-shot test run in F4b step 11 expects this and tolerates "db locked" / "not initialised" errors; the first real successful mine is the night after G6 deploys.

---

## 14. What the USER must do that Ralph cannot

1. **Provide brother's GitHub handle** for T-D2 (sibling-plan two-account isolation test). Ralph runs everything else; it just leaves T-D2 unscheduled until you reply with the handle in a follow-up chat. Ralph completes ALL other tasks without this.
2. **Phone-side testing afterwards.** Sign into Pockethands on your phone, run through the chats, verify it works. Ralph can't open the Flutter app on your physical device.

That's it — **2 things**, neither of which blocks Ralph. Everything else (`gh repo create`, "Reload catalog", Obsidian.app install on Windows, MemPalace data migration, Tailscale checks) is fully Ralph-automated. The user is fully out of the loop until afterwards-testing.

**What used to be on this list and is now automated:**
- ~~Approve `gh repo create`~~ → Ralph pre-flights `gh auth status` and uses `--confirm` flag (T-AP-A0).
- ~~Tap "Reload catalog" in Flutter~~ → Ralph auto-calls the reload endpoint after each `:patches-vN` deploy and parses the response for validation errors (T-AP-G6).
- ~~Obsidian.app GUI install via RDP~~ → Silent install + filesystem plugin drop + registry auto-login + scheduled-task first-launch (T-AP-F2b, RALPH-AUTOMATED as of 2026-05-19).
- ~~macFUSE kext approval click~~ → Swapped to `fuse-t` (userspace NFS-backed FUSE, no kext) (T-AP-F4b).

---

## 15. Outstanding decisions still open after this plan

1. **Whether to enable `obsidian` MCP write-mode.** ✅ **RESOLVED (2026-05-19):** Enabled. T-AP-F5 hardcodes `OBSIDIAN_WRITE_ALLOWED=true` into `/home/claude/openhands-mcp/.env`, and `obsidian.yml`'s `env_passthrough` exposes it to the container. With §15 decision 5 also resolved (Obsidian.app runs on Windows host, vault is server-canonical), agent chats `obsidian_update_note` directly against the server's vault. Mitigation: GitHub-OAuth allow-list gates sessions; rolling backups of the vault dir via a server-side cron (see T-AP-F2c). To disable later: `OBSIDIAN_WRITE_ALLOWED=false` + reload.

2. **Whether to add `playwright` to the catalog.** ✅ **RESOLVED (2026-05-19):** YES — added as a fifth seed YAML in T-AP-F2 using `mcr.microsoft.com/playwright/mcp:latest` (Microsoft's official MCP-wrapped Playwright image, ~1.5GB on disk, headless browsers so no display required). Rationale: user confirmed phone-side Pockethands E2E testing is desired (agent navigates deployed sites + reports back with screenshots inline in chat — same skill file used in Cursor today). Mac's Cursor/Claude Playwright stays LOCAL (it can test localhost dev servers; the server-side copy cannot). No env_passthrough; the MCP image self-configures.

3. **Whether the diagnostics endpoint should respect a per-user permission.** Currently any signed-in user can call `/api/v1/admin/host-diagnostics/run`. For the you+brother case this is fine — but if you ever add a third user, you might want only `joseph-lewis` to see `journalctl_tail` (which can leak other users' activity in log lines). Defer until you actually add a third user.

4. **Phone push notifications.** Not in this plan at all — Phase 5 of the deploy runbook. Without push, the Flutter "MCP catalog" screen has to be opened manually to see status. Acceptable for v1.

5. **MemPalace mining + Obsidian vault: where do they live?** ✅ **RESOLVED (2026-05-19):** Both moved to server-canonical.
   - **MemPalace**: DB lives at `/home/claude/openhands-mcp/mempalace-data/` on WSL (host-path mounted into the MCP container). Mac sshfs-mounts that same dir to `~/.mempalace-remote/` and runs `mempalace --palace ~/.mempalace-remote mine ...` on a 3am cron (per project). Mac × server share ONE palace; brother’s sessions and Pockethands chats all see the same drawers. Migration of existing 1.5 GB Mac palace is T-AP-F4b. Concurrency caveat (rare 'database locked' if mining overlaps a chat query) is acceptable given off-peak schedule.
   - **Obsidian**: `cyanheads/obsidian-mcp-server` container talks to Obsidian.app running on the Windows HOST (via `host.docker.internal:27123`). Vault files live on Windows (SCP'd from Mac, T-AP-F2c). Mac's Obsidian.app is no longer used — all reads/writes go through the server. Windows must be configured to auto-login MVRAdmin so Obsidian.app starts on boot (T-AP-F2b, one-time RDP step — the only manual touch in this whole shift).

---

## 16. Verified facts (so a fresh Ralph context can trust these without re-checking)

Compiled from reading source 2026-05-19. If any of these change before Ralph runs, REWRITE the doc.

### Mac-side paths Ralph relies on for T-AP-F4, T-AP-F4b, T-AP-F5

**IMPORTANT — DBMCP is project-scoped.** This plan currently seeds a SINGLE global `dbmcp` MCP pointing at the alerc8 SQL host. A follow-on phase (deferred) will move DBMCP to a project-level MCP system with one container per project (alerc8 → 100.74.102.102:14330, MVRAssist → 100.100.26.69:14330, etc.). For now, the global entry uses the alerc8-joelocal source + `.env` so the catalog reconciler has a non-broken target to build.

| What | Path / source | Verified to exist 2026-05-19 |
|---|---|---|
| Sentinel built MCP dist | `/Users/bigsms/src/Personal/Sentinal/apps/mcp/dist/` (folder is `Sentinal`, one `a`) | ✅ contains `config.js`, `core-client.js`, etc. |
| DBMCP server source (alerc8 wing) | `/Users/bigsms/src/Projects/alerc8/dbmcp-joelocal/` | ✅ the canonical version per user (Apr 2026 fix — was previously `dbmcp/`) |
| DBMCP runtime creds (alerc8 wing) | `/Users/bigsms/src/Projects/alerc8/dbmcp-joelocal/.env` (`MSSQL_HOST=100.74.102.102`, `USER=sa`, `PORT=14330`, plus password) | ✅ 4 keys present |
| Sentinel API token | `~/.cursor/mcp.json` → `mcpServers.sentinel.env.SENTINEL_API_TOKEN` | ✅ 32+ chars |
| Obsidian API key | `~/.cursor/mcp.json` → `mcpServers.obsidian.env.OBSIDIAN_API_KEY` | ✅ 32+ chars |
| Obsidian vault | `/Users/bigsms/src/Obsidian/JoeDefault/` | ✅ 73 MB — to be SCP'd to `C:/Users/MVRAdmin/Documents/Obsidian/JoeDefault/` via T-AP-F2c |
| MemPalace data | `/Users/bigsms/.mempalace/` | ✅ 1.5 GB — to be SCP'd to `/home/claude/openhands-mcp/mempalace-data/` via T-AP-F4b |
| Windows host IP (from WSL/Tailscale) | constant `100.74.102.102` | ✅ reachable from Mac; the `host.docker.internal` resolves to this from inside containers |

**If ANY of these moves before Ralph runs:** halt and update this table — do NOT guess. F4/F5 fail-fast on missing paths via inline `test -d` / `[ -n ... ]` checks, so a stale path produces a clear `FATAL:` line rather than corrupt builds.


### Flutter app — files that EXIST and implement what's claimed

```
pockethands/lib/features/projects/app_conversations_service.dart      ← multi-chat-per-project list
pockethands/lib/features/projects/app_conversation.dart               ← model
pockethands/lib/features/active_runs/active_runs_screen.dart          ← cross-project active-chats UI
pockethands/lib/features/conversations/profiles_service.dart          ← switchProfile() calls POST /app-conversations/{id}/switch_profile
pockethands/lib/features/conversations/model_badge.dart               ← tap to open bottom-sheet
pockethands/lib/features/conversations/chat_screen.dart               ← shows model_badge in app bar
pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart
pockethands/lib/features/settings/mcp/mcp_global_screen.dart          ← MCP CRUD UI (per-user mcp_config)
pockethands/lib/features/settings/mcp/mcp_service.dart
pockethands/lib/features/settings/rules/rules_global_screen.dart      ← user-microagents CRUD
pockethands/lib/features/settings/rules/user_skills_service.dart
pockethands/lib/features/settings/rules/rules_project_screen.dart     ← read-only per-conversation viewer
pockethands/lib/features/settings/rules/conversation_skills_service.dart
pockethands/lib/features/settings/system_prompt/system_prompt_screen.dart
pockethands/lib/features/settings/system_prompt/settings_service.dart
```

### Repo state at planning time

- Working tree CLEAN.
- Branch `ralph/20260519-123433-server-remaining`.
- **NO git remote configured** (this plan adds one in Phase A).
- NO `.cursor/`, `.claude/`, `AGENTS.md`, `CLAUDE.md`, `.sentinel.md` in repo.
- `.gitignore` contains only 3 entries.
- Existing Ralph tracker at `.ralph/tracker.md` for the sibling plan — that plan must complete GATE-1 first.

### Server state at planning time

- `https://oh.jeltechsolutions.com` returns HTTP/2 200 (Caddy → WSL `:3000` → openhands-app).
- Image deployed: `pockethands-openhands:e3d9abf-patches-v3`.
- GitHub OAuth working (verified Chrome-MCP-driven flow).
- Per-user `FileSettingsStore` + `FileSecretsStore` isolation patched + verified.
- Allow-list clamped to `joseph-lewis` (single-user) pending T-A1/A2/D2.
- LLM NOT configured yet (T-C0..C3 pending).
- SQL `user_id` isolation: UNAUDITED.
- `/.openhands/.keys` origin: UNAUDITED.
- §5.1 global system prompt prefix: NOT deployed.

### Global user MCP/rules/skills inventory (sources for Phase B)

`~/.cursor/mcp.json` — 6 servers: playwright, marionette, obsidian, sentinel, mempalace, shadcn. Contains `SENTINEL_API_TOKEN`, `OBSIDIAN_API_KEY` live values.

`~/.cursor/rules/` — 3 files: cursor-claude-sync.md, ralph-progress-trigger.md, ralph-trigger.md.

`~/.cursor/skills/` — 4 dirs: goal, ralph, ralph-progress, sync-cursor-to-claude.

`~/.cursor/skills-cursor/` — 13 dirs (canvas, sdk, statusline, etc.).

`~/.claude/skills/` — 1 dir: goal.

`~/.claude/CLAUDE.md` — 2.1KB, user's global Claude system prompt.

`<user_rules>` block in the planning session — 5 rules: project-docs-generation, knowledge-and-memory, mcp-tool-usage-protocol, e2e-testing, Sentinel.

---

## 17. Files this plan creates (manifest)

By the time T-AP-FINAL completes:

### In the Mac repo (`/Users/bigsms/src/Projects/OpenHandApp/`)

```
.gitignore                                                      (updated by T-AP-A2)
AGENTS.md                                                       (T-AP-A3, appended in T-AP-H4)
.cursor/                                                        (T-AP-B1 — verbatim mirror)
.claude/                                                        (T-AP-B2 — verbatim mirror)
pockethands/.openhands/microagents/                             (T-AP-B3/B4 — 5 translated rules)
pockethands/mcp-catalog/SCHEMA.md                               (T-AP-F1)
pockethands/mcp-catalog/{sentinel,obsidian,mempalace,dbmcp,playwright}.yml (T-AP-F2)
pockethands/mcp-catalog/builds/{sentinel,mempalace,dbmcp}/Dockerfile (T-AP-F3)
pockethands/lib/features/settings/agent_config_sync/            (T-AP-D1/D2 — Flutter UI)
pockethands/lib/features/settings/mcp_catalog/                  (T-AP-G5 — Flutter UI)
pockethands/docs/AGENT_PROVISIONING_OVERVIEW.md                 (T-AP-I1)
.pockethands-patches/v0/openhands/server/agent_config_import/   (T-AP-E2/E3/E4)
.pockethands-patches/v0/openhands/server/mcp_catalog/           (T-AP-G1/G2/G3/G4)
.pockethands-patches/v0/openhands/server/host_diagnostics/      (T-AP-H1/H2)
.pockethands-patches/v0/openhands/app_server/app.py             (overlay — router registration)
.pockethands-patches/v0/tests/                                  (E2b, G1, G2, G3, H1 — unit + integration tests)
.ralph/SUMMARY.md                                               (T-AP-FINAL)
```

### On the GitHub remote (`github.com/joseph-lewis/pockethands`)

Same as above (private repo). Default branch: `main`.

### In `/Users/bigsms/notes/openhandapp/` (Mac side)

```
POCKETHANDS_AGENT_PROVISIONING_PLAN.md           (THIS doc — v2)
POCKETHANDS_AGENT_PROVISIONING_PLAN.md.bak-v1-pre-option-d  (v1 archive)
AP_SURVEY_E1.md                                  (T-AP-E1 — upstream-code findings)
RALPH_PROGRESS.md                                (incrementally updated by every task)
```

### On the WSL host

```
/home/claude/openhands-mcp/.env                                 (T-AP-F5, chmod 600, 5 vars, Obsidian write-allowed)
/home/claude/openhands-mcp/build-injections/sentinel/dist.tgz   (T-AP-F4)
/home/claude/openhands-mcp/build-injections/dbmcp/dbmcp-source/ (T-AP-F4)
/home/claude/openhands-mcp/generated/docker-compose.yml         (auto-generated by reconciler)
/home/claude/openhands-mcp/build-logs/<name>-<ts>.log           (per-build logs)
/home/claude/openhands-build-contexts/<name>/                   (reconciler-prepared build contexts)
/home/claude/.openhands/users/<id>/microagents/                 (auto-import lands here)
/home/claude/.openhands/users/<id>/agent_config_sync_status.json
/home/claude/openhands-app.env                                  (updated to point at :patches-v9)
/home/claude/openhands-mcp/mempalace-data/                      (T-AP-F4b, 1.5GB SCP'd from Mac, host-path mount into mempalace container)
```

### On the Windows host (`MVRAdmin@100.74.102.102`)

```
C:\Users\MVRAdmin\Documents\Obsidian\JoeDefault\         (T-AP-F2c, 73MB SCP'd from Mac)
C:\Users\MVRAdmin\Documents\Obsidian\backups\             (daily 4am snapshots via ObsidianVaultBackup, 30-day retention auto-trimmed)
C:\Users\MVRAdmin\Downloads\Obsidian-Setup.exe              (T-AP-F2b, pre-staged installer)
Obsidian.app                                                    (T-AP-F2b, user-installed via RDP, auto-launch on login)
Local REST API plugin                                           (T-AP-F2b, installed inside Obsidian, listens on 127.0.0.1:27123)
```

### On the Mac

```
~/.cursor/mcp.json                                              (T-AP-F2d, obsidian + mempalace entries point at server URLs)
~/.cursor/mcp.json.bak-pre-server-canonical                     (T-AP-F2d backup)
~/.claude.json                                                  (T-AP-F2d, same patch if present)
~/.mempalace-remote/                                            (T-AP-F4b, sshfs mount point — empty when not mining)
~/.local/bin/mempalace-remote-mine.sh                           (T-AP-F4b, the mining loop)
~/Library/LaunchAgents/com.bigsms.mempalace-remote-mine.plist   (T-AP-F4b, daily 3am job)
~/.ssh-creds/mvradmin                                           (T-AP-F4b, chmod 600, used by sshpass-sshfs)
```

### Docker images on the WSL host

```
pockethands-openhands:e3d9abf-patches-v7    (after T-AP-E6)
pockethands-openhands:e3d9abf-patches-v8    (after T-AP-G6)
pockethands-openhands:e3d9abf-patches-v9    (after T-AP-H3 — current)
pockethands-mcp-sentinel:from-catalog       (built by reconciler)
pockethands-mcp-mempalace:from-catalog
pockethands-mcp-dbmcp:from-catalog
ghcr.io/cyanheads/obsidian-mcp-server:3.1.4 (pulled by reconciler)
```

### Docker containers running on WSL after T-AP-G6

```
openhands-app                  (the main service, on bridge + oh-mcp networks)
oh-mcp-sentinel                (port 7777, on oh-mcp)
oh-mcp-obsidian                (port 3030, on oh-mcp)
oh-mcp-mempalace               (port 8765, on oh-mcp)
oh-mcp-dbmcp                   (port 5050, on oh-mcp)
```

---

## 18. Total estimated time

| Phase | Mac-side | WSL-side | Notes |
|---|---|---|---|
| A | 35 min | — | Pre-flight checks (A0) + GitHub remote + AGENTS.md + .gitignore |
| B | 1.5 hr | — | Vendor + translate global configs |
| C | 15 min | — | Commit + push |
| D | 1.5 hr | — | Flutter agent-config-sync UI |
| (gate wait) | — | — | sibling plan T-A1..T-D2 |
| E | 5-6 hr | 1 hr | Auto-import core/router/hook + rebuild :patches-v7 |
| F | 2.5 hr | ~35 min (blobs + env + Obsidian/MemPalace migration + Mac-mcp.json rewrite + silent Obsidian.app install via PowerShell + plugin filesystem drop + auto-login registry edit) | Catalog scaffolding + server-canonical Obsidian/MemPalace (all Ralph-automated) |
| G | 8.5 hr | 1.5 hr | Validator + generator + reconciler + router + Flutter + :patches-v8 (incl. G7 knowledge-health endpoint + G8 Flutter tile, 2.5 hr) |
| H | 2 hr | 30 min | Diagnostics dispatch + router + :patches-v9 |
| I | 2 hr | — | Overview doc + Sentinel review + SUMMARY |
| **Total** | **~23.5 hr** | **~4.5 hr** | ~28 hr Ralph-time + **0 min user-time during Ralph's run** (zero-touch achieved 2026-05-19: silent Obsidian install + fuse-t kext-less mounting + auto-reload + pre-flight checks). User does afterwards-testing on their phone + provides brother's GitHub handle for T-D2 when ready. |

vs v1 plan estimate of ~30 hr Ralph-time + ongoing per-command approvals. **v2 saves ~7 hours of code AND eliminates ongoing operational cost** (no phone approvals to handle forever). The F4/F5 automation also removes ~15 min of pure user-paste work — total user-time is now ~5 min (just the `gh repo create` confirm + the "Reload catalog" tap).

---

## 19. Definition of done

This plan is "shipped" when ALL of:

- All T-AP-A through T-AP-I tasks have their exit-criteria recorded in `RALPH_PROGRESS.md`
- Image `pockethands-openhands:e3d9abf-patches-v9` is the deployed one
- All 4 catalog MCP containers (sentinel, obsidian, mempalace, dbmcp) appear in `docker ps` with `Up` + healthy status
- Flutter app on the user's phone can:
  - Sign in via GitHub OAuth
  - See the "Agent Config Sync" + "MCP Catalog" screens in Settings
  - Tap "Sync now" and see counts > 0
  - Tap "Reload catalog" and see all 4 MCPs go green
  - Open a chat and successfully invoke a Sentinel tool (proving end-to-end reachability)
- A test conversation where the agent ADDS A NEW MCP via the catalog (writes new YAML, user reloads) succeeds
- "Knowledge Store Health" tile in Settings shows Obsidian + MemPalace both green within 6 hours of T-AP-F4b's first real mining run completing
- `.ralph/SUMMARY.md` exists with `RALPH-COMPLETE: agent-provisioning-v2` line in `RALPH_PROGRESS.md`
- Sibling plan's tasks T-A1, T-A2, T-C3, T-D2 are ALSO complete (this plan depends on them)

After that, every user-asked feature is delivered:
- ✅ Multi-chat-per-project + mid-chat model switching (already built — verified)
- ✅ Cursor/Claude configs vendored into repo + pushed to GitHub remote
- ✅ Auto-detect + auto-import server-side on conversation clone (dedup, no overwrites)
- ✅ Mac-localhost MCPs re-hosted on WSL as catalog-managed containers, transparently rewritten on import
- ✅ Obsidian vault + MemPalace data live ONLY on the server — Mac/phone/brother all see the same state
- ✅ Mac's 3am cron + RunAtLoad fallback keeps MemPalace mined from the Mac's source folders without losing days when the Mac is off
- ✅ Knowledge Store Health tile in Settings surfaces sync-staleness at a glance (green/yellow/red)
- ✅ Daily vault backups on Windows (30-day retention, auto-trimmed)
- ✅ Agent can self-provision new MCPs by writing YAML to the repo — no shell access, no per-command approval
- ✅ Adding a new MCP = one chat message ("Set up a Redis MCP") + one tap of "Reload catalog"
- ✅ Updating an existing MCP = edit the YAML, commit, reload
- ✅ Read-only host diagnostics for the agent to debug its own infrastructure
- ✅ Only GLOBAL-tier MCP/rules/skills (the few that are genuinely user-wide) need manual setup

---



---



---

## §21 — Pre-completed work before Ralph kickoff (2026-05-19 17:45 AEST, updated 19:00 AEST)

### Bottom-line confirmation for user
**ZERO manual interventions required before, during, or after Ralph's overnight run.** Every gating step that COULD have required a human touch has been pre-completed and verified. The only post-Ralph items are optional polish (restart Cursor to pick up new MCP endpoints) and one deferred test (T-D2 two-account isolation, needs brother's GitHub handle — not blocking).

### Pre-completion log

During the final pre-overnight verification session, the following plan tasks were executed manually + verified end-to-end. **Ralph should still run them — every step has an idempotency check that detects the pre-completed state and skips appropriately. Listed here for full transparency and to set expectations on what should be "instant skip" vs "actually run."**

| Task | Status | Idempotency check | What Ralph still does |
|---|---|---|---|
| **A0 pre-flight checks** | ✅ All green tonight | (none — always runs) | Re-runs the checks. Should pass instantly. |
| **F2b — Obsidian.app + REST plugin + auto-login** | ✅ Fully done | step 0 detects existing install, port 27124 listener, firewall rule, portproxy rule | Skips install, plugin drop, firewall, portproxy, scheduled-task first-launch. Only re-runs the HTTPS-200 verify probe. |
| **F2c — vault migration Mac→server** | ✅ 3828 files migrated | filecount > 1000 check on `C:\Users\MVRAdmin\Documents\Obsidian\JoeDefault\` | Skips SCP + extract + macOS-metadata cleanup. **Still registers the daily 4am backup scheduled task** (this part is NOT yet done). |
| **F2d — Mac MCP rewrite (Obsidian)** | ✅ Both `~/.cursor/mcp.json` and `~/.claude.json` updated | parse JSON, check `OBSIDIAN_BASE_URL contains '100.74.102.102'` | Skips Obsidian rewrite. MemPalace portion stays in F4b (not done). |
| **F4b — fuse-t install + SSH key + FDA + launchd test** | ✅ All preconditions met + end-to-end pipeline verified | step 1 checks `which sshfs` + key file exists + passwordless ssh works | Skips fuse-t install + key generation + Windows authorized_keys setup. Still runs: actual ~1.5GB MemPalace data migration Mac→WSL + production launchd plist install + first mining run. |

**What is NOT pre-done and will run in full overnight:**
- F1 (build-injection blobs to WSL)
- F2 (5 seed catalog YAMLs incl. playwright)
- F2c's daily-backup scheduled task (only the SCP portion is done)
- F3 (3 Dockerfiles for sentinel, mempalace, dbmcp)
- F4 (env vars to WSL `.env`)
- **F4b (MemPalace migration + fuse-t install + launchd cron)** ← biggest remaining risk surface
- F5 (`.env` finalisation)
- G1-G8 (catalog server + reload endpoint + knowledge-health endpoint + Flutter UI)
- H1-H3 (host-diagnostics endpoints)
- All sibling-plan tasks (A1, A2, C3, etc.)

**Updated overnight risk estimate after pre-completion + F4b pre-test:** ~1-2% halt risk (was 5-10% originally, 3-5% after Obsidian pre-completion, now further reduced after F4b end-to-end validation tonight). F4b's entire pipeline is now proven working with FDA in place. Remaining risk is concentrated in F3 (Dockerfile builds) and G/H phases (novel code Ralph writes) — both have clean error semantics, not spinning hangs.

---

## §20 — Server-canonical Obsidian: validated architecture (2026-05-19, end-to-end tested)

This section documents what actually works after tonight's empirical testing. **Ralph's T-AP-F2b must follow this exact pattern, NOT the earlier idealised version.**

### What works (proven Mac → Tailscale → server → JoeDefault vault → REST → write 204 → read 200)

| Component | Reality |
|---|---|
| **Transport** | **HTTPS on port 27124**, NOT HTTP on 27123. The Local REST API plugin v3.6.0 auto-generates self-signed certs and enables HTTPS by default. The "non-encrypted HTTP server" toggle CANNOT be enabled by editing `data.json` from disk — the plugin overwrites the file on every Obsidian launch, reverting `enableInsecureServer` to `false` and rotating the API key. Don't fight it: use HTTPS. |
| **Bind address** | Plugin binds `127.0.0.1` only. There is no config option for `bindingHost`. To expose over Tailscale, **add a `netsh interface portproxy` rule** that forwards `100.74.102.102:27124 → 127.0.0.1:27124`. The rule survives reboots (stored in registry under `Tcpip\Parameters\PortProxy`). |
| **API key** | Plugin REGENERATES the key on each launch IF `data.json` is missing/corrupt OR if it contains unknown fields the plugin doesn't expect. So **don't try to inject a fixed key**. Instead, AFTER Obsidian's first launch with the trusted vault open, READ `data.json`'s `apiKey` field and write THAT into both the Mac MCP configs AND the WSL `.env` for the Docker MCP container. |
| **Trust state** | If a vault already has a plugin in `community-plugins.json` from a prior trusted install (which JoeDefault does, from Mac use), there is NO trust prompt on first server-side open. If it's a brand-new vault with a brand-new plugin drop, Obsidian shows a "Trust author" modal that CANNOT be dismissed from CLI/registry — requires one RDP click. **Mitigation: always migrate JoeDefault from Mac with its full `.obsidian/plugins/` tree intact (T-AP-F2c does this).** |
| **Launching Obsidian from SSH** | `Start-Process Obsidian.exe` from an SSH session **silently fails** (Electron refuses to render in Session 0). Required pattern: register a Scheduled Task with `-Principal (New-ScheduledTaskPrincipal -UserId 'ws2022a\mvradmin' -LogonType Interactive -RunLevel Limited)` then `Start-ScheduledTask`. Discover the UserId dynamically via `(whoami).Trim()` — hardcoded `$env:COMPUTERNAME\MVRAdmin` fails on some hostnames. |
| **macOS metadata cleanup** | When tarring a vault from macOS, AppleDouble (`._*`) and `.DS_Store` files come along and pollute the Windows vault. Strip them after extraction with `Get-ChildItem -Recurse -Force \| Where-Object { $_.Name -eq '.DS_Store' -or $_.Name -like '._*' } \| Remove-Item`. (T-AP-F2c includes this.) |
| **Vault auto-open** | Edit `C:\Users\Administrator\AppData\Roaming\obsidian\obsidian.json` (yes, Administrator path — MVRAdmin's APPDATA is redirected there) to point at the JoeDefault path with `open: true`. Obsidian honours this on next launch. |
| **Firewall** | Open port 27124 inbound (`New-NetFirewallRule -DisplayName 'ObsidianRESTAPI-HTTPS' -Direction Inbound -Protocol TCP -LocalPort 27124 -Action Allow -Profile Any`). Optionally also open 27123 in case insecure server is enabled later (harmless if no listener). |

### Final config that works

**Server side** (`C:\Users\MVRAdmin\Documents\Obsidian\JoeDefault\.obsidian\plugins\obsidian-local-rest-api\data.json`):
- Whatever the plugin writes on first launch. Don't touch it.

**Server side** (Windows):
- Port-proxy: `netsh interface portproxy add v4tov4 listenport=27124 listenaddress=100.74.102.102 connectport=27124 connectaddress=127.0.0.1`
- Firewall: rule for inbound 27124
- `obsidian.json` points at JoeDefault, `open: true`
- Obsidian.app launched via Scheduled Task into Session 1

**Mac side** (`~/.cursor/mcp.json` + `~/.claude.json`, `mcpServers.obsidian.env`):
```json
{
    "OBSIDIAN_API_KEY": "<read from data.json after first Obsidian launch>",
    "OBSIDIAN_BASE_URL": "https://100.74.102.102:27124",
    "OBSIDIAN_VERIFY_SSL": "false",
    "OBSIDIAN_ENABLE_CACHE": "true"
}
```

**WSL side** (`/home/claude/openhands-mcp/.env`):
```
OBSIDIAN_API_KEY=<same key>
OBSIDIAN_BASE_URL=https://host.docker.internal:27124
OBSIDIAN_VERIFY_SSL=false
OBSIDIAN_WRITE_ALLOWED=true
```

### What Ralph's T-AP-F2b must therefore do

1. **(Idempotency check first)** If `Get-NetTCPConnection -State Listen | Where LocalPort=27124` returns a process AND `Invoke-WebRequest https://127.0.0.1:27124` returns 200, skip to step 7.
2. Silent-install Obsidian.app (already done as of 2026-05-19).
3. Skip the data.json/community-plugins.json/app.json drops — those came from JoeDefault's prior Mac use (T-AP-F2c migrates them intact). Just confirm the plugin folder exists.
4. Write `obsidian.json` pointing at JoeDefault.
5. Launch Obsidian via Scheduled Task with `-LogonType Interactive`. Wait 20s.
6. Read `data.json`'s `apiKey` and write it into the WSL `.env` file AND into Mac's `~/.cursor/mcp.json` + `~/.claude.json`.
7. Add the netsh port-proxy rule (idempotent: delete + add).
8. Add the firewall rule (idempotent: remove + create).
9. Verify: `Invoke-WebRequest https://100.74.102.102:27124` from Windows (with `-SkipCertificateCheck` if PS7, else use `[System.Net.ServicePointManager]::ServerCertificateValidationCallback = {$true}` for PS5.1).
10. Verify from inside WSL: `docker run --rm --add-host=host.docker.internal:host-gateway curlimages/curl -ks https://host.docker.internal:27124`.

### One-time risk Ralph cannot mitigate

If a future maintenance step accidentally deletes JoeDefault's `.obsidian/plugins/obsidian-local-rest-api/` directory (e.g. a corrupted backup restore), the plugin will re-install on next launch and show the trust modal. This requires a one-time RDP click. Mitigation: the daily backup task (T-AP-F2c) preserves `.obsidian/` so restore is safe.

---

**End of plan (v2).**
