---
name: sync-cursor-to-claude
description: Mirror Cursor's per-project and global MCP, rule, and skill configuration into Claude Code's equivalent locations. Use when the user wants Claude (running standalone or inside a Ralph loop) to have access to the same project-level Supabase/Vercel/DB MCPs they have in Cursor, or when they add a new project and want both editors to "just work" together. Triggers: "sync to claude", "mirror my cursor mcps", "add claude mcps", "make claude work in this project", "convert cursor rules to claude", "claude doesn't have my project mcps".
---

# Sync Cursor → Claude

Mirrors per-project + global Cursor config into Claude Code's equivalent paths. Re-runnable; idempotent.

## What gets mirrored

| Cursor location | → | Claude location |
|---|---|---|
| `~/.cursor/mcp.json` mcpServers | → | `claude mcp add-json --scope user` (global) |
| `~/.cursor/skills/<name>/` (selected) | → | `~/.claude/skills/<name>/` |
| `~/.cursor/rules/*.md` (selected) | → | `~/.claude/CLAUDE.md` |
| `<repo>/.cursor/mcp.json` mcpServers | → | `<repo>/.mcp.json` |
| `<repo>/.cursor/rules/*.{md,mdc}` | → | `<repo>/CLAUDE.md` |
| `<repo>/.cursor/skills/<name>/` | → | `<repo>/.claude/skills/<name>/` |

## How to use

```bash
# Dry-run: show what WOULD change for every project
bash ~/.cursor/skills/sync-cursor-to-claude/scripts/sync.sh --dry-run

# Sync a single project (cd into it first or pass --project)
bash ~/.cursor/skills/sync-cursor-to-claude/scripts/sync.sh --project /Users/bigsms/src/Projects/alerc8

# Sync everything under ~/src/Projects
bash ~/.cursor/skills/sync-cursor-to-claude/scripts/sync.sh --all

# Sync only the global stuff (skip projects)
bash ~/.cursor/skills/sync-cursor-to-claude/scripts/sync.sh --global-only
```

## When to re-run

- After adding a new project that has a `.cursor/mcp.json`.
- After editing a global Cursor rule/skill.
- After adding a new MCP to Cursor (per-project or global).
- Periodically (monthly?) to catch drift.

## What it WON'T do

- Touch the existing global `~/.claude/CLAUDE.md` if it's been manually edited (writes a backup first).
- Overwrite existing `.mcp.json` blindly (merges new servers, preserves existing).
- Touch the `ralph` skill in Cursor (Cursor-only — `~/.claude/skills/ralph` would never run).
