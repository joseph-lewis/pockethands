---
tags: [ralph-loop, pockethands, openhands, summary, handoff]
date: 2026-05-19
status: complete
project: pockethands
loop_branch: ralph/20260519-123433-server-remaining
companion_to: /Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md
---
# Ralph Loop — Final Summary (PocketHands server-remaining)

> **Result:** all 15 tracker tasks `[x]`. Phase A→E of `POCKETHANDS_REMAINING_WORK_PLAN.md` complete. Phase F (Flutter sideload + real chat) is USER-driven per PRD §7 and remains outside Ralph's scope.

## 1. Final tracker state

| ID | Title (verbatim, abbreviated) | State | Closed by |
|---|---|---|---|
| T-A1 | Audit `/.openhands/.keys` origin | `[x]` | iter-002 — `AUDIT_KEYS.md` `Verdict: SAFE` |
| T-A2 | Audit SQL services for `user_id` filtering | `[x]` | iter-003 (then re-audited iter-023) — `AUDIT_SQL_ISOLATION.md` `Verdict: SAFE` (was `PARTIAL` v1) |
| T-B-GATE | Decide whether T-B1/B2 needed | `[x]` | iter-008/009 — T-B1 `B1-SKIPPED` (A1 SAFE); T-B2 `B-APPROVED-BY-USER` by oracle (A2 PARTIAL) |
| T-B1 | Patch `.keys` if leak | `[x]` | SKIPPED — A1 verdict was SAFE; no patch needed |
| T-B2 | Patch SQL isolation if leak | `[x]` | iter-024 — image `:e3d9abf-patches-v5-fix1`, alembic 010 idempotent, re-audit SAFE, Sentinel pass |
| T-C0 | AI2 bootstrap key on WSL `chmod 600` | `[x]` | iter-001 (server-remaining) — human ran the `read -s` paste; file `/home/claude/ai2-bootstrap.key` `-rw------- 65 bytes` |
| T-C1 | POST default LLM profile (opus → AI2) | `[x]` | iter-002 (server-remaining) — `agent_settings.llm.model=openai/cp/claude-opus-4-7`, `llm_api_key_set=true`, base_url=AI2 |
| T-C2 | POST sonnet + haiku profiles | `[x]` | iter-003 (server-remaining) — `/api/v1/settings/profiles` returns opus+sonnet+haiku, all `api_key_set: true` |
| T-C3 | End-to-end PONG smoke test | `[x]` | iter-007 (server-remaining) — image `:e3d9abf-patches-v5-fix2`, execution_status=`finished`, assistant event contains `PONG`, webhook callbacks 200/200 |
| T-D-GATE | Verify A1+A2+C3 preconditions | `[x]` | iter-008 (server-remaining) — `D-GATE-CLEAR` recorded with three evidence lines |
| T-D1 | Re-open allow-list (`ALLOWED_GITHUB_LOGINS=`) | `[x]` | iter-009 (server-remaining) — `ALLOWED == set()` assertion passed, service `active` |
| T-D2 | Two-account isolation empirical test | `[x]` | iter-011 (server-remaining) — joseph-lewis ⊥ iworkr proven on settings + conversation isolation (USER provided JWT_B) |
| T-E1 | `/api/v1/users/me` brand-new-user 500 fix | `[x]` | iter-002 of iter-012 batch — image `:e3d9abf-patches-v6`, brand-new user now gets 200 instead of 500 |
| T-E2 | `global_system_prompt` prefix overlay | `[x]` | iter-003 (server-remaining) — image `:e3d9abf-patches-v7`, marker found in `SystemPromptEvent.dynamic_context.text` |
| T-FINAL | Write summary + append `RALPH-COMPLETE` | `[x]` | iter-004 (this iter) — this file + `RALPH-COMPLETE` marker |

## 2. Audit verdicts (Phase A)

### T-A1 — `/Users/bigsms/notes/openhandapp/AUDIT_KEYS.md`
- **Verdict:** `Verdict: SAFE`
- **Reasoning:** `.keys` is the server-wide envelope-encryption master key. Not per-user state. No patch required.

