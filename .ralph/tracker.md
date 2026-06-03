# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Add `project_settings_schema.py` (§3 schema: `version`, `llm`, `git_publish`, `push`; `notify` delegated to the Notify schema) with a validator (reject unknown keys / bad enums) + `effective_project_settings(global, override)` deep-merge. Pytest: defaults, deep-merge correctness, unknown-key/bad-enum rejection.
- [x] Add the per-project settings store (global blob + per-repo overrides keyed by normalised `repo_key`, reusing the Notify `repo_key` normalisation) on the per-user `FileSettingsStore` root. Pytest: upsert/read/delete, ssh/https repo_key equivalence, per-user isolation.
- [x] Add the 6 `/api/v1/project-settings*` endpoints (§4.2), delegating the `notify` sub-object to the existing Notify store/validator (no duplication). Per-user isolation, `extra="forbid"`. Mount on the app factory. Pytest: full isolation matrix, effective-merge endpoint returns overridden-vs-inherited flags.
- [x] Add `project_settings_model.dart` (§3 mirror, forgiving parse) + `project_settings_service.dart` (effective read, global + per-repo writes). Unit tests: parse partial/forgiving JSON, partial writes, inherit-vs-override flags.
- [x] Add `project_settings_controller.dart` (StateNotifier, optimistic + revert). Unit tests for optimistic write + revert on failure.
- [x] Add `project_settings_screen.dart` with the Models + Git publishing sections (§5.2): default-branch picker, publish-mode segmented (default Merge & push), auto-publish switch with first-enable confirm dialog, protected-branch guard switch. Per-project mode shows "Inheriting global · Override" per field with revert. Widget tests: override + revert, first-enable confirm, default posture (Create PR off, auto-publish off).
- [x] Wire the Notify section to route to the Notify PRD's `NotifySettingsScreen` scoped to the repo (do NOT rebuild Notify UI); add the Phone-notifications `push.*` toggles + quiet hours. Widget tests for the push toggles. Degrade gracefully if the Notify screen isn't present yet (show a "coming soon"/disabled row, never crash).
- [x] Add entry points: "Project settings" row on `project_detail_screen.dart` (per-repo) + "Project defaults (global)" row in `settings_hub_screen.dart` (global mode) + route registration. Widget tests for both entry points opening the right scope.
- [x] `/docs` summary `GOCODE_PROJECT_SETTINGS_SUMMARY.md` (schema, scopes, effective-merge, the git-publish defaults PRD B reads, the notify-vs-push distinction). Update the deploy runbook with the new endpoints + WSL rebuild note.
- [x] Final gate: `flutter analyze` clean + `flutter test` green across `pockethands/`; the effective-settings endpoint returns correct merged values for a repo with and without an override; PRD B's documented fallback keys (`git_publish.default_branch`, `git_publish.mode`, `git_publish.auto_on_finish`) are present and readable via `GET /api/v1/project-settings?repo_key=…`.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
