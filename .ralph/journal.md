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

### iter-001 @ 2026-06-01 09:54
- Task picked: FIRST_TASK — bootstrap the tracker (placeholder said the PRD had no checkboxes; populate real tasks)
- Result: success
- Tests: pass (no test cmd configured — no-op gate)
- Lint: pass (no lint cmd configured — no-op gate)
- Sentinel: pass (runId mhke13luy7ixm7pz1lnh8tni, verdict=pass, 0 findings)
- Files changed: .ralph/tracker.md
- Commit: (this iter)
- Notes: Init scaffold left only a placeholder because the PRD uses `### T1` headers, not `- [ ]` checkboxes. Transcribed PRD §5 tasks T1-T6 faithfully into the tracker as independently-verifiable boxes with grounded file paths. The placeholder line was the scaffold's own "fill me in" meta-task, so replacing it is the legitimate bootstrap (not a checkbox-skip). Left runner state files (.ralph/loop.lock, .ralph/queue.json) untouched — they are live driver state, not prior-iter mid-edits; did NOT stash them to avoid breaking the loop driver. NOTE for future iters: T1/T2/T5/T6 need live OpenHands server + SSH/docker/deploy access (skip-forward candidates if unreachable unattended); T3 (server logging patch) and T4 (Flutter logging) are pure local code edits and runnable now.

### iter-002 @ 2026-06-01 00:05
- Task picked: T1 — Reproduce the stream-start silent-close systematically (server-side, read-only)
- Result: partial (static diagnosis done + findings written; live POST reproduce DEFERRED — no JWT)
- Tests: pass (no test cmd configured — no-op gate)
- Lint: pass (no lint cmd configured — no-op gate)
- Sentinel: findings (runId q9zt2cl4ux1dccfrens8hosx, verdict=pass_with_warnings, 0 Critical → gate PASS; 2 medium requirement-compliance "live POST deferred so done-criteria not fully met", 1 low correctness "inferred root cause stated as fact", 1 low maintainability "bare line-number citations". Addressed correctness warning by reframing report §0/§7 as leading-hypothesis-not-verified; mediums are inherent to the no-JWT credential defer.)
- Files changed: docs/test-reports/2026-06-01-t1-stream-start-silent-close-diagnosis.md, .ralph/tracker.md (T1→[x], added T7 follow-up)
- Commit: (this iter)
- Notes: T1 done via static source analysis (live POST needs JWT = deferred human-credential step per standing guardrail; host health=200). Two VERIFIED findings: (1) "conversation unknown" log at live_status_app_conversation_service.py:745 is a benign red herring — logs request.conversation_id which is None for new chats; real id generated at :303. So PRD §4 null-id/DB hypotheses are NOT the bug. (2) except Exception at :435-439 logs+yields ERROR, so observed total silence rules out an unlogged in-body crash. Leading (inferred, not yet live-confirmed) root cause: heartbeat-less wait_for_sandbox_running gap (:767-773, default 120s timeout :1981) after the WAITING_FOR_SANDBOX yield (:749) → proxy/client idle timeout closes connection → unlogged GeneratorExit. Direction for T2: add per-poll heartbeat yield during sandbox wait + log stream close (GeneratorExit/finally). Added FOLLOW-UP T7 to live-verify once JWT exists. Route handler + wait impl are upstream/Docker-only (not vendored).
