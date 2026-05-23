# K6 Stub PRD B — auto-advanced from queue

Trivial PRD B. Loaded into the queue by the smoke test and expected to
auto-advance after PRD A completes (PRD §5.2.2). The first task
references PRD A's output files to assert cumulative-build semantics
(PRD §9 Phase V V-09 — queue cumulative-build verified).

## Tasks
- [ ] K6B-1 — verify `/tmp/ralph-k6-a-3.txt` exists then write `/tmp/ralph-k6-b-1.txt`
- [ ] K6B-2 — write a 1-line file `/tmp/ralph-k6-b-2.txt` saying "advanced"
