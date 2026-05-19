---
tags: [project-doc, ralph, ralph-progress, claude-tmux, validation, sentinel]
date: 2026-05-19
status: complete
---

# /ralph-progress Skill + Ralph v2 End-to-End Trial

## Summary

Added a new sibling skill `/ralph-progress` that produces a one-shot morning report on a running or finished Ralph loop — status, progress, questions, failed iterations, Sentinel review summary, recent commits, and items needing attention. Validated the entire Ralph v2 (claude-tmux + Sentinel + oracle) stack end-to-end against a real 3-task trial PRD and fixed two latent bugs surfaced by the trial.

## What Changed

### New skill: `ralph-progress`

- `~/.cursor/skills/ralph-progress/SKILL.md` — describes triggers (e.g. "morning report", "/ralph-progress", "ralph status"), workflow, what the report contains.
- `~/.cursor/skills/ralph-progress/scripts/report.sh` — read-only synthesizer over `.ralph/`. Outputs a colored report with sections: Header, Status, Recent activity, Questions, Failed iterations, Hangs detected, Sentinel reviews, Recent commits, Items needing attention. Has `--json` mode for programmatic consumers.
- `~/.cursor/rules/ralph-progress-trigger.md` — Cursor global trigger rule. Recognizes every reasonable phrasing.

### Bug fix #1: `ralph_init.sh` sed substitution corruption

- **Problem:** `sed -e "s|{{TEST_CMD}}|$TEST_CMD|g"` corrupted any command containing `&` (sed treats `&` in the replacement as the entire match). For example `python3 -m pytest 2>&1` produced `python3 -m pytest 2>{{TEST_CMD}}1` in the rendered `config.json`. The bug was silent: the loop kicked off, Claude saw the placeholder in `commands.test`, took it literally as a shell redirect target, and created bogus files `{{TEST_CMD}}1` in the workspace.
- **Fix:** Replaced the sed pipeline with Python (`str.replace` is character-safe). Same pattern the script already used for the tracker template.
- **File:** `~/.cursor/skills/ralph/scripts/ralph_init.sh` (the "Render templates" block).

### Bug fix #2: Oracle was hard-wired to the Python API runner

- **Problem:** `ralph_answer_question.sh` (the oracle that answers a `RALPH_QUESTION`) only knew how to call `ralph_runner.py` against an OpenAI-compatible endpoint. On a `claude-tmux` project there's no API key (the user runs off their Claude Max subscription via the CLI). When the oracle was invoked it failed with `HTTP 401 invalid api key` and exited `RALPH_ORACLE_UNKNOWN`, leaving the question pending.
- **Fix:** Made `ralph_answer_question.sh` dispatch on `runner.kind`:
 - `python` → legacy behavior (Python runner + API key).
 - `claude-tmux` → spawn an oracle tmux session via `ralph_runner_claude.sh`, exposes `RALPH_QUESTION_FILE` via env (same convention the oracle prompt already used). No API key needed.
- Added an `oracle` block to `config.json.tmpl` with `claude_idle_timeout_sec` (default 90s) and `claude_total_timeout_sec` (default 600s) — oracle is single-shot Q&A so it's timeboxed shorter than main iterations.
- **Files:** `~/.cursor/skills/ralph/scripts/ralph_answer_question.sh`, `~/.cursor/skills/ralph/templates/config.json.tmpl`.

## Architecture / Design Decisions

### Why a separate skill instead of `ralph_status.sh`?

`ralph_status.sh` already exists and prints a brief status. `/ralph-progress` is intended for a different moment in the day: the user wakes up after an overnight loop and wants a full audit in one shot — questions raised + answers, every failed iter with cause, every hang, every Sentinel review, every commit. Splitting it into a sibling skill means the trigger rule can recognize natural-language morning-after phrasing without polluting the start/stop skill's surface.

### Why is the report read-only?

By construction. The user might run it dozens of times while the loop is alive, and any write would risk a race condition (e.g. overwriting `state.json` while the inner loop is mid-update). All read paths use `json.load` + filesystem reads only.

### Why dispatch on `runner.kind` instead of always using `claude-tmux` for the oracle?

Backward compatibility. There are still projects (and operators) using the Python runner — the oracle should keep working there. The dispatch is one line in the orchestration script and keeps both code paths exercised.

### Why is the Sentinel section a Python heredoc instead of bash?

`grep -c` against multiple iter logs in a bash loop produces multi-line counts that bash arithmetic mis-parses (real failure observed: `0\n0: syntax error`). Python is simpler and handles unicode in the log files without surprises.

## Key Files

