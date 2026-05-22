# Ralph Tracker — PocketHands Agent Provisioning Part 2

> Source PRD: `.ralph/prd.md` (POCKETHANDS_AGENT_PROVISIONING_PLAN_PART2.md)
> Order follows PRD §13.4 (deps respected). Each task's "Exit:" line is the REAL gate — Ralph greps that exact marker before flipping the box.
> The repo-wide `test`/`lint` commands in `config.json` are no-op by design. Per-task exit criteria from the PRD §11 is what actually gates each box.
> NEVER rewrite or split a task line. Only flip `- [ ]` → `- [x]`.

## Tasks

<!-- TASKS_START -->

### Phase 0 — Pre-flight gates (PRD §13.1)

- [x] T-AP2-PRE1 — Verify `RALPH-AP-COMPLETE` marker exists in `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md`. If missing, HALT and ask the user via oracle question. Exit: marker present (grep returns ≥1 line).
- [x] T-AP2-PRE2 — Verify T-D2 (empirical two-account isolation test from Part 1) is GREEN within 14 days. Exit: a recent green run logged in `docs/audits/T-D2-*.md`. If absent (sibling T-D2 was deferred per Part 1 SUMMARY §10), Ralph HALTS and raises oracle question with options: "skip TEST* and rely on unit tests" / "wait until user provides brother's GitHub handle" / "use a throwaway test account".
- [x] T-AP2-PRE3 — Read last shipped image tag (`pockethands-openhands:e3d9abf-patches-v16` per Part 1 SUMMARY §10) and record next tag as `:patches-v17` in `.ralph/state.json` under `IMAGE_TAG`. Exit: state.json has `IMAGE_TAG` key set to next version.

### Phase Y — Catalog YAML schema (PRD §5)

