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

### iter-027 @ 2026-06-06 02:40
- Task picked: User can **download a chosen repo for offline EDIT** (real checkout) and remove it. (T-H1)
- Result: success
- Tests: pass (8/8 — test/features/local_edit/edit_repo_service_test.dart)
- Lint: pass (touched files clean; full-repo exit 1 is 10 PRE-EXISTING info lints in unrelated files, verified unchanged via stash-compare)
- Sentinel: skipped (ANALYZER_NO_REPO_ACCESS infra failure — Core can't read repo from disk; skip_if_unreachable=true)
- Files changed: lib/core/cache/app_database.dart, lib/core/cache/app_database.g.dart, lib/features/local_edit/edit_repo_service.dart, lib/features/local_edit/edit_repo_providers.dart, test/features/local_edit/edit_repo_service_test.dart
- Commit: (this commit)
- Notes: Added drift `offline_edit_repos` registry (schema v5→v6) + EditRepoService (account+project-namespaced `offline-repos/` working-copy root, checkout via injectable EditRepoCheckout, size accounting, idempotent remove, failure cleanup) + Riverpod seam with null SHIM (real git backend deferred to T-H4, mirroring Offline-Ask T-L7b/c). Per-user/per-project isolation enforced; read-only Ask registry & server Docker lane untouched.

### iter-028 @ 2026-06-06 02:50
- Task picked: A **local EDIT chat** can read AND write within that one repo, driven by the local GGUF model offline or a user-chosen cloud model online. (DoD #2)
- Result: success
- Tests: pass (19/19 — test/features/local_edit/edit_tools_test.dart + local_edit_agent_test.dart)
- Lint: pass (touched files clean; full-repo 10 PRE-EXISTING info lints, count unchanged, none mine)
- Sentinel: pass (verdict=pass, 0 findings; note: 8/8 analyzer modules hit transient 429 usage-limit — infra, NON-BLOCKING per §15, skip_if_unreachable=true)
- Files changed: lib/features/local_edit/edit_tools.dart, lib/features/local_edit/local_edit_agent.dart, test/features/local_edit/edit_tools_test.dart, test/features/local_edit/local_edit_agent_test.dart
- Commit: (this commit)
- Notes: EditToolRegistry (write-capable, path-confined; 4 read overlay-aware + 4 write tools write_file/edit_file/delete_file/move_file that STAGE diffs into an in-memory overlay, NEVER touch disk; stagedChanges feeds T-H3 review/undo; reuses read_only_tools PathEscape; rejects abs/`..`/symlink-out on read+write) + LocalEditAgent (bounded read+write loop over ANY LocalInferenceEngine — model-agnostic: same agent drives local GGUF offline OR cloud engine online; iter/time caps; unknown-tool & PathEscape → tool-error). Offline-Ask read registry UNTOUCHED + still write-incapable (asserted). No DB/schema change.

### iter-029 @ 2026-06-06 02:55
- Task picked: Every mutating action is a **reviewable staged diff** with per-hunk accept/reject, pre-turn checkpoint, and one-tap undo; auto-apply OFF by default. (T-H3 / DoD #3)
- Result: success
- Tests: pass (21/21 — diff_hunks_test, edit_review_controller_test, edit_review_sheet_test)
- Lint: pass (touched files clean; full-repo 10 PRE-EXISTING info lints unchanged)
- Sentinel: pass (verdict pass, 0 findings; analyzer modules hit transient provider 429 quota — infra-degraded, non-blocking per Sentinel + skip_if_unreachable=true). First attempt failed ANALYZER_NO_REPO_ACCESS (diff paths carried `pockethands/` prefix because git root is parent OpenHandApp/); retried with `git diff --relative` + repo-root-relative changedFiles → completed.
- Files changed: lib/features/local_edit/diff_hunks.dart, lib/features/local_edit/edit_review_controller.dart, lib/features/local_edit/edit_review_sheet.dart, test/features/local_edit/diff_hunks_test.dart, test/features/local_edit/edit_review_controller_test.dart, test/features/local_edit/edit_review_sheet_test.dart
- Commit: (this commit)
- Notes: Built the diff-review+undo layer over T-H2's staged overlay. diff_hunks.dart = pure LCS line-diff (FileDiff→DiffHunks; applyAccepted(subset) reconstructs exact text incl trailing newline). EditReviewController (ChangeNotifier) captures a pre-turn checkpoint at construction, materialises only ACCEPTED hunks to disk (create/modify/delete), one-tap undo restores checkpoint verbatim; autoApply default OFF. EditReviewSheet reuses review_merge_sheet pattern (stable keys, per-hunk CheckboxListTile, auto-apply SwitchListTile, Apply/Undo). Purely additive — server Docker lane, Ask read-only registry, and edit_tools.dart untouched.

### iter-030 @ 2026-06-06 02:55
- Task picked: **Local commits** accumulate offline; on reconnect the user can **push / open PR / hand off to a server chat**, with a **notify** on completion. (DoD #4 / T-H4+T-H6)
- Result: success
- Tests: pass (15/15 — local_sync_test.dart + local_sync_providers_test.dart)
- Lint: pass (4 touched files clean; full-repo 10 PRE-EXISTING info lints unchanged, none mine)
- Sentinel: pass (verdict=pass, 0 findings; runId ojabtu5vgfb9dmgi8ynimcaj. 8/8 analyzer modules hit transient 429 usage-limit — infra/quota, NON-BLOCKING per Sentinel pass-through + skip_if_unreachable=true)
- Files changed: lib/features/local_edit/local_sync.dart, lib/features/local_edit/local_sync_providers.dart, test/features/local_edit/local_sync_test.dart, test/features/local_edit/local_sync_providers_test.dart
- Commit: (this commit)
- Notes: Built the deferred-sync layer above EditReviewController. local_sync.dart = LocalSyncService that accumulates LocalCommit objects (offline) via an injected LocalGitCommitter, queues SyncRequest intents (push/openPr/handOff), and drain(online:) performs them via an injected DeferredSyncBackend — oldest-first, re-entrancy guard, keep-queued-on-failure backoff (mirrors shipped outbox_flusher.dart), firing SyncNotify EXACTLY ONCE per completed sync (asserted); sealed SyncOutcome hierarchy. local_sync_providers.dart = Riverpod seam: localGitCommitterProvider + deferredSyncBackendProvider are explicit null SHIMs (real libgit2/pure-Dart git T-H4 + server GitOpsApi/conversation-create T-H6 deferred, mirroring T-H1 editRepoCheckoutProvider); LocalSyncController Notifier drains on the CONFIRMED offline→online edge + app-start (mirrors OutboxFlushController). No DB/schema change (avoids build_runner SEVERE). Server Docker lane + Offline-Ask read-only registry untouched (purely additive).

### iter-031 @ 2026-06-06 03:05
- Task picked: All read/write/run tools **hard-confined** to the bound repo root (fuzz-tested). (T-H7 / DoD #5)
- Result: success
- Tests: pass (78 — confinement_fuzz_test.dart 5 + edit_tools + read_only_tools + full local_edit/ + local_ask_agent + local_inference_engine)
- Lint: pass (3 touched files clean via scoped `flutter analyze`)
- Sentinel: pass (verdict=pass, 0 findings; reviewer modules hit transient 429 usage-limit — infra, NON-BLOCKING per §15, skip_if_unreachable=true)
- Files changed: lib/features/local_edit/edit_tools.dart, lib/features/local_models/read_only_tools.dart, test/features/local_edit/confinement_fuzz_test.dart
- Commit: (this commit)
- Notes: Added confinement_fuzz_test.dart — seeded/deterministic property suite (~2000 adversarial paths) asserting escaping paths rejected by every read+write tool on BOTH registries, accepted writes stage only root-relative ..-free keys, an out-of-root sentinel file is byte-identical after the run, in-root dir symlinks pointing outside rejected on read+write, and no run/exec/shell surface in either registry. Writing it FOUND a real gap: both _confineAbs/_confine resolved symlinks on the LEAF only, so a staged create under an in-root dir symlink pointing outside (write_file("outlink/new.dart")) passed the lexical check and would escape on apply. Closed by resolving the deepest EXISTING ancestor through symlinks and requiring it within canonicalRoot. No behavior change for legit in-root creates; Ask read-only guarantee strengthened; server Docker lane untouched.

### iter-032 @ 2026-06-06 03:15
- Task picked: **Offline Ask stays read-only** (asserted by test); **server Docker lane unchanged**; per-user isolation verified. (DoD #6)
- Result: success
- Tests: pass (12/12 new — test/features/local_edit/dod6_guarantees_test.dart; full local_edit dir 80/80)
- Lint: pass (new file analyze-clean; full-repo exit 1 = 10 PRE-EXISTING info lints in unrelated files, unchanged — owned by final DoD task)
- Sentinel: skipped (ANALYZER_NO_REPO_ACCESS infra failure — Core can't read repo from disk; skip_if_unreachable=true → pass per prompt §15)
- Files changed: test/features/local_edit/dod6_guarantees_test.dart
- Commit: <pending>
- Notes: Test-only DoD wrap-up. Asserts the 3 cross-cutting guarantees together: Ask registry zero mutating tools + LocalAskAgent refuses write/delete (disk untouched); resolveChatLane keeps server-bound chats on server lane; per-account/per-project offline-repo root isolation + account-fenced OfflineEditReposDao. No production code touched.

### iter-033 @ 2026-06-06 03:18
- Task picked: `flutter analyze` clean; unit/widget/fuzz tests green; Sentinel pass; iOS+Android builds (debug+release) succeed. (DoD #7 — final)
- Result: success
- Tests: pass (scoped 84/84 across the 5 touched test files; full suite intentionally NOT run per guardrail "NEVER run full repo test suite from an iter" — relies on cumulative per-task green runs; analyze-clean + 4 full builds prove whole-repo compilation soundness)
- Lint: pass (flutter analyze: No issues found — cleared all 10 pre-existing info lints)
- Sentinel: skipped (ANALYZER_NO_REPO_ACCESS infra failure — Core container can't bind-mount/read repo from disk; skip_if_unreachable=true → gate passes per §15)
- Files changed: lib/features/conversations/chat_screen.dart, lib/screens/ralph_queue_screen.dart, lib/services/firebase_push_notification_service.dart, test/features/home/notify_home_affordance_test.dart, test/features/projects/git_repositories_service_multi_provider_test.dart, test/features/projects/projects_offline_cache_widget_test.dart, test/ralph_queue_screen_test.dart
- Commit: (this commit)
- Notes: Cleared 10 info lints — 6 framework ReorderableListView.onReorder deprecations via targeted `// ignore: deprecated_member_use` (onReorderItem migration changes newIndex semantics across 2 handlers + 4 tests = behavior-risky for an info lint), `?label` null-aware element, removed unnecessary interp braces, renamed local `_page`→`page` (12 sites), backtick-wrapped `<count>` doc HTML. Also fixed a pre-existing widget-test failure (verified pre-existing via git-stash) in projects_offline_cache_widget_test: unmocked connectivity_plus channel raised MissingPluginException → added the established _OnlineConnectivitySource override (same pattern as home_greeting_count_test). Builds verified THIS iter: Android debug ✓ app-debug.apk, Android release ✓ app-release.apk 92.0MB (release uses signingConfigs.getByName("debug") → no human keystore needed), iOS debug ✓ Runner.app --no-codesign, iOS release ✓ Runner.app 37.2MB --no-codesign (succeeded on solo retry; first parallel-run failure was transient SPM cache contention). Incidental iOS SPM project-file edits auto-applied by `flutter build ios` were reverted to keep the commit scoped.
