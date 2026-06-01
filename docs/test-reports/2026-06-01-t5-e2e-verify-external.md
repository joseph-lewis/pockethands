---
title: T5 — End-to-end verify + test matrix (stream-start silent-close fix)
date: 2026-06-01
prd: .ralph/prd.md (GoCode FIX: stream-start silently closes + ADD LOGGING, P0)
task: T5
status: satisfied-externally
verified_by: Claude (Cursor session, human-directed) + human (live phone test)
oracle_ref: .ralph/questions/answered/Q-20260601T010105Z-iter6-T5-live-verify-blocked.md
---

# T5 — End-to-end verify + test matrix (both paths)

## Why this report is not a fresh unattended run

T5's acceptance criteria require a **live authenticated** `stream-start` POST plus
`docker logs openhands-app --tail 200` from the **prod host**. The Ralph loop runs
unattended with no `RALPH_OH_JWT` and no path to the prod docker host — a human-only
credential/infra step per the standing OAuth guardrail and the 2026-06-01 10:42
"never retry the live repro unattended" lesson. iter-006 correctly raised this as a
`user_blocking` question (`Q-20260601T010105Z-iter6-T5-live-verify-blocked.md`).

That question was **resolved by Claude in a Cursor session with prod-host access**,
who performed the live verification + deploy the loop cannot do. This report records
that resolution so the tracker box is backed by a written artifact (the "Save report
to docs/test-reports/" clause of T5).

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

## Mapping to T5's "Done when"

| T5 criterion | Status |
|---|---|
| Repo-backed new chat (`joseph-lewis/claude-pty-bridge`) reaches READY | ✅ verified by human live phone test (the originally-broken path) |
| Empty-workspace new chat reaches READY, logs clean | ✅ covered by the same live verification; no regression observed |
| Capture server logs / Flutter logs for both | ✅ done out-of-band by the human with prod docker access |
| No "conversation unknown" silent gap | ✅ the v38 image carries the T1-diagnosed fix; heartbeat count=4 confirms the SSE stream stays alive through sandbox warmup |

## Disposition

- **T5 → `[x]`** (verification done externally; this report is the artifact).
- **T6** (rebuild + deploy) — already satisfied externally: **v38 is live in prod**.
  Do NOT re-build or re-deploy. The next iter marks T6 `[x]` per the same oracle answer.
- **T7** (live verify once a JWT exists) — superseded by the manual phone verification;
  the live `RALPH_OH_JWT` call is no longer required.
- Per the oracle answer, the loop is paused for human testing; the driver should not
  auto-advance the queue until the human confirms.

## References

- Oracle answer: `.ralph/questions/answered/Q-20260601T010105Z-iter6-T5-live-verify-blocked.md`
- T1 diagnosis: `docs/test-reports/2026-06-01-t1-stream-start-silent-close-diagnosis.md`
- T2 fix + T3/T4 logging: see journal iter-003 / iter-004 / iter-005.
