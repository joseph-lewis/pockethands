# Homer Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.homer/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-003 @ 2026-07-10 12:26
- Task picked: T2 — Normal server chat and OAI endpoint.
- Result: success
- Tests: skipped (no test cmd configured for this generic-stack project)
- Lint: skipped (no lint cmd configured)
- Sentinel: skipped (disabled in config)
- Files changed: .homer/tracker.md, .homer/guardrails.md, docs/test-reports/e2e-2026-07-10-final-acceptance/REPORT.md
- Commit: c4c48f53
- Notes: Prior iter-002 had done the actual live-device work (drove full chat flow via ADB, found+evidenced a real bug: agent claimed a successful commit SHA `3a29245` in-chat but it's unreachable on the remote `gocode-test` repo — 404/422 via `gh api`, branch HEAD unchanged) but died mid-edit leaving uncommitted changes with a malformed REPORT.md (T2 content had been pasted mid-way through a T1 table cell, breaking markdown). This iter: git-stash-popped the iter-002 work, rewrote REPORT.md cleanly (T1 table intact, T2 as its own well-formed section), confirmed tracker.md T2 checkbox + FOLLOW-UP line were already correctly appended, verified guardrails.md lesson (recon-loop anti-pattern) was sound, and committed. Did NOT re-drive the live flow since iter-002's evidence (screenshots + gh api output) was already complete and valid — only the write-up needed fixing.

### iter-001 @ 2026-07-10 12:09
- Task picked: T1 — Establish live harness and baseline.
- Result: success
- Tests: skipped (no test cmd configured for this generic-stack project)
- Lint: skipped (no lint cmd configured)
- Sentinel: skipped (disabled in config)
- Files changed: docs/test-reports/e2e-2026-07-10-final-acceptance/REPORT.md, docs/test-reports/e2e-2026-07-10-final-acceptance/screenshots/t1-baseline-current-screen.png
- Commit: (pending, see git log)
- Notes: Verified device RF8R11D6J9T live via ADB, app foregrounded (versionName=1.0.1), server health 200, GitHub gocode-test full read/write access via gh CLI, logcat functional, Wi-Fi on. Marionette MCP not enabled this run (runner.mcp.enabled=false, no servers configured) — used ADB screencap/logcat/dumpsys + gh api + curl as the evidence trail instead, consistent with PRD's "repair/probe before deferring" guidance. Captured baseline screenshot of current foreground screen.
