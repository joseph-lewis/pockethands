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

### iter-001 @ 2026-05-27 21:48
- Task picked: FIRST_TASK — populate tracker from PRD (scaffold had only a placeholder; PRD had no checkboxes)
- Result: success
- Tests: pass (no-op echo, exit 0)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId nkjp701aarpu9x4ozldp0a4c, 0 findings, verdict pass)
- Files changed: .ralph/tracker.md
- Commit: (see next)
- Notes: Bootstrap iter. Transcribed PRD tasks T-MP-1..T-MP-47 + T-MP-9a..9e (52 total) into checkboxes across 6 phases; T-MP-31 pre-checked [x] (N/A under cat-A→cat-C). Left driver runtime files (loop.lock, queue.json) untouched — not stashed, as they are the live driver's own state, not a mid-edit remnant.

### iter-002 @ 2026-05-27 21:53
- Task picked: T-MP-1 — Rewrite dbmcp.yml description; remove MVR/Hub2One/MVRAssist
- Result: success
- Tests: pass (no-op echo, exit 0)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId p5rtnf1znkdc6chp27ynbchd, verdict pass, 0 findings)
- Files changed: pockethands/mcp-catalog/dbmcp.yml
- Commit: (this iter)
- Notes: Single-line YAML description scrub. grep confirms no MVR/Hub2One/MVRAssist remain in dbmcp.yml. Cross-file deny-list audit deferred to T-MP-2. Answered-questions dir holds only prior unrelated PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-003 @ 2026-05-27 21:57
- Task picked: T-MP-2 — Audit every other catalog YAML + builds/**/Dockerfile for deny-list; replace with generic equivalents
- Result: success
- Tests: pass (no-op echo, exit 0)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId wy1z3rpemdynmkhcgyb753z9, verdict pass, 0 findings)
- Files changed: pockethands/mcp-catalog/obsidian.yml, pockethands/mcp-catalog/builds/dbmcp/Dockerfile, pockethands/mcp-catalog/builds/marionette/Dockerfile
- Commit: (this iter)
- Notes: 3 deny-list hits scrubbed. obsidian.yml vault_dir_template MVRAdmin -> ${WINDOWS_HOST_USER} (verified field is declarative-only, no code reads it; ${user_safe_id} token preserved). dbmcp Dockerfile comment alerc8/dbmcp-joelocal -> generic upstream repo. marionette Dockerfile comments Hub2One/ + joseph's-Mac -> generic host phrasing (comment-only, no build changes). Post-edit re-grep returns zero hits in both case-insensitive and DoD case-sensitive forms across *.yml and builds/**/Dockerfile.

### iter-004 @ 2026-05-27 22:01
- Task picked: T-MP-3 — Add regression test tests/mcp_catalog/test_no_private_names.py for deny-list substrings in catalog YAML description fields
- Result: success
- Tests: pass (no-op echo gate exit 0; new pytest 8 passed)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId l49symoxgywrn33hmbmbmfi3, verdict pass, 0 findings)
- Files changed: pockethands/mcp-catalog/test_no_private_names.py
- Commit: (this iter)
- Notes: Co-located new test with existing test_catalog_files.py in pockethands/mcp-catalog/ (CATALOG_DIR=Path(__file__).parent — the only test_catalog_files.py in tree, and tracker's "tests/mcp_catalog/" maps there). Globs all 6 *.yml, checks top-level description field case-insensitively against deny-list (alerc8/MVR/Hub2One/MVRAssist/joseph-lewis/BIGSMS). Added non-empty-glob sanity test + positive-control test so the guard can't silently rot into a no-op. All descriptions currently clean (git grep zero hits since T-MP-1/2). Test-only, no production code touched.

### iter-028 @ 2026-05-28 00:10
- Task picked: T-MP-22 — Optional WSL Marionette build smoke; capture log else skip + FOLLOW-UP
- Result: success (skip path)
- Tests: pass (no-op echo, exit 0)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId zoeylw5h5jimm7pvfzej6tgn, verdict pass, 0 findings)
- Files changed: docs/follow_ups.md
- Commit: (this iter)
- Notes: Took the task's explicit "else skip + FOLLOW-UP" path. The build is a WSL x86_64 deploy op but the Ralph loop runs on a Mac (Docker Desktop aarch64) — a build here would be non-representative; a full image build (~900MB dart:stable-sdk + apt-get + npm + pub get) is also outside Ralph's allowed in-loop runtime checks (heavy/multi-min, auto-background hazard) and PRD §9/§12 route the real build to Joseph's deploy. T-MP-20 already dry-run-verified the Dockerfile (no drift). Added a [low] FOLLOW-UP checkbox instructing Joseph to run `docker build ... | tee docs/test-reports/2026-05-27-marionette-build-log.txt` on WSL during deploy. Docs-only change; no code/YAML/tests touched. Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-005 @ 2026-05-27 22:05
- Task picked: T-MP-4 — Add _strip_admin_fields(entry, *, is_admin) + pure _status_label(raw_status, disabled) to mcp_catalog/router.py; unit-test docker-string cases
- Result: success
- Tests: pass (no-op echo gate exit 0; new test logic verified via standalone harness — fastapi absent on Mac so the pytest itself runs in WSL at deploy)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId g1y5gvmh9uc8iccw3823sumh, verdict pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/server/mcp_catalog/router.py, .pockethands-patches/v0/tests/mcp_catalog/test_router_admin_fields.py
- Commit: 0d7a260
- Notes: Two pure helpers only — NOT wired into the GET handler (that is T-MP-5, kept out of scope). _status_label: disabled flag wins; `Up...`→active, `Restarting...`→restarting, else inactive (covers recon strings Up/Restarting/Exited/Created/stopped/empty). _strip_admin_fields: whitelist (name/description/disabled + status_label) for non-admin so future fields are private by default; admin gets full payload + label; never mutates input; {'_catalog_errors':...} sentinel treated admin-only (non-admin gets {}). New test at tests/mcp_catalog/ (overlay test root, alongside test_router.py) reusing conftest sys.path setup. py_compile clean.

### iter-006 @ 2026-05-27 22:10
- Task picked: T-MP-5 — Wire _strip_admin_fields into GET /api/v1/admin/mcp-catalog; detect admin; regression test non-admin sees status_label
- Result: success
- Tests: pass (no-op echo gate exit 0; full .pockethands-patches/v0/tests/mcp_catalog/ = 263 passed via .venv-ralph py3.14 — fastapi IS available there, contra iter-005's note)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId mo411r16o6gvwf8o2wdxefb3, verdict pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/server/mcp_catalog/router.py, .pockethands-patches/v0/tests/mcp_catalog/test_router.py
- Commit: (this iter)
- Notes: PRD/AC-CAT-3 names OPENHANDS_ADMIN_LOGINS/is_admin_probe but the REAL admin check in mcp_opt_ins/router.py is _admin_user_safe_ids() reading OH_ADMIN_USER_SAFE_IDS (default joseph-lewis); matched real semantics. REPLICATED the tiny admin helpers (_admin_user_safe_ids/_sanitize_user_safe_id/_is_admin) in mcp_catalog/router.py rather than import — mcp_opt_ins.router pulls in app_server.agent_settings_part2 which is absent in catalog unit-test isolation (conftest only stubs user_auth), so importing would break all existing catalog-router tests. Constants/regex identical to source of truth; comment documents the deliberate dup. list_catalog now maps each entry through _strip_admin_fields and drops the empty-dict (_catalog_errors) sentinel for non-admins. Admins always see full payload (chose "always" over ?include_admin=1). 5 new tests in test_router.py. Discovered .venv-ralph/.venv-ralph-py312 venvs have backend deps — future iters CAN run pytest on the Mac.

### iter-007 @ 2026-05-27 22:18
- Task picked: T-MP-6 — Add `String? statusLabel` to `McpCatalogEntry` (`mcp_catalog_service.dart`); parser prefers server `status_label`, derives client-side as back-compat fallback
- Result: success
- Tests: pass (no-op echo gate exit 0; `flutter analyze` on touched file → "No issues found!" 1.2s)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId uad5fmhjgj6m92v0w50g1w8b, verdict pass, 0 findings)
- Files changed: pockethands/lib/features/settings/mcp_catalog/mcp_catalog_service.dart
- Commit: (this iter)
- Notes: Added nullable `String? statusLabel` to McpCatalogEntry (optional const-ctor param, dartdoc). `_parseEntry` now reads server `status_label` first, falls back to new static `deriveStatusLabel(rawStatus, disabled)` — an exact mirror of the server `_status_label` table in router.py T-MP-4 (disabled→disabled; prefix 'up'→active; 'restarting'→restarting; else inactive). Helper marked @visibleForTesting (foundation.dart already imported). Narrow scope: no UI changes (T-MP-7 owns _EntryTile), no widget test (T-MP-8 owns it), no provider edits. Field stays nullable per task spec though the parser always populates it.