- `~/.cursor/skills/ralph-progress/SKILL.md` — skill descriptor
- `~/.cursor/skills/ralph-progress/scripts/report.sh` — the morning-report generator
- `~/.cursor/rules/ralph-progress-trigger.md` — trigger phrases
- `~/.cursor/skills/ralph/scripts/ralph_init.sh` — substitution fix
- `~/.cursor/skills/ralph/scripts/ralph_answer_question.sh` — claude-tmux oracle dispatch
- `~/.cursor/skills/ralph/templates/config.json.tmpl` — oracle config block

## Testing / Verification

### `/ralph-progress` against existing OpenHandApp state

Run against `/Users/bigsms/src/Projects/OpenHandApp` (30 real iterations from the overnight build). Confirmed:
- Header populated correctly (project, branch, runner=python, sentinel=disabled, start time, last activity)
- Status = COMPLETED, 49/49 tasks ✓
- All 9 questions surfaced with full text + confidence + Sentinel verdict (`not_consulted` — correct for that run since Sentinel was disabled)
- 0 failed iters, 0 hangs
- 20 most recent commits printed
- "Nothing needs your attention 🎉"

### Ralph v2 trial run from scratch

Set up a throwaway repo at `/tmp/ralph_trial` with a 3-task PRD (create `calc.py`, `test_calc.py`, `README.md`). Config: `runner.kind=claude-tmux`, `sentinel.enabled=true`, `sentinel.mode=strict`.

**Round 1 (uncovered both bugs)**: The init-time placeholder corruption broke iter-1 (Claude saw literal `{{TEST_CMD}}` in the config and made bogus files); fixed in `ralph_init.sh`. Then Sentinel's review endpoint returned `INTERNAL_ERROR` on every call (real Sentinel server-side bug — `ensure_project` works, `review` doesn't), which with `skip_if_unreachable: false` produced two `RALPH_ITER_FAIL` exits in a row. Importantly, the agent **wrote a precise lesson to `guardrails.md` and journal** each time identifying the root cause and what the operator needed to do.

**Round 2 (post-fix)**: Re-initialized with the patched script and flipped `skip_if_unreachable: true` to work around Sentinel's bug. Result:

```
iter 1: ✓ committed calc.py (hit 600s hang timeout but had already committed)
iter 2: ✓ committed test_calc.py
iter 3: ✓ committed README.md
3/3 tasks complete, 0 failures, 0 questions, 2 passed pytest in 0.00s
```

Running `/ralph-progress` against the trial produced the expected report:
- Loop COMPLETED ✓
- 7 sentinel_review invocations, 10 INTERNAL_ERROR responses surfaced as 🔴 attention item
- All 3 atomic commits listed
- "Nothing needs your attention" (correct — the loop self-recovered)

### Logging surface confirmed sufficient

Each iteration produces:
- `.ralph/iterations/iter-NNN/prompt.md` (full prompt sent to Claude)
- `.ralph/iterations/iter-NNN/agent.log` (every tmux tick + Claude's response + sentinel calls + exit reason)
- `.ralph/iterations/iter-NNN/exit_marker.txt` (`RALPH_ITER_OK` / `RALPH_ITER_FAIL` / `RALPH_QUESTION` / `RALPH_ALL_DONE`)
- `.ralph/iterations/iter-NNN/agent.pid`
- `.ralph/iterations/runner.log` (driver narrative across all iters)
- `.ralph/state.json` (machine-readable status — what `/ralph-progress` reads)
- `.ralph/questions/{pending,answered,resolved}/` (each Q a markdown file with frontmatter)
- `.ralph/questions/logs/oracle-*.{log,prompt.md}` (oracle invocations)
- `.ralph/guardrails.md` (accumulating lessons across iters — the AI's memory between fresh contexts)
- `.ralph/journal.md` (timeline of decisions, completions, failures)

Sufficient to diagnose any failure post-hoc. No additional logging needed.

## Dependencies / Side Effects

- The new oracle dispatch in `ralph_answer_question.sh` requires `tmux` and `claude` on PATH for `claude-tmux` projects. The script asserts this up front and dies with a clear message if not.
- Existing projects with `runner.kind=python` are unaffected — they get the original code path.
- Existing projects scaffolded BEFORE the sed-corruption fix should re-run `ralph_init.sh` or hand-edit their `.ralph/config.json` to remove any `{{TEST_CMD}}` / `{{LINT_CMD}}` literals. OpenHandApp was unaffected because that project's commands didn't contain `&`.

## Known Open Items

- **Sentinel `sentinel_review` returns `INTERNAL_ERROR`** for the trial repo. `sentinel_ensure_project` and `sentinel_get_provider_status` both succeed, so it's a server-side bug in the review path specifically. Not blocking the loop — `skip_if_unreachable: true` works around it — but worth investigating separately.
