# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] **B-AC1:** In Ralph mode, the chat page outlines (incl. the composer text-field outline at `chat_screen.dart:1945`), the mode toggle, and accent text render orange (`kRalphOrange`). Agent mode visually unchanged.
- [x] **B-AC2:** A single Ralph brand colour token (`kRalphOrange`) is the sole source of truth; no ad-hoc orange shades added to the chat page.
- [x] **B-AC3:** The orange theme is scoped to the chat subtree of a Ralph-mode conversation only — no other screen changes colour.
- [x] **B-AC4:** Empty chat shows the Ralph placeholder (distinct icon + title + body) in Ralph mode, and the original agent placeholder otherwise.
- [ ] **B-AC5:** On a populated chat, the only Ralph differentiation is the orange colour + the pre-existing Ralph strip/drafting bubble (no new chrome).
- [ ] **B-AC6:** Toggling Agent⇄Ralph live re-themes instantly with no flicker or navigation churn; all existing composer-mode tests stay green.
- [ ] **B-AC7:** `flutter analyze` clean + new B-Test-1..4 green.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