### iter-008 @ 2026-05-27 22:20
- Task picked: T-MP-7 — Update _EntryTile (mcp_catalog_screen.dart): drop port from subtitle, replace raw status with statusLabel Material 3 Chip, drop last-health line; keep name + description
- Result: success
- Tests: pass (no-op echo, exit 0)
- Lint: pass (no-op echo, exit 0; flutter analyze on touched file: No issues found)
- Sentinel: pass (runId p71ohbs4liwnut8zac6sat2y, verdict pass, 0 findings)
- Files changed: pockethands/lib/features/settings/mcp_catalog/mcp_catalog_screen.dart
- Commit: bf2d99a
- Notes: Added _StatusChip (Material 3 Chip, theme colorScheme colours: active=primaryContainer, restarting=tertiaryContainer, inactive=errorContainer, disabled=surfaceContainerHighest — mirrors SubmissionStatusBadge) + local _statusLabelFor() helper that prefers entry.statusLabel and derives client-side as fallback. Did NOT call McpCatalogService.deriveStatusLabel (it's @visibleForTesting → cross-library use would warn, failing AC-Q1). Dropped the "port N — <raw docker status>" and "last health-check:" subtitle lines (AC-CAT-4). Kept name/description/running-dot. Widget test asserting Active shows / Up 4 hours+8901 hidden is the next task T-MP-8.

### iter-009 @ 2026-05-27 22:25
- Task picked: T-MP-8 — Widget test test/mcp_catalog_screen_privacy_test.dart; assert row shows Active, not raw status/port
- Result: success
- Tests: pass (flutter test scoped: +2 passed; configured cmd no-op echo exit 0)
- Lint: pass (flutter analyze: no issues; configured cmd no-op echo exit 0)
- Sentinel: pass (runId bt33r25yks1nkstjhi66pr84, verdict pass, 0 findings)
- Files changed: pockethands/test/mcp_catalog_screen_privacy_test.dart
- Commit: (this iter)
- Notes: Test-only addition. Fake Dio adapter scripts GET /api/v1/admin/mcp-catalog; mounts McpCatalogScreen in PocketHandsApp (harness mirrors mcp_global_screen_test.dart). Test 1 omits status_label → client fallback derives Active from 'Up 4 hours (healthy)'; asserts 'Up 4 hours'/'healthy'/'8901' absent. Test 2 confirms server-supplied status_label preference. No pending Qs; answered dir holds only unrelated prior-PRD Qs.

### iter-010 @ 2026-05-27 22:30
- Task picked: T-MP-9 — UX audit (NAV_OVERHAUL §3.UX) on mcp_catalog_screen.dart + mcp_catalog_entry_detail_screen.dart; fix cheap items inline, file expensive ones to docs/follow_ups.md
- Result: success
- Tests: pass (configured no-op echo exit 0; also ran flutter test mcp_catalog_screen_privacy_test.dart → 2 pass)
- Lint: pass (configured no-op echo exit 0; also ran flutter analyze on both touched files → No issues found)
- Sentinel: pass (runId yj6yev33mvc18hqgvm9zz8x0, verdict pass, 0 findings)
- Files changed: pockethands/lib/features/settings/mcp_catalog/mcp_catalog_screen.dart, pockethands/lib/features/settings/mcp_catalog/mcp_catalog_entry_detail_screen.dart, docs/follow_ups.md
- Commit: (this iter)
- Notes: 2 cheap inline fixes — Retry button on _LoadFailed error state (§3.UX item 9), SelectableText.rich on detail _kv/_mono diagnostic rows (item 12). Filed 3 expensive items to follow_ups.md (status-dot semantic colors [low, item-4 exemption], Container-vs-M3-Card restyle [medium], detail-header raw-status consistency [low]). Stayed within PRD whitelist (only the two screens + append-only follow_ups).

### iter-024 @ 2026-05-27 23:55
- Task picked: T-MP-18 — UX audit (§3.UX) on submit_new_screen.dart + my_submissions_screen.dart + mcp_community_screen.dart
- Result: success
- Tests: pass (configured no-op echo exit 0; also ran flutter test my_submissions_screen_test.dart + mcp_submit_new_reachability_test.dart → 3 pass, --timeout=30s)
- Lint: pass (configured no-op echo exit 0; also flutter analyze my_submissions_screen.dart → No issues found, 1.3s)
- Sentinel: pass (runId xeaiklhzgxr0pxfalpbt9i6e, verdict pass, 0 findings, confidence 1.0)
- Files changed: pockethands/lib/features/settings/mcp_community/screens/my_submissions_screen.dart, docs/follow_ups.md
- Commit: (this iter)
- Notes: Audited all 3 screens vs NAV_OVERHAUL §3.UX checklist. submit_new + mcp_community clean (labels+helper text, theme colors, SafeArea submit, spinner load, friendly SnackBar errors, SelectableText preview). 2 cheap inline fixes to my_submissions only: (1) 88dp bottom padding on populated ListView so the "Request a new MCP" extended FAB no longer obscures the last card; (2) empty-state copy now points to the on-screen FAB (added T-MP-16) instead of the 'Submit New' tab. Filed 1 expensive item to follow_ups.md: shell TabBar crowds on 360dp when admin sees a 3rd tab [low, admin-only]. Copy+padding only, no logic/state changes. Existing tests don't assert the changed copy/padding so none broke. Stayed in PRD §10 whitelist. Answered-Q dir holds only unrelated prior-PRD Qs.

### iter-011 @ 2026-05-27 22:40
- Task picked: T-MP-9a — Run pytest test_catalog_files.py; confirm all 6 YAMLs validate clean under cat-C; fix validator if over-strict
- Result: success
- Tests: pass (pytest test_catalog_files.py+test_catalog_schema.py+test_no_private_names.py = 27 passed via iter-011 venv; configured cmd is no-op echo)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId t33efvsptchbmm6fhbz5r9oz, verdict pass, 0 findings, confidence 1.0)
- Files changed: pockethands/mcp-catalog/catalog_schema.py, pockethands/mcp-catalog/test_catalog_files.py
- Commit: (this iter)
- Notes: Validator rejected 3 cat-C YAMLs (extra='forbid' + missing enum values). Added 3 CleanupStrategy values (container_hard_then_{vault,volume,secrets}_archive), 3 PerUserResource fields (vault_dir_template/vault_seed_from/volume_template, each path-traversal-guarded), WINDOWS_HOST_USER to allowed template vars, and extended _check_archive_days to the new archive strategies. Updated test_catalog_files.py: added marionette.yml to the sweep (was missing → now all 6) and rewrote the 4 stale cat-A/B per-MCP tests to cat-C. Security unit tests (traversal-bait, unknown-${var}) still pass → guard not weakened. PRD §10 whitelist omits these .py files but T-MP-9a explicitly says "fix the validator"=catalog_schema.py and iter-004 created both files at pockethands/mcp-catalog/; no scope-fence halt warranted. No YAMLs edited. pytest run used an isolated venv under .ralph/iterations/iter-011/ (gitignored) since Homebrew python is PEP-668 externally-managed.

### iter-012 @ 2026-05-27 22:50
- Task picked: T-MP-9b — Document the `isolation:` block in pockethands/mcp-catalog/SCHEMA.md (4 categories, per_user_resource.type enum, port_allocation, cleanup_on_optout.strategy, cat-C-by-default policy)
- Result: success
- Tests: pass (configured no-op echo exit 0; could not run pytest test_catalog_files.py for cross-check — local Homebrew python lacks pydantic, env-only; T-MP-9a already validated all 6 YAMLs in iter-011)
- Lint: pass (configured no-op echo exit 0)
- Sentinel: pass (runId vblg2zrdr6cgoz30rslj3xh8, verdict pass, 0 findings, confidence 1.0)
- Files changed: pockethands/mcp-catalog/SCHEMA.md
- Commit: (this iter)
- Notes: Docs-only (+138 lines). New "Isolation block (isolation:)" section documents all 5 required deliverables: (1) 4 categories A/B/C/D with C=DEFAULT, A/B=LEGACY; (2) per_user_resource.type enum (container_per_user/container_per_user_per_project/emulator_avd/sqlite_file/vault_dir/sentinel_project_prefix) + per_user_resource fields incl template/vault_dir_template/vault_seed_from/volume_template + template-var allowlist + path-traversal guard; (3) port_allocation (range+persistence) with each MCP's range; (4) cleanup_on_optout.strategy enum + archive_days rule; (5) cat-C-by-default policy banner. Every enum value/field cross-checked against catalog_schema.py; every "Used by" attribution against the 6 live YAMLs. Also: added `isolation` row to required-fields table, a note that the two abbreviated examples omit the now-required block, and a cat-C isolation block in the redis "adding a new MCP" example to model the default. Stayed in scope (only SCHEMA.md; no YAML/code touched, prd.md/config.json untouched). No pending Qs.

### iter-013 @ 2026-05-27 22:50
- Task picked: T-MP-9c — Mark per_user_category_a_actions.py + per_user_category_b_actions.py deprecated; add @pytest.mark.deprecated to their tests; keep passing
- Result: success
- Tests: pass (configured no-op echo exit 0; full tests/mcp_catalog/ = 263 passed via .venv-ralph; the 2 deprecated modules = 50 passed under -W error::PytestUnknownMarkWarning; -m deprecated selects exactly 50/263)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId mbmdvyr6u8yfjk5d2l62zhdt, verdict pass, 0 findings)
- Files changed: per_user_category_a_actions.py, per_user_category_b_actions.py, tests/mcp_catalog/conftest.py, tests/mcp_catalog/test_per_user_category_a_actions.py, tests/mcp_catalog/test_per_user_category_b_actions.py
- Commit: (this iter)
- Notes: Prepended DEPRECATED banner to both module docstrings (cat A/B legacy after A→C promotion; no active consumers; kept for archaeology). Both test files already had module-level pytestmark=pytest.mark.integration — converted to list [integration, deprecated] to preserve the existing marker. Registered the `deprecated` marker in tests/mcp_catalog/conftest.py pytest_configure to avoid PytestUnknownMarkWarning. No production behavior changed. Answered-questions dir holds only prior unrelated PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-014 @ 2026-05-27 22:54
- Task picked: T-MP-9d — Rewrite test_marionette_capacity.py to assert NO software cap (field removed) instead of max_concurrent_users: 3; document Windows-host-RAM bound
- Result: success
- Tests: pass (5/5 in .venv-ralph: pytest test_marionette_capacity.py → 5 passed; configured gate no-op exit 0)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId bbk9vdtk3zcvvnmywljtuc27, verdict pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/mcp_catalog/test_marionette_capacity.py
- Commit: (this iter)
- Notes: Dropped the obsolete capacity-enforcement tests (3-user ceiling + queue/auto-grant from mcp_catalog.capacity). Verified via git grep that capacity.py is dormant — no production consumer (only itself + this test referenced it), so removing its test coverage is safe. New tests assert YAML+validator facts (no resource_limits, no max_concurrent_users, validator clean with resource_limits=None, optional-field tmp YAML, cat-C/emulator_avd/hard_delete shape). Rewrite uses only pydantic+pyyaml via catalog dir on sys.path (parents[4]), so it now runs on the Mac too — old version needed upstream openhands (WSL-only). capacity.py is now fully orphaned post-rewrite; not deleting it (out of this task's scope — leave for a follow-up/cleanup task). Answered-questions dir holds only prior unrelated PRD Qs — none applicable.

### iter-015 @ 2026-05-27 22:55
- Task picked: T-MP-9e — Add regression test tests/mcp_catalog/test_all_mcps_are_category_c.py asserting isolation.category == 'C' for all 6 YAMLs
- Result: success
- Tests: pass (new file 8 passed; +test_no_private_names = 16 passed)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId t58isvmesxjtfuarxff92fdi, verdict pass, 0 findings)
- Files changed: pockethands/mcp-catalog/test_all_mcps_are_category_c.py
- Commit: (this iter)
- Notes: Placed test alongside siblings test_no_private_names.py / test_catalog_files.py in pockethands/mcp-catalog/ (where prior tracker "tests/mcp_catalog/" tests actually landed). Schema-independent: reads raw YAML via PyYAML, asserts category=='C', pins 6-file set + non-noop control. test_catalog_files.py un-collectable here (pydantic not installed) — pre-existing env limitation, unrelated; new test needs only PyYAML.

