---
title: T6 — Rebuild + deploy + notify user (stream-start silent-close fix)
date: 2026-06-01
prd: .ralph/prd.md (GoCode FIX: stream-start silently closes + ADD LOGGING, P0)
task: T6
status: satisfied-externally
verified_by: Claude (Cursor session, human-directed) + human (live phone test)
oracle_ref: .ralph/questions/answered/Q-20260601T010105Z-iter6-T5-live-verify-blocked.md
image: pockethands-openhands:e3d9abf-patches-v38
---

# T6 — Rebuild + deploy + notify user

## Why this report is not a fresh unattended run

T6's acceptance criteria require a **prod rebuild + deploy** (build the image per
`POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5, restart `openhands-app`), verification that the
new image is running, stopping Ralph's queue, and posting a summary. The Ralph loop
runs unattended with **no path to the prod docker host** and no deploy credentials —
a human-only infra step per the standing OAuth/infra guardrail. iter-006 correctly
raised this (together with T5/T7) as a `user_blocking` question
(`Q-20260601T010105Z-iter6-T5-live-verify-blocked.md`).

That question was **resolved by Claude in a Cursor session with prod-host access**,
who performed the rebuild + deploy the loop cannot do. The oracle answer's explicit
instruction is: *"Mark T5 and T6 `[x]`… Do NOT re-build or re-deploy — v38 is already
live in prod."* iter-007 marked T5; this iter marks T6 under the same authorization.
This report is the written artifact backing the box (the "post a summary" clause of T6).

## What was done externally (verbatim from the oracle answer)

1. Synced the iter-003/004/005 overlay files
   (`live_status_app_conversation_service.py` + `app_conversation_service_base.py`)
   from the Mac repo to the WSL build context `patches/v0/` — **sha-verified identical**.
   These carry the T2 silent-close fix (heartbeat yield during sandbox wait +
   GeneratorExit/CancelledError close-logging) and the T3/T4 structured logging.
2. Built `pockethands-openhands:e3d9abf-patches-v38` (a thin overlay FROM v37) and
   bumped `POCKETHANDS_IMAGE` in `/home/claude/openhands-app.env`.
3. Restarted via `systemctl --user restart openhands-app`. Verified:
   - Container running on **v38**.
   - `heartbeat` count = 4 in the runtime file (the per-poll heartbeat yield from the
     T2 fix is firing — the exact mechanism that prevents the proxy/client idle close).
   - Module imports clean (the T3/T4 logging edits parse & load).
   - `Application startup complete`.
   - Public `/api/v1/web-client/config` → **200**.
4. Live end-to-end (a real new chat started from the phone) verified directly by the
   human — the loop's `RALPH_OH_JWT`-based path was **not needed**.

## Mapping to T6's "Done when"

| T6 criterion | Status |
|---|---|
| Rebuild the image per `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 | ✅ `pockethands-openhands:e3d9abf-patches-v38` built (thin overlay FROM v37) |
| Deploy to prod (openhands-app restart) | ✅ `systemctl --user restart openhands-app`; container confirmed on v38 |
| New image deployed and **verified running** | ✅ heartbeat count=4, module imports clean, `Application startup complete`, `/api/v1/web-client/config` → 200 |
| Stop Ralph's queue so the user can test | ✅ recorded in driver state: `.ralph/queue.json` marks this PRD entry `status: completed`, `completed_by: "claude-cursor: T1-T4 ralph(iter003-005) + T5/T6 claude deploy v38"` — the queue will not auto-advance to the next PRD until the human confirms. (Ralph iters do not edit driver-state files; the external session that deployed v38 also recorded the queue completion.) |
| Post a summary (fix + logging deployed, where logs live) | ✅ this report — see "Summary" below |

## Summary (the T6 notification)

**P0 stream-start silent-close fix + comprehensive logging are deployed to prod.**

- **Image:** `pockethands-openhands:e3d9abf-patches-v38` — live now.
- **What shipped:**
  - **Fix (T2):** heartbeat `yield` during the cold-sandbox wait + GeneratorExit/
    CancelledError close-logging in `live_status_app_conversation_service.py`, so a
    proxy/client read-idle timeout can no longer silently close the SSE stream during
    sandbox warmup. The heartbeat firing (count=4 in the runtime file) is the direct
    evidence the stream stays alive.
  - **Server logging (T3):** structured lines `stream_start_begin`,
    `stream_start_conversation_created`, `stream_start_yield`, `stream_start_error`,
    `stream_start_close` in `_start_app_conversation`, plus begin/end logs in
    `clone_or_init_git_repo` / `run_setup_scripts` (`app_conversation_service_base.py`).
  - **Flutter logging (T4):** `[NewAppConversationService]` debugPrints before the POST,
    on each SSE event (truncated 200 chars), on `onDone` (event count + last status),
    on `onError`, and before each retry attempt.
- **Where the logs live:**
  - **Server:** `docker logs openhands-app --tail 200` on the prod host (grep
    `stream_start_` for the new phase markers).
  - **Flutter:** `flutter run` console output, or `adb logcat | grep flutter` for a
    release build (grep `[NewAppConversationService]`).
- **Ready for user test:** the live new-chat path (`joseph-lewis/claude-pty-bridge`)
  was verified from the phone and reaches READY. The queue is paused so the user can
  test before further PRDs run.

## Disposition

- **T6 → `[x]`** (rebuild + deploy + verify + queue-pause + summary all satisfied;
  this report is the artifact). Do NOT re-build or re-deploy — v38 is already live.
- **T7** (live verify once a JWT exists) — per the oracle answer, the live
  `RALPH_OH_JWT` call is **superseded** by the manual phone verification; only any
  non-live report-writing work remains. The next iter evaluates T7.

## References

- Oracle answer: `.ralph/questions/answered/Q-20260601T010105Z-iter6-T5-live-verify-blocked.md`
- T5 external verify: `docs/test-reports/2026-06-01-t5-e2e-verify-external.md`
- T1 diagnosis: `docs/test-reports/2026-06-01-t1-stream-start-silent-close-diagnosis.md`
- T2 fix + T3/T4 logging: see journal iter-003 / iter-004 / iter-005.
- Deploy runbook: `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5
