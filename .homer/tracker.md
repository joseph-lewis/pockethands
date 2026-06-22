# Homer Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] `GET https://ai.jeltechsolutions.com/v1/models` lists the new Claude variants (e.g. `cc/claude-opus-4-8-xhigh`) alongside the unchanged base models.
- [x] Base `cc/claude-opus-4-8` behaves IDENTICALLY to pre-patch (same default effort/thinking — confirmed by request capture, not assumption).
- [x] A suffixed variant (e.g. `cc/claude-opus-4-8-xhigh`) returns a correct streamed completion, with extended thinking actually engaged, AND tool-calls still work.
- [x] Effort variants exist for opus + sonnet + haiku families.
- [x] Re-running the patch script is a clean no-op (idempotent).
- [ ] Simulated update (`npm i -g 9router` then restart) → variants come back automatically via the start-time patch hook. Logins/usage DB untouched.
- [ ] Timestamped backup exists and a documented revert restores stock behavior.
- [ ] No other provider (cx/kr/kc/cl/gh) is affected.
- [x] Patch source + runbook committed to this repo.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "homer: all tasks complete" message.
3. Write a summary to `.homer/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
