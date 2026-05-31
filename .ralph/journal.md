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

## iter-001 — 2026-05-31
- Task picked: (Phase 1, T01) ComposerMode enum + per-conversation persisted Riverpod provider.
- Result: question_raised
- Tests: pass (flutter test composer_mode_test.dart = 12/12)
- Lint: pass (flutter analyze both files = No issues found)
- Sentinel: unreachable (FAIL) — run f97cikzy210vzm3h99y7t7ok aborted: 11/11 reviewer modules 401 token_expired from provider cx/gpt-5.5-review.
- Files changed: none (committed then reverted; HEAD=d1b6613, tree clean)
- Commit: none
- Notes: Strict Sentinel (skip_if_unreachable=false) → unreachable = guardrail FAIL. Reviewer provider auth expired = human-only fix; gates every PRD task. Raised user_blocking question .ralph/questions/pending/Q-*-sentinel-reviewer-auth-expired.md. Code is reproducible (analyze+test green) and will be re-done after re-auth. Repo note: Flutter code under pockethands/lib (PRD §1.3). Harness tool-stdout delivery was heavily batched this iter.

## iter-002 — 2026-05-31
- Task picked: (Phase 1, T01) ComposerMode enum + per-conversation persisted Riverpod provider. (Re-do of reverted iter-001 work; Sentinel reviewer auth resolved per answered Q-20260530T163637Z.)
- Result: success
- Tests: pass (flutter test composer_mode_test.dart = 15/15)
- Lint: pass (flutter analyze both files = No issues found)
- Sentinel: findings (PASS) — run h2zuk30cbf0p6lic18d2l247 verdict pass_with_warnings (conf 0.766), 2 LOW warnings only, no Critical. First review run ud3lvz7k3g3sqxqb04o5ge4k (pass_with_warnings, 6 findings) flagged a real medium bootstrap race + fire-and-forget error path; fixed both (added _userTouched guard + try/catch in _bootstrap), re-reviewed clean of mediums.
- Files changed: pockethands/lib/features/conversations/composer_mode.dart (new), pockethands/test/features/conversations/composer_mode_test.dart (new)
- Commit: (this iter)
- Notes: Scope held to state+persistence layer (enum + injectable ComposerModeStore mirroring composer_draft_store.dart + AutoDispose family StateNotifier, default agent, save(agent)=delete key). Remaining 2 LOW Sentinel warnings (no bootstrap-load logging; optimistic save w/o rollback) left as deliberate pattern-conformant trade-offs — adding a logger/rollback would diverge from the draft-store pattern T01 must follow. Toggle widget (T02), _send() wiring (T03), status strip (T06) are downstream tasks, untouched.

## iter-003 — 2026-05-31 (OK)
- Task: Add an Agent⇄Ralph segmented toggle to the composer in chat_screen.dart, left of the model badge, with tooltip + a11y labels and stable ValueKey('composer-mode-toggle').
- Files: NEW pockethands/lib/features/conversations/composer_mode_toggle.dart (ComposerModeToggle ConsumerWidget — compact SegmentedButton<ComposerMode>, per-segment tooltip, Semantics wrapper, key kComposerModeToggleKey = ValueKey('composer-mode-toggle'); reads/writes composerModeControllerProvider via setMode). NEW pockethands/test/features/conversations/composer_mode_toggle_test.dart (4 widget tests: render+default agent, tap→persist, persisted-ralph bootstrap, disabled-not-interactive). MOD chat_screen.dart (import + ComposerModeToggle placed first in AppBar actions, immediately before ModelBadge, guarded by !s.unauthorized).
- Placement note: ModelBadge lives in the AppBar actions (not the bottom Composer), so "left of the model badge" was honored by placing the toggle first in actions. Gate-1 intent (toggle visible + persists per conversation) is met. Reversible if a later task wants it relocated into the bottom composer.
- Gates: dart analyze (3 files) = "No issues found!" (exit 0); flutter test test/features/conversations/composer_mode_toggle_test.dart = +4 ALL PASSED; configured test/lint = no-op pass. Sentinel run f8k8rofm6xee0gyilh8lbufu = verdict pass_with_warnings, NO Critical (1 medium + 4 low) → gate PASS.
- Sentinel findings (non-blocking, logged for follow-up): [medium] toggle placed in AppBar vs literal "composer" (deliberate — see placement note); [low] no ChatScreen-level integration/placement test; [low] tooltip/Semantics labels not asserted in tests; [low/warn] no observability signal on mode switch; [low/note] setMode failure not surfaced in onSelectionChanged. Candidates for the later "Tests:" + polish tracker items.
- Result: OK.

