# ### Needs server redeploy — backfill default `mcp_opt_ins` for None users (T21)

**Status:** NOTE ONLY — written by Ralph iter-037 (T21). Client work for T21 is
done (the opt-out screen is now reachable from Knowledge Store Health and from a
plainly-labelled "Agents & integrations" entry in Project defaults). This file
flags the *server-side* half for the human / next deploy session. **Do NOT block
the client loop on this.**

## The bug

Existing users created before the Part-2 settings work have
`agent_settings.mcp_opt_ins == None` (never set). The client renders every
integration (Sentinel / Obsidian / MemPalace / DBMCP / Playwright / Marionette)
as **OFF** for these users, even though the product intent is that the curated
defaults (`default_opt_in_names()`) are opted-in out of the box. So a user opens
the new opt-out screen and sees everything dark, which is wrong.

`migrate_part2.py` already handles the case where a user HAS
`mcp_config.servers` (it reverse-maps them into `mcp_opt_ins`). It does **not**
seed the curated defaults for a user who simply never had any servers — those
users stay `None`/`[]` and read as all-off.

## The fix (idempotent backfill)

A one-shot, idempotent backfill that runs on first boot of the next image,
ALONGSIDE the existing Part-2 migration (same marker-guard discipline):

- For each per-user settings JSON in the settings dir **(strictly that one
  user's own file — never cross-user; AGENTS.md §3 per-user isolation is
  non-negotiable)**:
  - If `agent_settings.mcp_opt_ins` is `None` (the field was never set):
    seed it from `default_opt_in_names()` (the curated catalog defaults).
  - If it is already a list (`[]` included — an explicit opt-out of
    everything), **leave it untouched** — `[]` is a deliberate user choice,
    not an un-migrated null.
  - Append a matching `mcp_opt_in_history` entry per seeded name so the audit
    trail is consistent with the normal opt-in path.
- Write a `MIGRATION_OPTIN_BACKFILL_DONE` marker so re-runs short-circuit.
- Per-user log line: `user=<id> seeded=<names>` (or `skipped (already set)`).

Key distinction the implementation MUST get right: **`None` (never set) → seed
defaults; `[]` (explicitly empty) → do nothing.** Conflating them would silently
re-enable integrations a user deliberately turned all off.

## Where it lands

- New module beside `migrate_part2.py`, e.g.
  `.pockethands-patches/v0/openhands/agent_provisioning/backfill_optin_defaults.py`,
  reusing `normalize_agent_settings` + `default_opt_in_names()` so the shape
  stays in lockstep with the catalog.
- Wired into the same first-boot migration entrypoint that runs
  `migrate_part2`, after it (so any server-derived opt-ins are present before
  the None→defaults seed decides whether to act).

## Verify after deploy

1. Pick a user whose settings JSON has no `mcp_opt_ins` key. Boot the new
   image. Confirm the file now has `mcp_opt_ins == default_opt_in_names()` and a
   matching `mcp_opt_in_history`.
2. Pick a user with `mcp_opt_ins == []`. Confirm it is **unchanged** after boot.
3. Re-run the migration entrypoint (or restart): confirm the marker
   short-circuits and nothing is re-seeded.
4. In the app: such a user now sees the curated integrations as ON in the
   opt-out screen reached from Knowledge Store Health / Project defaults.
