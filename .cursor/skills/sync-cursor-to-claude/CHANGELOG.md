---
tags: [project-doc, sync-cursor-to-claude, claude-code, mcp]
date: 2026-05-19
status: complete
---
# sync-cursor-to-claude — Initial build

## Summary

New skill that mirrors Cursor's MCP, rule, and skill configuration into Claude Code's equivalent locations. Eliminates the manual `claude mcp add` per-server / per-project workflow. Re-runnable, idempotent, dry-run capable, safe (writes backups before destructive edits).

Built tonight as a follow-up to Ralph v2 — Ralph uses Claude with MCP access, so every project Ralph runs against needs its Cursor MCPs mirrored into a `.mcp.json`. This skill is the bulk-import tool.

## What it does

### Global (run once per Mac, then occasionally)
| Source | → | Destination |
|---|---|---|
| `~/.cursor/mcp.json` mcpServers | → | `claude mcp add-json --scope user` (global) |
| `~/.cursor/skills/<name>/` (selected) | → | `~/.claude/skills/<name>/` |

`ralph` and `sync-cursor-to-claude` themselves are explicitly skipped from being copied to `~/.claude/skills/` — they're Cursor-only.

### Per-project (re-run when project changes)
| Source | → | Destination |
|---|---|---|
| `<repo>/.cursor/mcp.json` mcpServers | → | `<repo>/.mcp.json` |
| `<repo>/.cursor/rules/*.{md,mdc}` | → | `<repo>/CLAUDE.md` (aggregated, frontmatter stripped) |
| `<repo>/.cursor/skills/<name>/` | → | `<repo>/.claude/skills/<name>/` |

## Architecture / Design Decisions

### Why `.mcp.json` per project (not user-scope-with-prefix)?
Three reasons:
1. **Security boundary** — Claude only spawns a project's MCPs when you `cd` into that project. A leaked Supabase MCP in one repo can't be accessed while working in another.
2. **Mirrors Cursor's behavior** — Cursor's `.cursor/mcp.json` is also project-scoped. Symmetry.
3. **Avoids name conflicts** — if every project's `supabase` MCP were registered globally as `projectA-supabase`, `projectB-supabase`, etc., the agent's tool list gets noisy. `.mcp.json` keeps each project's tool surface clean.

### Why aggregate `.mdc` files into one `CLAUDE.md` (vs. multiple files)?
Claude's native rule mechanism is `CLAUDE.md` at the project root (one file, auto-loaded). It doesn't read `.cursor/rules/*.mdc` natively. Putting everything in one file with section headers ("From: foo.mdc") preserves provenance while matching Claude's expected layout.

### Why `<!-- BEGIN ... END -->` markers?
So re-running the sync replaces JUST the synced block, never the user's manually-added content. The merge logic detects the markers and rewrites only between them.

### Why `enableAllProjectMcpServers: true` + `mcp__*` allow pattern?
Without these, every new project would require manual approval for its `.mcp.json` MCPs the first time you `cd` in. With them, projects auto-load and tools auto-approve — Ralph can run unattended without intervention. (The security trade-off: a hostile `.mcp.json` in a cloned repo could spawn commands. Same risk Cursor has. The user accepted this trade for autonomy.)

### Why a separate skill (not embedded in Ralph)?
- It's useful standalone — even users who don't run Ralph want their MCPs to work in `claude` interactively.
- Re-runnable on a different cadence (Ralph runs nightly; sync runs only when projects change).
- Easier to test, easier to extend (e.g. add hook syncing later).

## Key Files

- `~/.cursor/skills/sync-cursor-to-claude/SKILL.md` — public-facing skill descriptor
- `~/.cursor/skills/sync-cursor-to-claude/scripts/sync.sh` — the work-doer
- `~/.cursor/rules/cursor-claude-sync.md` — Cursor trigger rule (auto-loaded for every agent)
- `~/.claude/settings.json` — `mcp__*` allow + `enableAllProjectMcpServers: true`
- `~/.claude/CLAUDE.md` — global Claude instructions (Ralph awareness + knowledge layer guidance)

## Testing / Verification

### First-run dry-run
- Listed 10 projects with `.cursor/` directories
- Correctly identified: 4 needed new `.mcp.json`, 1 needed merge, 7 needed CLAUDE.md, 1 had a project skill to mirror
- Skipped all global MCPs (already done in prior session)
- Skipped global skills correctly (only `goal` was eligible; `ralph` + `sync-cursor-to-claude` blacklisted)

### Apply run
- 4 new `.mcp.json` files written ✅
- 1 `.mcp.json` merge — preserved 6 existing servers, added 2 new ones, backup written ✅
- 7 `CLAUDE.md` files generated, frontmatter stripped, body preserved with section markers ✅
- 1 project skill mirrored (alerc8/ui-ux-pro-max) ✅
- 3 backups created before destructive edits ✅

### Functional verification
- `cd /Users/bigsms/src/Projects/alerc8 && claude mcp list` → DBMCP appears as `✓ Connected`. Confirms project MCPs are discovered correctly by Claude.

## Dependencies / Side Effects

### How to re-run
```bash
# Periodically (e.g. weekly) or after adding any new project
bash ~/.cursor/skills/sync-cursor-to-claude/scripts/sync.sh

# Dry-run first
bash ~/.cursor/skills/sync-cursor-to-claude/scripts/sync.sh --dry-run

# Single project
bash ~/.cursor/skills/sync-cursor-to-claude/scripts/sync.sh --project ~/src/Projects/Foo
```

### Things to be aware of
- `claude mcp list` from a project root can take **minutes** if any MCP has a slow health check (e.g. Vercel URL MCP without auth header times out). The script doesn't run health checks — it just writes the config. Health is verified lazily when Claude actually tries to call the MCP.
- The script copies skills with a timestamp-newer check (`stat -f %m` on `SKILL.md`). Editing a Cursor skill triggers re-sync next time.
- The script does NOT delete stale entries on the Claude side. If you remove an MCP from Cursor, you must manually remove it from the corresponding `.mcp.json` or `claude mcp remove` it.
- The Ralph trigger rule (`~/.cursor/rules/ralph-trigger.md`) is NOT mirrored to `~/.claude/CLAUDE.md` — they serve different purposes (`/ralph` is invoked from Cursor; Claude only sees Ralph from inside loop iterations).

## Future work

- `--remove-stale` flag to detect MCPs in `.mcp.json` that no longer exist in `.cursor/mcp.json` and prune them.
- Hook syncing (`.cursor/hooks/` → `.claude/hooks/`) — Boop already has hooks; should be propagable.
- Periodic launchd job (every Sunday 3am) to re-run automatically.
- Self-test: after sync, smoke-call `claude mcp list` once per project and report any newly-broken connections.
