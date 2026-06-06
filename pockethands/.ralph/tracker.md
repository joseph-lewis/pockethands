# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [ ] Rising-bubble sound plays in ALL six states (foreground/background/cold-start × Android/iOS) from the test matrix.
- [x] Upgrade installs (Android) pick up the new sound (channel bumped).
- [x] Server `build_payload` emits the `android` + `apns` sound blocks, with a unit test, and a data-only push emits neither.
- [x] Bundled asset confirmed present in built APK + `.app`.
- [x] No regression: deep-link, title decoration, dedup, retry all still pass.
- [x] Feature Catalog updated (✅ branded sound).
- [ ] All work committed (AGENTS.md rule 5 — commit before any Ralph op).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
