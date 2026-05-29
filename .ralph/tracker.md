# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] FIRST_TASK: Decompose the PRD into real, independently-verifiable tasks. (DONE iter-001 — see T1–T22 below; build order follows PRD §10.1, tests follow §10.2.)

### Phase 1 — §4 Add-MCP redesign (transport-first, block non-portable)
- [x] T1 (§4.2): Implement the shared pure function `classifyMcpEntry(entry) -> {transport, portable, reason}` on the Flutter/Dart side. Encode the §4.2 rules (stdio host-path / localhost / known-local launcher = non-portable; url-remote + self-contained uvx-style stdio = portable; unsure stdio = non-portable). Unit test the truth table: remote ok, stdio-local blocked, uvx-package allowed, localhost blocked, Windows path blocked.
- [x] T2 (§4.1 Mode C): Implement the Paste-JSON parser that accepts BOTH the Cursor/Claude `{"mcpServers":{...}}` shape AND the OpenHands native `{"sse_servers":[],"shttp_servers":[],"stdio_servers":[]}` shape, normalising each into entries for `classifyMcpEntry`. Unit test: both shapes parse; malformed JSON is rejected gracefully (no crash).
- [x] T3 (§4.2/§4.4): Mirror `classifyMcpEntry` server-side in Python (extend `agent_config_import.core._is_non_portable_mcp`) and add validate-on-add that returns 422 + reason for blocked entries (never trust the client). Backend test covering the §4.2 truth table + the 422 path.
- [x] T4 (§4.1): Redesign `_McpEditorPage` in `mcp_global_screen.dart` with a transport picker — Mode A Remote (URL) default, Mode B Command (stdio) behind an Advanced expander, Mode C Paste JSON. Widget test: switching transport switches the visible field set.
- [x] T5 (§4.3/§4.4): Persist a Mode-A remote entry as `{"url":..., "headers":{...}}` into `agent_settings.mcp_config.servers` via the validated add path (whole-list re-POST, no migration). Backend round-trip test: adding a remote keeps sibling `servers` keys intact (extend `test_agent_settings_part2.py`).
- [x] T6 (§4.2): Non-portable block dialog in Flutter showing the §4.2 copy + a "Request this MCP" CTA that pre-fills from the rejected entry. Widget test: blocked entry renders the dialog with the CTA.

### Phase 2 — §7.2 phone-side paste/upload import
- [x] T7 (§7.2): Phone-side "Paste MCP JSON" import flow reusing the T2 parser, with a per-entry preview (✅ portable will-import / ⛔ blocked + reason). Portable entries POST to the T3 validated add path. Widget test: mixed list renders both states.
- [x] T8 (§7.2): Phone-side paste/upload of rules → create user microagents via `PUT /api/v1/user-skills/{name}` (dedup by filename, never overwrite). Backend/integration test: paste creates a microagent, duplicate is skipped.
- [x] T9 (§7.4): Import results summary UI rendering the `ImportResult` counts (synced rules/skills/mcp, skipped duplicate, skipped non-portable, warnings). Widget test: counts render.

### Phase 3 — §6 Request-an-MCP
- [x] T10 (§6.2): Add the `mcp_requests` store/model matching the billing/sentinel_sync storage pattern under `.pockethands-patches/v0/openhands/server/` (columns per §6.2 table). Unit test: insert + select round-trip.
- [x] T11 (§6.2): `POST /api/users/me/mcp_requests` — authenticated submit, rate-limited (≤10/day/user), validates + inserts a `new` row scoped to the caller. Backend test: insert + rate-limit rejection.
- [x] T12 (§6.2/§8): `GET /api/admin/mcp_requests` — admin-gated (reuse `OH_ADMIN_USER_SAFE_IDS`) list with status filter + redaction of Bearer/api_key/token-looking values in `raw_entry_json`. Backend test: 401 anon, 403 non-admin, 200 admin, secret redacted.
- [x] T13 (§6.2): `PATCH /api/admin/mcp_requests/{id}` — admin sets `status` + `admin_note` (+ `reviewed_at`). Backend test: admin patch updates row; non-admin 403.
- [x] T14 (§6.1): Flutter "Request a global MCP" form reachable from the T6 block dialog (pre-filled) and a button on `global_mcps_screen.dart`. Widget test: form submits required fields.

### Phase 4 — §5 default-ON + bundled rules
- [x] T15 (§5.3): Create one bundled rule per default MCP at `pockethands/mcp-catalog/rules/<name>.md` (sentinel, obsidian, mempalace, playwright, marionette) and add the optional `bundled_rules:` field to each catalog `<name>.yml`. Test: each default MCP's YAML resolves a readable rule file.
- [x] T16 (§5.2, default §5.1a lazy-provision): Server-side default opt-in seeding on first settings-file creation, driven by `OH_DEFAULT_MCP_OPT_INS=sentinel,obsidian,mempalace,playwright,marionette` (dbmcp ABSENT) routed through the existing `_do_opt_in` path. Backend test: first sign-in seeds the five (not dbmcp); idempotent on re-sign-in; never duplicates.
- [x] T17 (§5.3.1): Bidirectional bundled-rule lifecycle inside `_do_opt_in`/`_do_opt_out`/`_do_restore` (`mcp_opt_ins/router.py`): opt-IN attaches `mcp-<name>-<stem>.md`, opt-OUT surgically detaches ONLY this MCP's recorded files, restore re-attaches, double-toggle is a no-op, attached filenames tracked on the opt-in entry, attach/detach failure never fails the opt-in/opt-out. Backend test per §10.2 lifecycle (incl. user-edited rule survives re-attach, removed on detach).
- [x] T18 (§5.4): `global_mcps_screen.dart` UI — new users see the five ON and dbmcp OFF, each row gets an "Includes usage rules" affordance, header copy changes from "Default to OFF" to "on by default — turn off any you don't need". Widget test: affordance renders; dbmcp row defaults OFF.

### Phase 5 — §7.3 repo-import tightening + isolation
- [ ] T19 (§7.3): Tighten `agent_config_import/core.py` MCP import from warn-and-import to BLOCK (skip + report non-portable via T3 classify). Backend test: dedup-never-overwrite preserved; non-portable entries skipped + reported (not imported).
- [ ] T20 (§7.5): Factor the shared importer contract — `parse_mcp_json(text|dict)`, `classify(entry)`, `import_into_user_namespace(...)` returning `ImportResult` — so paste (§7.2) and repo (§7.3) share one path; `import_agent_config_from_repo` becomes a thin caller. Backend test: both callers produce the same `ImportResult` shape.
- [ ] T21 (§7.3): Flutter "Sync from repo" button on the import screen letting the user pick a connected repo, calling `POST /api/v1/admin/agent-config/sync`. Widget test: button triggers sync + renders the T9 summary.
- [ ] T22 (§8): Two-user isolation regression test mirroring `test_background_reconciler_two_users.py`: two users each import + opt into all six MCPs + add a self-hosted remote; assert neither user's settings/microagents/mcp_request rows ever contain the other's data.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
