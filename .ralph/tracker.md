# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Create `pockethands/lib/features/conversations/autopilot_routing.dart` with `AutopilotRoute`, `AutopilotRoutingThresholds` (autoFire 0.90, suggestFloor 0.60), `AutopilotHeuristicResult`, `classifyHeuristically(message)` (§3.1), and `resolveRoute(...)` (§3.2). No Flutter/network imports.
- [x] Add `test/features/conversations/autopilot_routing_test.dart` covering: hard-agent short messages, questions, single-file edits, strong-autopilot keywords (overnight/e2e/marionette/playwright/build-the-whole), multi-item checklists, and every confidence→outcome boundary (0.59, 0.60, 0.89, 0.90). All pass with `flutter test`.
- [x] Add `classify_task_route()` + `ralph_classify_prompt.md` asset + `_FALLBACK_CLASSIFY_PROMPT` to `.pockethands-patches/v0/openhands/server/routes/ralph_synthesis.py`, mirroring `synthesize_prd_markdown()` (guarded imports, off-thread `llm.completion()`, `POCKETHANDS_RALPH_CLASSIFY_TIMEOUT_SEC` default 12.0 floor 1.0, returns `None` on any failure).
- [x] Add `POST /api/v1/ralph/classify` to `.pockethands-patches/v0/openhands/server/routes/ralph.py` (auth `ralph:start`, body `{message, conversation_id, selected_repository?}`, defensive JSON parse + clamp, `422 empty_message`, fallback `{route:"agent",confidence:0,source:"fallback"}` on any model failure, info-log on fallback). NEVER 5xx for model errors.
- [x] Add a Python unit test (overlay test dir) for the classify route: empty message → 422; model-unavailable → fallback agent; well-formed model JSON → passthrough; malformed model JSON → fallback. Document the WSL rebuild step in the tracker note (human triggers rebuild per runbook §2.5).
- [x] Add typed classifier client `classify(...)` (in `autopilot_classifier_api.dart` or `ralph_api.dart`) → `AutopilotClassification`, with a 12s timeout and a safe `fallback` (route agent) on any error. Unit-test the JSON parse + error→fallback path.
- [x] Rework `chat_screen.dart` `_send()` to: parse slash commands → `classifyHeuristically` → (conditionally) `classify()` → `resolveRoute` → branch to `_sendAgentTurn` / `_startAutopilot` (+Undo) / show suggestion chip. Keep `_sendRalphMode` logic intact (rename to `_startAutopilot`, no duplication). `flutter analyze` clean.
- [x] Create `autopilot_suggestion_chip.dart` (§3.4) and mount it above the composer when `_pendingSuggestion != null`. "Run on Autopilot" → `_startAutopilot`; "Just chat" → `_sendAgentTurn` + per-conversation soft-bias so it stops suggesting.
- [x] Implement the auto-fire Undo snackbar (§3.3): "Building this on Autopilot — Undo" (~8s); Undo calls `RalphApi.stop(force)` for the conversation and restores the message to the composer.
- [x] Add the always-on manual "Run on Autopilot" action (composer overflow menu AND/OR send-button long-press, §3.5). Bypasses the classifier. Add a widget test asserting it triggers `_startAutopilot`.
- [x] Remove `ComposerModeToggle` from `chat_screen.dart` AppBar; delete `composer_mode_toggle.dart` and its tests. Re-key the orange Autopilot chrome off "loop active for this conversation" (§6.4), not the removed toggle.
- [x] Decide `composer_mode.dart`'s fate (keep store for soft-bias OR delete if unreferenced); ensure NO dead imports / unused providers. `flutter analyze` clean; rewrite/delete the toggle widget tests so the suite passes.
- [x] In `slash_command_handler.dart`: add `/autopilot` + `/auto` (+ `autopilot-status`, `autopilot-queue*`, `autopilot-stop`, `autopilot-progress`, `autopilot-stream` aliases) mapping to the same `SlashCommandKind`s; KEEP all `ralph*` tokens as hidden back-compat aliases. Update all user-facing help/hint strings to `/autopilot`.
- [x] Add/extend `slash_command_handler` tests: `/autopilot <text>` and `/auto <text>` parse to `start`; `/ralph <text>` still parses to `start` (back-compat); the longest-first ordering still resolves `/autopilot-queue-add` correctly.
- [x] Run `rg -n "Ralph" pockethands/lib` and rename ONLY user-facing display strings per the §5.2 table (status pill "Autopilot NN%", queue screen "Autopilot queue", LLM profile "Default Autopilot Model", empty-state, snackbars, home tiles, the 5 screens' titles). Do NOT touch identifiers/files/keys/endpoints/enum cases/comments.
- [x] `rg -n "\"Ralph|'Ralph| Ralph |>Ralph" pockethands/lib` (display-ish hits) returns no user-facing "Ralph" left; `flutter analyze` clean; `flutter test` green; visually confirm Settings shows "Default Autopilot Model".
- [ ] Add the 6 `/api/v1/git/*` endpoints (§11.7) as an additive overlay router in `.pockethands-patches/v0/openhands/server/routes/` (new `git_ops.py`): `pull` (rebase --autostash), `push` (FF-only, never force), `diff`, `merge` (source→target + push), `pull-request` (push + open GitHub/GitLab PR via the user's linked OAuth token), `branches/search`. Branch guard + structured `{reason,detail}` errors. Mount on the app factory. Pytest with a fake git runner + temp repo + isolation test. (Human triggers WSL rebuild per runbook §2.5.)
- [ ] Add typed client `pockethands/lib/services/git_ops_api.dart` for the 6 endpoints, each with a safe error path mapped to a user message. Unit-test JSON parse + error mapping.
- [ ] Add `pockethands/lib/features/conversations/git_bar.dart` (key `chat-git-bar`): Pull + Push always; "Review & Merge" only when the conversation has a mergeable `ralph/*` Autopilot branch; collapses while the composer is focused/non-empty, expands when idle. Widget test: collapse-on-typing, Review&Merge visibility gating, muted state with no repo.
- [ ] Add `pockethands/lib/features/conversations/review_merge_sheet.dart`: header + commit count + changed-files summary (`/git/diff`) + target-branch picker (default pre-selected from PRD C / repo default, remembers on change, §11.5) + side-by-side **Merge & push** (default) and **Create PR** (secondary) actions wired to `/git/merge` and `/git/pull-request`. Widget test both actions + branch retarget + remember-on-change.
- [ ] Wire `chat_screen.dart`: mount the git bar; read `git_publish.mode` + default branch + `git_publish.auto_on_finish` from settings (PRD C if present, else fallbacks per §11); implement auto-publish-on-finish (§11.6) that fires Merge&push or Create PR when the loop finishes IF `auto_on_finish` is ON, respects branch guard + pull-before-push safety, and sends a phone notification on success/failure. Widget/integration test: auto-publish OFF (explicit affordance shown) vs ON (publishes + notifies); failure → explicit affordance + error notification.
- [ ] FOLLOW-UP: re-add widget coverage for the loop-active orange chrome + `_ChatEmpty` (§6.4) — iter-011 re-keyed it off `autopilotLoopActiveProvider` but added no test; the 9 old toggle-driven retheme/empty-state tests were deleted in the composer_mode.dart removal. Drive `autopilotLoopActiveProvider` / ralph status to assert orange-when-loop-active and neutral otherwise.
- [ ] Full `flutter analyze` clean + `flutter test` green across the whole `pockethands/` suite. No dead code, no unused imports, no references to the removed toggle. Update `docs/` with a short `GOCODE_UNIFIED_CHAT_AND_AUTOPILOT_SUMMARY.md` (what changed, files touched, the new routing thresholds, the rename map, the git-bar/merge endpoints, and the WSL-rebuild reminder for the classify + git endpoints).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