- [x] T-AP2-Y2 — Write JSON-schema validator for catalog YAMLs at `pockethands/mcp-catalog/catalog_schema.py` (or wherever Part 1's catalog lives — confirm via grep first). Uses pydantic, rejects unknown fields. Exit: 6 unit tests cover valid + each error path (missing category, unknown category, bad type, traversal-bait template, etc.); `pytest` GREEN for the new test file.
- [x] T-AP2-Y1 — Add `isolation:` block per PRD §5 schema to each existing catalog YAML: `sentinel.yaml`, `obsidian.yaml`, `mempalace.yaml`, `dbmcp.yaml`, `playwright.yaml`. Exit: each YAML validates against T-AP2-Y2's validator; `pytest tests/catalog/test_schema.py` (or equivalent path) GREEN for all 5 files.
- [x] T-AP2-Y3 — Create `catalog/marionette.yaml` (new file). category=C, image=`oh-mcp-marionette:latest`, port-pool 6100-6199, isolation block per PRD §5. Exit: YAML validates; loads without errors via the validator.

### Phase S — Schema migration (PRD §7)

- [x] T-AP2-S1 — Extend OpenHands' settings model (find AgentSettings via grep; likely `openhands/app_server/agent_settings.py`) with `mcp_opt_ins: list[str|dict]`, `mcp_resources: dict`, `mcp_opt_in_history: list[dict]`. Backward-compat: missing fields default to empty. Exit: `pytest tests/settings/` GREEN; a pre-Part-2 settings JSON fixture loads without crash.
- [x] T-AP2-S2 — Migration script `agent_provisioning/migrate_part2.py` per PRD §7.3. Detects pre-Part-2 settings (no `mcp_opt_ins`), back-fills from existing `mcp_config.servers`. Writes `MIGRATION_PART2_DONE` marker; idempotent. Exit: synthetic pre-Part-2 settings JSON → migration runs → file has all new fields; second run is no-op (unit test).
- [x] T-AP2-S3 [VERIFY] — Migrate joseph-lewis's vault on disk: rename `JoeDefault/` → `joseph-lewisDefault/`, add symlink `JoeDefault → joseph-lewisDefault`, update `mcp_resources.obsidian.vault_path`. Exit: on server, both dir names reachable; joseph's existing notes visible via Obsidian MCP using new path; audit logged to `docs/audits/T-AP2-S3-<date>.md`.
- [x] T-AP2-S4 [VERIFY] — Migrate joseph-lewis's MemPalace DB: `mv /existing/path/palace.db /data/mempalace/joseph-lewis/palace.db`; update `mcp_resources.mempalace.palace_path`; update bridge's per-user routing config. Exit: `mempalace_search` from joseph's session returns same drawer count as before migration; audit logged.
- [ ] T-AP2-S5 [VERIFY] — Migrate joseph-lewis's Sentinel projects: rename to `joseph-lewis/<original-name>` for all existing projects. SQL migration script with rollback. Exit: `sentinel_list_runs({projectIdOrName: "joseph-lewis/OpenHandApp"})` returns prior runs; audit logged.

### Phase MAR — Marionette infrastructure (PRD §9) — parallel-safe with phases Y/S

- [x] T-AP2-MAR1 — Build `oh-mcp-marionette` Docker image (Dockerfile at `pockethands/mcp-catalog/builds/marionette/Dockerfile` + entrypoint). Pinned `@marionette/mcp` version via lockfile. Exit: image builds locally; `docker run --rm oh-mcp-marionette:dev` shows MCP server starts and registers tools.
- [x] T-AP2-MAR2 — Windows-bridge agent at `windows_bridge/` (Python FastAPI, ~200 LOC). Endpoints: `POST /avd/clone`, `POST /emulator/start`, `POST /emulator/stop`, `POST /emulator/snapshot`, `GET /emulator/status`. Bearer-token auth from env. Exit: pytest with mocked subprocess for adb/avdmanager passes; smoke `curl` test in README.
- [x] T-AP2-MAR3 [VERIFY] — Windows-host setup script `windows_bridge/setup_emulator_host.ps1` per PRD §9.2. Installs SDK, accepts licenses, creates template AVD `AVD_TEMPLATE_Pixel6API34`, pre-boots it. Exit: run on Windows host (via SSH MVRAdmin@100.74.102.102 → powershell.exe), `emulator -list-avds` shows the template; can boot manually. Audit logged.

### Phase RC — Reconciler extensions (PRD §8)

- [x] T-AP2-RC1 — Extend Part 1 reconciler (`pockethands/.pockethands-patches/v0/openhands/server/mcp_catalog/reconciler.py` per repo layout) to read `mcp_opt_ins` from each user's settings file and build per-user desired-state list. No actions yet — just structured logging. Exit: log file shows desired-state list correctly for 2 synthetic users in a unit test.
- [x] T-AP2-RC2 — Extend `mcp_opt_ins` array elements to be objects (not just strings): `{"name": "sentinel", "status": "active"|"provisioning"|"provisioning_failed"|"archiving"}`. Backward-compat for existing string-only entries. Status surfaced to UI later. Exit: unit test handles both forms; migration runs cleanly on synthetic fixtures.
- [x] T-AP2-RC3a — Reconciler create/archive/delete actions for category A (Obsidian, MemPalace, Sentinel). Provision per-user vault dir / palace dir / sentinel prefix. Exit: integration test using ephemeral fake-Docker shim asserts correct calls in correct order for 2 synthetic opt-in users.
- [x] T-AP2-RC3a-bridge — Per-user MemPalace HTTP bridge (PRD §4.2 lines 140-148). Standalone FastAPI shim (NEW `mempalace_bridge/` dir at repo root, mirroring `windows_bridge/` layout — NOT inside `.pockethands-patches/v0/openhands/` per "NEVER edit backend Python files on the Mac" guardrail). Reads `X-User-Id` header, lazily spawns `python -m mempalace.mcp_server --palace /data/mempalace/<user_safe_id>/palace.db` per user, keeps subprocess warm 5 min idle, reaper sweeps every 60s, tracks PIDs in `/data/mempalace/.sessions.json`. Per-user `asyncio.Lock` serializes same-user calls. `_is_safe_user_id` validator reused from `windows_bridge/main.py` (T-AP-E5 lesson). Exit: pytest with mocked subprocess covers (a) first-call spawn, (b) warm-call routing, (c) 5-min idle reap, (d) PID-file recovery on restart, (e) header-missing → 401 explicit refusal, (f) adversarial `user_safe_id` inputs (`.`, `..`, `/`, `\`, empty, len>32) all 400; smoke `curl -H "X-User-Id: joseph-lewis"` recipe in README returns a real `mempalace_status` reply.
- [x] T-AP2-RC3a-bridge-openapi — mcpo-compatible OpenAPI-per-tool routes on `mempalace_bridge/main.py` (PRD §4.2 lines 140-148, wire-shape gap identified iter-22 — oracle authorization Q-20260521T154500Z). Hardcode the live MemPalace tool surface (canonical list confirmed via `curl http://127.0.0.1:8765/openapi.json` against the running `oh-mcp-mempalace` container at iter-23 start = 30 tools): mempalace_status, mempalace_search, mempalace_sync, mempalace_list_wings, mempalace_list_rooms, mempalace_list_drawers, mempalace_get_drawer, mempalace_add_drawer, mempalace_update_drawer, mempalace_delete_drawer, mempalace_check_duplicate, mempalace_create_tunnel, mempalace_delete_tunnel, mempalace_find_tunnels, mempalace_follow_tunnels, mempalace_list_tunnels, mempalace_diary_read, mempalace_diary_write, mempalace_get_taxonomy, mempalace_get_aaak_spec, mempalace_graph_stats, mempalace_hook_settings, mempalace_kg_add, mempalace_kg_invalidate, mempalace_kg_query, mempalace_kg_stats, mempalace_kg_timeline, mempalace_memories_filed_away, mempalace_reconnect, mempalace_traverse. Each route accepts `POST /<tool_name>` with the tool's arguments object as the JSON body and `X-User-Id` header (same auth model as `/mcp`); internally constructs `{"jsonrpc":"2.0","method":"tools/call","params":{"name":<tool_name>,"arguments":<body>}}` and forwards through the existing `SessionManager.call()` path. Returns mcpo's response shape exactly (live container confirmed at iter-23 start: extract `result.content[0].text` and JSON-parse → return that object directly). PRESERVE the existing `/health`, `/sessions`, `/mcp` endpoints (add-only, no breaking changes). Implement via a `make_handler(tool_name)` factory so all 30 routes share one ~10-line body (DRY). Reuse the per-user `asyncio.Lock` from `/mcp` — DO NOT introduce a parallel lock. Reuse `_is_safe_user_id` validator. Exit: pytest extends `mempalace_bridge/tests/test_main.py` with (a) parametrized test that every route exists and returns 200 with valid body via mocked subprocess, (b) `X-User-Id` missing → 401 on each route, (c) adversarial user_safe_id (`.`, `..`, `/`, `\`, empty, len>32) → 400 on each route, (d) two-user routing test asserts `POST /mempalace_status` from `joseph-lewis` and `brother` routes to two different palace.db files, (e) mcpo wrapper-shape parity test queues a real MCP-formatted response (`result.content[0].text` = JSON string) and asserts the handler returns the parsed object directly, (f) `GET /openapi.json` returns a 3.1.0 doc enumerating all routes; smoke recipe in README: `curl -H "X-User-Id: joseph-lewis" -X POST http://127.0.0.1:8765/mempalace_status -d '{}'` returns a real status reply. Sentinel review GREEN before checking the box.
- [x] T-AP2-RC3b — Reconciler actions for category B (DBMCP). Per-user-per-project container provisioning. Exit: integration test with fake creds + fake Docker; asserts container spawned with `--env-file` pointing to per-user secrets path.
- [x] T-AP2-RC3c — Reconciler actions for category C (Playwright + Marionette). Per-user container provisioning, dynamic port allocation. Exit: integration test asserts unique ports per user; concurrent provision of 2 users yields 2 different ports.
- [x] T-AP2-RC3d — Reconciler actions for category D (stateless). Pass-through: ensure shared container exists, no per-user logic. Exit: integration test asserts no per-user resources created for a category-D entry.
- [x] T-AP2-RC4 — Property-based test for idempotency: run `reconcile()` N=100 times in random order; assert state identical at each fixed-point. Use `hypothesis` (add to dev deps). Exit: test GREEN; CI config updated to run it on every reconciler-touching PR.
- [x] T-AP2-RC5 — Port-registry file `/data/openhands/mcp-ports.json` with flock-based concurrent-safe allocation. Recovery on boot: scan running containers, rebuild from reality. Exit: simulated crash mid-allocation doesn't lose ports (unit test); double-allocation test asserts collision-free under concurrency.

### Phase MAR (cont.) — lifecycle + capacity

- [x] T-AP2-MAR4 — Hibernation loop in reconciler: idle detection (last-MCP-call timestamp per container), snapshot+stop after 10 min, wake-on-call via reverse proxy. Exit: integration test with fake clock advances time, asserts hibernation; second call wakes and serves.
- [x] T-AP2-MAR5 — Capacity enforcement: reconciler refuses Marionette opt-in past 3 concurrent emulators. UI shows queue position. Auto-grant when slot opens (per PRD §13.3 default). Exit: synthetic 4-user opt-in scenario; 4th sees `queued` status; freeing a slot promotes to `active`.

### Phase API — HTTP endpoints (PRD §6.3)

- [x] T-AP2-API1 — `POST /api/users/me/mcp_opt_ins/{name}` — toggle ON, per-user lock, settings mutation, reconciler enqueue. Exit: unit test toggles, asserts settings file mutated and reconciler queue contains item.
- [x] T-AP2-API2 — `DELETE /api/users/me/mcp_opt_ins/{name}` — toggle OFF, archive flow per PRD §6.5. Exit: unit test toggles off, asserts archive scheduled with correct strategy from catalog.
- [x] T-AP2-API3 — `POST /api/users/me/mcp_opt_ins/dbmcp/projects` — add a DBMCP project (multi-step form). Validates creds by test-connecting from a transient container BEFORE persisting secrets. Exit: happy-path + bad-password unit tests; secrets file mode 0600 asserted.
- [x] T-AP2-API4 — `DELETE /api/users/me/mcp_opt_ins/dbmcp/projects/{name}` — remove a single DBMCP project (immediate, no archive). Exit: unit test removes project, asserts container stopped and secrets file deleted.
- [x] T-AP2-API5 — `POST /api/users/me/mcp_opt_ins/{name}/restore` — undo opt-out within 7-day window. Restores archived resources. Exit: unit test archives then restores; resulting state identical to pre-archive.
- [x] T-AP2-API6 — `GET /api/admin/mcp_state.json` — admin read-only view of per-MCP user counts + disk usage. Gated on `is_admin` (joseph-lewis only initially). Exit: returns correct counts for synthetic 3-user fixture; non-admin gets 403.

### Phase FL — Flutter UI (PRD §6.2 / §6.4 / §6.5)

- [x] T-AP2-FL1 — `pockethands/lib/features/settings/global_mcps_screen.dart` — toggle screen. Reads `GET /api/users/me/mcp_opt_ins`, displays one row per catalog entry per the PRD §6.2 mockup. Exit: screen renders with 6 mock catalog entries (the 5 from Part 1 + marionette); toggling fires correct API; widget test GREEN.
- [x] T-AP2-FL2 — `pockethands/lib/features/settings/dbmcp_projects_screen.dart` — sub-screen for DBMCP project list + add/remove form (PRD §6.4). Exit: form validates inputs; submits to API; widget test shows error on bad creds.
- [x] T-AP2-FL3 — `pockethands/lib/features/settings/mcp_admin_screen.dart` — admin-only view per PRD §6.6. Hidden for non-admin. Exit: widget test asserts shown for `is_admin=true`, hidden for `is_admin=false`.
- [x] T-AP2-FL4 — Confirmation dialogs with per-MCP wording from PRD §6.5 (vault → archive 7 days; DB → immediate). Exit: widget test asserts dialog text matches the table for each of 6 MCPs.
- [x] T-AP2-FL5 — Status indicators on toggles: green=active, orange=provisioning, red=failed, gray=off. Realtime via existing OpenHands websocket events (event type `mcp.opt_in.status_change`). Exit: integration test using stub server transitions states correctly across all 4 states.
- [x] T-AP2-FL6 — First-sign-in banner widget per PRD §6.1. Dismissable, persists dismissal in `shared_preferences`. Auto-hides after 3 days OR first MCP opt-in. Exit: widget test dismisses + reloads, asserts banner stays gone; 3-day decay also tested with mocked clock.

### Phase TEST — Empirical multi-user tests (PRD §13)

- [x] T-AP2-DEPLOY-PRETEST — Build the Part 2 image `:patches-v17` (the `IMAGE_TAG` recorded by T-AP2-PRE3) from the `.pockethands-patches/v0/` overlay and deploy it to the live server, so Phase TEST has deployed Part 2 server-side code to test against. Build + deploy happen on WSL (apply overlay onto the server's openhands tree → `docker build` → restart container), NEVER by editing backend Python on the Mac. Exit [VERIFY]: live server runs `:patches-v17`; `curl -sI https://oh.jeltechsolutions.com/api/users/me/mcp_opt_ins` returns `content-type: application/json` (Part 2 route registered, no longer falling through to the SPA `index.html`); container boots healthy; audit logged to `docs/audits/T-AP2-DEPLOY-PRETEST-<date>.md`; `state.json` `IMAGE_TAG_PREVIOUS` updated to `:patches-v17`.
- [x] T-AP2-TEST1 [VERIFY] — Two-user opt-in Obsidian isolation test. joseph + test-account both opt into Obsidian; assert disjoint vault contents (cross-vault read returns 404). Exit: scripted test on live server returns GREEN; report archived to `docs/audits/T-AP2-TEST1-<date>.md`.
- [x] T-AP2-TEST2 [VERIFY] — Two-user concurrent Playwright opt-in. Both opt-in, both launch browser, both navigate to different URLs, assert no cross-contamination (different cookies, different DOM). Exit: GREEN report at `docs/audits/T-AP2-TEST2-<date>.md`.
- [x] T-AP2-TEST3 [VERIFY] — Two-user concurrent Marionette opt-in. Both opt-in, both run `takeScreenshot`, assert different emulators answer (different device IDs in screenshot metadata or pixel-diff). Exit: GREEN report at `docs/audits/T-AP2-TEST3-<date>.md`.
- [x] T-AP2-TEST4 [VERIFY] — Brother default-OFF test. Fresh GitHub account signs in → assert `mcp_opt_ins == []`, no containers spawned for him, no vault/palace/sentinel-project on disk for his user_safe_id. Exit: GREEN report at `docs/audits/T-AP2-TEST4-<date>.md`.
- [ ] T-AP2-TEST5 — Restore-within-7-days unit test (no [VERIFY] — can run locally with accelerated clock). Opt out → advance fake clock 3 days → restore → assert resources reinstated. Exit: integration test GREEN.

### Phase FINAL — Wrap up

- [ ] T-AP2-FINAL [VERIFY] — Update `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md` with final Part-2 summary, mark `RALPH-AP-PART2-COMPLETE`. Build + deploy `:patches-v<IMAGE_TAG>` (from PRE3), run all smoke tests on live server. Write `.ralph/SUMMARY.md` per Part 1's pattern. Exit: marker present; image built+pushed+deployed; smoke tests GREEN; SUMMARY.md exists.

<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite smoke test on the deployed image.
2. Commit a "ralph: agent-provisioning-part2 complete" message.
3. Write a summary to `.ralph/SUMMARY.md` mirroring Part 1's format.
4. Exit cleanly. Driver sees zero unchecked tasks and stops spawning iters.
