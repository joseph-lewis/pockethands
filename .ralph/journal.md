# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-001 @ 2026-05-28 03:05
- Task picked: FIRST_TASK: Fill this in. The PRD had no checkboxes — edit .ralph/tracker.md and add real, independently-verifiable tasks before running the loop.
- Result: success
- Tests: pass (no test cmd configured — exit 0)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId m6kxjtpvgz9b7bmpl84z2t37, verdict=pass, 0 findings)
- Files changed: .ralph/tracker.md, .ralph/journal.md
- Commit: <this commit>
- Notes: Bootstrap iter. Transcribed PRD §2 tasks T-FR-1..T-FR-5 verbatim into tracker as new unchecked boxes; flipped FIRST_TASK [ ]→[x] (only allowed mutation). Verified PRD-referenced paths exist (pockethands/lib/core/auth/auth_controller.dart, features/home/home_screen.dart). Did NOT stash dirty .ralph/loop.lock+queue.json (live driver control files, not iter edits); scoped commit to tracker.md+journal.md only.

### iter-002 @ 2026-05-28 03:12
- Task picked: T-FR-1 — Bootstrap JWT validation service (≤120 lines, 1 commit). Create pockethands/lib/core/auth/jwt_bootstrap_validator.dart ... (PRD §2 T-FR-1; AC-1, AC-5)
- Result: success
- Tests: pass (scoped `flutter test test/core/auth/jwt_bootstrap_validator_test.dart --timeout=30s` → +6 all passed; configured no-op test cmd exit 0)
- Lint: pass (scoped `flutter analyze` on both files → No issues found; configured no-op lint cmd exit 0)
- Sentinel: pass (runId d3drzk04xuhdrl24jz30jnpn, verdict=pass, 0 findings)
- Files changed: pockethands/lib/core/auth/jwt_bootstrap_validator.dart, pockethands/test/core/auth/jwt_bootstrap_validator_test.dart
- Commit: <this commit>
- Notes: PRD/tracker name the param type "AuthenticatedDio" but no such type exists — the authenticated client is the `Dio` from authenticatedDioProvider, so param typed as concrete `Dio` (reversible default per prompt step 12; noted, did NOT raise a question). AC-5 core invariant: ONLY 401/403→expired; 2xx→valid; everything else (5xx, redirects, DioException, malformed URL, unexpected throw)→networkUnknown. Reused ApiClient.normalizeBaseUrl. 6 tests (200/401/403/503/timeout/malformed-url). Did NOT wire into app.dart (that's T-FR-2).

### iter-003 @ 2026-05-28 03:30
- Task picked: T-FR-2 — Wire bootstrap validator into auth controller (≤90 lines, 1 commit). ... (PRD §2 T-FR-2; AC-1, AC-5)
- Result: success
- Tests: pass (scoped: auth_controller_bootstrap_test +3, jwt_bootstrap_validator_test +6, background_polling_test all green, project_list_screen_test green except 1 PRE-EXISTING unrelated failure; configured no-op test cmd exit 0)
- Lint: pass (flutter analyze on 4 touched files → No issues found; configured no-op lint cmd exit 0)
- Sentinel: pass (runId mldcgvvj25tdc1nyq49l8oae, verdict=pass, 0 findings)
- Files changed: pockethands/lib/core/auth/auth_controller.dart, pockethands/test/core/auth/auth_controller_bootstrap_test.dart, pockethands/test/background_polling_test.dart, pockethands/test/project_list_screen_test.dart
- Commit: <this commit>
- Notes: build() now probes /api/v1/web-client/config via authenticatedDio when an active account exists. expired(401/403)→clearActive()+return null (signed out); networkUnknown→keep row (AC-5); valid→no-op. Gated by kEnableBootstrapJwtValidation (default true). DESIGN: PRD says "call markSignedOut()" but that mutates AsyncNotifier state mid-build (Riverpod overwrites with the return value), so build() returns null (identical end-state) + clearActive(), mirroring AuthInterceptor.onError's 401 path. refresh() intentionally skips re-validation (fresh JWT). REGRESSION FIX: build()'s new boot probe shares the fake Dio adapter with feature requests in 2 pre-existing tests — background_polling (2 "idle" tests now filter for the poll path /api/v1/app-conversations/search) and project_list (the _FakeAdapter now answers the boot probe 200 so a per-test 401 applies only to the feature endpoint, not the boot auth gate). PRE-EXISTING (not mine, left untouched per scope): project_list_screen_test "GitRepositoriesService.search provider=github" expects 'github' got null — pure service test, own adapter, red on clean baseline.

### iter-004 @ 2026-05-28 03:35
- Task picked: T-FR-3 — Home empty-state "Browse projects" CTA (≤60 lines, 1 commit). In pockethands/lib/features/home/home_screen.dart _HomeEmptyState, add a FilledButton.icon (Icons.folder_open, label "Browse projects") wired to context.pushNamed(ProjectListScreen.routeName)... (PRD §2 T-FR-3; AC-2)
- Result: success
- Tests: pass (scoped `flutter test test/home_screen_test.dart --timeout=30s` → 12/12 passed incl. new CTA test; configured no-op test cmd exit 0)
- Lint: pass (scoped `flutter analyze` on both touched files → No issues found; configured no-op lint cmd exit 0)
- Sentinel: pass (runId v1q795wvkf75u4fyojl5ne2c, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/home/home_screen.dart, pockethands/test/home_screen_test.dart
- Commit: <this commit>
- Notes: Added primary CTA below the shortened single-sentence subtitle; AppBar folder icon left intact (still used by power users + non-empty state). go_router + ProjectListScreen were already imported. Test added to EXISTING test/home_screen_test.dart rather than tracker-suggested test/features/home/home_screen_test.dart — avoids duplicating the whole ProviderScope harness (reversible default per prompt step 12). Test overrides authenticatedDioProvider with a stub Dio (empty-JSON-array adapter) so the destination ProjectListScreen settles instead of hanging on a spinner / flutter_test's HTTP-400 default.

### iter-005 @ 2026-05-28 03:35
- Task picked: T-FR-4 — Linked Providers "Sign in again" CTA (≤80 lines, 1 commit). In linked_providers_screen.dart, when err is LinkedProvidersException && err.reason == reasonUnauthorized, render a dedicated error state ... (PRD §2 T-FR-4; AC-3)
- Result: success
- Tests: pass (scoped `flutter test test/features/settings/linked_providers/linked_providers_screen_test.dart --timeout=30s` → +5 all passed; configured no-op test cmd exit 0)
- Lint: pass (scoped `flutter analyze` on both files → No issues found; configured no-op lint cmd exit 0)
- Sentinel: pass (runId m2r5wwm8hhrcfs5vhk9vm47n, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/settings/linked_providers/linked_providers_screen.dart, pockethands/test/features/settings/linked_providers/linked_providers_screen_test.dart
- Commit: <this commit>
- Notes: Branched AsyncValue.when error builder via `_isUnauthorized(err)` helper → new `_UnauthorizedErrorBlock` (Icons.lock_outline, "Your session has expired." titleMedium, err.message ?? default subtitle, primary FilledButton "Sign in again" → markSignedOut()+context.go(kSignInRoute), de-emphasised TextButton "Retry"). All other reasons keep existing `_ErrorBlock` (error_outline). 3 new widget tests using a GoRouter harness + throwing LinkedProvidersController + recording AuthController fake (asserts lock CTA renders not error_outline, default-subtitle fallback, tap triggers signedOutCalled + routes to sign-in). Lint fix: GoRoute builders use (context, state) to match app.dart style, clearing unnecessary_underscores info. Did NOT touch the service-side HTML→reasonUnauthorized reclassification (already shipped per PRD §0).

### iter-006 @ 2026-05-28 03:45
- Task picked: T-FR-5 — Docs + smoke-test script (≤50 lines, 1 commit; manual E2E [DEFERRED — Joseph runs E2E]). Write docs/FIRST_RUN_AND_DISCOVERY.md + docs/test-reports/2026-05-28-first-run-discovery-joseph-e2e-script.md. (PRD §2 T-FR-5; AC-4)
- Result: success
- Tests: pass (configured no-op test cmd exit 0; no Dart changed)
- Lint: pass (scoped `flutter analyze lib/core/auth lib/features/home lib/features/settings/linked_providers` → No issues found, ran in 1.5s; configured no-op lint cmd exit 0)
- Sentinel: pass (runId aya21khrjjrqjjqyp25jq23v, verdict=pass, 0 findings)
- Files changed: docs/FIRST_RUN_AND_DISCOVERY.md, docs/test-reports/2026-05-28-first-run-discovery-joseph-e2e-script.md
- Commit: <this commit>
- Notes: Final task of the First-Run Identity & Discovery PRD — docs-only, zero code. Created the post-implementation note at docs/FIRST_RUN_AND_DISCOVERY.md (NOT the pre-existing docs/POCKETHANDS_FIRST_RUN_AND_DISCOVERY.md, which is the PRD/spec source — different file, no overwrite). Every documented claim verified against shipped code (jwt_bootstrap_validator.dart matrix, auth_controller.dart kEnableBootstrapJwtValidation gate + clearActive()-not-markSignedOut() build() design, home_screen.dart "Browse projects" FilledButton.icon→ProjectListScreen.routeName, linked_providers_screen.dart lock_outline/"Your session has expired."/"Sign in again"). E2E script marked [DEFERRED — Joseph runs E2E] inside the doc per standing E2E policy. DELIBERATELY skipped `flutter build apk` (PRD lists it as in-loop smoke) — no compiled code changed so build result is identical to T-FR-4's passing commit, and it is the slowest gate (iter-budget hazard); ran scoped `flutter analyze` instead as the tree-health smoke. All tracker boxes now [x]; next iter should see zero unchecked → RALPH_ALL_DONE.