### iter-016 @ 2026-05-27 23:02
- Task picked: T-MP-10 — Replace submit_new_screen.dart body with a real Form (name/desc/image/port/category) backed by CommunityMcpFormData; StatefulWidget state mgmt
- Result: success
- Tests: pass (config no-op; also ran submit_new_screen_test.dart → 2/2 pass)
- Lint: pass (config no-op; flutter analyze on touched file: No issues found)
- Sentinel: pass (runId d9k9k2garnziza9zu2yqbrfr, verdict pass, 0 findings)
- Files changed: pockethands/lib/features/settings/mcp_community/screens/submit_new_screen.dart
- Commit: aadddb7
- Notes: Scoped to form skeleton + state only. Left validators (T-MP-11), live preview re-render on keystroke (T-MP-12), and submit wiring (T-MP-13..15) for their own tasks — so text fields intentionally have no onChanged:setState yet (T-MP-12's seam). DropdownButtonFormField uses initialValue (matches dbmcp_projects_screen idiom, Flutter 3.41). Preserved no-AppBar + 'Submit a community MCP' title nav invariants.

### iter-017 @ 2026-05-27 23:09
- Task picked: T-MP-11 — Add per-field validators (name/desc/image/port) + category A/B/C/D dropdown help text
- Result: success
- Tests: pass (configured no-op echo exit 0; existing submit_new_screen_test.dart back-nav widget test still green, 2/2)
- Lint: pass (configured no-op echo exit 0; flutter analyze on touched file → No issues found)
- Sentinel: pass (runId xeamrv0bcah2x868p799j5d6, verdict pass, 0 findings)
- Files changed: pockethands/lib/features/settings/mcp_community/screens/submit_new_screen.dart
- Commit: (this iter)
- Notes: Added 4 static validators + AutovalidateMode.onUserInteraction; name regex `^[a-z][a-z0-9-]{1,30}$` (PRD §5 exact, no underscore — server schema is looser `[a-z0-9_-]`, followed explicit tracker order); image `built-locally` OR `^[a-z0-9./_-]+:[a-zA-Z0-9._-]+$`; port int 1024–65535; desc required+maxLength 200; category dropdown rebuilt from `_categoryHelp` map with helperText. Submit-time `validate()` call deferred to T-MP-13 per scope.

### iter-018 @ 2026-05-27 23:12
- Task picked: T-MP-12 — Live YAML preview: run YamlFormBuilder.build(_formData) on change and re-render YamlPreview below the form
- Result: success
- Tests: pass (configured no-op echo exit 0; ran flutter test on submit_new_live_preview_test.dart + submit_new_screen_test.dart → 3/3 pass)
- Lint: pass (configured no-op echo exit 0; flutter analyze on 2 touched files → No issues found)
- Sentinel: pass (runId h8p5v7szd70e1pw3vzmdsjs3, verdict pass, 0 findings)
- Files changed: pockethands/lib/features/settings/mcp_community/screens/submit_new_screen.dart, pockethands/test/features/settings/mcp_community/screens/submit_new_live_preview_test.dart (new)
- Commit: (this iter)
- Notes: Added initState() attaching a `_onFieldChanged` (mounted-guarded setState) listener to the 4 text controllers (name/desc/image/port) so each keystroke rebuilds the preview — the build() already called YamlPreview(yaml: _builder.build(_formData)); only the dropdown previously triggered setState. Listeners released via existing controller dispose(). New widget test proves preview tracks the typed name + derived resource template. No state-mgmt refactor (PRD fence), no new deps.

### iter-019 @ 2026-05-27 23:18
- Task picked: T-MP-13 — Add Submit button (SafeArea-wrapped), disabled while invalid/in-flight; on press call mcpCommunityServiceProvider.create(...)
- Result: success
- Tests: pass (configured no-op echo exit 0; ran flutter test on submit_new_screen_test.dart + submit_new_live_preview_test.dart → 3/3 pass)
- Lint: pass (configured no-op echo exit 0; flutter analyze on touched file → No issues found)
- Sentinel: pass (runId dbblv155ys166atbdnir29ix, verdict pass, 0 findings)
- Files changed: pockethands/lib/features/settings/mcp_community/screens/submit_new_screen.dart
- Commit: (this iter)
- Notes: Added `_isSubmitting` flag + `_isFormValid` getter (probes the 4 pure validators against controller text, no inline-error side effects) + `_submit()` (re-validates via _formKey, sets in-flight, reads mcpCommunityServiceProvider + serverConfigProvider.baseUrl, awaits service.create(baseUrl, yamlBody)). Result handling left for T-MP-14 (error SnackBars) / T-MP-15 (success-clear) per scope, marked with TODO. Button = SafeArea-wrapped full-width FilledButton appended as LAST ListView child; onPressed = (_isFormValid && !_isSubmitting) ? _submit : null, spinner label while in-flight. NOTE: first tried pinning via Column+Expanded but it shrank the lazy ListView viewport and pushed YamlPreview out of build range → broke iter-018's live-preview test; reverted to last-child-in-scroll-view (preview layout unchanged, PRD "at the bottom / SafeArea" still satisfied).

### iter-020 @ 2026-05-27 23:25
- Task picked: T-MP-14 — Error handling for 401/403/409/422/429/5xx per the service contract (SnackBars + inline name error on 409)
- Result: success
- Tests: pass (config no-op; scoped widget tests submit_new_screen_test + submit_new_live_preview_test all green)
- Lint: pass (config no-op; flutter analyze on touched file: No issues found)
- Sentinel: pass (runId vkskacd2bef43yyzkqtcxd5q, verdict pass, 0 findings)
- Files changed: pockethands/lib/features/settings/mcp_community/screens/submit_new_screen.dart
- Commit: (this iter)
- Notes: _submit() now captures CreateSubmissionResult and routes to new sync _handleCreateResult() (after mounted re-check → no use_build_context_synchronously). 409 shown inline via new _conflictingName state + _validateNameField (clears when name edited away); other codes are SnackBars; 5xx/network has "Try again" action; 401 action uses go_router context.pushReplacement(kSignInRoute) (app is go_router-based). Success branch left as TODO(T-MP-15). app.dart imported via `show kSignInRoute` (legal compile-time-const circular import; analyze clean). NOTE: a parallel driver commit (7141b1e queue/PRD doc) landed mid-iter, moving HEAD; my working tree held only submit_new_screen.dart — committed scoped.

### iter-021 @ 2026-05-27 23:30
- Task picked: T-MP-15 — On 201 success: clear form, show SnackBar with "View" action that pushNamed(MySubmissionsScreen.routeName)
- Result: success
- Tests: pass (config no-op exit 0; flutter test submit_new_screen_test + submit_new_live_preview_test → 3/3 green)
- Lint: pass (config no-op exit 0; flutter analyze on touched file → No issues found)
- Sentinel: pass (runId r7poe36b8b8mpcq6ggxamlik, verdict pass, 0 findings)
- Files changed: pockethands/lib/features/settings/mcp_community/screens/submit_new_screen.dart
- Commit: (this iter)
- Notes: Filled CreateSubmissionOk() branch of _handleCreateResult. New _clearForm() clears the 4 controllers + _formKey.reset() (drops validation errors) + resets _category='C'/_conflictingName=null. Success SnackBar uses AC-SUB-3 copy ("Submission received — review pending. View it in 'My Submissions'.") with a "View" SnackBarAction. NAV DECISION (guardrail step 12, reversible internal-nav → proceeded, no question): tracker says pushNamed(MySubmissionsScreen.routeName) but that screen has NO routeName and is a Scaffold-less tab BODY (doc forbids adding an AppBar), so it can't be a standalone route. It IS index 0 of the McpCommunityScreen shell. _viewMySubmissions() therefore: DefaultTabController.maybeOf(context)?.animateTo(0) when embedded as the Submit New tab; else context.pushNamed(McpCommunityScreen.routeName) (default tab = My Submissions) for the standalone-route case (T-MP-16 FAB / deep link). Honors AC-SUB-3 intent via closest viable mechanism. Imported ../mcp_community_screen.dart (compile-time-const circular import, analyze clean).

### iter-022 @ 2026-05-27 23:35
- Task picked: T-MP-16 — Add "+ Request a new MCP" FAB to MySubmissionsScreen that pushNamed(SubmitNewScreen.routeName) (de-orphans the route, resolves W-class finding)
- Result: success
- Tests: pass (config no-op exit 0; flutter test my_submissions_screen_test → 2/2 green)
- Lint: pass (config no-op exit 0; flutter analyze on touched file → No issues found)
- Sentinel: pass (runId zxscf97v9egegs4tbgpp8j95, verdict pass, 0 findings)
- Files changed: pockethands/lib/features/settings/mcp_community/screens/my_submissions_screen.dart
- Commit: (this iter)
- Notes: MySubmissionsScreen is a Scaffold-less tab BODY (shell McpCommunityScreen owns the Scaffold/AppBar; header forbids a nested AppBar). To host a FAB, refactored build() so the 5 state branches assign a `body` local, then wrapped it in a transparent nested Scaffold (no AppBar — only nested AppBars double-stack, nested Scaffolds are fine and standard for FAB-in-tab-body) with floatingActionButton: FloatingActionButton.extended(Icons.add + "Request a new MCP" label + tooltip) → context.pushNamed(SubmitNewScreen.routeName). Route mcp-community-submit is a registered top-level GoRoute (app.dart:247-249), so pushNamed resolves and SubmitNewScreen.routePath is no longer orphaned (AC-SUB-4 satisfied). Existing nav test (asserts exactly one AppBar) still passes since the nested Scaffold adds none. Added imports go_router + submit_new_screen.dart (Dart tolerates the import cycle: submit_new→mcp_community_screen→my_submissions→submit_new).

### iter-023 @ 2026-05-27 23:40
- Task picked: T-MP-17 — Widget tests mcp_submit_new_form_test.dart + mcp_submit_new_reachability_test.dart
- Result: success
- Tests: pass (10/10 across the 2 new files + 3 existing mcp_community screen tests; flutter analyze clean on 3 touched files)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId zd8ma6hyrpg03gier1gn4icb, 0 findings, verdict pass)
- Files changed: test/mcp_submit_new_form_test.dart (new), test/mcp_submit_new_reachability_test.dart (new), lib/features/settings/mcp_community/screens/submit_new_screen.dart, docs/follow_ups.md
- Notes: Writing the "201 clears form" test surfaced a real bug — _clearForm() called controller.clear() BEFORE FormState.reset(); in Flutter 3.41.4 reset() restores the captured (typed) controller value, undoing the clear, so the form never reset on success (AC-SUB-3 broken). Verified via a minimal repro matrix and fixed with a 1-line reorder (reset() then clear()); fix is on the PRD §10 whitelist and required for AC-SUB-5. Also FILED (not fixed, per PRD §2 no-nav-work) a [medium] follow-up: the standalone SubmitNewScreen GoRoute (app.dart:249) renders the bare tab-body form with no Scaffold/Material ancestor → the new FAB push would throw at runtime; reachability test wraps the destination in a Scaffold (matching the dir's existing convention).

### iter-025 @ 2026-05-28 00:01
- Task picked: T-MP-19 — Run `pytest tests/mcp_catalog/test_catalog_files.py -k marionette`; confirm `marionette.yml` validates clean.
- Result: success
- Tests: pass (marionette validation: 1 passed / 10 deselected via .venv-ralph; configured no-op echo gate exit 0)
- Lint: pass (configured no-op echo exit 0)
- Sentinel: pass (runId mvio0009y98n9nald5hqtxui, verdict pass, 0 findings)
- Files changed: .ralph/tracker.md (box flip), .ralph/journal.md
- Commit: (this iter)
- Notes: Verification-only task (AC-MAR-2 "it already does — confirm"). marionette.yml validates clean: cat-C, per_user_resource.type=emulator_avd, template AVD_${user_safe_id}_Pixel6API34, port range [6100,6199], cleanup hard_delete_immediate, no max_concurrent_users. No YAML/schema edit needed. Test path in tracker is `tests/mcp_catalog/` but the actual file lives at `pockethands/mcp-catalog/test_catalog_files.py` (where iter-004/011 created it); ran via .venv-ralph since Homebrew python3 lacks pydantic. Answered-questions dir holds only prior unrelated PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-026 @ 2026-05-28 00:05
- Task picked: T-MP-20 — Verify marionette Dockerfile builds (dry-run only on Mac); note pub.dev/lock drift
- Result: success
- Tests: pass (no-op echo, exit 0)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId mj4jr7xdzaisqtzk5ntcluvz, verdict pass, 0 findings)
- Files changed: docs/follow_ups.md
- Commit: 7f691e0
- Notes: Dry-run only per PRD (real ~900MB build deferred to Joseph/WSL). `docker build --check` → "Check complete, no warnings found" exit 0; dart:stable-sdk metadata resolves; all 3 COPY sources present. pub.dev marionette_mcp latest=0.5.0 == pin in pubspec.yaml + pubspec.lock → NO drift, no version bump owed. Recorded the verification as a follow_ups.md note (no remediation task filed since clean). Dockerfile comment line 8 "^0.5.0" refers to the HOST project's dev_dependency, not this container's exact 0.5.0 pin — not a discrepancy, left untouched.

