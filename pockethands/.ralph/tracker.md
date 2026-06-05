# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [ ] Airplane-mode cold launch (post-first-online-launch) lands on Home with real cached recent chats, project count, and projects list — no error screen.
- [ ] Opening a previously-viewed chat offline shows its full transcript incl. the last AI message ("continue where I left off" — read-only).
- [ ] All read-only Settings screens + LLM profiles render offline.
- [ ] Status dot is RED offline, GREEN online (AMBER = server unreachable).
- [ ] A prompt composed offline is queued, survives an app restart, and auto- flushes to the server on reconnect, then behaves as a normal pending message.
- [ ] Two accounts on one device never see each other's cached data (ADB-verified).
- [ ] Sign-out wipes that account's cache; re-launch offline shows onboarding.
- [ ] Navigation is visibly snappier on a warm cache.
- [ ] `flutter analyze` clean; all unit/widget tests green; Sentinel pass; builds succeed on iOS + Android.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
