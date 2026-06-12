-- ============================================================================
-- PocketHands push.db additive migrations — applied by scripts/deploy-server.sh
-- ============================================================================
-- WHY: `Base.metadata.create_all()` (used by the push models at startup) CREATEs
-- missing TABLES but can NOT add columns to tables that already exist. When a
-- model gains a column on an existing table, you MUST add it here or the server
-- throws "no such column" at runtime.
--
-- RULES
--   * One statement per line (the deploy runner splits on newlines).
--   * Only ADDITIVE, idempotent-safe statements. SQLite `ADD COLUMN` cannot say
--     IF NOT EXISTS, so the runner swallows "duplicate column" errors — that
--     makes re-running this file safe.
--   * NEVER put DROP / destructive ALTER here. New TABLES are handled
--     automatically by create_all(); you only list COLUMN adds (and indexes).
--   * Keep entries in chronological order with a dated comment, as a migration
--     ledger. This file is the source of truth for hand-applied schema drift.
--
-- 2026-06-12 — v74 push-generation catch-up: external_transcripts gained git +
-- autopilot + sync metadata columns (from the newer ide_chats sync pipeline).
ALTER TABLE external_transcripts ADD COLUMN autopilot BOOLEAN NOT NULL DEFAULT 0;
ALTER TABLE external_transcripts ADD COLUMN repo_key VARCHAR(64);
ALTER TABLE external_transcripts ADD COLUMN repo_label VARCHAR(512);
ALTER TABLE external_transcripts ADD COLUMN git_provider VARCHAR(32);
ALTER TABLE external_transcripts ADD COLUMN branch VARCHAR(255);
ALTER TABLE external_transcripts ADD COLUMN synced BOOLEAN;