## iter-004 — 2026-05-31 (OK)
- Task: Allow switching mode mid-conversation; the next _send() reads the current mode. (Phase 1, T03)
- Files: MOD pockethands/lib/features/conversations/chat_screen.dart (added `import composer_mode.dart`; new top-level `enum ComposerSendAction { agentSend, ralphSynthesize }` + pure mapper `composerSendActionForMode(ComposerMode)` + `const kRalphModePlaceholderMessage`; `_send()` now does a fresh `ref.read(composerModeControllerProvider(conversationId))` at send-time and dispatches; existing send body extracted verbatim into `_sendAgentTurn(notifier)`; new `_sendRalphMode()` Phase-1 placeholder shows a non-destructive SnackBar and leaves composer text intact). NEW pockethands/test/features/conversations/composer_send_mode_test.dart (3 tests: mapper per-mode, mid-conversation switch flips the next send action both directions, placeholder copy non-empty + mentions Agent).
- Design note: slash-command interception unchanged and still runs BEFORE the mode branch. Ralph branch is a deliberate placeholder — real message→PRD synthesis + auto-start is Phase 3 (T17–T20); falling through to a normal agent turn in Ralph mode would be wrong, so it no-ops with a notice. Scope held to chat_screen.dart + one new test; no server/overlay changes.
- Gates: flutter analyze (chat_screen.dart + new test) = "No issues found!" (exit 0); flutter test composer_send_mode_test.dart = 3/3 PASSED (--timeout=30s); configured test/lint = no-op pass. Sentinel run kdo5g2xgofsfrop8qtxqyi8e = verdict pass_with_warnings (conf 0.754), NO Critical (1 medium + 2 low) → gate PASS. (First wait_for_run hit a transient CORE_UNREACHABLE/30s timeout; retried, run completed clean.)
- Sentinel findings (non-blocking, follow-up candidates): [medium] mode-switch not exercised through the real Composer._send() widget path (unit-level only) — fits the dedicated "Tests:" task T08; a full Composer widget test needs heavy provider scaffolding + risks the pumpWidget hang hazard, so deferred. [low] no telemetry on the new mode-routing decision / Ralph placeholder path. [low/note] send-policy mapper lives in the large chat_screen.dart module rather than beside composer_mode.dart.
- Result: OK.

