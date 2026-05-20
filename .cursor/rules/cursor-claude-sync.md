---
description: Trigger rule for the sync-cursor-to-claude skill. Recognize requests to mirror Cursor MCPs/rules/skills into Claude Code.
alwaysApply: true
---

# Cursor → Claude Sync — Trigger Rule

The user has a global skill at `~/.cursor/skills/sync-cursor-to-claude/` that mirrors Cursor's MCP / rule / skill config into Claude Code's equivalent locations. When the user invokes any of the phrases below, read and follow `~/.cursor/skills/sync-cursor-to-claude/SKILL.md` IMMEDIATELY.

## Trigger phrases

- "sync to claude", "sync claude", "mirror to claude", "/sync-cursor-to-claude"
- "add claude mcps", "claude doesn't have my mcps", "make claude work in this project"
- "convert cursor rules to claude", "claude rules from cursor"
- "set up a new project for claude", "wire claude into this project"
- "claude can't see my supabase / vercel / db mcps"
- After adding a new project: "make sure claude has the mcps too"

## What to do when triggered

1. Read `~/.cursor/skills/sync-cursor-to-claude/SKILL.md` for the workflow.
2. Run `bash ~/.cursor/skills/sync-cursor-to-claude/scripts/sync.sh --dry-run` first to show what would change.
3. Confirm briefly with the user (or proceed if they said "yolo" / "just do it").
4. Run `bash ~/.cursor/skills/sync-cursor-to-claude/scripts/sync.sh` to apply.
5. Tell the user what changed; remind them they can re-run anytime.

## Key facts

- `mcp__*` allow-pattern is already global in `~/.claude/settings.json` — any new MCP is auto-permitted.
- `enableAllProjectMcpServers: true` means new `.mcp.json` files auto-load without per-project consent prompts.
- The script is **idempotent and safe** — re-running won't damage anything. Existing `CLAUDE.md` files are merged (synced block updated, manual content preserved). Existing `.mcp.json` files are merged (existing servers kept, new ones added). Backups are written the first time.
- Ralph (`/ralph` skill) and the sync skill itself are explicitly EXCLUDED from `~/.claude/skills/` because they're Cursor-only.
- Global Cursor MCPs are already all in Claude. Project-level discovery happens when the script walks `~/src/Projects/`.

Never tell the user to manually run `claude mcp add` for each MCP — that's what this skill is for.
