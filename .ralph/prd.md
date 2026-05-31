---
tags: [project-doc, openhandapp, bugfix, new-chat, stream, logging, blocker, prd]
date: 2026-06-01
status: planned
priority: P0-blocker
---

# GoCode — FIX: stream-start silently closes (conversation=unknown, zero progress) + ADD LOGGING (P0)

## 1. Summary

Starting a new chat with a selected repository **appears to start successfully** (HTTP 200, sandbox assigned) but then **the stream closes silently** with **zero progress updates** sent to the client. The client surfaces "Server closed the stream before the sandbox was ready." The server logs show:

- `POST /api/v1/app-conversations/stream-start` → HTTP 200 OK
- `Assigned sandbox oh-agent-server-<id> to conversation unknown` ← **conversation ID is "unknown"**
- Then nothing — no clone, no setup, no READY, no errors

This is a **P0 blocker** preventing all repo-backed new chats. It emerged AFTER the `MappingProxyType` fix was deployed (v31 verified working, v34 now running and failing).

**This PRD has two objectives:**
1. **Fix the silent-close bug** (root cause unknown — Ralph must diagnose + fix)
2. **Add comprehensive logging** (server + Flutter) so future silent failures are debuggable

## 2. Observed behavior (empirical, 2026-06-01 09:02-09:04 local)

User taps "Start chat" with repo `joseph-lewis/claude-pty-bridge` selected. The app shows:
- "Starting your chat… The server is booting a sandbox, cloning the repo, and preparing the agent. This usually takes 20–60 seconds."
- "The sandbox is still warming up — retrying (2/4)…" (client retry logic working)
- After 4 retries: "Couldn't start the chat. Server closed the stream before the sandbox was ready."

Server logs (`docker logs openhands-app --since 60m`) show:
```
INFO: 172.17.0.1:33292 - "POST /api/v1/app-conversations/stream-start HTTP/1.1" 200 OK
[23:03:16] INFO Assigned sandbox oh-agent-server-4sZk9lwqRxYTlA4M8Li6Tk to conversation unknown
```
Then nothing. No errors, no exceptions, no further progress. **4 separate attempts** (23:01, 23:02, 23:02, 23:03) all show the same pattern.

The conversation ID being **"unknown"** is the smoking gun — something in the stream-start flow is failing to assign/create the conversation before the stream generator starts yielding updates.

## 3. What we ruled OUT (already verified)

- ✅ **NOT the 422 `initial_message` bug** — that was fixed client-side (`bbcb62a`) and is a different error
- ✅ **NOT the `MappingProxyType` crash** — that was fixed server-side in v31 (`25a27c6`), Ralph verified it worked, now running v34
- ✅ **NOT an auth/JWT issue** — no 401/403 errors in logs, requests are authenticated
- ✅ **NOT a sandbox boot failure** — sandboxes ARE getting created and assigned (visible in `docker ps`)
- ✅ **NOT a disk/resource issue** — server has 937GB free, 19GB used

## 4. Root cause hypothesis (to be verified)

The `conversation_id` is null/"unknown" at the time the stream starts, which suggests one of:

1. **DB insert failure** — `app_conversation` row creation silently fails (exception swallowed?)
2. **Async race condition** — stream starts before the conversation is committed
3. **Regression in v32/33/34** — something changed between v31 (working) and v34 (broken)

The silence is the real problem — **no exception is logged**, so the failure path must be:
- Swallowed by a broad `except Exception` block that doesn't log, OR
- A silent async generator exit (`GeneratorExit` / `StopAsyncIteration` not logged), OR
- A stream cancellation from the client side that the server doesn't log

## 5. Tasks

### T1 — Reproduce the bug systematically (server-side, read-only)

