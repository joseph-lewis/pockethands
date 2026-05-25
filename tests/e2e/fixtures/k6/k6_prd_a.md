# K6 Stub PRD A — first loop

A trivially-small PRD used only by `tests/e2e/ralph_phone_smoke.sh` to
exercise the `/ralph` start flow. Three no-op tasks so PRD A finishes
in ~3 iters and exercises queue auto-advance to PRD B.

## Tasks
- [ ] K6A-1 — write a 1-line file `/tmp/ralph-k6-a-1.txt` saying "hello"
- [ ] K6A-2 — write a 1-line file `/tmp/ralph-k6-a-2.txt` saying "world"
- [ ] K6A-3 — write a 1-line file `/tmp/ralph-k6-a-3.txt` saying "done"
