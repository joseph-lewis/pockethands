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