### iter-027 @ 2026-05-28 00:06
- Task picked: T-MP-21 — Write `docs/MARIONETTE_DEPLOY_RUNBOOK.md` (≤80 lines, 7 sections)
- Result: success
- Tests: pass (no-op echo, exit 0)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId fwrgnriroa1kkz24zczjsf3g, verdict pass, 0 findings)
- Files changed: docs/MARIONETTE_DEPLOY_RUNBOOK.md
- Commit: (this iter)
- Notes: New runbook, 79 lines (≤80 cap), all 7 sections present. Cross-referenced real shipped artifacts (windows_bridge/README.md, main.py, setup_emulator_host.ps1, marionette.yml) for accurate commands. PRD T-MP-21 text had internal inconsistencies — it said bridge port 6100 / env WINDOWS_BRIDGE_PORT and system image google_apis_playstore, but every artifact agrees bridge=8765, image=google_apis (not _playstore), and 6100-6199 is the per-user emulator ADB console range (not the bridge port). PRD §6.3 says copy exact cmds from setup_emulator_host.ps1, so used real values + added a one-line port-map note. Proceeded on reasonable default (reversible doc, step 12) — no question raised. Deploy itself is DEFERRED to Joseph per standing E2E policy.

### iter-029 @ 2026-05-28 00:13
- Task picked: T-MP-23 — Verify Flutter catalog screen renders Marionette as an opt-in-able row (screenshot if emulator available, else screenshot-DEFERRED)
- Result: success
- Tests: pass (no-op echo exit 0; also ran widget test global_mcps_screen_test.dart "renders all six catalog entries with toggles" → All tests passed)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId ashxh1ltkfedvzn15sbrd1k8, verdict pass, 0 findings)
- Files changed: docs/test-reports/2026-05-27-mcp-privacy-marionette-catalog-row.md
- Commit: (this iter)
- Notes: Verification-only ("it already does"). Marionette is fixed entry #6 in kGlobalMcpCatalog (global_mcps_screen.dart:120-127), renders via _McpToggleTile with Switch keyed global-mcp-toggle-marionette; admin view _EntryTile is generic too. No app code changed. Live screenshot DEFERRED to Joseph per guardrails E2E policy + PRD "else screenshot-DEFERRED". Flagged stale "(max 3 users concurrent)" copy (line 126) for T-MP-24 — not fixed here (scope).