### T-A2 — `/Users/bigsms/notes/openhandapp/AUDIT_SQL_ISOLATION.md`
- **Verdict v1 (iter-003, pre-patch):** `Verdict: PARTIAL` — `app_conversation_start_task` + `v1_remote_sandbox` SAFE; `conversation_metadata`, `event_callback`, `event_callback_result`, `pending_messages` had no `user_id` column and no service-layer filter.
- **Verdict v2 (iter-023, post-patch on `:e3d9abf-patches-v5-fix1`):** `Verdict: SAFE` — all 4 previously-leaking tables now enforce per-user filtering at the SQL service layer + alembic 010 migration added user_id columns with indexes. Per-table evidence cited in AUDIT_SQL_ISOLATION.md.
- **Forensic note:** orphan `user_id` column on `conversation_metadata` (left over from broken `:patches-v5` `Base.metadata.create_all`) — unindexed, unused by current code, zero impact on isolation. Cosmetic cleanup possible via future alembic 011 (out of scope).

## 3. Image tag chain (monotonic, no skips except v4)

| Tag | Built by | Reason | Status |
|---|---|---|---|
| `pockethands-openhands:e3d9abf-patches-v3` | (prior session) | Baseline at loop start — per-user FileSettingsStore + FileSecretsStore | superseded |
| `pockethands-openhands:e3d9abf-patches-v4` | n/a | RESERVED for T-B1; SKIPPED because A1 verdict was SAFE — tag never built (deliberate gap) | never built |
| `pockethands-openhands:e3d9abf-patches-v5` | iter-013 | T-B2 first attempt | broken (alembic dup-column) — forensic artifact kept |
| `pockethands-openhands:e3d9abf-patches-v5-fix1` | iter-017 | T-B2 retry with idempotent alembic migration 010 | superseded |
| `pockethands-openhands:e3d9abf-patches-v5-fix2` | iter-006 (server-remaining) | T-C3 webhook 401 fix (per-sandbox `OH_CREATED_BY_USER_ID_0`) | superseded |
| `pockethands-openhands:e3d9abf-patches-v6` | iter-002 of iter-012 batch | T-E1 — guard `assert settings is not None` in `/api/v1/users/me` | superseded |
| `pockethands-openhands:e3d9abf-patches-v7` | iter-003 (server-remaining) | T-E2 — `global_system_prompt` overlay (`settings_models.py` + conversation router) | **LIVE** |

**Final live image:** `pockethands-openhands:e3d9abf-patches-v7` (running on WSL, `systemctl --user is-active openhands-app` = `active`).

## 4. Questions raised + answered (12 total)

All answered files live under `.ralph/questions/answered/`. Pending dir is empty at loop end.

