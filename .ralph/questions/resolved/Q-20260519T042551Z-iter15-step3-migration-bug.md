---
iter: 15
task: "T-B2 STEP 3 — Verify + deploy `:e3d9abf-patches-v5` per oracle Q-20260519T033644Z-iter10-hung.md (poll log, update env, restart, alembic upgrade, smoke-test)"
asked_at: 2026-05-19T04:25:51Z
severity: blocking
---
# Question

The v5 image built fine and the smoke tests in the rebuild script passed, but on deploy (env → `:patches-v5` + systemd restart) the container exits at startup because the alembic 010 migration fails with `sqlite3.OperationalError: duplicate column name: created_by_user_id` on `ALTER TABLE conversation_metadata ADD COLUMN created_by_user_id VARCHAR`. Root cause: at app boot the lifespan calls SQLAlchemy `Base.metadata.create_all(...)` BEFORE alembic runs the pending migration; create_all reads the patched stored-model classes and adds all four user_id columns to the DB schema first, then alembic 010 tries to `op.add_column(...)` on tables that already have those columns. v3 has been re-deployed and is healthy (HTTP 200), but the box stays unchecked. Need oracle blessing on the migration-fix strategy and the replacement tag.

## Context

- Failure trace (journalctl --user -u openhands-app, the exact tail line):
  `sqlalchemy.exc.OperationalError: (sqlite3.OperationalError) duplicate column name: created_by_user_id`
  `[SQL: ALTER TABLE conversation_metadata ADD COLUMN created_by_user_id VARCHAR]`
  Container exits with status=3, systemd auto-restarts; service was stopped + reverted to `:patches-v3`.
