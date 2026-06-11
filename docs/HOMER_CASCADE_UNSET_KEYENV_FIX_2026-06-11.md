---
tags: [project-doc, pockethands, homer, resilience, bugfix]
date: 2026-06-11
status: complete
---
# Homer cascade resilience — unset `api_key_env` no longer nukes the whole loop

## Summary
A Homer loop paused with `paused_max_failures` because a single fallback model in
the cascade named an `api_key_env` that was empty in the loop's process env. The
runner **raised** on that one entry, which aborted the ENTIRE chat-completion (not
just that model), so the cascade never tried any other model → `[RUNNER FATAL]`
every iter → pause. Fixed globally so one misconfigured/unset key env can never
again kill a whole loop, on ANY project.

## Root cause
`homer_runner.py::_resolve_fallback_entry()` treated a named-but-unset
`api_key_env` as a HARD `raise RuntimeError(...)`. That raise propagated up through
`_build_targets()` → `chat_complete()`, so the cascade target list was never even
built. The original intent ("don't silently borrow the primary key against the
wrong provider") was correct; the **blast radius** was the bug.

### How the pause actually happened (post-mortem)
The loop was launched from a non-interactive bash shell that never sourced
`~/.zshenv`, so `HOMER_ORACLE_API_KEY` (the AI2 bridge token used by the
`cp/claude-sonnet-4-6` fallback) was empty. The cheap workers (glm-4.6 + 9router
cascade) were all on cooldowns, so the cascade fell to the bridge sonnet → unset
key → raise → fatal. NOT caused by changing models mid-run (model/endpoint changes
correctly apply on the next iter boundary).

## What changed
`~/.cursor/skills/homer/scripts/homer_runner.py` (the GLOBAL runner used by every
Homer loop on every project):
- `_resolve_fallback_entry()` now returns `None` (skip signal) for an unset
  `api_key_env` instead of raising.
- `_build_targets()` skips `None` results with a `[runner WARN]` line and only
  raises a clear `"no callable model targets"` error if EVERY entry (incl. the
  primary) is empty/unset — turning a confusing empty-list crash into a loud,
  actionable message.
- Added `Log.warn` (always-on, like `Log.err`).

Behavior verified with 4 scenarios: (A) unset-key fallbacks skipped, primary
survives; (B) present-key fallback kept; (C) all-unset raises loudly; (D) legacy
plain-string fallbacks unchanged (no regression).

## Also patched (running loops)
Each loop pins its own copy of `homer_runner.py` in `.homer/bin/` at launch, so the
two in-flight loops (`homer-20260611-131043-knowledge-health`,
`homer-20260611-093544-sync-autopilot`) had their pinned copies patched too (with
`.bak-pre-cascadefix-*` backups). The next iter re-execs the patched runner; no
restart needed.

## Not affected
The Ralph/Autopilot runner (`ralph_runner_openhands.sh`, WSL event-stream poller)
does NOT share this code path — no exposure there.

## Key files
- `~/.cursor/skills/homer/scripts/homer_runner.py` (`_resolve_fallback_entry`,
  `_build_targets`, `Log.warn`).
