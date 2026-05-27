# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] `flutter analyze` clean (zero new warnings; pre-existing warnings unchanged).
- [ ] `flutter test` green across all new tests.
- [ ] Bash unit tests T-B1..T-B8 green.
- [ ] Bash integration test §10.2 green.
- [ ] Server-side tests §10.5 green.
- [ ] `ralph_run.sh --runner-kind openhands-conversation --prompt-file <tmp.md>` against a real PocketHands server with a real user JWT actually runs an iter and emits a `RALPH_*` marker.
- [ ] Two test users (`alice`, `bob`) can each pick a different default model in the app, see it persist across app restarts, and start loops that don't interfere.
- [ ] The Flutter app's LLM Profiles screen shows the new "Default Ralph Wiggums Loop Model" tile with the exact label string (case + wording matters — the user specifically named it).
- [ ] AGENTS.md mentions the third runner kind in the runner-list section.
- [ ] No `claude` binary, no tmux, and no Anthropic credentials are needed to run a `openhands-conversation` loop end-to-end.
- [ ] Sentinel review on the final diff: PASS (any findings addressed or recorded as `false_positive` / `wont_fix` with reasons).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
