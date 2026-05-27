# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->

### Phase 1 — Catalog UI privacy
- [x] T-MP-1 — Rewrite `pockethands/mcp-catalog/dbmcp.yml` `description:` to `"SQL Server bridge — connect your own SQL Server databases."`; remove MVR/Hub2One/MVRAssist references.
- [x] T-MP-2 — Audit every other catalog YAML + `builds/**/Dockerfile` for `alerc8|MVR|Hub2One|MVRAssist|joseph-lewis|BIGSMS`; replace with generic equivalents.
- [x] T-MP-3 — Add regression test `tests/mcp_catalog/test_no_private_names.py` that fails if any catalog YAML `description:` contains a deny-list substring.
- [x] T-MP-4 — Add `_strip_admin_fields(entry, *, is_admin)` + pure `_status_label(raw_status, disabled)` to `.pockethands-patches/.../mcp_catalog/router.py`; unit-test the docker-string cases.
- [x] T-MP-5 — Wire `_strip_admin_fields` into `GET /api/v1/admin/mcp-catalog`; detect admin via `OPENHANDS_ADMIN_LOGINS`; regression test non-admin sees `status_label`.
- [x] T-MP-6 — Add `String? statusLabel` to `McpCatalogEntry` (`mcp_catalog_service.dart`); parser prefers server `status_label`, derives client-side as back-compat fallback.
- [x] T-MP-7 — Update `_EntryTile` (`mcp_catalog_screen.dart`): drop port from subtitle, replace raw status with `statusLabel` Material 3 Chip, drop last-health line; keep name + description.
- [x] T-MP-8 — Widget test `test/mcp_catalog_screen_privacy_test.dart`: stub entry `status='Up 4 hours (healthy)'`, `port=8901`; assert row shows `Active`, not `Up 4 hours` or `8901`.
- [x] T-MP-9 — UX audit (NAV_OVERHAUL §3.UX) on `mcp_catalog_screen.dart` + `mcp_catalog_entry_detail_screen.dart`; fix cheap items inline, file expensive ones to `docs/follow_ups.md`.

### Phase 1.5 — Catalog YAML isolation hardening
- [x] T-MP-9a — Run `pytest tests/mcp_catalog/test_catalog_files.py`; confirm all 6 YAMLs validate clean under cat-C; if validator is over-strict about old cat-A shape, fix the validator.
- [x] T-MP-9b — Document the `isolation:` block in `pockethands/mcp-catalog/SCHEMA.md` (4 categories, `per_user_resource.type` enum, `port_allocation`, `cleanup_on_optout.strategy`, cat-C-by-default policy).
- [x] T-MP-9c — Mark `per_user_category_a_actions.py` + `per_user_category_b_actions.py` deprecated (top-of-file docstring); add `@pytest.mark.deprecated` to their tests, keep them passing.
- [x] T-MP-9d — Rewrite `tests/mcp_catalog/test_marionette_capacity.py` to assert NO software cap (field removed) instead of `max_concurrent_users: 3`; document Windows-host-RAM bound.
- [x] T-MP-9e — Add regression test `tests/mcp_catalog/test_all_mcps_are_category_c.py` asserting `isolation.category == 'C'` for all 6 YAMLs.

### Phase 2 — Submit New MCP form
- [x] T-MP-10 — Replace `submit_new_screen.dart` body with a real `Form` (name/desc/image/port/category fields) backed by `CommunityMcpFormData`; StatefulWidget state mgmt.
- [x] T-MP-11 — Add per-field validators: name regex `^[a-z][a-z0-9-]{1,30}$`, desc ≤200 chars, image regex OR `built-locally`, port int 1024–65535, category A/B/C/D dropdown with help text.
- [x] T-MP-12 — Live YAML preview: run `YamlFormBuilder.build(_formData)` on change and re-render the `YamlPreview` widget below the form.
- [x] T-MP-13 — Add Submit button (SafeArea-wrapped), disabled while invalid/in-flight; on press call `mcpCommunityServiceProvider.create(...)`.
- [x] T-MP-14 — Error handling for 401/403/409/422/429/5xx per the service contract (SnackBars + inline name error on 409).
- [x] T-MP-15 — On 201 success: clear form, show SnackBar with "View" action that `pushNamed(MySubmissionsScreen.routeName)`.
- [x] T-MP-16 — Add "+ Request a new MCP" FAB to `MySubmissionsScreen` that `pushNamed(SubmitNewScreen.routeName)` (de-orphans the route, resolves W-class finding).
- [x] T-MP-17 — Widget tests `test/mcp_submit_new_form_test.dart` (validation, create() once, 409 inline, 201 clears) + `test/mcp_submit_new_reachability_test.dart` (FAB pushes, canPop).
- [x] T-MP-18 — UX audit (§3.UX) on `submit_new_screen.dart` + `my_submissions_screen.dart` + `mcp_community_screen.dart`.

### Phase 3 — Marionette deploy
- [x] T-MP-19 — Run `pytest tests/mcp_catalog/test_catalog_files.py -k marionette`; confirm `marionette.yml` validates clean (fix YAML, not schema, if needed).
- [x] T-MP-20 — Verify `pockethands/mcp-catalog/builds/marionette/Dockerfile` builds (dry-run only on Mac); note pub.dev/lock drift in `docs/follow_ups.md` without bumping versions.
- [x] T-MP-21 — Write `docs/MARIONETTE_DEPLOY_RUNBOOK.md` (≤80 lines, 7 sections: deploy overview, Windows prereqs, AVD template build, bridge-as-service, WSL env, smoke test, opt-in flow).
- [x] T-MP-22 — Optional WSL Marionette build smoke (only if no password prompt); capture log to `docs/test-reports/2026-05-27-marionette-build-log.txt`; else skip + FOLLOW-UP.
- [x] T-MP-23 — Verify Flutter catalog screen renders Marionette as an opt-in-able row (screenshot if emulator available, else screenshot-DEFERRED).
- [x] T-MP-24 — UX audit (§3.UX) on the Marionette catalog row.

