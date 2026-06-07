# T-N5 applied — 2026-06-08

## What was edited
`~/.cursor/skills/ralph/scripts/_loop_inner.sh` → `push_notify_local()`:
1. **Friendly project name** — derives basename of `loop.origin_repo`
   (= `OpenHandApp`) instead of the ugly worktree dir (`ralph-20260607-211432`).
   Falls back to `loop.repo_label` → raw `PROJECT_NAME`.
2. **`--autopilot` flag** — added to every loop `gocode-notify send` so the
   Autopilot tray badge is forced on (belt-and-braces vs server kind mapping).
3. **PRD/chat context in body** — derives a humanized PRD title from
   `running_prd_path` and appends it to `--body` (CLI has no `--chat` flag, so
   the context rides in the body, which the client renders verbatim).

## What was DEFERRED (and why)
- The IDENTICAL edit to `~/.cursor/skills/homer/scripts/_loop_inner.sh` was NOT
  applied because a Homer loop was actively iterating at edit time (guardrail #4:
  never edit loop scripts mid-run — caused a crash 2026-06-07). Apply the same
  change to the Homer copy when no Homer loop is running.
- The `GOCODE_AUTOPILOT_OWNS_TURN=1` env-marker export (PRD T-N5 #4) is tied to
  the npm package's `on_stop.ts` suppression contract, which is part of the
  separate source-reconstruction Homer PRD. Deferred until that lands.

## Verification
- `bash -n _loop_inner.sh` → VALID (no syntax error).
- Backup taken: `_loop_inner.sh.bak-tn5-20260608-024419`.
