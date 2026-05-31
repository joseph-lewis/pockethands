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
