# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] A user can create **multiple** webhooks (≥2 simultaneously), each with its own URL + secret + label, and revoke any one without affecting the others.
- [x] Pasting a webhook URL+secret into a real outbound-webhook config (or a `curl` POST) delivers a phone push within the existing notify latency.
- [x] Per-user isolation holds (test #2 green).
- [x] Plaintext secret is shown once and never stored (test #4 green).
- [ ] No regression to the existing CLI `/notify/send` path or `gocode-notify`.
- [ ] `agent_config_import` is untouched (this PRD is notify-only).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
