# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] FIRST_TASK: Fill this in. The PRD had no checkboxes — edit .ralph/tracker.md and add real, independently-verifiable tasks before running the loop. (DONE iter-001: transcribed PRD §2 tasks T-FR-1..T-FR-5 below.)
- [x] T-FR-1 — Bootstrap JWT validation service (≤120 lines, 1 commit). Create `pockethands/lib/core/auth/jwt_bootstrap_validator.dart` with a single static entry-point `Future<JwtBootstrapResult> validate({required AuthenticatedDio dio, required String baseUrl})`: GET `/api/v1/web-client/config` with a 5s timeout; returns `JwtBootstrapResult.valid`, `.expired` (401/403 ONLY), or `.networkUnknown` (any other failure — never log out on a network blip). Add `test/core/auth/jwt_bootstrap_validator_test.dart` covering all 4 branches (valid, 401, 503, network timeout). DO NOT wire into `app.dart` (that's T-FR-2). (PRD §2 T-FR-1; AC-1, AC-5)
- [x] T-FR-2 — Wire bootstrap validator into auth controller (≤90 lines, 1 commit). Extend `pockethands/lib/core/auth/auth_controller.dart` `build()` to call `JwtBootstrapValidator.validate(…)` after the secure-storage read. Call `markSignedOut()` ONLY on `JwtBootstrapResult.expired`; on `.networkUnknown` keep the row + render the existing offline banner (`server_status_provider.dart`); `.valid` = no-op. Gate the call site behind a `kEnableBootstrapJwtValidation` const (default `true`) for trivial rollback. Add `test/core/auth/auth_controller_bootstrap_test.dart` with 3 tests (one per result branch). (PRD §2 T-FR-2; AC-1, AC-5)
- [ ] T-FR-3 — Home empty-state "Browse projects" CTA (≤60 lines, 1 commit). In `pockethands/lib/features/home/home_screen.dart` `_HomeEmptyState`, add a `FilledButton.icon` (`Icons.folder_open`, label "Browse projects") wired to `context.pushNamed(ProjectListScreen.routeName)`. Shorten the subtitle to a single sentence ("Tap below to pick a Git repo and start a conversation."). Keep the existing AppBar folder icon. Add a widget test in `test/features/home/home_screen_test.dart` verifying the CTA exists, is tappable, and routes correctly. (PRD §2 T-FR-3; AC-2)
- [ ] T-FR-4 — Linked Providers "Sign in again" CTA (≤80 lines, 1 commit). In `pockethands/lib/features/settings/linked_providers/linked_providers_screen.dart`, when `err is LinkedProvidersException && err.reason == LinkedProvidersException.reasonUnauthorized`, render a dedicated error state: `Icon(Icons.lock_outline)`, title "Your session has expired.", subtitle `err.message ?? 'Sign in again to load your linked providers.'`, primary action "Sign in again" → `ref.read(authControllerProvider.notifier).markSignedOut()` then `context.go(kSignInRoute)`, plus a de-emphasised secondary "Retry". All other reasons keep the existing generic error UI. Add a widget test for the unauthorized branch (right CTA renders + tapping it triggers sign-out). (PRD §2 T-FR-4; AC-3)
- [ ] T-FR-5 — Docs + smoke-test script (≤50 lines, 1 commit; manual E2E [DEFERRED — Joseph runs E2E]). Write `docs/FIRST_RUN_AND_DISCOVERY.md` (stale-JWT root cause, validator behaviour matrix, new Home CTA discoverability win) and `docs/test-reports/2026-05-28-first-run-discovery-joseph-e2e-script.md` (manual checklist for Joseph: (1) clear app data → confirm `/onboarding`; (2) sign in → confirm empty Home now has CTA; (3) tap → land on Projects; (4) edit secure-storage row to a 90-day-old fake JWT → confirm boot-time validator catches it → land back on `/onboarding`). Ralph runs in-loop only: `flutter analyze` clean + scoped `flutter test` green + `flutter build apk` succeeds + Sentinel pass. Ralph does NOT execute the manual emulator script. (PRD §2 T-FR-5; AC-4)
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
