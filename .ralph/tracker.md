# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Preconditions (§2.1) all ✓ at start — emulator booted, flutter debug running, Marionette MCP attached.
- [ ] OAuth sign-in with `joseph.evan.lewis@gmail.com` succeeds; the app shows Joseph's GitHub avatar / username on Home.
- [ ] All 18 screens in §4 visited; each has a screenshot saved.
- [ ] Every interactive element on each screen has been tapped (or explicitly skipped with a logged reason).
- [ ] Smoke conversation (§2.3) sends + receives at least one reply.
- [ ] `joseph-lewis/OpenHandApp` appears in the project list.
- [ ] MCP Catalog / Global / Knowledge Health screens render without error.
- [ ] Theme toggle (Light ↔ Dark) exercised on at least 4 screens.
- [ ] All mobile-polish edits (§6) committed individually with the required commit-message prefix.
- [ ] Final report at `docs/test-reports/<DATE>-pockethands-e2e-mac-report.md` with embedded screenshots is committed.
- [ ] One Obsidian AI-Capture written at `Inbox/AI-Captures/openhandapp-e2e-mac-<DATE>.md` summarising the pass (title, total findings, critical bugs, polish fixes applied, follow-ups).
- [ ] Sentinel review of the final diff returns terminal with `silentSuccess: true` OR all findings either dismissed (with a written `reason`) or addressed.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