## iter-005 — 2026-05-31 (OK)
- Task: Add GoRoutes in app.dart for the 5 Ralph screens (/ralph/dashboard, /ralph/stream, /ralph/progress, /ralph/queue, /ralph/archives), each taking a projectId (= conversation id) param. (Phase 1, T04)
- Files: MOD pockethands/lib/app.dart (added 5 `import 'screens/ralph_*_screen.dart'`; added 5 GoRoute entries after the ShareIntakeScreen route, each referencing the screen's routePath/routeName constants and a builder that extracts `state.pathParameters['projectId'] ?? ''` then constructs the screen — same inline pattern as the existing ChatScreen/RulesProjectScreen builders). MOD pockethands/lib/screens/ralph_{dashboard,stream,progress,queue,archives}_screen.dart (each `routePath` const changed from `/ralph-dashboard` etc. to the PRD path `/ralph/dashboard/:projectId` etc.; `routeName` unchanged; doc comment updated to point at app.dart/T04).
- Design note: projectId carried as a path segment (not query param) following the established `ChatScreen.routePath` = `/conversations/:id` convention — conversation UUIDs are opaque strings with no embedded `/`, so safe as a segment. The old `/ralph-*` constant values were referenced nowhere outside the screen files (verified via grep across lib + test), so changing them is non-breaking. The screen doc comments literally said "wired into go_router by a later task" — this task is that wiring. Entry points / navigation calls (StreamOpened branch T05, status strip T06, app-bar/home entry T07) and route tests (T08) are explicit sibling tracker items, deliberately out of scope; T04 only registers the routes so future `goNamed(...)` calls resolve.
- Gates: flutter analyze (app.dart + 5 screens) = "No issues found!" (exit 0); flutter test (5 ralph screen tests, --timeout=60s) = 46/46 PASSED (no test asserts the old paths — the `/ralph/status`,`/ralph/review` strings in tests are API endpoints, not routes); configured test/lint = no-op pass. Sentinel run xkqewbhv0iu0tvj5br8xawjl = verdict pass_with_warnings (conf 0.778), NO Critical (1 low) → gate PASS. (First wait_for_run hit a transient CORE_UNREACHABLE/30s timeout; retried, run completed clean — same as iter-004.)
- Sentinel findings (non-blocking, follow-up candidate): [low/maintainability] the 5 route builders repeat the `state.pathParameters['projectId'] ?? ''` + construct-screen pattern — deliberate: it matches the existing inline builder convention in app.dart (ChatScreen, RulesProjectScreen, NewChatScreen all do the same); a shared helper for 5 routes would diverge from surrounding style and isn't warranted yet.
- Result: OK.

## iter-006 — 2026-05-31 (OK)
- Task: Replace the SnackBar-only _handleSlashCommand StreamOpened branch so it pushes RalphStreamScreen (real navigation). (Phase 1, T05)
- Files: MOD pockethands/lib/features/conversations/chat_screen.dart (added `import '../../screens/ralph_stream_screen.dart'`; in `_handleSlashCommand`, the `SlashCommandStreamOpened()` switch arm now also sets a new `openStream` flag; after the shared field-clear block, `if (openStream)` does `GoRouter.of(context).pushNamed(RalphStreamScreen.routeName, pathParameters: {'projectId': widget.conversationId})` then `return` — skipping the now-redundant SnackBar). Reuses the exact pushNamed pattern already used for RulesProjectScreen in the same file; context guarded by the earlier `if (!mounted) return`.
- Design note: the route (registered in app.dart T04) builds `RalphStreamScreen(projectId:)` with no events param, so the dispatched `SlashCommandStreamOpened.events` are intentionally not threaded through — the screen opens its own SSE stream via RalphApi.stream from projectId. Push (not go) keeps the chat on the back stack. Scope held to one branch + one import; status strip (T06) and app-bar/home entry points (T07) remain separate untouched tracker items.
- Gates: flutter analyze (chat_screen.dart + app.dart) = "No issues found! (1.1s)" (exit 0); configured test/lint = no-op pass (exit 0). Sentinel run wgp6re4n9n3ooomrdk0e7igx = verdict pass_with_warnings (conf 0.774), NO Critical (2 low + 1 informational) → gate PASS. (First wait_for_run hit a transient CORE_UNREACHABLE/30s timeout; retried, run completed clean — same transient as iter-004/005.)
- Sentinel findings (non-blocking, follow-up candidates): [low/ux] field-clear still calls `_focusNode.requestFocus()` before pushing the stream screen (could nudge the soft keyboard) — harmless on navigation, candidate for the T08 polish pass; [low/observability] no log/metric breadcrumb around the route push if pushNamed fails; [info/maintainability] the navigation-only branch still assigns `message = 'Ralph stream opened.'` to satisfy the shared SnackBar control flow.
- Result: OK.

## iter-007 — 2026-05-31 (OK)
- Task: Mount a compact inline Ralph status strip (reuse RalphStatusTile) in the composer area, shown only when a loop is running for this conversation; include View-PRD / Stream / Stop affordances. (Phase 1, T06)
- Files: NEW pockethands/lib/features/conversations/ralph_composer_status_strip.dart (RalphComposerStatusStrip ConsumerStatefulWidget: REUSES RalphStatusTile for the live display + a Stream/View-PRD/Stop action row; pure top-level ralphStripVisibleForStatus gate; polls GET /ralph/status on the shared ralphStatusTilePollIntervalProvider; Stop→RalphApi.stop w/ re-entrancy guard; nav via GoRouter.pushNamed {projectId:conversationId}; stable keys ralph-composer-status-strip / ralph-strip-{stream,view-prd,stop}). NEW pockethands/test/ralph_composer_status_strip_test.dart (8 tests). MOD chat_screen.dart (import + mount in composer Column, gated on ComposerMode.ralph).
- Design notes: (1) Visibility gated on Ralph mode AND a live loop per PRD §3.1 verbatim ("When Ralph is active and a loop is running…"); the tracker line is shorthand. The mode gate also means the default Agent mode never mounts/polls the strip → existing composer/chat tests stay green. (2) View-PRD is a Phase-1 interim → routes to RalphProgressScreen; the dedicated PRD markdown sheet + /ralph/prd endpoint are Phase 3 (T20/T21). (3) Deliberate double-poll with the embedded RalphStatusTile — its file-header forbids refactoring it; reuse over extraction.
- Gates: dart analyze (3 touched files) = "No issues found!" (exit 0); flutter test strip = 8/8; flutter test chat_screen_test+composer_test = 57/57; configured test/lint = no-op pass. Sentinel: first review run b29f2voxiymqw0riuhq8hqvr = pass_with_warnings (no Critical) but flagged a real MEDIUM — strip stayed stale-visible after a 404/no-loop. Fixed: _poll() now clears _status on RalphApiException.statusCode==404 (collapse when loop gone) while keeping last status on transient (non-404) errors; added a sequenced-adapter test locking the 404→collapse path. RE-REVIEW run fn51pgz5uc9zpcwtoiwtpux2 = pass_with_warnings (conf 0.766), NO Critical, NO medium → gate PASS.
- Sentinel residual findings (LOW, non-blocking, follow-up candidates): [low/observability] polling errors swallowed without log/metric (matches existing RalphStatusTile pattern); [low-note/error_handling] _poll catches only RalphApiException (RalphApi.status always wraps DioException, and RalphStatus.fromJson is defensive, so non-RalphApiException is unreachable in practice). Both fit the T08 tests/polish pass.
- Result: OK.

## iter-008 — 2026-05-31 (OK)
- Task: Add an entry point to the Ralph dashboard from the chat app-bar overflow menu and from home_body.dart. (Phase 1, T07)
- Files: MOD pockethands/lib/features/conversations/chat_screen.dart (import ralph_dashboard_screen.dart; ChatOverflowAction gains `openRalphDashboard`; new keyed PopupMenuItem `chat-overflow-ralph-dashboard` "Ralph dashboard" after View rules; `_runAction` gains a read-only nav branch → GoRouter.pushNamed(RalphDashboardScreen.routeName, pathParameters:{'projectId': conversationId}), mirroring the existing viewRules branch exactly). MOD pockethands/lib/features/home/home_body.dart (import ralph_dashboard_screen.dart; `_RecentChatRow` trailing chevron Icon replaced by a min-size Row[keyed IconButton `home-chat-ralph-<id>` (dashboard_customize_outlined, tooltip "Ralph dashboard") + chevron]; the IconButton's onPressed pushes the dashboard route with projectId == conv.id and does NOT fall through to the row onTap).
- Design notes: Both surfaces reuse the established projectId == conversation-id route convention (route registered in app.dart T04; same convention used by the RalphStreamScreen push in T05). Read-only navigation only; no controller/state changes. Dedicated widget/route tests are the separate T08 tracker item — kept out of scope. Home entry lives per-recent-chat-row (the only place in home_body that carries a conversation/project id); a global home button would have no projectId to pass.
- Gates: flutter analyze (chat_screen.dart + home_body.dart) = "No issues found!" (exit 0); flutter test chat_screen_test.dart + home_screen_test.dart (--timeout=60s) = 45/45 PASSED (existing tests, no regressions from the new trailing Row / overflow item); configured test/lint = no-op pass. Sentinel run om9oafd9d6dw8ef7f8vtnv6r = verdict PASS (conf 1.0), 1 LOW maintainability note only, NO Critical → gate PASS.
- Sentinel finding (LOW/note, non-blocking, follow-up candidate): [maintainability] the two inline `pushNamed(RalphDashboardScreen.routeName, {'projectId': ...})` call sites duplicate the route-name + param-key + id-mapping convention — deliberate: matches the surrounding inline-nav style (viewRules, RalphStreamScreen push all do the same); 2 call sites don't yet warrant a shared nav helper. Candidate for a later consolidation pass if more Ralph entry points appear.
- Result: OK.
