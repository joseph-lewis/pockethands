# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] User can **download a chosen repo for offline EDIT** (real checkout) and remove it.
- [ ] A **local EDIT chat** can read AND write within that one repo, driven by the local GGUF model offline or a user-chosen cloud model online.
- [ ] Every mutating action is a **reviewable staged diff** with per-hunk accept/reject, pre-turn checkpoint, and one-tap undo; auto-apply OFF by default.
- [ ] **Local commits** accumulate offline; on reconnect the user can **push / open PR / hand off to a server chat**, with a **notify** on completion.
- [ ] All read/write/run tools **hard-confined** to the bound repo root (fuzz-tested).
- [ ] **Offline Ask stays read-only** (asserted by test); **server Docker lane unchanged**; per-user isolation verified.
- [ ] `flutter analyze` clean; unit/widget/fuzz tests green; Sentinel pass; iOS+Android builds (debug+release) succeed.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
