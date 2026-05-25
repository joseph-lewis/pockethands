# K6 Stub PRD C — HALT case

Queued during PRD B's run to verify the HALT case (PRD §9 Phase V
V-08): if PRD B ends in a non-clean status (or is force-stopped), the
queue MUST NOT auto-advance PRD C.

## Tasks
- [ ] K6C-1 — must NOT execute until the user manually re-runs `/ralph`
