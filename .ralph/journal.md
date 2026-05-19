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

### iter-002 @ 2026-05-19 12:42
- Task picked: T-A1 — Audit /.openhands/.keys origin
- Result: success
- Tests: pass
- Lint: pass
- Sentinel: pass (0 findings, confidence 1.0, runId lj2jkw1vcw04i7ipqk1afvp9)
- Files changed: .ralph/tracker.md, .ralph/journal.md (+ /Users/bigsms/notes/openhandapp/AUDIT_KEYS.md outside repo)
- Commit: pending
- Notes: Verdict SAFE — .keys is server-wide envelope-encryption master key (encryption_key.py:51 → jwt_service.py:335 → config.py:417 JwtServiceInjector w/ server-scoped persistence_dir=/.openhands). JWT_SECRET unset so file IS read; setting it would eliminate .keys from bind-mount (filed as hygiene rec, not blocking). T-B1 may be skipped.

### iter-003 @ 2026-05-19 12:48
- Task picked: T-A2 — Audit SQL services for user_id filtering
- Result: success
- Tests: pass (no-op `true` per config)
- Lint: pass (no-op `true` per config)
- Sentinel: pass (security mode, 0 findings, confidence 1.0, runId vyey4dkgoiu05v2br4h4ds3w)
- Files changed: .ralph/tracker.md, .ralph/journal.md (+ /Users/bigsms/notes/openhandapp/AUDIT_SQL_ISOLATION.md outside repo)
- Commit: pending
- Notes: Verdict PARTIAL — `app_conversation_start_task` (sql_app_conversation_start_task_service.py:58,99-102,167-170,199-202,224-227,238-244,263-266) and `v1_remote_sandbox` (remote_sandbox_service.py:90,214-218,222,297,372,391,423,646,679) SAFE (user_id col + WHERE). `conversation_metadata` (sql_app_conversation_info_service.py:65,514-518,601 — _secure_select only filters conversation_version=='V1'), `event_callback` + `event_callback_result` (sql_event_callback_service.py:45 literal "TODO: Add user level filtering" + 48,68 no user_id col), `pending_messages` (pending_message_service.py:27-38 no user_id col, all queries by conversation_id only) all LEAK. Wrapper `LiveStatusAppConversationService` (live_status_app_conversation_service.py:179,217,226,1897) passes through to leaky SQL layer without adding user filter. No `with_loader_criteria` / `event.listen()` / Injector-level user_context wrapper anywhere in app_server. Filesystem-backed events SAFE (path-scoped via event_service_base.py:47-65 + filesystem_event_service.py:63). T-B-GATE next must raise question — T-B2 patch surface is well-defined (4 files, ~5 columns to add, alembic migration needed). T-D1 hard-blocked until T-B2 or explicit user override.

### iter-008 @ 2026-05-19 13:20
- Task picked: T-B-GATE — clear hard gate before any T-B patch
- Result: success
- Tests: pass (no-op `true` per config)
- Lint: pass (no-op `true` per config)
- Sentinel: pass (quick mode, 0 findings, confidence 1.0, runId e795mpan2vb6swjqwj3ohzrf)
- Files changed: .ralph/tracker.md, .ralph/journal.md (+ .ralph/questions/answered/Q-20260519T025516Z.md added to git from prior iter)
- Commit: pending
- Notes: Gate condition was already satisfied — RALPH_PROGRESS.md:30-31 contains `B-APPROVED-BY-USER: T-B2 — patch four leaking tables...` and `B1-SKIPPED: T-A1 verdict SAFE` (appended by iter-005 from oracle answer in .ralph/questions/answered/Q-20260519T025516Z.md, confidence high, answered_at 2026-05-19T12:56:43Z). Iters 005, 006, 007 hung before flipping the tracker box (see Q-20260519T031658Z-iter7-hung.md). This iter only flipped `[ ]`→`[x]` on T-B-GATE; no other repo files touched. AUDIT_KEYS.md=SAFE, AUDIT_SQL_ISOLATION.md=PARTIAL. Next unchecked is T-B1 (will short-circuit on B1-SKIPPED marker since T-A1 was SAFE) then T-B2 (the actual SQL-isolation patch — security-mode Sentinel review mandatory there).

### iter-009 @ 2026-05-19 13:23
- Task picked: T-B1 — (CONDITIONAL) patch `.keys` if T-A1 was a leak
- Result: success (SKIP-via-marker — conditional branch did not fire)
- Tests: pass (no-op `true` per config)
- Lint: pass (no-op `true` per config)
- Sentinel: pass (quick mode, 0 findings, confidence 1.0, verdict pass, runId k2rniwi4so9ugehmebrf9w7c)
- Files changed: .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: T-A1 verdict is SAFE (AUDIT_KEYS.md:13) — the CONDITIONAL preconditions for T-B1 do NOT fire. RALPH_PROGRESS.md:31 already contains the explicit `B1-SKIPPED: T-A1 verdict SAFE — .keys is server-wide envelope-encryption master key...` marker (appended iter-005 from oracle answer Q-20260519T025516Z, confidence high). Tracker exit criterion "DONE when ... explicitly marked SKIP in RALPH_PROGRESS.md" is satisfied — flipped `[ ]`→`[x]` on T-B1. No image rebuild, no `.keys` patch, no upstream OpenHands code touched. Per-iter guardrail "Patch versioning is monotonic" preserved: `:e3d9abf-patches-v4` remains unallocated for any future re-do. Next unchecked is T-B2 — the real SQL-isolation patch (4 files, ~5 columns, alembic migration, image bump to `:e3d9abf-patches-v5`), which must run security-mode Sentinel review per oracle's follow-up reminder.

