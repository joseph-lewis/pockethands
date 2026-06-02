# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Home screen has a `NavigationBar` with Home / Projects / Ralph / Settings tabs. Projects IconButton is gone from the app bar.
- [x] Greeting card shows time-of-day greeting + active chat count + project count. Updates on each page visit.
- [x] `RalphStatusTile` appears between greeting and chats when a loop is running; absent (zero height) otherwise.
- [x] Recent chats section shows 5 items by default; "Show N more" expands to all. Collapsed/expanded state persists across app restarts.
- [x] Projects section is a full scrollable list (not height-constrained to 50%); shows 8 items with a "Browse all" button if more exist.
- [x] Typing in the search bar filters chats AND projects locally (fuzzy). - "busminder driver" returns a project named "driver-busminder-flutter". - "bug" returns chats with "bug" in the title.
- [x] AI search triggers after 600ms debounce when local results are 0.
- [x] On confident AI match: auto-navigates after 1.2s with a cancel toast.
- [x] On no match (local + AI both fail): red snackbar with the query text.
- [x] Filter chips allow narrowing search to chats-only or projects-only.
- [x] `flutter analyze` clean; `flutter test` green.
- [ ] No regression in the existing navigation (ChatScreen, ProjectDetail, Settings, onboarding).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
