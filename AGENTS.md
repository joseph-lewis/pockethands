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
# Password lives at ~/.config/openhandapp/wsl_password (chmod 600 on the Mac).
# Load it without echoing: sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh ...
sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh MVRAdmin@100.74.102.102 \
    'wsl -d Ubuntu-24.04 --user claude -- bash -lc "<cmd>"'

# Tailscale IP for the Windows host: 100.74.102.102
# Public URL: https://oh.jeltechsolutions.com
# AI2 bridge: https://ai2.jeltechsolutions.com
#   Admin password lives at ~/.config/openhandapp/ai2_admin (chmod 600 on the Mac).
#   Paste from `cat ~/.config/openhandapp/ai2_admin | pbcopy`, never echo to shell.
```

## Hard-and-fast rules

1. **Author backend Python overlays on the Mac (in git), then deploy to WSL.** The Mac repo is the source of truth: server-side `.py` files live as overlay copies under `.pockethands-patches/v0/openhands/…` and are baked into the Docker image at build time (deploy runbook §2.5). WSL is a deploy target, not the authoring host — this keeps a full git record so the server can be redeployed fresh anywhere if the box dies. The ONLY hard risk is uncommitted work: Ralph's git-stash-pop and queue-advance can silently discard uncommitted working-tree state, so **commit overlay edits BEFORE any Ralph operation or branch switch** (see rule 5).
2. **Never commit secrets.** `.env`, `*.jwt`, `*.key`, `*.pem`, `GoogleService-Info.plist`, `google-services.json` are all .gitignored. If you need to share a secret across hosts, use a file at `chmod 600` and pipe contents — never echo to shell.
3. **Per-user isolation is non-negotiable.** Two users on the same OpenHands server must NEVER see each other's chats / settings / secrets / MCP config. See `POCKETHANDS_REMAINING_WORK_PLAN.md` audits T-A1/T-A2. Don't open `OPENHANDS_ALLOWED_GITHUB_LOGINS` past `joseph-lewis` until the multi-user gate (T-D2) is empirically green.
4. **Auth strategy is GitHub OAuth only** (`OPENHANDS_AUTH_STRATEGY=github_oauth`). JWT-paste flows are out. The OAuth callback mints a 30-day JWT with `sub: github:<numeric-id>`.
5. **Commit before you walk away.** Ralph's stash/pop cycle and queue-advance branch creation will silently discard uncommitted working-tree state — this is the same class of bug that rule 1 already documents, but it applies to ANY uncommitted file, not just backend Python. After a human session that touches PRDs, docs, configs, or generated files (e.g. `flutterfire configure` output): `git add` + `git commit` BEFORE the next ralph operation or branch switch. Anything in `.ralph/` (queue.json, journal, tracker) is especially fragile — treat it as ephemeral and persist canonical copies elsewhere. **Lost-work post-mortems:** 2026-05-22 firebase-fcm session (see `pockethands/docs/FCM_FIREBASE_SETUP.md` §"Why this work was lost"); 2026-05-25 queue-repop incident (see `docs/RALPH_QUEUE_REPOP_BUG_FIX.md`).
6. **Ralph queue state machine is authoritative (post-2026-05-25 fix).** `.ralph/queue.json` entries cycle through `pending → active → completed/failed`. `ralph_init.sh` marks an entry `active` when it starts; `_loop_inner.sh` marks it `completed`/`failed` at loop end; `archive_and_advance.sh` self-heals + has a safety net that refuses to re-pop the same PRD. **Never** hand-edit `.ralph/queue.json` to set `status=pending` on a PRD that's already shipped — you'll re-trigger the very bug we fixed. If you need to retry a PRD, give it a new `id` and `added_at`. See `docs/RALPH_QUEUE_REPOP_BUG_FIX.md` for the full state machine.

## How Ralph runs (runner kinds)

A Ralph loop's `.ralph/config.json` → `runner.kind` selects how each iteration's agent is driven. Three kinds exist:

- **`claude-tmux`** — drives Claude Code via tmux send-keys. Mac-only; needs the Anthropic CLI + a Claude subscription. Full MCP + skill access.
- **`python`** — calls an OpenAI-compatible `/chat/completions` endpoint directly. No MCPs, no skills — a thin chat-completions wrapper.
- **`openhands-conversation`** — drives each iter as a user-turn into a per-user, server-managed OpenHands conversation, using the user's active `LlmProfile` (any model OpenHands supports — OpenAI, Google, Groq, OpenRouter, Ollama, etc.). Runs inside the user's existing JWT-isolated docker sandbox with their per-user MCP set; no `claude` binary, no tmux, no Anthropic credentials required. Its default model is the per-user **"Default Ralph Wiggums Loop Model"** setting (LLM Profiles screen). See `.ralph/prd.md` (POCKETHANDS_RALPH_MULTI_MODEL_RUNNER).

### ⚠️ GoCode "Autopilot" in production = `openhands-conversation` (NOT tmux)

**Do not assume Autopilot is the `claude-tmux` runner.** "Autopilot" is the user-facing name for a **Ralph** loop launched from the GoCode phone app. In production it runs on the WSL server via the **`openhands-conversation`** runner, per-user JWT-isolated in docker, driven by the user's **BYO LLM profiles** — the user picks which profile is the **Worker / Oracle / Prime** plus per-role **cascade fallbacks** (all on the LLM Profiles screen). The app can be closed; the loop keeps running server-side. `claude-tmux` is a **Mac-only operator/dev** runner — any `claude-tmux` configs you find on WSL (e.g. `.ralph.flutter-done`, `.ralph-*stale-cleanup*`) are stale archives, NOT production. Wire identifiers stay `ralph` everywhere (`/api/v1/ralph/*`, runner kinds, prefs keys) even though the UI says "Autopilot" (see `GOCODE_UNIFIED_CHAT_AND_AUTOPILOT_PRD_2026-06-02.md`).

**Where Autopilot's loop logic actually lives (so you edit the right file):**
- `_loop_inner.sh` (shared ralph+homer+autopilot, prefix auto-detected) owns **loop-level** Oracle-Prime rescue + same-task-hang/consecutive-failure escalation + the runner-kind dispatch.
- `ralph_runner_openhands.sh` is the production worker driver. Its `oh_poll_loop` is an in-process poll loop over the OpenHands conversation **event stream** — that is where in-iter spiral detection, Prime takeover/handback, the worker cascade, AND the semantic progress-stall / MCP-as-progress detectors live (NOT in a python round-loop; `homer_runner.py` does NOT exist on the Ralph/Autopilot side).
- `ralph_answer_question.sh` already auto-applies oracle guardrail lessons to `.ralph/guardrails.md` (T15 `RALPH_ORACLE_GUARDRAIL_LESSON:` sentinel).
- **File-lineage gotcha:** the Mac *global* `~/.cursor/skills/ralph/` copies of `ralph_runner_openhands.sh` + `ralph_answer_question.sh` are thin/old **stubs**. The **project-local** `OpenHandApp/.cursor/skills/ralph/scripts/*` copies are the production lineage (byte-identical to WSL `/home/claude/openhands-ralph/bin/`). `_loop_inner.sh` has **diverged** across all installs since the 2026-06-03 "unified loop" snapshot — apply targeted patches, never whole-file copy. Full write-up: `docs/AUTOPILOT_RESILIENCE_PORT_FROM_HOMER_2026-06-10.md`.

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
