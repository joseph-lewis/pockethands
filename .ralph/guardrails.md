# Ralph Guardrails — Hard-Won Lessons

> This file is the loop's long-term memory. Every iteration reads it BEFORE picking a task.
> When a guardrail check fails or a bug is introduced, the loop appends a SHORT lesson here.
> Future iterations see these lessons in their fresh context and avoid repeating mistakes.

## Format for new entries

```
### [YYYY-MM-DD HH:MM] <one-line title>
- **Trigger:** what the agent was trying to do
- **Failure:** what broke (1-2 lines, paste the error if short)
- **Root cause:** the actual reason
- **Rule going forward:** the imperative to follow next time
```

## Universal rules (always-on)

- Never commit secrets, API keys, .env files, or credentials.
- Never delete a tracker checkbox to "skip" a task. If a task is wrong, escalate it in `journal.md` and stop the loop.
- Never edit `.ralph/prd.md` (it's the spec — read-only to the loop).
- Never run on a branch that isn't `ralph/*`. Check `git branch --show-current` first.
- Always run the configured test command before checking a box. No exceptions.
- Always run the configured lint command before checking a box. No exceptions.
- If a guardrail fails twice in a row on the same task, append a lesson AND stop the loop (the loop driver enforces this via `max_consecutive_failures`).
- Prefer reverting failing changes over committing partial work. Clean working tree at iter end.

## Project-specific rules

### [2026-05-24 16:30] MCP connectivity matrix — when each MCP is reachable
- **Trigger:** Ralph (and OpenHands agent) sessions assume MCPs are available; an unreachable MCP must be diagnosed against this matrix instead of being chased as a code bug.
- **Failure:** Without the matrix, prior iters spent budget probing socat/Docker/Tailscale/Flutter when the actual cause was "the upstream external service isn't running right now" (e.g., Mac Obsidian app closed, Windows emulator not started).
- **Root cause:** The 5 MCPs split cleanly into "self-contained" vs "needs-an-external-service-up". The PRD §6 (Current State table) and PRD §11 (Dependencies) document this — promote that knowledge into a guardrail so every fresh-context iter sees it without re-deriving from the PRD.
- **Rule going forward:** Use the table below as the diagnostic ladder when an MCP shows `✗ Failed to connect` or hangs. Don't change code until you've verified the matching external dependency is up. Tracker task T-MCP-INT2.

| MCP | Mac status | WSL status | External dependency (must be running) | Self-contained? |
|---|---|---|---|---|
| `sentinel` | ✅ Connected | ✅ Connected (via Tailscale → Mac Core) | Mac Docker + sentinel-core container | No — Mac-host gated |
| `playwright` | ✅ Connected | ✅ Connected (npx local) | None (Chromium/Firefox auto-downloaded) | Yes — fully local |
| `obsidian` | ✅ Connected | ✅ Connected (via socat 100.112.195.57:27124 → loopback) | Mac Obsidian app open + Local REST API plugin enabled | No — Mac-app gated |
| `mempalace` | ✅ Connected (own palace) | ✅ Connected (pipx, own palace at `/home/claude/.mempalace/`) | None (local palace; cross-machine sync is optional) | Yes — fully local |
| `marionette` | ✗ Failed to connect | ✅ Connected (Dart 3.12.0) | Windows host: Android emulator running + Flutter app in debug mode + VM service URI reachable | No — emulator+app gated |

Diagnostic notes:
- `sentinel` Mac-host gated → if Mac is asleep or Docker isn't running, both Mac and WSL clients fail. Wake Mac and confirm `docker ps` shows the sentinel container before retrying.
- `obsidian` Mac-app gated → opening Obsidian on Mac isn't enough; the Local REST API plugin must be enabled inside Obsidian and the launchd socat proxies (`com.bigsms.obsidian-tailscale-proxy`*) must be loaded (see iter-077 journal).
- `marionette` is "✓ Connected" in `claude mcp list` even when no emulator is running — the MCP server process just starts. The actual usability (getScreenDescription, tap, takeScreenshot) requires the Windows emulator + Flutter debug app + correct VM service URI. Tracker tasks T-MCP-R5/R6/R7 capture the emulator-lifecycle scripts that make this reliably reachable.
- WSL host is `100.74.102.102` over Tailscale; not currently SSH-reachable from Mac (publickey-denied since iter-077). Any task whose verify-clause needs to OBSERVE behavior on WSL (vs documenting it Mac-side) must either be (a) verification-only-against-prior-WSL-evidence, (b) chunked into a Mac-side `Ra` (docs/script) + a deferred WSL-side `Rb` (execution+evidence), or (c) skip-forward via the task-skip policy in the iter prompt.
