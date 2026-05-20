# .claude/ in this repo

Same purpose as `.cursor/` — verbatim mirror of the user's `~/.claude/` global Claude Code config at the time of `T-AP-B2` in `POCKETHANDS_AGENT_PROVISIONING_PLAN.md`. Committed here so:

1. Claude Code sessions on this project pick up the user's preferences (global system prompt, skills).
2. The server-side auto-import (Phase E of the agent provisioning plan) can read these files and translate the portable subset into the user's OpenHands per-user namespace.

Currently includes:

- `CLAUDE.md` — global system prompt for all Claude Code sessions (Ralph-trigger awareness, Sentinel review reminder, knowledge-layer protocol, E2E testing, UI components).
- `skills/goal/` — per-session goal/token-budget tracker (Cursor-stop-hook based; not directly applicable to OpenHands but kept for reference and to round-trip back into Cursor on developer machines).

## Excluded by design

The following items live under `~/.claude/` but are **runtime state, not config**, so they are NOT mirrored here per PRD §5 T-AP-B2 ("Skip `~/.claude/settings.json`, `~/.claude/sessions/`, etc."):

- `settings.json` — local terminal-side preferences (theme, permissions, hook registrations).
- `sessions/`, `history.jsonl`, `file-history/`, `shell-snapshots/`, `session-env/`, `tasks/`, `telemetry/`, `cache/`, `chrome/`, `plans/`, `projects/`, `ide/`, `backups/`, `plugins/` — per-session state, history, caches, browser auth state, IDE integration state.
- `overnight.sh`, `.last-cleanup` — local automation helpers tied to this machine's paths.

`__pycache__/` and `*.pyc` artifacts under `skills/` are stripped after the verbatim copy — they are build cruft, not source.

## Credential-safety

No live credentials reside in this directory at the time of commit. The PRD §5 T-AP-B2 exit-criteria runs a case-sensitive scan over `.claude/` for the credential-string regex enumerated in PRD §4 T-AP-B2 (covering bearer-token, key, and similar identifiers); that scan returns zero matches across the committed tree.

If a future skill needs a bearer credential, follow the same pattern used in `.cursor/mcp.json.example`: commit a `*.example` placeholder with `${ENV_VAR}` substitutions and `.gitignore` the live-hydrated file.

The `.claude/.claude.json` runtime file (per-project Claude Code state) is `.gitignore`d (see repo-root `.gitignore` for the entry added in T-AP-B1).

## How this stays in sync

The user's `cursor-claude-sync` skill mirrors `~/.cursor/` → `~/.claude/` on the developer machine. To refresh this in-repo mirror after upstream changes, re-run T-AP-B2's copy block manually (or wait for a future maintenance task). Phase F's MCP self-provisioning replaces the localhost MCP endpoints referenced indirectly here once the docker-compose-hosted MCPs are running on the WSL server.