- Live DB state (post-revert, alembic_version=`009`, on `/home/claude/.openhands/openhands.db`):
  - `conversation_metadata.created_by_user_id` (col 27) — present (this column is in upstream model app_conversation_models.py:95,252 — iter-012 journal already flagged this).
  - `event_callback.user_id` (col 7) — present (added by SQLAlchemy create_all on the v5 boot before alembic failed).
  - `event_callback_result.user_id` (col 7) — present (ditto).
  - `pending_messages.user_id` (col 5) — present (ditto).
  - All four target tables have `row_count: 0`, so the backfill UPDATE to `'github:42229769'` is a no-op anyway (joseph-lewis is the sole real user per AUDIT, hasn't created any conversation_metadata/event_callback rows yet).
- Migration file at fault: `/tmp/oh-patches/v0/openhands/app_server/app_lifespan/alembic/versions/010_add_user_id_to_isolation_tables.py:43-71` — 4 unconditional `op.add_column(...)` + `op.create_index(...)` pairs.
- Stored model overlays add the user_id field to each model (so SQLAlchemy create_all DOES create the column). E.g. `app_server/event_callback/sql_event_callback_service.py` overlay declares `user_id: Mapped[str | None] = mapped_column(String, index=True, nullable=True)` on the stored class.
- Lifespan ordering (upstream `openhands/app_server/app_lifespan/lifespan.py`): the first call inside the lifespan is `await Base.metadata.create_all(...)` (or equivalent SQLAlchemy schema bootstrap), and `alembic upgrade head` is called AFTER. This means any new column added to a model gets created by SQLAlchemy first; alembic must therefore use `IF NOT EXISTS` semantics or `inspector.has_column()` checks.
- Image build artifacts on WSL: `pockethands-openhands:e3d9abf-patches-v5` exists (sha256:097b98378743), built 14:04:03 AEST. Service currently running `:patches-v3` (sha256:9f731a2d4e6b). Backup of v5-attempt env at `/home/claude/openhands-app.env.v5-attempt`.
- Guardrail constraint (`.ralph/guardrails.md` §"Patch versioning is monotonic"): "Image tags go `v3` (current) → `v4` (T-B1) → `v5` (T-B2) → `v6` (T-E1) → `v7` (T-E2). Never reuse a tag. Never skip a number." — v4 was skipped because T-B1 was skipped (no image built); v5 was built today but is broken on deploy; v6 is reserved for T-E1.

## Options I considered

1. **Make migration 010 idempotent.** Wrap each `op.add_column` + `op.create_index` in an `inspector.has_column(...)` / `inspector.has_index(...)` check; keep the backfill `op.execute(text("UPDATE ... SET ... WHERE ... IS NULL"))` calls as-is (they're already idempotent). Rebuild as a new tag. Pros: minimal change to the migration; alembic_version still bumps to 010; future migrations chain from 010 cleanly. Cons: needs a new image tag (see option 4).

2. **Strip migration 010 to a no-op marker.** Replace upgrade()/downgrade() bodies with `pass`. SQLAlchemy create_all handles all schema, alembic just bumps version_num to 010. Pros: trivially correct; can't fail. Cons: future migrations that *modify* (rather than add) the user_id columns can't reference 009 as ancestor without thinking; but that's a non-issue if 010 is just a marker.

3. **Make migration 010 backfill-only (no schema DDL).** Drop the 4 `op.add_column`/`op.create_index` blocks entirely; keep only the `UPDATE conversation_metadata SET created_by_user_id='github:42229769' WHERE created_by_user_id IS NULL` and equivalents for the other 3 tables. Pros: still does something meaningful (the backfill), and bumps version_num to 010. Cons: today the row counts are all 0 so the backfill is a no-op anyway; but future deployments on a non-empty DB would benefit.

4. **Tagging strategy for the rebuild.** Three sub-options that the oracle should pick:
   - (a) Reuse `:patches-v5` (overwrite the broken image). Violates "Never reuse a tag" guardrail.
   - (b) Use `:patches-v4` (was reserved for T-B1 which was skipped, so v4 is still unallocated). Cleanest read of "Never skip a number" — fills the gap.
   - (c) Use `:patches-v5-fix1` (suffix variant). Preserves v5/v6/v7 numbering for the next features.

## My default guess (if forced)

Option **1 (idempotent migration)** combined with tag option **4(c) (`:patches-v5-fix1`)**. Rationale: the idempotent-add-column pattern is the standard alembic-on-SQLAlchemy-create-all coexistence fix (see e.g. alembic FAQ on `IF NOT EXISTS` for SQLite), it preserves the backfill semantics for any future non-empty DB, and the `-fix1` suffix sidesteps both the "never reuse" and "never skip" rules without burning v6 (which is still reserved for T-E1). Concretely:
- Patch `/tmp/oh-patches/v0/openhands/app_server/app_lifespan/alembic/versions/010_add_user_id_to_isolation_tables.py` upgrade() to:
  ```python
  bind = op.get_bind()
  inspector = sa.inspect(bind)
  if 'created_by_user_id' not in {c['name'] for c in inspector.get_columns('conversation_metadata')}:
      op.add_column('conversation_metadata', sa.Column('created_by_user_id', sa.String(), nullable=True))
      op.create_index(op.f('ix_conversation_metadata_created_by_user_id'), 'conversation_metadata', ['created_by_user_id'], unique=False)
  # ... same pattern for event_callback.user_id, event_callback_result.user_id, pending_messages.user_id
  # then the 4 UPDATE backfills (already idempotent via WHERE ... IS NULL)
  ```
- Re-tar `/tmp/oh-patches/v0/` → SCP → re-run `/tmp/oh-rebuild-v5-buildonly.sh` with `NEW_TAG=e3d9abf-patches-v5-fix1` → wait for `REBUILD_V5_BUILD_DONE` → env → `:patches-v5-fix1` → restart → confirm alembic_version=`010` post-boot → joseph-lewis JWT smoke test → flip box → Sentinel security review on full diff. Treat as a continuation of STEP 3 (no new STEP number; same task budget).

If the oracle disagrees on tagging, prefer 4(b) (`:patches-v4`) over 4(a) (reuse `:patches-v5`); the latter is the only one that breaks an existing guardrail.
