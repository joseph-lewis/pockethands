# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Claude-running-inside-Cursor produces **ONE** notification (source = Cursor); two genuinely different chats finishing together still produce **two**.
- [x] Single-source notifications (Cursor / Claude / OpenCode alone) unchanged; subagents still never notify.
- [x] FOLLOW-UP (T-N2): client fast-path lock in `tools/gocode-notify/src/on_stop.ts` (best-effort, fail-open defence-in-depth; server dedup in `dispatcher.py` is authoritative and shipped in iter-027).
- [x] Synced IDE chats appear on the **home** Recent list (badged read-only) and the external-IDE notification **deep-links into the synced chat**, not Home.
- [ ] The home greeting shows the **true total** project count across linked providers (no flicker, no paint block).
- [ ] Per-user isolation verified (dedup + synced surfacing); `flutter analyze` clean; unit/widget/CLI tests green; Sentinel pass (best-effort); iOS+Android builds (debug+release) succeed.
- [ ] CLI change noted for the next `@trygocode/notify` publish; server change is an overlay baked at image build (operator rebuild step noted in the tracker).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
