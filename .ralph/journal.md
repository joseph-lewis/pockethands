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

### iter-001 @ 2026-05-21 10:34
- Task picked: T-AP2-PRE1 — Verify `RALPH-AP-COMPLETE` marker exists in `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md`.
- Result: success
- Tests: pass (no-op `true`)
- Lint: pass (no-op `true`)
- Sentinel: pass (runId bq02wnqnlroytcp6903piyqo, 0 findings, verdict=pass)
- Files changed: .ralph/tracker.md
- Commit: pending
- Notes: 4 matches for RALPH-AP-COMPLETE in RALPH_PROGRESS.md (lines 1282/1284/1324/1357) — Part 1 completion marker confirmed present. GATE-3' (PRD §13.1) satisfied.

### iter-002 @ 2026-05-21 10:39 (UTC 2026-05-20 22:39)
- Task picked: T-AP2-PRE2 — Verify T-D2 (empirical two-account isolation test from Part 1) is GREEN within 14 days.
- Result: success
- Tests: pass (no-op `true`)
- Lint: pass (no-op `true`)
- Sentinel: pass (runId msqv69kg1umpdizyh9hr6y0z, verdict=pass, mode=security, 0 critical/warning, 2 low-severity NOTES — see below)
- Files changed: docs/audits/T-D2-2026-05-19.md (new), .ralph/tracker.md (box flip)
- Commit: pending
- Notes: Sibling T-D2 (joseph-lewis ⊥ iworkr, 2026-05-19 18:30 UTC) is 2 days old vs 14-day requirement — IN WINDOW. "Brother's handle deferred" framing in tracker line was already retired in docs/RALPH_AP_PROVISIONING_COMPLETE.md (iworkr was the independent second GitHub account). GATE-3'a (PRD §13.1) cleared. Sentinel notes (logged, not blocking): (1) audit `verified_at` is in UTC but cites 2026-05-21-dated NZST events — these are the same physical day; (2) audit references Mac-local absolute path as source-of-truth — acceptable for Part-1 deliverable, but future audits should excerpt inline.

### iter-003 @ 2026-05-21 10:46 (UTC 2026-05-20 22:46)
- Task picked: T-AP2-PRE3 — Record next image tag `:patches-v17` in `.ralph/state.json` under `IMAGE_TAG`.
- Result: success
- Tests: pass (no-op `true`)
- Lint: pass (no-op `true`)
- Sentinel: pass (runId rkiy13jm6k6fe7p2ggwfa1zq, mode=quick, verdict=pass, 0 findings — after one fix-and-rereview cycle; prior runId abqble008sckrmcev4u64oje flagged one low finding "IMAGE_TAG omits required leading colon", addressed by changing value to ":patches-v17" verbatim from PRD)
- Files changed: .ralph/state.json (gitignored runtime state — added IMAGE_TAG/IMAGE_TAG_PREVIOUS/IMAGE_FULL keys), .ralph/tracker.md (box flip)
- Commit: pending
- Notes: Verified prior tag = `e3d9abf-patches-v16` via 3 independent confirmations in /Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md (lines 1229 "AP-H3-COMPLETE: image=:patches-v16", 1290 "Final live image", 1311 "Live image"). State.json now carries: IMAGE_TAG=":patches-v17", IMAGE_TAG_PREVIOUS=":patches-v16", IMAGE_FULL="pockethands-openhands:e3d9abf-patches-v17" for T-AP2-MAR1 (build) and T-AP2-FINAL (rebuild+deploy) to consume. Phase 0 (pre-flight gates) now fully complete; iter-4 onward enters Phase Y (catalog YAML schema work) — first unchecked is T-AP2-Y2.

### iter-004 @ 2026-05-21 10:47 (UTC 2026-05-20 22:47)
- Task picked: T-AP2-Y2 — Write JSON-schema validator for catalog YAMLs at `pockethands/mcp-catalog/catalog_schema.py`. Uses pydantic, rejects unknown fields.
- Result: success
- Tests: pass (8 unit tests GREEN in `.venv-ralph` — pydantic 2.13.4, pytest 9.0.3, python 3.14)
- Lint: pass (no-op `true`)
- Sentinel: pass_with_warnings (runId t4w5z1153mftqaor7xal5yts, mode=thorough, 0 critical, 7 medium/low findings) — addressed in-scope fixes for #1/#2 (docstring lie about absolute-path rejection — aligned to PRD §4.1 where `X-Vault-Path: /vaults/...` is a legitimate absolute container path), #6 (regex `\$\{([a-z_]...)\}` only matched lowercase identifiers — broadened to `\$\{([^}]*)\}` so `${ADMIN_TOKEN}` is now caught; updated test to use uppercase), #7 (build_from prefix check allowed `..` traversal after prefix — added segment check), #3 (validate_file FS error contract — added OSError + UnicodeDecodeError catches). Skipped #4 (mutable default lists — moved 3 fields to `Field(default_factory=list)` for explicitness) and partially #5 (Pydantic coerces `port: "3010"` to int — out-of-scope to flip strict mode globally, would need re-tuning all enum/int fields).
- Files changed: pockethands/mcp-catalog/catalog_schema.py (new, 263 LOC), pockethands/mcp-catalog/test_catalog_schema.py (new, 8 tests), .gitignore (+`.venv-ralph`), .ralph/tracker.md (box flip)
- Commit: pending
- Notes: New validator is standalone — intentionally does NOT replace Part 1's dataclass validator at `.pockethands-patches/v0/openhands/server/mcp_catalog/validator.py`. Module docstring + a TODO-equivalent comment notes a later task will reconcile the two on the server side (most likely surfaces in T-AP2-RC1 or a dedicated Y3 follow-on). Pydantic was not installed system-wide (Homebrew Python 3.14 enforces PEP 668); created project-local `.venv-ralph` and gitignored. Future iters that touch this module should reuse `.venv-ralph/bin/python3` for pytest. Tracker spec required 6 tests; shipped 8 (added category-D-rejects-per_user_resource and unknown-template-var coverage that the security claim depends on).