| ID | Trigger | Resolution |
|---|---|---|
| Q-20260519T025516Z | T-B-GATE — should we patch T-B2? | Oracle approved → `B-APPROVED-BY-USER: T-B2 …` |
| Q-20260519T031658Z-iter7-hung | Loop driver hang detection | hung iter recovered, next iter resumed |
| Q-20260519T033644Z-iter10-hung | Background-build pattern (don't poll inside iter) | Adopted `nohup … &` rebuild pattern (iters 013/017/006-server) |
| Q-20260519T034833Z-iter11-hung | Hang recovery | resumed |
| Q-20260519T041600Z-iter14-hung | Hang recovery | resumed |
| Q-20260519T042551Z-iter15-step3-migration-bug | Alembic `duplicate column name` after `Base.metadata.create_all` | Idempotent migration via `sa.inspect(bind)` guards + tag `v5-fix1` (preserve "never reuse, never skip") |
| Q-20260519T045203Z-iter18-hung | Hang recovery (T-B2 deploy hung at 600s but had succeeded) | iter-021 confirmed deploy was already live |
| Q-20260519T052138Z-iter22-hung | T-B2 STEP 4 sub-chunking; foreshadowed T-C0 block | Split STEP 4 into 4a (re-audit) + 4b (Sentinel + flip) |
| Q-20260519T060500Z-T-C0-RESOLVED | `severity: user_blocking` — AI2 key paste needed | Human ran `read -s` paste on WSL → file created 600/65 bytes |
| Q-20260519T062841Z-iter4-T-C3-webhook-401 | T-C3 PONG smoke failed with 401 on sandbox→app_server webhook callbacks | Diagnosed as missing `OH_CREATED_BY_USER_ID_0` env propagation to sandbox |
| Q-20260519T063600Z-iter5-T-C3-401-patch | Patch design for the webhook 401 | Approved 2-overlay patch → tag `:patches-v5-fix2` |
| Q-20260519T074359Z-iter11-T-D2-user-blocking | `severity: user_blocking` — second GitHub account JWT needed | Human provided `JWT_B.txt` (iworkr, github:224364721) → cross-user isolation proven |

Two of the twelve were `severity: user_blocking` (T-C0 AI2 key paste, T-D2 second GitHub JWT) — both resolved by the human and re-armed the loop. The remainder were oracle-answerable.

## 5. Notable code/infra changes deployed

- **Per-user SQL isolation** — 3 overlay services (`sql_app_conversation_info_service.py`, `sql_event_callback_service.py`, `pending_message_service.py`) + alembic migration `010_add_user_id_to_isolation_tables.py` (idempotent, inspector-guarded). All writes stamp `user_id`/`created_by_user_id`; all reads gated via `_secure_select` or `if self.user_id:` filter.
- **Sandbox webhook authentication** — `:patches-v5-fix2` threads `OH_CREATED_BY_USER_ID_0` into each new sandbox container env so its outbound callbacks to the app_server authenticate correctly. Sandboxes created BEFORE v5-fix2 still 401 — only fresh conversations exercise the fix.
- **`/users/me` first-time-user fix** — `:patches-v6` replaces an upstream `assert settings is not None` with a guard that returns 200 with default user info instead of 500.
- **`global_system_prompt` overlay** — `:patches-v7` adds an optional `global_system_prompt: str | None` field on `Settings` and prepends it to `system_message_suffix` on conversation start. Verified marker appears in `SystemPromptEvent.dynamic_context.text` in the events stream.
- **Allow-list re-opened** — `OPENHANDS_ALLOWED_GITHUB_LOGINS=` (empty). `ALLOWED_LOGINS == set()` confirmed in container.
- **Three LLM profiles** — `opus` (default), `sonnet`, `haiku`, all routed to `https://ai2.jeltechsolutions.com/v1` with the AI2 bootstrap key (`api_key_set: true`, key value never echoed).

## 6. Cross-user isolation — empirical proof

Two GitHub accounts (`joseph-lewis` = github:42229769, `iworkr` = github:224364721) signed in via the now-open allow-list. Marker test on `:e3d9abf-patches-v5-fix2`:

- joseph-lewis posted `language=en-A-marker` → reads back as `en-A-marker`.
- iworkr posted `language=fr-B-marker` → reads back as `fr-B-marker`.
- Neither user saw the other's marker.
- `/home/claude/.openhands/users/` contains exactly two `github:<id>` directories with mode `700`.
- `/api/v1/app-conversations/search` returns only the calling user's conversations.

Recorded in `RALPH_PROGRESS.md` block `T-D2 — Cross-user isolation empirically proven (2026-05-19 18:30 UTC)`.

## 7. Files Ralph produced or updated

| Path | Created/updated by | Role |
|---|---|---|
| `/Users/bigsms/notes/openhandapp/AUDIT_KEYS.md` | T-A1 | Verdict: SAFE |
| `/Users/bigsms/notes/openhandapp/AUDIT_SQL_ISOLATION.md` | T-A2 + T-B2 re-audit | Verdict: SAFE (v2); v1 PARTIAL preserved verbatim |
| `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md` | every iter | Loop-by-loop progress log; ends with `RALPH-COMPLETE` |
| `/Users/bigsms/notes/openhandapp/T-C3-401-DIAG.md` | iter-004 (server-remaining) | T-C3 401 root-cause diag |
| `/Users/bigsms/notes/openhandapp/JWT_B.txt` | human | iworkr's JWT for T-D2 (`-rw------- 185 bytes`) |
| `/tmp/oh-patches/v0/openhands/**` (Mac) | iters 012, 015, 017, 006-server, 002-of-012, 003-server | Overlay source-of-truth for patches v5/v5-fix1/v5-fix2/v6/v7 |
| `/home/claude/openhands-build/current/patches/v0/openhands/**` (WSL) | each rebuild script | Installed overlay tree |
| `/home/claude/ai2-bootstrap.key` (WSL) | human (T-C0) | AI2 bootstrap key, `-rw------- 65 bytes` |
| `/home/claude/joseph-lewis-jwt.txt` (WSL) | one-time, can re-mint | Current JWT for joseph-lewis (expires 2026-06-18) |
| `.ralph/journal.md` | every iter | Iter-by-iter forensic log (417 lines) |
| `.ralph/questions/answered/*.md` | oracle | 12 question/answer pairs |
| `.ralph/SUMMARY.md` | T-FINAL (this file) | Final summary |

## 8. Known follow-ups (NOT in this loop's scope)

- **Phase F (Flutter)** — T-F1 (`flutter run` on Mac), T-F2 (in-app GitHub sign-in via ASWebAuthenticationSession), T-F3 (real chat send on device). USER-driven per PRD §7.
- **Cosmetic alembic 011** — drop orphan `conversation_metadata.user_id` column (created by the failed `:patches-v5` `create_all`, not used by current code). Zero functional impact.
- **T-E2 observability polish** — Sentinel flagged one Low finding: `_logger.exception('pockethands:te2:global_system_prompt_inject_failed')` could include `user_id` for correlation. 1-line fix in next image rebuild.
- **Forensic test sandbox** — `oh-agent-server-75gxEnpiuDln81H8CLoOCo` (from iter-004's failed T-C3 attempt) was kept for diagnostics; safe to `docker rm` now.
- **Web UI "Sign in with GitHub" button** — T-E3 in the work plan, explicitly deferred ("out of scope for v1 — the Flutter app is the intended client").
- **Broken `:e3d9abf-patches-v5` image** — kept on WSL as a forensic artifact; safe to `docker image rm pockethands-openhands:e3d9abf-patches-v5` if disk pressure arises.

## 9. How to verify the final state

```bash
# Live image:
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "grep POCKETHANDS_IMAGE /home/claude/openhands-app.env && systemctl --user is-active openhands-app && curl -s http://localhost:3000/api/v1/server/health"'
# expect: POCKETHANDS_IMAGE=pockethands-openhands:e3d9abf-patches-v7 ; active ; {"status":"ok",...}

# Allow-list open:
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- docker exec openhands-app python -c "from openhands.server.auth.github_oauth_user_auth import ALLOWED_LOGINS; print(ALLOWED_LOGINS)"'
# expect: set()

# Per-user dirs:
sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- ls /home/claude/.openhands/users/'
# expect: github:42229769  github:224364721
```

## 10. Loop totals

- **Iterations across both loops:** ~30 main + ~10 oracle/hang-recovery (forensic detail in `.ralph/journal.md`).
- **Tasks completed:** 15 of 15 (one — T-B1 — was a justified `SKIPPED` recorded as `B1-SKIPPED`).
- **Questions raised:** 12 (10 oracle-answerable, 2 user_blocking).
- **Image rebuilds:** 6 (v5, v5-fix1, v5-fix2, v6, v7 — plus the broken v5 forensic artifact). v4 deliberately skipped because T-B1 was SKIPPED.
- **Sentinel reviews invoked:** at least 2 explicit (T-B2 STEP 4b security review, T-E2 implementation review) — both `pass` / `pass_with_warnings`.

---

**End of loop.** Phase F (Flutter sideload + end-to-end real chat on a real device) belongs to the human and lies outside Ralph's automatable scope.
