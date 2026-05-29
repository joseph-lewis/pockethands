# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [ ] Holding the mic on a real phone records audio and returns real transcribed text (not the stub).
- [ ] A spoken `handleUserAuthCallback` / `git diff` / `pubspec.yaml` transcribes accurately (context injection working).
- [ ] Dictating with the cursor mid-prompt inserts AT the cursor, caret lands after the insert, keep typing — NOT appended to the end.
- [ ] **Two users NEVER see each other's dictionary or conversation context (per-user isolation test green — rule 3).**
- [ ] `GROQ_API_KEY` is NOT in git; backend is swappable via env with zero code change.
- [ ] Moving to a new server = same overlay + env vars; transcription works with no extra code (self-deploy verified).
- [ ] On permission-denied / empty / network failure, the user's typed text is NEVER discarded; a non-blocking SnackBar shows instead.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