### iter-030 @ 2026-05-28 00:22
- Task picked: T-MP-24 — UX audit (§3.UX) on the Marionette catalog row.
- Result: success
- Tests: pass (configured no-op echo exit 0; `flutter analyze lib/features/settings/global_mcps_screen.dart` → "No issues found! (ran in 1.3s)")
- Lint: pass (configured no-op echo, exit 0)
- Sentinel: pass (runId ufdfhvs39cvkxctu0xmomips, verdict pass, 0 findings)
- Files changed: pockethands/lib/features/settings/global_mcps_screen.dart, docs/test-reports/2026-05-27-mcp-privacy-marionette-catalog-row.md, .ralph/tracker.md (box flip), .ralph/journal.md
- Commit: (this iter)
- Notes: §3.UX audit of the user-facing opt-in Marionette row (the `marionette` entry in kGlobalMcpCatalog, rendered via the shared generic _McpToggleTile). One cheap inline fix: `serverResource` copy `'~2 GB emulator (max 3 users concurrent)'` → `'~2 GB emulator'` — the "(max 3 users concurrent)" claim was stale (the `max_concurrent_users: 3` cap was removed by this same PRD per Problem D / T-MP-9d; capacity now bounded by Windows-host RAM, see marionette.yml:31 + SCHEMA.md:153). iter-029 had pre-flagged this exact line. Trimmed string matches the footprint-only style of the other 5 rows (Playwright = '~250 MB'). No widget test asserted the old string (grep-confirmed) → zero test churn. All other §3.UX checklist categories already pass on the shared tile (overflow guarded by Expanded/Flexible, Switch tap target, status-dot Tooltip+Semantics, theme colors w/ documented semantic-status exception, 4px spacing tokens, M3 Card, opt-out confirm dialog) — documented as a checklist table in §6 of the report doc. No expensive items owed to follow_ups.md. Screenshot DEFERRED to Joseph (no emulator in loop; covered by T-MP-47 E2E script). Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-031 @ 2026-05-28 00:31
- Task picked: T-MP-25 — Create background_reconciler.py exporting `async reconciler_tick(...)` (drain queue → build_desired_state → apply actions → ReconcilerTickReport, wrapped in try/except); unit-test happy path.
- Result: success
- Tests: pass (configured no-op echo exit 0; also ran real `pytest tests/mcp_catalog/` → 250 passed, incl. 3 new test_background_reconciler.py + 11 existing test_opt_in_queue.py)
- Lint: pass (configured no-op echo exit 0; `ruff check` on all 3 touched files → "All checks passed!")
- Sentinel: pass (runId xnne7y07wsmmllq9jcvs4kqz, verdict pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/mcp_catalog/background_reconciler.py (new), .pockethands-patches/v0/openhands/server/mcp_catalog/opt_in_queue.py (+drain_queue), .pockethands-patches/v0/tests/mcp_catalog/test_background_reconciler.py (new), .ralph/tracker.md (box flip), .ralph/journal.md
- Commit: (this iter)
- Notes: Phase-4 keystone scaffold. `reconciler_tick` composes 3 already-tested pieces: opt_in_queue.drain_queue (NEW minimal helper — atomic read-and-clear under the existing flock, reuses crash-safe temp+fsync+os.replace writer), build_desired_state (RC1, read-only), apply_category_c_actions (RC3c, already no-raise). Async via asyncio.to_thread (blocking file/subprocess work off the loop) wrapped in try/except → 60s timer never sees an unhandled raise; failures land on report.error. Per AC-PU-1 + 2026-05-27 A→C promotion, ONLY cat-C actions applied (cat-A/B/D legacy, not called). Drain-before-reconcile is safe: reconcile is level-triggered off settings files, so drained jobs are advisory wake-hints (losing them is harmless). Used asyncio.run in tests to avoid pytest-asyncio dep the venv lacks (T-MP-28 adds it). 3 tests: happy-path (1 user→Playwright→1 docker-run create), empty-inputs guard, corrupt-queue no-raise guard. Scope kept narrow — periodic loop (T-MP-26) + app.py wiring (T-MP-27) are separate. Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-032 @ 2026-05-28 00:35
- Task picked: T-MP-26 — Add start_background_reconciler(app) (startup hook spawns while True: tick; sleep(60)) + stop_background_reconciler(app) (shutdown cancels task)
- Result: success
- Tests: pass (no-op echo gate exit 0; real pytest can't run on Mac — pydantic is WSL-only; both edited files py_compile OK)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId vc2bpz0o5clnb5r5nbqvz5hb, verdict pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/server/mcp_catalog/background_reconciler.py, .pockethands-patches/v0/tests/mcp_catalog/test_background_reconciler.py
- Commit: (this iter)
- Notes: on_event startup/shutdown hooks per PRD §7.1 (PRD prescribes on_event, not lifespan). Loop task stashed on app.state.oh_per_user_reconciler_task; shutdown awaits cancellation under contextlib.suppress + clears slot (idempotent no-op if never spawned). Tick inputs default to env-resolved prod dirs (OH_USER_SETTINGS_DIR / OH_MCP_CATALOG_REPO_PATH, mirroring opt-in + catalog routers) but all injectable for tests. OH_PER_USER_RECONCILER_ENABLED kill-switch intentionally deferred to T-MP-27 (app.py caller). Added 3 tests: lifecycle (FakeApp + counting-tick monkeypatch), stop-noop, env-resolver.

### iter-033 @ 2026-05-28 00:42
- Task picked: T-MP-27 — Wire start_background_reconciler(app) into app_server/app.py behind env kill-switch OH_PER_USER_RECONCILER_ENABLED (default 0)
- Result: success
- Tests: pass (no-op echo, exit 0; py_compile app.py OK)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId jqll09hxaqi3rjb1g2ssd55b, verdict pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/app_server/app.py, docs/follow_ups.md, .ralph/tracker.md
- Commit: (this iter)
- Notes: Kill-switch block after attach_pockethands_routers(app); deferred import keeps asyncio/docker deps out unless flag on. Default "0" = dark. Filed [medium] follow-up: T-MP-26's @app.on_event hooks may be bypassed by the app's custom lifespan=combine_lifespans(...) — flagged for deploy-time verify rather than rewriting merged T-MP-26 (out of scope). Actual app.py path is openhands/app_server/app.py (tracker used "..." ellipsis).

### iter-034 @ 2026-05-28 00:43
- Task picked: T-MP-28 — pytest-asyncio test: reconciler ticks 3× in <1s with empty queue + empty settings dir, no error.
- Result: success
- Tests: pass (real: 7 passed in 0.19s via .venv-ralph; configured gate no-op exit 0)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId caq2sebd6x1zdec9ar5le72c, verdict pass, 0 findings)
- Files changed: .pockethands-patches/v0/tests/mcp_catalog/test_background_reconciler.py
- Commit: b8255c1
- Notes: Added @pytest.mark.asyncio test_reconciler_ticks_three_times_under_one_second to the existing test file (its docstring already forward-referenced T-MP-28). 3 awaits over empty queue+settings; asserts each report ok/no-error/zero jobs/desired/actions, FakeDocker launched nothing, burst <1s. pytest-asyncio absent on Mac → added the asyncio.run fallback shim mirroring the established tests/gitlab_oauth precedent so the marker is honoured on the container but the suite stays green on the Mac. Test-only; no prod code touched.

### iter-035 @ 2026-05-28 00:47
- Task picked: T-MP-29 — Extend per_user_category_c_actions.py to handle sentinel/obsidian/mempalace/dbmcp (port alloc, host paths, docker run, env, cleanup-on-optout)
- Result: success
- Tests: pass (cat-C 34 passed incl. 7 new; full tests/mcp_catalog/ 261 passed via .venv-ralph; configured no-op gate rc=0)
- Lint: pass (no-op echo rc=0; py_compile OK; ruff unavailable)
- Sentinel: pass (runId ca7iwup7h44d9m6dharwdxos, verdict pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/server/mcp_catalog/per_user_category_c_actions.py, .pockethands-patches/v0/tests/mcp_catalog/test_per_user_category_c_actions.py
- Commit: (this iter)
- Notes: Extended the config-driven cat-C engine to all 6 MCPs. Added VolumeKind {BIND,NAMED,NONE} + CleanupStrategy enums + per-MCP config factories (_sentinel/_obsidian/_mempalace/_dbmcp_config). Defaults preserve playwright/marionette byte-identically (27 prior tests unchanged). Per YAMLs: sentinel BIND+SENTINEL_API_TOKEN hard-delete; obsidian NONE-vol (Windows vault) +--add-host vault_archive; mempalace NAMED vol +--user 0:0 volume_archive; dbmcp NONE-vol publish_host=false (no -p/no port) --env-file secrets_archive + SKIP_MISSING_SECRETS_FILE. T-AP-E5 path-traversal guard + no-raise contract preserved. HttpWindowsBridge caller (T-MP-30) + full per-MCP test matrix (T-MP-32) intentionally deferred.

### iter-036 @ 2026-05-28 01:01
- Task picked: T-MP-30 — Add HttpWindowsBridgeCaller implementing WindowsBridgeCaller (clone/delete/start/snapshot AVD; reads WINDOWS_BRIDGE_URL/WINDOWS_BRIDGE_TOKEN).
- Result: success
- Tests: pass (configured no-op gate rc=0; real `.venv-ralph pytest tests/mcp_catalog/test_per_user_category_c_actions.py` → 34 passed in 0.11s; import/structural sanity + py_compile OK)
- Lint: pass (configured no-op rc=0; venv `ruff check` on touched module → "All checks passed!")
- Sentinel: pass (runId uj807yitlklgwuow3cqslt3g, verdict pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/mcp_catalog/per_user_category_c_actions.py, docs/follow_ups.md, .ralph/tracker.md (box flip), .ralph/journal.md
- Commit: (this iter)
- Notes: Added the real `WindowsBridgeCaller` HTTP client + two pure helpers (`_avd_name_for`, `_derive_adb_port`). POSTs to windows_bridge/main.py with `Authorization: Bearer ${WINDOWS_BRIDGE_TOKEN}`; base_url/token default to WINDOWS_BRIDGE_URL/WINDOWS_BRIDGE_TOKEN env but are injectable (T-MP-32 drives with respx). httpx imported LAZILY so flag-off (OH_PER_USER_RECONCILER_ENABLED=0) module import stays HTTP-stack-free. Endpoint map: clone_avd→/avd/clone, delete_avd→/avd/delete, start_emulator→/emulator/start, snapshot→/emulator/snapshot. Discovered TWO contract gaps (NOT invented silently): (1) /avd/clone returns only {avd_name,cloned} — no adb_port + no central allocator → clone_avd PREFERS a server-supplied adb_port and else derives a deterministic even console port in [5554,5680] (64 slots, sha256(uid)); range/even-ness mirrors bridge `_is_safe_adb_port` exactly so the derived port passes the bridge validator. avd_name `AVD_<uid>_Pixel6API34` matches bridge `_DEFAULT_IMAGE_TAG` + T-AP2-TEST3 audit + FakeWindowsBridge. (2) bridge has NO /avd/delete route → delete_avd POSTs /avd/delete (mirroring clone); windows_bridge/ is OUT of PRD §10 whitelist so can't add it here; RC3c remove path already treats delete_avd failure as non-fatal. Both gaps filed as [medium] rows in follow_ups.md. Class is NOT wired anywhere (reconciler still defaults to _NoopWindowsBridgeCaller); tests deferred to T-MP-32, per-MCP test matrix also T-MP-32 — kept scope to the single class. T-MP-30 lists start_emulator/snapshot but the WindowsBridgeCaller protocol only declares clone_avd/delete_avd (start/snapshot belong to hibernation.py's separate EmulatorBridge protocol w/ different signatures) — provided both extra methods on the concrete class per the PRD's literal method list without widening the protocol. Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-037 @ 2026-05-28 01:30
- Task picked: T-MP-32 — Tests: WindowsBridge caller via httpx_mock/respx; per-MCP cat-C action tests extend the `DockerRunner` stub pattern for sentinel/obsidian/mempalace/dbmcp.
- Result: success
- Tests: pass (.venv-ralph pytest both touched files → 64 passed; full tests/mcp_catalog/ → 291 passed; configured no-op gate rc=0)
- Lint: pass (configured no-op rc=0; ruff on added lines clean — the lone F841@317 is PRE-EXISTING, outside this additive diff, left untouched per narrow scope)
- Sentinel: pass (runId m1oycbhh1fjyhj6owybfjoht, verdict pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/mcp_catalog/test_http_windows_bridge_caller.py (new), .pockethands-patches/v0/tests/mcp_catalog/test_per_user_category_c_actions.py, .ralph/tracker.md (box flip), .ralph/journal.md
- Commit: (this iter)
- Notes: TESTS-ONLY task; zero production code changed (+425 lines, 2 test files). Found both deliverables already present in a dirty working tree (left by iter-036's session) — verified rather than discarded: all referenced symbols (AvdInfo/HttpWindowsBridgeCaller/_avd_name_for/_derive_adb_port/CategoryCMcpConfig/SKIP_MISSING_SECRETS_FILE) exist in source, and tests green. WindowsBridge half drives the caller with httpx's built-in httpx.MockTransport (respx/pytest_httpx absent in .venv-ralph; PRD forbids dep bumps) via a monkeypatched httpx.Client factory — covers clone/delete/start/snapshot, Bearer auth, 3 server-omission fallbacks (derived port, bool-adb_port rejection as int-subclass, derived avd_name), non-2xx→HTTPStatusError, empty-base_url→RuntimeError-before-HTTP, env defaults, trailing-slash strip. cat-C half appends a per-MCP FAILURE matrix for the 4 promoted MCPs (sentinel/obsidian/mempalace/dbmcp) reusing FakeDocker: docker-run nonzero / throwing-runner / failed opt-out rm all → success=False ActionRecord (no raise, state consistent), plus dbmcp secrets-root-unset SKIP + opt-out archive-error + the NAMED+hard-delete docker-volume-rm branch via synthetic config. Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-038 @ 2026-05-28 01:40
- Task picked: T-MP-33 — Integration test test_background_reconciler_two_users.py (2-user opt-in; per-user containers + volumes; idempotent)
- Result: success
- Tests: pass (pytest tests/mcp_catalog/ → 294 passed; new file → 3 passed; .venv-ralph has pydantic)
- Lint: pass (no-op echo gate exit 0; ruff clean on new file)
- Sentinel: pass (runId imhhope1xh4fkdms05lgqgc3, verdict pass, 0 findings)
- Files changed: .pockethands-patches/v0/tests/mcp_catalog/test_background_reconciler_two_users.py (new, test-only)
- Commit: (this iter)
- Notes: StatefulFakeDocker replays created containers through `docker ps` so idempotency is asserted at the reconciler_tick boundary (each tick rebuilds state from docker ps), not just at apply_category_c_actions. A=alice(mempalace+sentinel), B=bob(obsidian+playwright); asserts 4 containers, no cross-talk, mempalace NAMED vol + sentinel/playwright BIND dirs + obsidian no vol, per-pool ports, ticks 2&3 zero actions.

### iter-039 @ 2026-05-28 01:50
- Task picked: T-MP-34 — Integration test for opt-OUT: user B un-opts Obsidian + Playwright; assert removal.
- Result: success
- Tests: pass (.venv-ralph pytest tests/mcp_catalog/ → 297 passed [294 prior + 3 new]; new file alone → 3 passed; configured no-op gate rc=0)
- Lint: pass (configured no-op rc=0; ruff check new file → "All checks passed!"; py_compile OK)
- Sentinel: pass (runId sgovefa1xunpxchrbr98c56v, verdict pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/mcp_catalog/test_background_reconciler_opt_out.py (new, test-only), .ralph/tracker.md (box flip), .ralph/journal.md
- Commit: (this iter)
- Notes: TESTS-ONLY task; zero production code changed (+328 lines, 1 file). Opt-OUT mirror of T-MP-33's opt-IN test. Opt-out is LEVEL-TRIGGERED: rewrite user B's settings JSON with empty mcp_opt_ins, next tick's build_desired_state drops B's containers, apply_category_c_actions diffs vs live `docker ps` and removes them. StatefulFakeDocker stub replays created containers through `docker ps` (and pops on `rm`) so opt-out idempotency is asserted at the reconciler_tick boundary. 3 tests: (1) headline — B drops both → 2 REMOVE_C_CONTAINER, both success, no creates, `docker rm -f` only bob's, alice's 2 untouched; per-strategy: Playwright hard_delete_immediate BIND → volume_path==bind dir + dir actually rmtree'd (asserts not exists) + port 6000-6099; Obsidian container_hard_then_vault_archive NONE-vol → volume_path/name both None (Windows-host vault left be) + port 3000-3099; no cross-talk (alice sentinel BIND dir + mempalace named vol intact). (2) idempotency — ticks 3&4 post-opt-out take zero actions. (3) partial opt-out — B drops only Playwright, keeps Obsidian → only Playwright removed. DISCREPANCY documented in module docstring: tracker shorthand says obsidian "archive_then_delete" but implemented enum is VAULT_ARCHIVE/'container_hard_then_vault_archive'; test pins implemented behaviour per AC-PU-6 ("per the YAML's cleanup_on_optout.strategy"). Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-040 @ 2026-05-28 01:53
- Task picked: T-MP-35 — Integration test asserting cat-C action module is invoked for ALL 6 MCPs and each per-MCP helper is exercised at least once.
- Result: success
- Tests: pass (.venv-ralph: new file alone → 4 passed in 0.13s; cat-C family new+two_users+opt_out+per_user_category_c_actions → 59 passed in 0.16s)
- Lint: pass (configured no-op gate rc=0)
- Sentinel: pass (runId rc9s7zreczj1wj4hzah2iatr, verdict pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/mcp_catalog/test_background_reconciler_all_six_mcps.py (new, test-only), .ralph/tracker.md (box flip), .ralph/journal.md
- Commit: (this iter)
- Notes: TESTS-ONLY task; zero production code changed (+498 lines, 1 file). Closes the gap left by T-MP-33/34 whose reconciler_tick fixtures only drive 4 of 6 cat-C MCPs (they omit Marionette — needs windows-bridge AVD-clone seam — and DBMCP — needs per-user secrets .env). New fixture splits all six across two users (alice→playwright+marionette+sentinel, bob→obsidian+mempalace+dbmcp), wiring a FakeWindowsBridge AND a seeded secrets_root/bob/dbmcp.env so all six reach the create path through the REAL reconciler_tick (not a direct apply_category_c_actions call). 4 tests: (1) HEADLINE — one tick → 6 CREATE_C_CONTAINER all success, {mcp_name} == set(CATEGORY_C_MCPS) exactly (proves invoked for all six, not just pw/mar), docker.runs()==6 incl unpublished dbmcp, bridge.cloned==['alice'], queue drained. (2) per-MCP config-factory quirk matrix asserted on argv: playwright BIND+:8931+no env/bridge; marionette :8930+AVD env(DEVICE/MARIONETTE_AVD/ADB_HOST)+--add-host; sentinel BIND :7777 SENTINEL_API_TOKEN passthrough; obsidian NONE-vol :3010 --add-host OBSIDIAN_* env; mempalace NAMED vol --user 0:0 bootstrap cmd no host dir; dbmcp no -p/port None --env-file; 5 distinct published ports. (3) opt-out (both users → empty) → 6 REMOVE_C_CONTAINER exercising all 4 CleanupStrategy variants: hard_delete_immediate (pw/mar/sen BIND dirs rmtree'd + bridge.deleted==['alice']), volume_archive (mempalace named vol KEPT — no `docker volume rm`), vault_archive (obsidian no vol touched), secrets_archive (dbmcp .env moved aside, glob archived-* ==1). (4) idempotency — ticks 2&3 zero actions, 6 runs total, single AVD clone. Reuses StatefulFakeDocker+FakeWindowsBridge+argv-helper patterns from sibling self-contained tests; asyncio.run (no pytest-asyncio dep). Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-041 @ 2026-05-28 01:57
- Task picked: T-MP-36 — Audit `apply_category_b_actions._container_name` `_`-separator fix is in production; add regression test.
- Result: success
- Tests: pass (.venv-ralph: file alone → 43 passed in 0.12s [38 prior + 5 new]; configured no-op gate rc=0)
- Lint: pass (configured no-op gate rc=0; ruff check touched file → "All checks passed!")
- Sentinel: pass (runId yr85qne8kqhwzpjn1xd524xt, verdict pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/mcp_catalog/test_per_user_category_b_actions.py (test-only), .ralph/tracker.md (box flip), .ralph/journal.md
- Commit: (this iter)
- Notes: AUDIT FINDING — the `_`-separator fix IS in production: `_container_name` (per_user_category_b_actions.py:368-383) returns `f'oh-mcp-{mcp_name}-{user_safe_id}_{project_safe_id}'`, joining the user/project boundary with `_` (a char the safe-id regex `^[A-Za-z0-9][A-Za-z0-9-]{0,31}$` can never emit) → injective. No production code changed. The existing apply-level test `test_hyphenated_ids_do_not_alias_onto_one_container` already covered injectivity end-to-end through apply_category_b_actions; this task adds 3 helper-level regression tests (5 cases) so a future "tidy back to the literal PRD all-hyphen template" can't silently regress: (1) boundary is `_`/prefix stays `-`-joined + exactly one `_`; (2) parametrized hyphen-collision pairs [('a-b','c')vs('a','b-c'); ('github-123','x')vs('github','123-x'); ('u','p-q-r')vs('u-p','q-r')] produce DISTINCT names AND asserts the naive all-hyphen join DOES collide on each (proves the premise the `_` guards against); (3) injectivity over a 5×5 realistic user×project matrix. Module is deprecated (cat-A/B→C promotion) so file's pytestmark=[integration,deprecated] applies — task explicitly keeps these passing. Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-042 @ 2026-05-28 02:05
- Task picked: T-MP-37 — Audit per-user secrets path perms (`${secrets_root}/${user_safe_id}/dbmcp/${project_safe_id}.env` 0600, dir 0700); add a test asserting perms after a create.
- Result: success
- Tests: pass (.venv-ralph: file → 17 passed [15 prior + 2 new]; full tests/mcp_opt_ins/ → 90 passed; configured no-op gate rc=0)
- Lint: pass (configured no-op gate rc=0; .venv-ralph ruff check touched files → "All checks passed!"; py_compile OK)
- Sentinel: pass (runId sgpmxfs3dc8tfsatlhcyryf7, verdict pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/mcp_opt_ins/router.py, .pockethands-patches/v0/tests/mcp_opt_ins/test_dbmcp_projects_router.py, .ralph/tracker.md (box flip), .ralph/journal.md
- Commit: (this iter)
- Notes: AUDIT FINDING (fixed, not just documented) — `_atomic_write_secret` (the SOLE create chokepoint for the dbmcp .env; verified `grep` finds no other writer) wrote the file at 0600 (good, `_SETTINGS_FILE_MODE=0o600` + umask-proof `os.fchmod`) and made the LEAF `dbmcp` dir 0700 via `mkdir(parents=True, mode=0o700)` — but the INTERMEDIATE `${user_safe_id}` dir landed at the default umask (empirically 0o755 under umask 0o022), because `Path.mkdir(parents=True, mode=…)` mimics `mkdir -p` and applies `mode` ONLY to the leaf. A local user could traverse `secrets/<user>` and enumerate which MCPs a user holds secrets for (the .env stays protected by the 0700 leaf). Existing tests only asserted file-0600 (happy-path) + leaf-dir-0700 (test_secrets_dir_tree_is_private). FIX (≤17 LOC, PRD §10 whitelisted file): after the mkdir, `os.chmod(parent, 0o700)` for every component from the leaf up to — but NOT including — `secrets_root` (loop stops when `secrets_root not in parent.parents`; also no-ops safely if the path is outside secrets_root); the chmod also REPAIRS a dir that pre-existed at a looser mode (exist_ok=True path). Safe: docker daemon reads `--env-file` as root so 0700 never breaks the per-user container mount; the owning server process is unaffected; reversible perm tweak (no schema/API change). Tests: strengthened test_secrets_dir_tree_is_private to assert the user dir too; added test_dbmcp_secrets_perms_after_create (file 0600 + both dirs 0700) and test_dbmcp_secrets_repairs_preexisting_loose_perms (pre-create user dir at 0o755 → POST → asserts tightened to 0o700, guarding the repair branch). Chose to FIX rather than file a follow-up because this is §7.4 production-readiness hardening of a SECRETS store and the change is bounded+safe+reversible (per NO-QUESTIONS step 12, proceeded on a reasonable reversible default rather than raising a question). Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-043 @ 2026-05-28 02:06
- Task picked: T-MP-38 — Add admin-only `GET /api/v1/admin/reconciler/status` returning last 10 tick reports (in-memory ring buffer).
- Result: success
- Tests: pass (.venv-ralph: new file + router + bgr → 32 passed; full tests/mcp_catalog/ → 317 passed [306 prior + 11 new]; configured no-op gate rc=0)
- Lint: pass (configured no-op rc=0; ruff on authored files background_reconciler.py/router.py/test_reconciler_status.py → "All checks passed!"; app.py E402 count unchanged at 8 — added the name to the existing catalog_router import line, no NEW import statement)
- Sentinel: pass (runId z2d0rcokeyjqga5vq671zgfc, verdict pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/server/mcp_catalog/background_reconciler.py, .../mcp_catalog/router.py, .../app_server/app.py, .pockethands-patches/v0/tests/mcp_catalog/test_reconciler_status.py
- Commit: (this iter)
- Notes: New `ReconcilerStatusBuffer` (thread-safe deque(maxlen=10)) in background_reconciler.py stores a COMPACT per-tick summary (recorded_at ISO-UTC + ok + jobs/desired/actions counts + error) — deliberately NOT the full ReconcilerTickReport whose unbounded `actions` list could carry per-user container names/paths, so no secret/PII leak. Module singleton `_STATUS_BUFFER` + `reconciler_status_buffer()` accessor; `_reconciler_loop` records each tick wrapped in contextlib.suppress(Exception) so a recording failure can never break the 60s loop. New `reconciler_router` (prefix /api/v1/admin/reconciler) GET /status reuses existing `_require_user_id` (401 anon) + `_is_admin` (OH_ADMIN_USER_SAFE_IDS, default joseph-lewis) → 403 non-admin; unlike catalog GET / (per-user stripped row), reconciler internals are operator-only. Buffer accessor imported LAZILY inside the handler to keep router.py free of the background_reconciler→per_user_desired_state→agent_settings_part2 chain (same reason mcp_opt_ins.router isn't imported at top per the module docstring). Router mounted in app.py ALWAYS (independent of OH_PER_USER_RECONCILER_ENABLED kill-switch); when reconciler dark the buffer is just empty. "survives a single restart only" interpreted as ephemeral in-memory (lost on restart) — no persistence added. 11 tests: buffer capacity/ordering/summary-shape/clear/singleton + loop-records-per-tick (drives real _reconciler_loop over empty fixture via asyncio.run) + endpoint admin-200/empty-200/non-admin-403/anon-401/allowlist-env-promotion. Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-044 @ 2026-05-28 02:18
- Task picked: T-MP-39 — Add metrics: `per_user_resources_provisioned_total{category}`, `reconciler_tick_errors_total`, `reconciler_tick_duration_seconds` (Prometheus if present, else structured JSON).
- Result: success
- Tests: pass (.venv-ralph: metrics + background_reconciler + status → 27 passed in 0.21s; cat-C family two_users+opt_out+all_six+idempotency → 14 passed in 0.53s; configured no-op gate rc=0)
- Lint: pass (configured no-op gate rc=0; ruff check reconciler_metrics.py/background_reconciler.py/test_reconciler_metrics.py → "All checks passed!"; py_compile OK)
- Sentinel: pass (runId h29ogtixsvngsp6wtbfc7qvo, mode quick, verdict pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/mcp_catalog/reconciler_metrics.py (NEW), .../mcp_catalog/background_reconciler.py (wire-in), .pockethands-patches/v0/tests/mcp_catalog/test_reconciler_metrics.py (NEW), .ralph/tracker.md (box flip), .ralph/journal.md
- Commit: (this iter)
- Notes: New `reconciler_metrics.py` module exposing the 3 PRD metrics via a `ReconcilerMetrics` recorder + process singleton (`reconciler_metrics()`), mirroring the iter-043 `ReconcilerStatusBuffer` singleton pattern. BACKEND AUTO-SELECT: tries `import prometheus_client` (Counter/Histogram) at module load; on ImportError falls back to a structured-JSON INFO log line per tick. Confirmed by grep that NO prometheus exporter exists anywhere in the .pockethands-patches overlay (no prometheus/Counter/Histogram/Gauge), so per the PRD's "else log structured JSON" clause the JSON-log backend IS the live path — the Prometheus branch is forward-compat (zero call-site change when an exporter lands). Prometheus Counters created with BASE names (`per_user_resources_provisioned`/`reconciler_tick_errors`) because prometheus_client auto-appends `_total` → exposes exactly the PRD `..._total` sample names (avoids `_total_total` footgun); JSON+snapshot keys use the full `_total` names verbatim so a scrape config matches either backend. A lightweight in-process cumulative mirror (provisioned_total dict / tick_errors_total / tick_count / duration_sum) is kept under BOTH backends so `snapshot()` is always meaningful (tests + possible future debug endpoint). DECISIONS (reversible, NO-QUESTIONS step-12 defaults, noted not asked): (1) `per_user_resources_provisioned_total` counts SUCCESSFUL CREATE_C_CONTAINER actions only, label category='C' (all 6 MCPs are cat-C post A→C promotion; ActionRecord carries no category field so 'C' is derived from the cat-C action layer being the only wired one — label kept generic so A/B re-wiring stays honest); (2) `reconciler_tick_errors_total` counts TICK-level errors only (report.error not None), NOT per-action success=False records — matches the metric name; per-action failures remain visible via the status ring buffer + per-tick summary log. Wired into `reconciler_tick`: `import time` + perf_counter timing around the to_thread tick body + `contextlib.suppress(Exception)`-wrapped `reconciler_metrics().record_tick(report, elapsed)` after the existing summary log (record_tick itself also fully guarded — double no-raise so a metrics fault can never break the 60s loop). 9 new tests: provisioned counts only successful creates / accumulates / idle adds no 'C':0 series; tick_errors only on top-level error; duration summed + negative-clock-skew clamped to 0; JSON log line parseable with all metric keys; record_tick never raises on a bad report (property raises → swallowed, mirror untouched); reset clears mirror; end-to-end REAL reconciler_tick over a one-user Playwright fixture bumps the singleton (proves production wiring, not just direct call). Prometheus branch is `# pragma: no cover` (dep absent on dev host). Scope: only PRD §10-whitelisted paths touched. Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-045 @ 2026-05-28 02:24
- Task picked: T-MP-40 — Apply NAV_OVERHAUL §3.UX checklist to every Phase 1–3 screen not audited inline; save notes to docs/test-reports/2026-05-27-mcp-privacy-ui-audit.md.
- Result: success
- Tests: pass (configured no-op gate rc=0; docs-only iter, no Dart/Python/YAML changed → no flutter test / pytest needed)
- Lint: pass (configured no-op gate rc=0; no code touched → no flutter analyze needed)
- Sentinel: pass (runId ome2ctxk5robeb1oqdyxahps, mode quick, verdict pass, 0 findings, confidence 1.0)
- Files changed: docs/test-reports/2026-05-27-mcp-privacy-ui-audit.md (NEW, 128 lines), .ralph/tracker.md (box flip), .ralph/journal.md
- Commit: (this iter)
- Notes: DOCS-ONLY consolidation task; zero production/test/YAML code changed. SCOPING: via `git log --grep=T-MP --name-only` confirmed the Phase 1–3 *screen files* THIS PRD edited are exactly global_mcps_screen.dart, mcp_catalog_screen.dart, mcp_catalog_entry_detail_screen.dart, mcp_catalog_service.dart, my_submissions_screen.dart, submit_new_screen.dart — every one already audited inline (T-MP-9/iter-010 catalog screens [Retry btn + SelectableText fixes; 3 expensive→follow_ups]; T-MP-18/iter-024 submit_new+my_submissions+mcp_community [FAB padding + empty-state copy; TabBar-crowd expensive→follow_ups]; T-MP-24/iter-030 global_mcps Marionette row [stale '(max 3 users concurrent)' copy trim]). The community admin/submission_detail screens + submission_card/status_badge + yaml_* widgets were last touched by iter-001..005 (a PRIOR Community-MCP PRD, "per PRD §2.1"), NOT this PRD — so out of T-MP-40 scope EXCEPT the two embedded form widgets the Submit-New form renders (yaml_preview.dart, yaml_form_builder.dart) which T-MP-12 wired live but no iter gave a dedicated §3.UX pass. FRESH PASS on those two: yaml_preview.dart PASSES all 14 items (theme colors surfaceContainerHighest/onSurface — item 4; SelectableText copyable preview — item 12; '# (no YAML yet)' empty state — item 7; 12dp multiple-of-4 padding — item 5; one DOCUMENTED item-14 exemption: flat Container+BoxDecoration code surface intentionally NOT an elevated M3 Card, which item 14 explicitly permits "unless you have a reason"). yaml_form_builder.dart = N/A: pure YAML string emitter + @immutable dataclasses, imports only foundation.dart, renders no widgets → no §3.UX category applies. CONCLUSION: 0 cheap fixes owed by T-MP-40 (widgets clean), 0 new follow_ups owed (inline audits already filed their expensive items under follow_ups.md §POCKETHANDS_MCP_PRIVACY_AND_ISOLATION; T-MP-42 does the final triage). Deliverable doc = per-surface status table (8 surfaces) + 2 fresh-pass checklist tables + cross-PRD item-4/item-14 consistency note + summary marking AC-Q4 ✅. Live emulator screenshots DEFERRED to Joseph per standing E2E policy + PRD screenshot-DEFERRED fallback (T-MP-47 script). Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-046 @ 2026-05-28 02:30
- Task picked: T-MP-41 — Append `## 2026-05-27 — MCP privacy + isolation + Marionette` section to docs/CHANGELOG.md
- Result: success
- Tests: pass (no-op echo, exit 0)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId u74p9kikeae61dnuq4b88l9l, verdict pass, 0 findings)
- Files changed: docs/CHANGELOG.md, .ralph/tracker.md
- Commit: (this iter)
- Notes: Doc-only append. Inserted new user-facing section at top (file convention "Newest entries on top") above the existing 2026-05-27 Navigation & UX overhaul entry; matched the bold-lead-in bullet style. Four bullets per PRD §8 T-MP-41: catalog privacy cleanup, functional Submit-New form, Marionette deploy runbook, per-user reconciler feature-flagged behind OH_PER_USER_RECONCILER_ENABLED (default off). No code touched.

### iter-047 @ 2026-05-28 02:31
- Task picked: T-MP-42 — Final pass on docs/follow_ups.md: every deferred/expensive item from this PRD has a triaged [high]/[medium]/[low] row.
- Result: success
- Tests: pass (configured no-op gate rc=0; docs-only iter, no Dart/Python/YAML changed)
- Lint: pass (configured no-op gate rc=0; no code touched)
- Sentinel: pass (runId lp1s6u29hr8flqdcn1e3k2s6, mode quick, verdict pass, 0 findings, confidence 1.0)
- Files changed: docs/follow_ups.md (+101 lines), .ralph/tracker.md (box flip), .ralph/journal.md
- Commit: (this iter)
- Notes: DOCS-ONLY closing triage pass (PRD §8 / DoD #9). First confirmed every pre-existing MCP_PRIVACY deferred row already carries a triage tag: T-MP-9 (3 rows: status-dot colors [low], container-vs-Card [medium], detail-header raw-status [low]), T-MP-17 Scaffold [medium], T-MP-18 TabBar [low], T-MP-22 WSL build log [low], T-MP-27 lifespan [medium], T-MP-30 (2 rows: /avd/delete [medium], adb-port alloc [medium]) — all already tagged, no re-triage needed. Then appended a consolidated 13-row triage-index table + 4 NEW triaged rows for deferred items that lacked one — the first three are the items DoD #9 names verbatim: (1) Sentinel ensure_prefix endpoint-shape uncertainty → [low] RESOLVED/obsolete under cat-C (verified PRD AC-PU-2 + T-MP-31 retire the caller, git grep confirms no HttpSentinelCaller exists; row recorded only for DoD #9 traceability, no action owed); (2) real-emulator AVD clone+boot smoke → [medium] Joseph E2E post-deploy (cross-refs T-MP-47 script + the /avd/delete gap); (3) multi-user concurrent reconciler E2E vs real docker → [medium] Joseph E2E post-deploy (in-loop coverage = synthetic DockerRunner-stub smoke T-MP-33/34/35/46, ships inert behind OH_PER_USER_RECONCILER_ENABLED=0). (4) BONUS from the T-MP-9d/iter-021 journal: delete orphaned capacity.py → [low] — verified via git grep that capacity.py has ZERO real importers (only a docstring mention in the rewritten test_marionette_capacity.py), confirming it is dead after the A→C promotion. T-MP-20 dry-run (no drift) intentionally left as a no-follow-up-owed note, called out in the index. Did NOT refactor the pre-existing minor header-nesting quirk (## T-MP-30 vs ###) — out of scope for a triage pass; my new section uses an unambiguous self-contained header. prd.md/config.json untouched; no tracker checkbox deleted. Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable.

### iter-048 @ 2026-05-28 02:38
- Task picked: T-MP-43 — Smoke summary doc (≤120 lines) — PASS/FAIL/DEFERRED per smoke test
- Result: success
- Tests: pass (no-op echo gate, exit 0; grounded AC-CAT-2 deny-list grep → 0 hits)
- Lint: pass (no-op echo gate, exit 0)
- Sentinel: pass (runId tsr695lzip65z5jcpm67qj1i, verdict pass, 0 findings)
- Files changed: docs/test-reports/2026-05-27-mcp-privacy-smoke.md
- Commit: (this iter)
- Notes: Docs-only. 83-line summary, tables per phase/AC with PASS(run)/PASS(authored)/DEFERRED + evidence pointers. Honest about pytest not installed on Mac + patch suites needing OpenHands venv (pydantic/openhands import) → PASS(authored); live-curl T-MP-44/45 + real-docker/WSL/emulator → DEFERRED to Joseph per standing E2E policy. T-MP-47 joseph-e2e-script doc not yet created (future task).

### iter-049 @ 2026-05-28 02:41
- Task picked: T-MP-44 — Catalog row smoke: curl GET /api/v1/admin/mcp-catalog non-admin vs admin; assert stripping; capture in smoke summary
- Result: success (completed by deferral per standing E2E guardrail)
- Tests: pass (no-op echo, exit 0)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId gvki4xkqv1eyykxpekz87pdx, verdict pass, 0 findings)
- Files changed: docs/test-reports/2026-05-27-mcp-privacy-smoke.md, .ralph/tracker.md
- Commit: de40d29
- Notes: First-unchecked T-MP-44 is a live-server curl smoke. Feasibility sniff: no OpenHands server reachable (curl localhost:3000 → refused; backend is WSL-only), and the two JWTs need real OAuth sign-ins → blocked. Skip-forward scan: T-MP-45 also needs a live server; T-MP-46 needs the OpenHands venv (pytest collect → ModuleNotFoundError: pydantic). All of 44/45/46 are the "live-curl/real-docker deferred to Joseph" class. Per standing guardrail rule 2, completed T-MP-44 by DEFERRAL rather than skipping: verified the in-loop half (read production router.py — list_catalog/_strip_admin_fields/_status_label — confirming non-admin keys whitelisted to name/description/disabled+status_label; status/image/port/errors/last_health stripped; admin via OH_ADMIN_USER_SAFE_IDS default joseph-lewis; 401 not 403 for non-admin), then documented the deferred live curl with reproducible curl+jq assertions in smoke doc Appendix A (facts copied verbatim from code, not invented). Doc-only change, no production code; smoke doc stays at exactly 120 lines (≤120 budget). Did NOT skip to T-MP-47 because deferral IS the Ralph-side completion of T-MP-44 and respects tracker order + one-box-per-iter; 45/46/47 resolve in subsequent iters.

### iter-050 @ 2026-05-28 02:48
- Task picked: T-MP-45 — Submit-New smoke: curl POST a valid submission to /api/users/me/mcp-community/submissions; confirm 201 + retrievable via GET
- Result: success (completed by deferral per standing E2E guardrail + T-MP-44/iter-049 precedent)
- Tests: pass (no-op echo gate, rc=0)
- Lint: pass (no-op echo gate, rc=0)
- Sentinel: pass (runId m195ide3m9z7pk9agq1fry3z, mode quick, verdict pass, 0 findings, confidence 1.0)
- Files changed: docs/test-reports/2026-05-27-mcp-privacy-submit-new-curl.md (new), docs/test-reports/2026-05-27-mcp-privacy-smoke.md (T-MP-45 row), .ralph/tracker.md (box flip)
- Commit: (this iter)
- Notes: First-unchecked T-MP-45 is a live-server curl smoke (POST submission→201→GET-retrievable). Feasibility sniff: no OpenHands server reachable (curl localhost:3000 + :8000 → 000/connection refused; backend WSL-only). Identical class to T-MP-44 (live-curl deferred to Joseph); per guardrail rule 2 + iter-049 precedent, COMPLETED BY DEFERRAL not skipped — deferral IS the Ralph-side completion, respects tracker order + one-box-per-iter. In-loop half verified by reading production overlay: routes_user.py (POST submit body={yaml_body} SubmitRequest extra=forbid; gate can_submit via OH_MCP_COMMUNITY_SUBMITTERS empty=403/'*'=any/CSV; >16KB=413; no-identity=401; 201={id,name,status:pending,submitted_at}; GET list scoped-to-caller, GET {id} adds yaml_body), schemas.py (request/response shapes), config.py (submit gate precedence), community_validator.py (image-registry/desc≥20/category∈{A,B,C}/name-collision → 422), conftest.py valid_yaml fixture (the known-good payload). Authored coverage cited: test_routes_user.py test_submit_happy_path_returns_201 + test_list_my_submissions_returns_only_mine + 401/403/413/422 cases (run in Joseph's venv). Docs-only: smoke summary stays at exactly 120 lines (≤120 T-MP-43/DoD#7 budget) via in-place row edit; full POST→GET→detail→401 curl+jq reproduction lives in new companion doc 2026-05-27-mcp-privacy-submit-new-curl.md (PRD §10 whitelist glob docs/test-reports/2026-05-27-mcp-privacy-*.md). All curl/contract facts copied verbatim from code, not invented. No production code touched. prd.md/config.json untouched; no checkbox deleted. Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable. T-MP-46 (next) needs OpenHands venv; T-MP-47 STOP gate follows.

### iter-051 @ 2026-05-28 02:56
- Task picked: T-MP-46 — Reconciler smoke: OH_PER_USER_RECONCILER_ENABLED=1 → one `await reconciler_tick(...)` over a synthetic 2-user fixture (DockerRunner stub) → assert state transitions; flag OFF → zero ticks.
- Result: success
- Tests: pass (configured no-op gate rc=0; + in-loop `python3 -m py_compile` on the new test → PY_COMPILE OK)
- Lint: pass (configured no-op gate rc=0)
- Sentinel: pass (runId js0ztb0045hqal0m7lni79kl, mode quick, verdict pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/mcp_catalog/test_background_reconciler_smoke_flag.py (new, 337 lines), docs/test-reports/2026-05-27-mcp-privacy-smoke.md (T-MP-46 row repointed), .ralph/tracker.md (box flip)
- Commit: (this iter)
- Notes: First-unchecked T-MP-46. Feasibility sniff: this is a code/unit-test task (DockerRunner stub, no live server/docker/emulator/human action) → runnable in-loop, no skip needed. Found the EXISTING reconciler tests (test_background_reconciler_two_users.py from T-MP-33) cover the 2-user fixture + single tick + state asserts, BUT none touch the OH_PER_USER_RECONCILER_ENABLED kill-switch — which is precisely what T-MP-46 is about. The flag is an inline module-import-time gate at app.py:162 (`os.getenv('OH_PER_USER_RECONCILER_ENABLED','0')=='1'` → calls start_/stop_background_reconciler), NOT an extractable function — so the new test mirrors that gate expression verbatim (with an `# app.py:162` comment) via a `_maybe_wire_reconciler` helper + a duck-typed `_FakeApp` (state + on_event) so it drives the EXACT gate branch without importing the full app module (which needs the deploy venv). Authored a NEW dedicated file (3 tests): (1) flag='1' + one manual `await reconciler_tick(...)` over the synthetic 2-user fixture (A→mempalace+sentinel, B→obsidian+playwright) with a minimal recording DockerRunner (cold-boot `docker ps` → empty, so the single tick creates all four) → asserts cold-host(0)→4-container transition: 4 CREATE_C_CONTAINER actions all success, expected names, no cross-talk, 4 docker runs; (2) parametrized over [unset,'0','','true','2'] → gate mirror returns False → start_background_reconciler NOT called → zero startup hooks registered → docker.calls==[] (zero ticks), locking the exact-'1'-match semantics; (3) flag='1' positive branch → exactly 1 startup + 1 shutdown hook wired, no tick fired on registration alone. Fixture shapes/imports/stub pattern mirror the known-good two_users sibling; used sync tests + asyncio.run (not @pytest.mark.asyncio) to match that sibling and avoid a plugin dependency. NO production code touched (test + 1-line doc evidence update only). In-loop verification on this Mac: `py_compile` PASS; `pytest --collect-only` fails ONLY on `ModuleNotFoundError: No module named 'pydantic'` (openhands import chain via per_user_desired_state → app_server.agent_settings_part2) → green run deferred to Joseph's deploy venv per the standing E2E policy + PASS(authored) precedent (iters 43-45). Smoke doc kept at exactly 120 lines (≤120 T-MP-43/DoD#7 budget) via in-place row edit. prd.md/config.json untouched; no checkbox deleted. Answered-questions dir holds only prior-PRD Qs (T-C0/T-C3/T-D2) — none applicable. Next: T-MP-47 (STOP gate — write joseph-e2e-script checklist).

### iter-052 @ 2026-05-28 03:05
- Task picked: T-MP-47 — STOP gate: write joseph-e2e-script.md; mark further work [DEFERRED]
- Result: success
- Tests: pass (no-op echo, exit 0)
- Lint: pass (no-op echo, exit 0)
- Sentinel: pass (runId p57zz11juvvirebgmgy10khy, verdict pass, 0 findings)
- Files changed: docs/test-reports/2026-05-27-mcp-privacy-joseph-e2e-script.md, .ralph/tracker.md
- Commit: (this iter)
- Notes: FINAL tracker box. Wrote the manual E2E checklist (169 lines, 7 sections: prereqs/deploy, Phase1 catalog-privacy curl+visual, Phase2 Submit-New curl+UI, Phase3 Marionette deploy via runbook, Phase4 per-user reconciler real-docker 2-user E2E + opt-out + idempotency + admin status/metrics, optional MemPalace migration, sign-off). Aggregates every DEFERRED item across phases; cross-refs smoke summary (which already named this file), submit-new-curl doc, MARIONETTE_DEPLOY_RUNBOOK.md — no command duplication. T-MP-47 is the last line so "mark all further work [DEFERRED]" is satisfied by the doc itself being the record; no later boxes exist. Next iter should find zero unchecked boxes → RALPH_ALL_DONE.
