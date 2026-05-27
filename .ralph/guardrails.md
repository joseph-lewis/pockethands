# Ralph Guardrails — Hard-Won Lessons

> This file is the loop's long-term memory. Every iteration reads it BEFORE picking a task.
> When a guardrail check fails or a bug is introduced, the loop appends a SHORT lesson here.
> Future iterations see these lessons in their fresh context and avoid repeating mistakes.

## Format for new entries

```
### [YYYY-MM-DD HH:MM] <one-line title>
- **Trigger:** what the agent was trying to do
- **Failure:** what broke (1-2 lines, paste the error if short)
- **Root cause:** the actual reason
- **Rule going forward:** the imperative to follow next time
```

## Universal rules (always-on)

- Never commit secrets, API keys, .env files, or credentials.
- Never delete a tracker checkbox to "skip" a task. If a task is wrong, escalate it in `journal.md` and stop the loop.
- Never edit `.ralph/prd.md` (it's the spec — read-only to the loop).
- Never run on a branch that isn't `ralph/*`. Check `git branch --show-current` first.
- Always run the configured test command before checking a box. No exceptions.
- Always run the configured lint command before checking a box. No exceptions.
- If a guardrail fails twice in a row on the same task, append a lesson AND stop the loop (the loop driver enforces this via `max_consecutive_failures`).
- Prefer reverting failing changes over committing partial work. Clean working tree at iter end.

## Project-specific rules (NAV_OVERHAUL run)

### Scope fences (PRD §2 — Ralph: READ EVERY ITER)

- **In scope:** new `SettingsHubScreen` + route registration + back-button audit + `go`→`push` migration for settings-style screens + UI/UX cheap fixes per PRD §3.UX. That's it.
- **Out of scope (DO NOT TOUCH):**
  - The OpenHands Python server (per AGENTS.md Rule 1 — never edit backend Python on the Mac).
  - LLM Profiles screen, MCP Catalog screen, Agent Config Sync screen — only their *icons* on Home AppBar (already removed in Phase 0).
  - Auth / GitHub OAuth flow.
  - Bottom-nav / shell-route patterns (PRD §7 says NO).
  - Material 3 ↔ Material 2 migration (PRD §7 says NO).
  - Any package additions other than `golden_toolkit` (PRD §7 says ONLY that).

### File whitelist (PRD §5 — never touch anything outside)

Allowed paths:
- `pockethands/lib/app.dart` (router config only)
- `pockethands/lib/features/settings/settings_hub/**` (new)
- `pockethands/lib/features/home/home_screen.dart`
- `pockethands/lib/features/mcp_community/my_submissions_screen.dart`
- `pockethands/lib/features/mcp_community/submit_new_screen.dart`
- `pockethands/lib/features/knowledge_health/knowledge_health_screen.dart`
- `pockethands/lib/features/notifications/notification_history_screen.dart` (read+wire only)
- `pockethands/lib/features/auth_diagnostics/oauth_logs_screen.dart` (read+wire only)
- `pockethands/lib/features/secrets/secret_metadata_screen.dart` (read+wire only)
- `pockethands/test/**` (new + updated tests)
- `pockethands/pubspec.yaml` (ONLY if adding `golden_toolkit`)
- `docs/test-reports/**`, `docs/follow_ups.md`, `docs/CHANGELOG.md`, `docs/POCKETHANDS_NAV_OVERHAUL_DONE.md`

If a fix would require touching anything else, STOP and file a FOLLOW-UP in `docs/follow_ups.md` — do NOT silently widen scope.

### Standing oracle guidance (PRD §7)

- **ShellRoute / StatefulShellRoute for bottom-nav?** → No, future PRD. Keep Settings hub a flat pushed screen.
- **Unify Material 2/3?** → No, out of scope. Use whatever the screen already uses.
- **Add `golden_toolkit`?** → Yes, AND ONLY that package.
- **Orphaned screen crashes on push?** → File FOLLOW-UP per T-NV-S3, wire route anyway, do NOT fix the provider.
- **Unrelated findings (F-1, F-2…)?** → All out of scope. This PRD is ONLY navigation.

### Test/lint commands (Flutter stack)

- Test: `cd pockethands && flutter test`
- Lint: `cd pockethands && flutter analyze`
- Both MUST be green before checking any box (per universal rules).
- DoD #3 requires **zero NEW analyzer warnings** on touched files. Existing warnings on untouched files are out of scope.

### Project AGENTS.md hard rules (from repo root)

- **Rule 1:** Never edit backend Python files on the Mac. (Not applicable to this PRD — it's pure Flutter — but listed for awareness.)
- **Rule 2:** Never commit secrets.
- **Rule 5:** Commit before walking away. Ralph commits per-iter automatically; do not leave untracked work that could be lost to stash/pop.
- **Rule 6:** Never hand-edit `.ralph/queue.json` to re-pop a completed PRD (use a new id+added_at).

### Phase 0 already shipped pre-Ralph

Phase 0 (T-NV-A1…A5) was completed manually by Claude before this PRD was queued (commit `e024677` on branch `ralph/20260527-092006` → carried into this branch's base). Ralph SHOULD:
1. Confirm the Phase 0 tests still pass (`cd pockethands && flutter test test/home_screen_test.dart`).
2. NOT re-do A1–A5.
3. Begin real work at T-NV-F1 (Phase 1).

If the Phase 0 widget tests now FAIL on this branch (which would mean something downstream broke them), the first iter must restore green before proceeding.

(Loop appends new lessons below this line.)

### [2026-05-27 08:09] sentinel_review needs a REAL git diff, not a summary
- **Trigger:** iter-023 T-NV-X1 closing review — passed an abbreviated/fabricated gitDiff (invented `@@ ... @@` hunk headers, summarized a 398-line new file as pseudo-code).
- **Failure:** `sentinel_review` ran (e7dmub9a9upabr49oev3i0yg) then FAILED with `ANALYZER_NO_REPO_ACCESS: ... could not read any of them from disk` — a deliberate refusal, NOT an infra outage.
- **Root cause:** Sentinel parses the gitDiff for changed-file paths then reads each file's FULL content from disk; a malformed/synthetic diff makes it unable to reconcile the diff with disk and it refuses rather than hallucinate.
- **Rule going forward:** Always pass the VERBATIM output of `git diff <base>..HEAD` (real `index`/`@@ -n,m +n,m @@` headers) to `sentinel_review.gitDiff`. Never abbreviate, summarize, or invent hunks. The repo IS readable — a clean single-file probe confirms it in seconds.