### oracle @ 2026-05-19 13:50
- Answered: Q-20260519T033644Z-iter10-hung.md → Resume T-B2 chunked into four STEP{1..4} markers; next iter does STEP 1 only (author overlay files + alembic migration locally, no rebuild).
- Confidence: high  • Sentinel: not_consulted (sequencing/runner-budget decision, not architectural; T-B2 architecture already approved by Q-20260519T025516Z)

### iter-012 @ 2026-05-19 13:55
- Task picked: T-B2 STEP 1 (author overlay patches, Mac-local only) per oracle Q-20260519T033644Z-iter10-hung.md
- Result: success (partial — STEP 1 of 4; T-B2 box stays `[ ]` until STEP 4)
- Tests: pass (no-op `true` per config)
- Lint: pass (no-op `true` per config)
- Sentinel: skipped (oracle-deferred to STEP 4 — partial diffs produce noise; this iter touches NO repo Python and only writes to /tmp/oh-patches/ + /Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md)
- Files changed: .ralph/journal.md (+ /tmp/oh-patches/v0/openhands/app_server/app_lifespan/alembic/versions/010_add_user_id_to_isolation_tables.py NEW; three service overlays already authored by prior hung iters were verified intact + ast-parseable; /Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md +21 lines)
- Commit: pending
- Notes: Iter-010 + iter-011 each hung @ 600s ceiling on T-B2 (the upstream PRD §3 estimate is "1-2 hr" — single-iter budget is impossible). Oracle (confidence high) prescribed chunking into four sequential STEP{1..4} sub-tasks tracked via T-B2-STEP{n}- markers in RALPH_PROGRESS.md. STEP 1 = author Mac-local overlays only, no SCP/rebuild/restart. The three service overlays (sql_app_conversation_info_service.py, sql_event_callback_service.py, pending_message_service.py) were already partially-authored by iter-010/iter-011 before they timed out — re-read all three end-to-end: each has the full T-B2 surface (user_id column on stored model, user_id field on service, user_id filter on every read/delete/update query, user_id set on insert, injector resolves via `await user_context.get_user_id()`). Authored fresh: alembic migration 010_add_user_id_to_isolation_tables.py at the overlay path /tmp/oh-patches/v0/openhands/app_server/app_lifespan/alembic/versions/ (matched upstream layout `app_lifespan/alembic/versions/`, NOT `migrations/versions/` as the oracle hinted — verified by `ls` on WSL). down_revision='009' (head was 009_agent_kind); upgrade() adds four indexed nullable columns + backfills NULLs to 'github:42229769' (joseph-lewis, sole real user per AUDIT). downgrade() reverses the four index+column pairs. AppConversationInfo pydantic model already carries `created_by_user_id: str | None` (app_conversation_models.py:95,252) so no model overlay needed. All four overlay files parse with `python3 ast.parse`. Next iter executes STEP 2 (tar+scp+nohup-rebuild in BG, exit immediately).


### iter-013 @ 2026-05-19 14:04
- Task picked: T-B2 STEP 2 (tar+scp+nohup-rebuild in background, exit immediately) per oracle Q-20260519T033644Z-iter10-hung.md
- Result: success (partial — STEP 2 of 4; T-B2 box stays `[ ]` until STEP 4)
- Tests: pass (no-op `true` per config)
- Lint: pass (no-op `true` per config)
- Sentinel: skipped (oracle-deferred to STEP 4 — this iter touches NO repo Python; only writes `.ralph/journal.md` + `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md` + Mac /tmp + WSL /tmp)
- Files changed: .ralph/journal.md (+ /Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md +14 lines outside repo)
- Commit: pending
- Notes: STEP 1 tarball on WSL at start of iter (oh-patches-v5.tgz at 13:34 by an iter-10/11 hang) was MISSING the alembic migration 010_add_user_id_to_isolation_tables.py — only had the 4 service overlays. Rebuilt fresh tarball on Mac from /tmp/oh-patches/v0/ (10 files, 17788 bytes incl. alembic), SCP'd via `MVRAdmin@100.74.102.102:` (delivered to C:\Users\Administrator\, since SSH user is Administrator not MVRAdmin), then `powershell Move-Item` to C:\Users\MVRAdmin\oh-patches-v5.tgz (which is /mnt/c/Users/MVRAdmin/ on WSL). Authored `/tmp/oh-rebuild-v5-buildonly.sh` (BUILD-ONLY: install patches, docker build, image-inspect verify, import smoke, alembic-file-in-image check, print REBUILD_V5_BUILD_DONE) — deliberately does NOT touch env or restart service (existing /tmp/oh-rebuild-v5.sh on WSL from iter-010 does too much and would conflate STEP 2 + STEP 3; STEP 3 owns env update + restart + alembic upgrade). Launched via WSL `nohup bash … >/tmp/oh-rebuild-v5.log 2>&1 </dev/null &` (used a launcher script /mnt/c/Users/MVRAdmin/launch-v5.sh to avoid $!/quoting issues across Mac→Windows→WSL bash); confirmed PID=2765 running at launch+2s with `ps -fp 2765` (STATE = bash running the build script; log shows STEP A files installed, STEP B context prepped, STEP C docker build at "[2/4] COPY .pockethands-patches/v0/" CACHED). Marker `T-B2-STEP2-REBUILD-LAUNCHED` appended to RALPH_PROGRESS.md with PID + log path + script path + tarball SHA-equivalent (size 17788 + included alembic file list) per oracle's exact format. Iter exits without polling — STEP 3 (next iter) polls /tmp/oh-rebuild-v5.log for `REBUILD_V5_BUILD_DONE`.
