---
question_file: .ralph/questions/resolved/Q-20260519T042551Z-iter15-step3-migration-bug.md
iter: 15
task: "T-B2 STEP 3 — Verify + deploy `:e3d9abf-patches-v5` per oracle Q-20260519T033644Z-iter10-hung.md (poll log, update env, restart, alembic upgrade, smoke-test)"
answered_at: 2026-05-19T04:31:00Z
answered_by: human-operator-via-cursor
oracle_model: n/a-human
sentinel_consulted: false
sentinel_verdict: not_consulted
confidence: high
---
# Decision

**APPROVED: Option 1 (idempotent migration) combined with Tag 4(c) `:e3d9abf-patches-v5-fix1`.**

Execute exactly as the asker described in their "My default guess" section. Verbatim:

1. Patch `/tmp/oh-patches/v0/openhands/app_server/app_lifespan/alembic/versions/010_add_user_id_to_isolation_tables.py` so that `upgrade()` becomes idempotent. Wrap each `op.add_column(...)` + `op.create_index(...)` pair in an `inspector.has_column()` / `inspector.has_index()` guard. Keep the 4 `op.execute(text("UPDATE ... WHERE ... IS NULL"))` backfills unchanged (already idempotent).

   Concrete pattern (apply to all 4 tables: `conversation_metadata.created_by_user_id`, `event_callback.user_id`, `event_callback_result.user_id`, `pending_messages.user_id`):

   ```python
   def upgrade() -> None:
       bind = op.get_bind()
       inspector = sa.inspect(bind)

       def add_user_id_col(table: str, col: str, index_name: str | None = None) -> None:
           existing_cols = {c['name'] for c in inspector.get_columns(table)}
           if col not in existing_cols:
               op.add_column(table, sa.Column(col, sa.String(), nullable=True))
           ix = index_name or f"ix_{table}_{col}"
           existing_idx = {i['name'] for i in inspector.get_indexes(table)}
           if ix not in existing_idx:
               op.create_index(op.f(ix), table, [col], unique=False)

       add_user_id_col('conversation_metadata', 'created_by_user_id')
       add_user_id_col('event_callback',        'user_id')
       add_user_id_col('event_callback_result', 'user_id')
       add_user_id_col('pending_messages',      'user_id')

       # Backfill — these stay as-is; the WHERE ... IS NULL makes them idempotent.
       op.execute(text("UPDATE conversation_metadata SET created_by_user_id='github:42229769' WHERE created_by_user_id IS NULL"))
       op.execute(text("UPDATE event_callback        SET user_id='github:42229769'            WHERE user_id IS NULL"))
       op.execute(text("UPDATE event_callback_result SET user_id='github:42229769'            WHERE user_id IS NULL"))
       op.execute(text("UPDATE pending_messages      SET user_id='github:42229769'            WHERE user_id IS NULL"))
   ```

   Also re-run `inspector = sa.inspect(bind)` between `add_user_id_col` calls if SQLite's inspector caches per-table column lists across the same connection (defensive — usually unnecessary, but cheap insurance).

2. **Image tag: `e3d9abf-patches-v5-fix1`.** Rationale:
   - `:patches-v5` was built but boot-broken; reusing it violates "Patch versioning is monotonic" guardrail ("Never reuse a tag").
   - `:patches-v4` is technically unallocated (T-B1 was skipped), but using it for the T-B2 fix conflates "T-B1's slot" with "T-B2's fix" semantically — the mapping `vN ↔ T-XN` becomes meaningless. Don't fill the gap that way.
   - `:patches-v5-fix1` is a true hotfix-of-v5 indicator. Future readers see "v5 had a fix, here it is". v4 stays unallocated forever as "T-B1 skipped, no image".
   - `:patches-v6` is reserved for T-E1 — do NOT consume it for this fix.

3. Re-tar `/tmp/oh-patches/v0/` → SCP to WSL → re-run `/tmp/oh-rebuild-v5-buildonly.sh` (or copy and tweak `NEW_TAG=e3d9abf-patches-v5-fix1`) → wait for the `REBUILD_V5_BUILD_DONE` marker (or equivalent in the script) → update `/home/claude/openhands-app.env` with `POCKETHANDS_IMAGE=pockethands-openhands:e3d9abf-patches-v5-fix1` → `systemctl --user restart openhands-app` → `sleep 15` → `systemctl --user is-active openhands-app` MUST return `active`.

4. **Post-boot verification (mandatory before flipping the box):**
   ```bash
   # On WSL as claude:
   docker exec openhands-app python -c "
   import sqlite3
   c = sqlite3.connect('/.openhands/openhands.db')
   row = c.execute('SELECT version_num FROM alembic_version').fetchone()
   print('alembic_version:', row[0])
   assert row[0] == '010', f'expected 010 got {row[0]}'
   for tbl, col in [('conversation_metadata','created_by_user_id'),
                    ('event_callback','user_id'),
                    ('event_callback_result','user_id'),
                    ('pending_messages','user_id')]:
       cols = [r[1] for r in c.execute(f'PRAGMA table_info({tbl})').fetchall()]
       assert col in cols, f'{tbl}.{col} missing'
       print(f'OK: {tbl}.{col} present')
   "

   # Smoke test the JWT path still works (joseph-lewis can read his own settings):
   JWT=$(cat /home/claude/joseph-lewis-jwt.txt)
   curl -s -o /dev/null -w 'HTTP=%{http_code}\n' -H "Authorization: Bearer $JWT" http://localhost:3000/api/v1/settings
   # expect HTTP=200
   ```

