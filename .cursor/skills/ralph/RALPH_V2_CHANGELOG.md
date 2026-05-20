---
tags: [project-doc, ralph, autonomous-loop, mcp, architecture]
date: 2026-05-19
status: complete
---
# Ralph v2 — Claude+MCP Runner

## Summary

Added a second runner backend (`claude-tmux`) to the Ralph autonomous loop alongside the original Python runner. The new runner drives interactive Claude Code in a fresh tmux session per iteration, giving each loop iteration full access to registered MCPs (Sentinel, Obsidian, MemPalace) and using the Claude Max subscription directly — no API credit billing, no per-token charges. The Python runner is preserved for back-compat and for runs where the Mac will be asleep.

## What Changed

### New scripts
- **`scripts/ralph_runner_claude.sh`** — the new runner. Spawns `tmux new-session -d` per iter, launches `claude --permission-mode bypassPermissions`, auto-handles trust + bypass prompts, scrapes pane for exit markers, kills on idle/total-timeout. ~400 lines.
- **`scripts/ralph_mcp_preflight.sh`** — runs at loop start (when `runner.kind=claude-tmux`); calls `claude mcp list`, refuses to start if any `runner.mcps.required` MCP is unreachable.

### Modified scripts
- **`scripts/_loop_inner.sh`** — added runner dispatch (`case "$RUNNER_KIND" in python | claude-tmux`), plus new config knobs `claude_idle_timeout_sec` / `claude_total_timeout_sec` / `claude_pane_size`.
- **`scripts/ralph_run.sh`** — preflight is now runner-aware. Python: checks `RALPH_API_KEY`. claude-tmux: checks `tmux` + `claude` + required MCPs via `ralph_mcp_preflight.sh`.

### Modified prompts / templates
- **`prompts/loop_body.md`** — added "Your environment" section instructing the agent to detect runner.kind and behave accordingly. Restored the strict Sentinel gate for claude-tmux runs; left a graceful skip path for python runs.
- **`templates/config.json.tmpl`** — added `runner.kind` (default `"claude-tmux"`), `runner.mcps.required` / `optional`, and Claude-specific timing knobs.

### Claude MCP setup (one-time, global)
- Registered `sentinel`, `obsidian`, `mempalace` at `--scope user` via `claude mcp add-json`.
- Updated `~/.claude/settings.json` to allow `mcp__sentinel__*` and `mcp__mempalace__*` patterns and added them to `enabledMcpjsonServers`.

### Docs
- **`SKILL.md`** — added "Runner 1 / Runner 2" section explaining when to use each.
- **`reference.md`** — fully replaced the "runner" section with a side-by-side comparison of both backends.

## Architecture / Design Decisions

### Why interactive Claude in tmux instead of `claude -p`?
`claude -p` (headless mode) is moving to credit-based billing in 2026 — incompatible with the Claude Max unlimited-subscription model. Interactive `claude` remains on the subscription. tmux is the cheapest possible way to give a non-PTY shell process a PTY so the Claude TUI runs.

### Why `--permission-mode bypassPermissions`?
Ralph is fully autonomous. Tool-call confirmation prompts would block the loop indefinitely. The `permissions.allow` list in `~/.claude/settings.json` is the security boundary instead — only `mcp__*__*` + standard tools are pre-approved.

### Why an MCP preflight?
Without it, a missing Sentinel (or any required MCP) would cause every iter to either fail or escalate to the oracle — wasting hours overnight. Preflight fails the entire run before iter 1 if a required MCP is down. Optional MCPs still warn but don't block.

### Why not replace the Python runner?
- The Python runner is faster per iter (no TUI overhead).
- It can target a server-side endpoint (AI2) and run while the Mac is asleep.
- It has no extra Mac dependencies (no tmux, no Claude CLI).
- It's been heavily battle-tested (the OpenHandApp overnight run hit 100% completion).

### Contract symmetry
Both runners take the same args (`--prompt-file`, `--workspace`) and emit the same exit markers (`RALPH_ITER_OK` etc.). `_loop_inner.sh`'s watchdog, marker parsing, hang-question synthesis, and oracle handoff all work unchanged. Only the spawn step branches on `runner.kind`.

## Key Files

- `/Users/bigsms/.cursor/skills/ralph/scripts/ralph_runner_claude.sh`
- `/Users/bigsms/.cursor/skills/ralph/scripts/ralph_mcp_preflight.sh`
- `/Users/bigsms/.cursor/skills/ralph/scripts/_loop_inner.sh`
- `/Users/bigsms/.cursor/skills/ralph/scripts/ralph_run.sh`
- `/Users/bigsms/.cursor/skills/ralph/prompts/loop_body.md`
- `/Users/bigsms/.cursor/skills/ralph/templates/config.json.tmpl`
- `~/.claude/settings.json`

## Testing / Verification

### Smoke test (MCP reachability inside Claude+tmux)
- Spawned claude in tmux, asked it to call `sentinel_get_provider_status`, `obsidian_list_files_in_vault`, `mempalace_search`.
- Result: Sentinel ✓, MemPalace ✓, Obsidian ✓ (when the desktop app is running).
- Verified the runner correctly answered the trust prompt and the new bypass-permissions warning prompt.
- Verified `RALPH_ITER_OK` was detected on the pane and the tmux session was cleaned up.

### Hang detection test
- Gave Claude a prompt that prints one line then deliberately goes silent.
- Watchdog detected pane unchanged for 20s of 20s idle limit.
- Process exited 124 (idle-timeout) as designed. tmux session cleaned up.

### Full end-to-end loop test
- Created a 2-task Python PRD ("create greet.py", "create test_greet.py with passing pytest").
- Ran the full `ralph_init.sh` → `ralph_run.sh` pipeline with `runner.kind=claude-tmux`.
- Result: 2 iters, both passed, both committed, loop self-terminated with "All tracker tasks complete". Real code produced. `pytest` confirmed green.

### Back-compat test
- Verified OpenHandApp (existing config with no `runner.kind` field) still dispatches to the Python runner.
- Dry-run printed the same plan as before. No regressions.

## Dependencies / Side Effects

### One-time setup needed before first claude-tmux run
1. `brew install tmux` (if not already)
2. `npm i -g @anthropic-ai/claude-code` and `claude` once to login
3. `claude mcp add-json --scope user sentinel '{...}'` (and obsidian, mempalace) — done globally on this Mac
4. `~/.claude/settings.json` must allow `mcp__*__*` + standard tools

### Mac must stay awake for overnight claude-tmux runs
Use `caffeinate -d` in another tab or `pmset` to disable sleep during the loop. The Python runner against AI2 endpoint remains the alternative for hands-off overnight runs.

### Migrating existing python-runner projects to claude-tmux
```bash
python3 -c "
import json
p='.ralph/config.json'
c=json.load(open(p))
c['runner']['kind']='claude-tmux'
c['runner'].setdefault('mcps', {'required':['sentinel'], 'optional':['obsidian','mempalace']})
json.dump(c, open(p,'w'), indent=2)
"
```

## Future work (deferred)

- Auto-pause the loop when MacBook battery drops below 20% (avoid mid-iter shutdown).
- "Hybrid" runner that uses claude-tmux for guardrail iters (Sentinel) and python for fast iters (bulk file edits).
- Per-iter token usage reporting (Claude CLI exposes this via `/usage` — could be scraped).
