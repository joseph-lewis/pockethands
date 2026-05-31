# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] FIRST_TASK: Fill this in. The PRD had no checkboxes — edit .ralph/tracker.md and add real, independently-verifiable tasks before running the loop.
- [x] T-1: Backend overlay (`.pockethands-patches/v0/openhands/server/agent_config_import/router.py`) — stop persisting *failed* syncs as the last-sync-status. Only write the per-user status file when `not body.dry_run and not result.errors`. A 0-synced/0-error sync still persists (timestamp update). Failed attempts return errors in the response body only.
- [ ] T-2: Backend overlay (`router.py`) — add a per-user-scoped `DELETE /api/v1/admin/agent-config/last-sync-status` endpoint that unlinks the user's `agent_config_sync_status.json` (idempotent on missing file) and returns the zeroed never-synced shape (`synced` all 0, `skipped` all 0, empty `errors`/`portability_warnings`, `timestamp: null`). Same auth + `_last_sync_file` isolation as the other routes.
- [ ] T-3: Flutter — add a Clear/Dismiss affordance for *historical* errors. (3a) `AgentConfigSyncService.clearLastSyncStatus({required String baseUrl})` issuing `DELETE .../last-sync-status`, reusing `_parse`/auth/result sealed types, returning a `LastSyncStatusResult` (cleared → never-synced semantics). (3b) `AgentConfigSyncController.clearStatus()` setting `hasNeverSynced: true`, `clearLastResult: true`, `clearLastError: true` on success. (3c) In `_SkippedAndErrors`, when `result.hasErrors`, add a trailing "Dismiss" button on the "Errors: N" ExpansionTile calling `ctrl.clearStatus()` + confirmation SnackBar. Keep distinct from the transient `_ErrorBanner`.
- [ ] T-4: Flutter (`agent_config_sync_screen.dart`) — tighten the empty-state copy (`_helperText()` + the `_onSync` pre-flight) so it explains that having GitHub/GitLab repos is NOT enough — a chat must be attached (clone a repo into an open chat, or enter a server path manually). Keep it in the neutral `_InfoBanner` (not red). No "OpenHands" wording in rendered strings.
- [ ] T-5: Tests. Backend overlay pytest (create/find under `.pockethands-patches/v0/tests/.../agent_config_import/`): `test_failed_sync_does_not_persist_status`, `test_clean_sync_persists_status`, `test_clear_last_sync_status_deletes_file` (idempotent), `test_clear_is_user_scoped`. Flutter (`pockethands/test/agent_config_sync_screen_test.dart`): errors+Dismiss renders, tapping Dismiss calls service DELETE and the section disappears, empty-state copy is the neutral banner with the new GitHub/GitLab-clarifying text. `flutter analyze` clean, `flutter test` + overlay `pytest` green.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
