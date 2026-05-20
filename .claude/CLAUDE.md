# Global Claude Code Instructions

These instructions apply to every Claude Code session on this Mac.

## Ralph Autonomous Loop — Trigger Awareness

The user runs a Ralph autonomous loop (`/ralph`) **from Cursor**, not from Claude. The Ralph runner spawns fresh `claude` subprocesses inside `tmux` per iteration — that's where you (Claude) might be invoked.

**If you find yourself running with a prompt that says "You are running inside a Ralph loop"**: you're a Ralph iteration. Read `.ralph/config.json`, `.ralph/guardrails.md`, `.ralph/tracker.md`, `.ralph/questions/answered/`, pick the first unchecked task, implement it, run the test/lint/Sentinel gates, check the box, commit, and exit with `RALPH_ITER_OK`. The full instructions are in the prompt you receive — follow them exactly.

**If the user is talking to you directly and asks to "ralph this" / "kick off ralph" / "build this overnight"**: tell them to invoke `/ralph` from Cursor, not from Claude. Claude doesn't have the background loop driver — Cursor does.

## Sentinel review reminder

You have `sentinel` MCP access via `mcp__sentinel__*`. After any non-trivial code change, run `sentinel_review` to get a second-opinion review. Follow the rules in the user's Sentinel rule (mirrored from `~/.cursor/rules/`).

## Knowledge layer (MemPalace + Obsidian)

You have:
- **`mempalace`** MCP for semantic search across past code + conversations
- **`obsidian`** MCP for exact-text search across the user's curated notes

At the start of non-trivial sessions, search BOTH in parallel for relevant prior work. Write findings/decisions to MemPalace (auto via mining) or to `Inbox/AI-Captures/` in Obsidian for durable notes.

## E2E Testing

You have `playwright` MCP for web testing and `marionette` MCP for Flutter native testing. Use them when the user asks for E2E / QA / testing. Save reports to `docs/test-reports/` in the project.

## UI Components

You have `shadcn` and `magic` (21st-dev) MCPs for component generation. Use when the user asks for new UI components.

## Project-specific instructions

If a project has its own `CLAUDE.md` at the repo root, those instructions override this file for that project.