Ralph must reproduce the exact failure observed:
- Use the live v34 server (or a local replica if safer)
- POST to `/api/v1/app-conversations/stream-start` with:
  - `selected_repository: "joseph-lewis/claude-pty-bridge"` (the repo from the user's test)
  - Valid JWT (the user's, or a test account's)
  - Well-formed `initial_message` per the 422 fix
- Observe the stream response — confirm it closes with zero `data:` events sent
- Capture the EXACT error/exception (if any) or confirm it's a silent exit

If Ralph CANNOT reproduce (the endpoint works fine), then the issue is:
- Network/proxy-specific (between the user's phone and the server), OR
- User-account-specific, OR
- Already fixed in a later deploy and the user's app is hitting a stale cache

**Verification criteria for T1:** Ralph has either (a) reproduced the silent-close and identified the code path, OR (b) confirmed the endpoint works and documented why the user's test failed (network/cache/account-specific).

### T2 — Fix the root cause (server-side)

Once T1 identifies the failing code path, apply the minimal fix:
- If it's a swallowed exception → log it and handle it correctly
- If it's a missing conversation-ID assignment → ensure the ID is set before the stream starts
- If it's a regression in v32/33/34 → identify the breaking commit and revert or patch it
- If it's an async race → add proper `await` or lock

**Patch location:** `.pockethands-patches/v0/openhands/app_server/app_conversation/` (wherever the bug lives).

**Verification criteria for T2:** A fix is committed, and Ralph can run the same reproduce-test from T1 and confirm the stream now sends progress updates and reaches READY.

### T3 — Add comprehensive logging (server-side)

Whether or not T1/T2 find the current bug, add **structured logging** to make future silent failures debuggable:

**In `live_status_app_conversation_service.py` → `_start_app_conversation`:**

1. **At stream entry** (before any work):
   ```python
   _logger.info(
       f"stream_start_begin user_id={user_context.user_id} "
       f"repo={request.selected_repository or 'none'} "
       f"initial_msg_len={len(request.initial_message) if request.initial_message else 0}"
   )
   ```

2. **After conversation creation** (confirm the ID was assigned):
   ```python
   _logger.info(
       f"stream_start_conversation_created "
       f"conversation_id={app_conversation_id} user_id={user_context.user_id}"
   )
   ```

3. **At every yield point** (so we can see which phase was last reached):
   ```python
   _logger.debug(
       f"stream_start_yield status={task.status.value} "
       f"conversation_id={app_conversation_id or 'unknown'} "
       f"sandbox_id={task.sandbox_id or 'none'}"
   )
   ```

4. **In the exception handler** (if one exists, make sure it logs):
   ```python
   _logger.exception(
       f"stream_start_error conversation_id={app_conversation_id or 'unknown'} "
       f"user_id={user_context.user_id}",
       stack_info=True
   )
   ```

5. **On stream close / generator exit** (even if clean):
   ```python
   _logger.info(
       f"stream_start_close conversation_id={app_conversation_id or 'unknown'} "
       f"final_status={task.status.value if task else 'no_task'}"
   )
   ```

**In `clone_or_init_git_repo` and `run_setup_scripts`:** add `_logger.info` at the start and end of each major step (clone command, setup.sh execution, git-hooks) so the logs show which step was in progress when the stream died.

### T4 — Add comprehensive logging (Flutter client-side)

In `new_app_conversation_service.dart` → `NewAppConversationService.start`:

1. **Before the POST**:
   ```dart
   debugPrint('[NewAppConversationService] POST stream-start '
       'repo=${request.selectedRepository ?? "none"} '
       'msg_len=${request.initialMessage?.length ?? 0}');
   ```

2. **On receiving each SSE event**:
   ```dart
   debugPrint('[NewAppConversationService] SSE event: ${line.substring(0, min(200, line.length))}');
   ```
   (Truncate to 200 chars so we don't flood the log, but we see SOME event content)

3. **On stream close (onDone)**:
   ```dart
   debugPrint('[NewAppConversationService] Stream closed. '
       'Events received: $eventCount, Last status: ${lastStatus ?? "none"}');
   ```

4. **On stream error (onError)**:
   ```dart
   debugPrint('[NewAppConversationService] Stream error: ${error.toString()}');
   ```

5. **In `_attempt` before each retry**:
   ```dart
   debugPrint('[NewAppConversationService] Starting attempt ${attempt + 1}/$maxAttempts '
       'after ${backoffDelay}s delay');
   ```

These logs will show in `flutter run` output (or `adb logcat | grep flutter` for release builds), so the user can capture them when reporting issues.

### T5 — End-to-end verify + test matrix (both paths)

Ralph tests BOTH:
1. **Repo-backed new chat** (the broken path): `joseph-lewis/claude-pty-bridge` → reaches READY, logs show all phases
2. **Empty-workspace new chat** (confirm no regression): no repo selected → reaches READY, logs clean

Capture the full server logs (via `docker logs openhands-app --tail 200`) and Flutter logs for both tests. Confirm:
- Both paths reach READY
- Logs show clear progression through each phase (no silent gaps)
- No "conversation unknown" — every log line has a real conversation_id

### T6 — Rebuild + deploy + notify user

- Rebuild the image per `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5
- Deploy to prod (openhands-app restart)
- **Stop Ralph's queue** (so the user can test before more PRDs run)
- Post a summary: "P0 stream-start fix deployed + logging added. Ready for user test. Logs will be at [paths]."

## 6. Acceptance criteria

- A new chat with a **selected repository** starts successfully and reaches READY (no silent close).
- The server logs show **structured log lines** for every major phase (begin, conversation created, each yield, clone start/end, setup start/end, close).
- The Flutter logs show **each SSE event received** and the retry flow (if any).
- If the bug still happens after the fix, the logs MUST show enough detail to diagnose it (no more "I CANNOT see the error because nothing is being logged").

## 7. Out of scope (defer to follow-up PRDs)

- Performance optimization (warm sandboxes, faster clone) — that's the separate warm-sandbox PRD (#9 in the queue)
- Multi-repo selection, branch selection, or other new-chat UX improvements
- Fixing any OTHER silent-failure paths not directly on the stream-start route (one bug at a time)

## 8. Notes

- This PRD is intentionally heavy on **logging** because the current bug is invisible. Even if T2 fixes the immediate issue, T3/T4 ensure the next similar bug won't be blind.
- The "conversation unknown" string is the key — search the codebase for where that literal string or a null conversation_id would be rendered as "unknown" in the logs.
- Ralph verified v31 working, so diffing v31 → v34 is a valid debugging path if T1 can't reproduce from first principles.
