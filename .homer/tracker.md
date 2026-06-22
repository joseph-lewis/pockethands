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
- [x] Timestamped backup exists and a documented revert restores stock behavior.
- [x] No other provider (cx/kr/kc/cl/gh) is affected.
- [x] Patch source + runbook committed to this repo.
- [ ] Variants use GA `output_config:{effort}` (NOT the obsolete `effort-2025-11-24` beta header, NOT raw `budget_tokens`); per-family valid levels enforced per F3 table (opus-4-8: low/medium/high/xhigh/max; sonnet-4-6 & opus-4-6: low/medium/high/max — NO xhigh; opus-4-5: low/medium/high; haiku: effort variants only if a live probe confirms support, else none).
- [ ] UI: new variants appear on the dashboard "Available Models" screen (Providers → Claude Code) with CLEAR display names (effort + hint); existing provider page / round-robin+sticky / Add-Model / Disable-All still work. (Grouping/effort-dropdown is STRETCH, not required.)
- [ ] `cc/claude-opus-4-8-ultracode` exists (Opus-4.8 only): sends `effort:"xhigh"` + a workflow-orchestration system-prompt permission; returns a valid streamed completion; and the run DOCUMENTS (from a live test) whether Dynamic Workflows actually fan out through 9Router or degrade to "xhigh + workflow-encouraging prompt only" (either outcome passes; the finding must be reported, not assumed).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "homer: all tasks complete" message.
3. Write a summary to `.homer/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