### Phase 4 — Per-user reconciler wiring
- [x] T-MP-25 — Create `.pockethands-patches/.../mcp_catalog/background_reconciler.py` exporting `async reconciler_tick(...)` (drain queue → build_desired_state → apply actions → ReconcilerTickReport, wrapped in try/except); unit-test happy path.
- [x] T-MP-26 — Add `start_background_reconciler(app)` (startup hook spawns `while True: tick; sleep(60)`) + `stop_background_reconciler(app)` (shutdown cancels task).
- [x] T-MP-27 — Wire `start_background_reconciler(app)` into `.pockethands-patches/.../app_server/app.py` behind env kill-switch `OH_PER_USER_RECONCILER_ENABLED` (default `0`).
- [x] T-MP-28 — pytest-asyncio test: reconciler ticks 3× in <1s with empty queue + empty settings dir, no error.
- [x] T-MP-29 — Extend `per_user_category_c_actions.py` to handle sentinel/obsidian/mempalace/dbmcp (`_create_*`/`_remove_*` helpers: port alloc, host paths, `docker run -d`, env, cleanup-on-optout).
- [x] T-MP-30 — Add `HttpWindowsBridgeCaller` implementing `WindowsBridgeCaller` (clone/delete/start/snapshot AVD; reads `WINDOWS_BRIDGE_URL`/`WINDOWS_BRIDGE_TOKEN`).
- [x] T-MP-31 — N/A under cat-C (Sentinel is now per-user-container; HttpSentinelCaller cat-A wiring removed per PRD).
- [x] T-MP-32 — Tests: WindowsBridge caller via httpx_mock/respx; per-MCP cat-C action tests extend the `DockerRunner` stub pattern for sentinel/obsidian/mempalace/dbmcp.
- [x] T-MP-33 — Integration test `test_background_reconciler_two_users.py`: 2-user opt-in (A: mempalace+sentinel, B: obsidian+playwright); assert per-user containers + volumes present + idempotent.
- [x] T-MP-34 — Integration test for opt-OUT: user B un-opts Obsidian (archive_then_delete) + Playwright (hard_delete_immediate); assert removal.
- [x] T-MP-35 — Integration test asserting cat-C action module is invoked for ALL 6 MCPs and each per-MCP helper is exercised at least once.
- [x] T-MP-36 — Audit `apply_category_b_actions._container_name` `_`-separator fix is in production; add regression test.
- [x] T-MP-37 — Audit per-user secrets path perms: `${secrets_root}/${user_safe_id}/dbmcp/${project_safe_id}.env` is 0600, dir is 0700; add a test asserting perms after create.
- [x] T-MP-38 — Add admin-only `GET /api/v1/admin/reconciler/status` returning last 10 tick reports (in-memory ring buffer).
- [x] T-MP-39 — Add metrics: `per_user_resources_provisioned_total{category}`, `reconciler_tick_errors_total`, `reconciler_tick_duration_seconds` (Prometheus if present, else structured JSON).

### Phase 5 — UX audit + release notes
- [x] T-MP-40 — Apply NAV_OVERHAUL §3.UX checklist to every Phase 1–3 screen not audited inline; save notes to `docs/test-reports/2026-05-27-mcp-privacy-ui-audit.md`.
- [x] T-MP-41 — Append `## 2026-05-27 — MCP privacy + isolation + Marionette` section to `docs/CHANGELOG.md`.
- [x] T-MP-42 — Final pass on `docs/follow_ups.md`: every deferred/expensive item from this PRD has a triaged `[high]`/`[medium]`/`[low]` row.
- [x] T-MP-43 — Smoke summary doc `docs/test-reports/2026-05-27-mcp-privacy-smoke.md` (≤120 lines) — PASS/FAIL/DEFERRED per smoke test.

### Phase 6 — Smoke tests (cheap, in-loop only)
- [x] T-MP-44 — Catalog row smoke: curl `GET /api/v1/admin/mcp-catalog` as non-admin + admin JWT; assert non-admin strips port/image/errors/last_health + uses `status_label`; capture in smoke summary. [DEFERRED — Joseph runs E2E (live curl, no server reachable); stripping logic verified in-loop via router.py + reproducible curl/jq in smoke doc Appendix A]
- [x] T-MP-45 — Submit-New smoke: curl POST a valid submission to `/api/users/me/mcp-community/submissions`; confirm 201 + retrievable via GET. [DEFERRED — Joseph runs E2E (live curl, no server reachable: curl localhost → 000); POST/GET contract + valid payload verified in-loop via routes_user.py/schemas.py/conftest.py + authored test_routes_user.py; reproducible curl+jq in docs/test-reports/2026-05-27-mcp-privacy-submit-new-curl.md]
- [x] T-MP-46 — Reconciler smoke: with `OH_PER_USER_RECONCILER_ENABLED=1`, run one `await reconciler_tick(...)` over a synthetic 2-user fixture (DockerRunner stub); assert state transitions; flag OFF → zero ticks.
- [x] T-MP-47 — STOP gate: mark all further work `[DEFERRED — Joseph runs E2E]`; write `docs/test-reports/2026-05-27-mcp-privacy-joseph-e2e-script.md` checklist. [DEFERRED — Joseph runs E2E; this task IS the last tracker line so the e2e-script doc itself is the deferred-work record — no later boxes to mark]
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
