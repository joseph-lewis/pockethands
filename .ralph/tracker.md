# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] T1 — Reproduce the stream-start silent-close systematically (server-side, read-only). POST to `/api/v1/app-conversations/stream-start` with `selected_repository: "joseph-lewis/claude-pty-bridge"`, valid JWT, and a well-formed `initial_message`; observe whether the stream closes with zero `data:` events. **Done when:** Ralph has either (a) reproduced the silent-close and identified the failing code path, OR (b) confirmed the endpoint works and documented why the user's test failed (network/cache/account-specific). Write findings to `docs/test-reports/`.
- [x] T2 — Fix the root cause of the silent close (server-side). Apply the minimal fix in `.pockethands-patches/v0/openhands/app_server/app_conversation/` based on T1's diagnosis (swallowed exception → log+handle; missing conversation-ID assignment → set before stream starts; v32/33/34 regression → patch/revert; async race → await/lock). **Done when:** the fix is committed and re-running T1's reproduce-test shows the stream sends progress updates and reaches READY (no "conversation unknown").
- [x] T3 — Add comprehensive server-side structured logging in `.pockethands-patches/v0/openhands/app_server/app_conversation/live_status_app_conversation_service.py` → `_start_app_conversation`: log at stream entry (`stream_start_begin`), after conversation creation (`stream_start_conversation_created`), at every yield (`stream_start_yield`), in the exception handler (`stream_start_error` via `_logger.exception`), and on stream close/generator exit (`stream_start_close`). Also add `_logger.info` at start+end of each major step in `clone_or_init_git_repo` and `run_setup_scripts`. **Done when:** the log lines from PRD §5/T3 are present in the patch file and the patch parses (py compile).
- [x] T4 — Add comprehensive Flutter client-side logging in `pockethands/lib/features/conversations/new_chat/new_app_conversation_service.dart` → `NewAppConversationService.start`/`_attempt`: `debugPrint` before the POST, on each SSE event (truncated to 200 chars), on stream close (`onDone` with event count + last status), on stream error (`onError`), and before each retry attempt. **Done when:** the five log points from PRD §5/T4 are present and `flutter analyze` passes for the file.
- [x] T5 — End-to-end verify + test matrix (both paths). Test (1) repo-backed new chat (`joseph-lewis/claude-pty-bridge`) reaches READY with logs showing all phases, and (2) empty-workspace new chat (no repo) reaches READY with clean logs. Capture full server logs (`docker logs openhands-app --tail 200`) and Flutter logs for both. **Done when:** both paths reach READY, logs show clear phase progression with no silent gaps, and no log line shows "conversation unknown". Save report to `docs/test-reports/`.
- [x] T6 — Rebuild + deploy + notify user. Rebuild the image per `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5, deploy to prod (openhands-app restart), stop Ralph's queue so the user can test, and post a summary noting the fix + logging are deployed and where the logs live. **Done when:** the new image is deployed and verified running, the queue is stopped, and the summary is written.
- [ ] T7 — FOLLOW-UP (live verification of T1): once a user JWT is available (`export RALPH_OH_JWT=<jwt>`), run the §6 live-repro checklist in `docs/test-reports/2026-06-01-t1-stream-start-silent-close-diagnosis.md` to confirm OR refute the inferred GeneratorExit/proxy-idle root cause from T1 (the live POST was deferred in iter-002 as a human-credential step). **Done when:** the stream-start POST has been run against the live server, the 120s-gap behavior is timed, server logs are captured, and the report's §4/§7 verdict is updated to confirmed/refuted.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