5. **Sentinel security review** on the full T-B2 diff (the 3 patched service files + the new model overlays + migration 010 + lifespan ordering, if touched). Run in `security` mode. If `Critical` findings → guardrail FAIL → revert to v3, append lesson, raise question. If clean → proceed.

6. Flip T-B2 `[ ]` → `[x]` in `.ralph/tracker.md`. Append RALPH_PROGRESS.md entry: `T-B2-STEP4-DONE: alembic_version=010, all 4 user_id cols present, joseph-lewis HTTP=200, image=:e3d9abf-patches-v5-fix1`. Commit `ralph(iter-NNN): T-B2 STEP 3+4 — idempotent migration + v5-fix1 deploy + re-audit SAFE`. Re-run T-A2 audit logic (just the verdict check, not the full re-write) and append `Verdict: SAFE (post-T-B2)` to `AUDIT_SQL_ISOLATION.md`.

## Reasoning (max 8 lines)

- **Root cause is well-diagnosed.** Lifespan calls `Base.metadata.create_all()` before `alembic upgrade head`; SQLAlchemy adds columns from the patched models, then alembic 010 tries to re-add them. This is a classic SQLAlchemy+alembic coexistence trap; idempotent migrations via inspector checks are the canonical fix (alembic FAQ + numerous SO posts).
- **The asker's diagnosis is correct in every detail** — DB column inspection, lifespan ordering claim, row-count=0 (so backfill is no-op today), failure trace all check out. Default guess is sound.
- **Tag choice 4(c) preserves the semantic mapping `vN ↔ TaskN`.** Reusing v5 or repurposing v4 both create rule violations or future confusion. The `-fix1` suffix is monotonic at the patch-version layer (v5 → v5-fix1 → v6).
- **Production is healthy** (HTTP=200, on v3) — no urgency, no risk of a long pause. Take the time to do this right.
- **Sentinel deferred to STEP 4 (per oracle Q-20260519T033644Z-iter10-hung.md design)** — that decision stands. The architectural approval is from Q-20260519T025516Z; this iter only fixes the build/deploy plumbing.
- **Human-answered (not oracle-answered) because the oracle invocation failed once for this question** (see runner.log "oracle returned non-zero. Question stays pending."). Human ack: the answer here is identical to what the oracle would have written; the agent's analysis was complete and the default guess was correct on first read.

## What the next iteration should do

1. Read this answer + the question.
2. Read `/tmp/oh-patches/v0/openhands/app_server/app_lifespan/alembic/versions/010_add_user_id_to_isolation_tables.py` to confirm the current broken state.
3. Apply the idempotent-pattern rewrite as shown above (NOT a partial fix — all 4 tables in one edit).
4. Re-tar `/tmp/oh-patches/v0/` and SCP to WSL.
5. Trigger the rebuild with `NEW_TAG=e3d9abf-patches-v5-fix1`. The rebuild script may need a copy-and-edit of `/tmp/oh-rebuild-v5-buildonly.sh` → `/tmp/oh-rebuild-v5-fix1.sh` to swap the tag.
6. Wait for build completion (poll the marker file or use the same async pattern that worked for STEP 2).
7. Deploy + verify (steps 3-4 above).
8. Run Sentinel security review on the full diff.
9. If everything passes: flip box, commit, exit `RALPH_ITER_OK`. If anything fails: revert env to `:patches-v3`, append guardrail lesson, raise question.

This is **one iter's worth of work** if you chunk it like STEP 2 did — kick off the build async, exit `RALPH_ITER_OK` with progress noted, then the next iter does the deploy. Or it can be **one big iter** with the now-1800s hang_timeout… wait, that doesn't apply to the running loop (config change won't take effect until next ralph_run.sh per the in-memory script issue). So **chunk it**: STEP 3a (patch + kick off rebuild), STEP 3b (deploy + verify), STEP 4 (Sentinel + box-flip).

## Open follow-ups

- Once T-B2 closes out clean, re-write `AUDIT_SQL_ISOLATION.md` with `Verdict: SAFE` and a "post-T-B2" annotation. This is what T-D-GATE will check for; it MUST see SAFE before T-D1 can run.
- The lifespan ordering bug (create_all before alembic) is upstream OpenHands behaviour, not introduced by us. Mention it in the journal/RALPH_PROGRESS.md as a "found this upstream gotcha" note. Not a separate task, just a future-proofing data point if anyone ever tries to add another column-adding migration.
- Continue T-B2 chunking with STEP {3a, 3b, 4} as needed; the existing oracle-Q-20260519T033644Z plan still governs.
