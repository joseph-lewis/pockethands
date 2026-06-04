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

### iter-027 @ 2026-06-04 16:39
- Task picked: T13a — Persist last-used model as the new-chat default.
- Result: success
- Tests: pass (scoped: test/features/conversations/last_used_model_store_test.dart, 13 cases)
- Lint: pass (scoped: changed/new files clean; full-repo analyze has pre-existing errors in build/ + missing autopilot_appbar_action.dart from init stash — not mine, project rule #4)
- Sentinel: unreachable (run1 ANALYZER_NO_REPO_ACCESS path-mismatch, run2 CORE_UNREACHABLE timeout — both infra; skip_if_unreachable=true → passed per prompt §15)
- Files changed: last_used_model_store.dart (new), model_badge.dart, new_chat/new_chat_screen.dart, new_chat/sandbox_warmup_controller.dart, chat_screen.dart, test/features/conversations/last_used_model_store_test.dart (new)
- Commit: (this iter)
- Notes: pure resolveDefaultProfile() + LastUsedModelStore (key chat.last_used_model_profile); badge seeds+persists last-used; new-chat threads it as llmModel into warmup (force-start on Open preserves no-regression fallback to server default). Default decision (no question): made new chat actually start on last-used via llm_model so badge display == server-bound model; stale persisted → null → server default.

### iter-028 @ 2026-06-05 02:55
- Task picked: T13b — Client send timeout → failed/retry (no bubble stuck greyed).
- Result: success
- Tests: pass (scoped: test/chat_screen_test.dart, 39 cases incl. 6 new T13b)
- Lint: pass (scoped: event.dart + message_bubble.dart clean; chat_screen.dart shows ONLY the 2 pre-existing errors from missing autopilot_appbar_action.dart — another session's init-stash file, project rule #4; my added code = 0 new issues, verified with dep temporarily restored)
- Sentinel: unreachable/skipped (run1 ANALYZER_NO_REPO_ACCESS path-mismatch — diff paths are pockethands/… but repoPath is the subdir; run2 with repoPath=git-root → CORE_UNREACHABLE 30s timeout x2 — both infra; skip_if_unreachable=true → passed per prompt §15)
- Files changed: event.dart (sendFailed field + copyWith), message_bubble.dart (_FailedSend Retry/Discard), chat_screen.dart (armOptimisticTimeout/_failOptimistic/retryOptimistic/discardOptimistic + reconcile-cancel + dispose-cancel + _sendImmediate arm + _MessageList wiring), test/chat_screen_test.dart (6 new tests)
- Commit: (this iter)
- Notes: 45s per-id Timer armed after a successful POST; expiry flips ConversationEvent.sendFailed → full-opacity "Failed to send" + Retry/Discard. Reconcile (server echo) cancels the timer; dispose tears all down. Retry reuses the SAME bubble, _retrying Set guards exactly-once re-send, re-arms timeout, non-OK → back to Failed. Image-only rows not retried (empty text). NOTE for human/other session: lib/features/conversations/autopilot_appbar_action.dart is referenced by committed chat_screen.dart (Issue 4/5) but is MISSING from the tree — it lives only in init stash@{0} (commit 707c755, path pockethands/lib/...). The app/full-repo analyze won't compile until it's restored. Recover with: git show 707c755:pockethands/lib/features/conversations/autopilot_appbar_action.dart > pockethands/lib/features/conversations/autopilot_appbar_action.dart (and the matching test). Left untouched per project rule #4.

### iter-029 @ 2026-06-05 03:10
- Task picked: T13c — Pending chat queue: reorder + edit + real delete.
- Result: success
- Tests: pass (scoped: test/pending_queue_test.dart 20 cases + test/pending_messages_test.dart 16 cases = 36; dep temporarily restored to compile chat_screen, then removed)
- Lint: pass (scoped: chat_screen.dart + pending_messages_service.dart + pending_queue_ops.dart clean except 1 info-level `onReorder` deprecation that mirrors existing lib/screens/ralph_queue_screen.dart:505 usage already in tree; full-repo analyze still has pre-existing errors in build/ios firebase_messaging mock + test/ralph_queue_screen_test.dart + missing autopilot_appbar_action.dart — project rule #4, not mine)
- Sentinel: pass_with_warnings (run w0cu0py7uazn3fi34vlz8qtf; 6 findings all medium/note, 0 Critical → pass per prompt §15; first wait timed out CORE_UNREACHABLE then completed on retry). Addressed top finding (0.82): wrapped _resyncServerQueue body in try/catch so the unawaited future can never surface an uncaught async error.
- Files changed: pending_queue_ops.dart (new — pure move/editText/removeById/sendTexts), pending_messages_service.dart (clearAll DELETE + ClearPendingMessages* result types), chat_screen.dart (reorderPending/editPending/deletePending/_resyncServerQueue on ChatEventsController; ReorderableListView PendingMessagesBar w/ drag handle + tap-to-edit + ×-delete; _EditPendingDialog StatefulWidget), test/pending_queue_test.dart (new), test/pending_messages_test.dart (2 new widget tests + tooltip update)
- Commit: (this iter)
- Notes: Server (app_server/pending_messages/...) exposes only add/list/count/delete-ALL — NO per-message delete/edit/reorder. Strategy per PRD: local `pending` list is source of truth; on each mutation update the mirror immediately then best-effort re-sync server via clearAll (DELETE collection) + re-enqueue survivors in new order. If server lacks DELETE route → ClearPendingMessagesUnsupported → degrade to local-only WITHOUT re-adding (never duplicates) — DOCUMENTED GAP: a delete then "doesn't get delivered" only fully holds when the deployed build has the DELETE route (Sentinel flagged this; it's the intended degradation, PRD: "document the gap"). removePending kept for composer enqueue-failure paths; deletePending is the user-intent variant that re-syncs.
