# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Cold-launch chat that was in Ralph mode → orange chrome visible on the FIRST frame, no flicker.
- [ ] Kill app while in ralph-mode chat → relaunch → same chat → still orange.
- [ ] Chat-page pill appears when `GET /ralph/status` returns a running/paused loop for this project's `projectId`.
- [ ] Pill shows correct `%` and `+N queued` badge.
- [ ] Tapping pill opens expanded sheet with ETA, elapsed time, queue list.
- [ ] Sheet "Manage queue →" navigates to `RalphQueueScreen`.
- [ ] Sheet "Stop loop" shows confirm dialog; confirming stops the loop.
- [ ] Pill is absent / shimmer when no loop / first poll in flight.
- [ ] Pill refreshes every 2 min (testable via `TestWidgetsFlutterBinding` fake timers) and on app-resume.
- [ ] Queue screen: pending entries are drag-reorderable.
- [ ] Queue screen: active entry is NOT draggable (no drag handle, pinned top).
- [ ] Queue screen: dragging calls `POST /ralph/queue/reorder`; server reject rolls back with snackbar.
- [ ] Queue screen: swipe OR ✕ icon both show confirm dialog before delete.
- [ ] Queue screen: each row shows ETA-until-start when status data available.
- [ ] `flutter analyze` clean; `flutter test` green.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
