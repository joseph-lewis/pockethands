# PocketHands — MCP Catalog Privacy, Isolation, Submit-New & Marionette Deploy

> **Status:** Draft for Ralph
> **Created:** 2026-05-27
> **Author:** Joseph (drafted by Claude after a two-agent recon pass over the MCP catalog UI, the per-user isolation code, and the Marionette build artefacts)
> **Estimated iters:** 60–85 (this is large — Ralph: it's intentionally split into 5 phases that can ship independently)
> **Track:** Privacy / Multi-tenancy / Polish
> **Pre-emptive smoke-test policy:** Joseph runs the full E2E afterwards. Ralph: just verify each phase builds + unit-tests pass + a short smoke test (curl / single-button-tap) per task. No exhaustive end-to-end testing inside the Ralph loop.

---

## 1. Why this PRD exists

PocketHands is about to be used by people who are not Joseph. A two-agent recon found four classes of problems that block that:

### Problem A — Catalog leaks private project names + raw infra strings (PUBLIC-FACING BUG)
- `pockethands/mcp-catalog/dbmcp.yml:6` description is `DBMCP — SQL Server bridge for MVR / Hub2One / project DBs`. A new public user has no idea what MVR or Hub2One is. Rendered verbatim on the catalog row (mcp_catalog_screen.dart:522).
- The catalog row subtitle includes `entry.status` which is the **raw `docker ps` `{{.Status}}` string** ("Up 4 days (healthy)", "Restarting (1) 30 seconds ago"). That's an admin-view detail, not a user-facing health indicator (mcp_catalog_screen.dart:516 + reconciler.py:281-318).
- No curated "Active/Inactive" toggle — just whatever docker says.

### Problem B — "Submit New MCP" is a UI-only skeleton (FEATURE LOOKS WIRED, ISN'T)
- `pockethands/lib/features/settings/mcp_community/screens/submit_new_screen.dart:23-61` renders a YAML preview of a hardcoded `_placeholder` constant. Body text on line 53-55: *"The form will be wired up in a subsequent iteration."*
- The server endpoint (`POST /api/users/me/mcp-community/submissions`) AND the Dart service method (`mcp_community_service.dart:202 create()`) both exist and work — nothing in the UI calls them.
- Result: from the user's perspective the "Submit New" tab is broken (no submit button).
- Standalone route `SubmitNewScreen.routePath = '/settings/mcp-community/submit'` is registered in app.dart:247 but NEVER `pushNamed`d by anything → ALSO orphaned (W-class finding).

### Problem C — Per-user MCP isolation is half-built (BIGGEST RISK)
- The architecture is correct: `pockethands/mcp-catalog/*.yml` each declare an `isolation:` block with category A/B/C/D + per-user-resource templates + cleanup strategies.
- Server code for the per-user reconciler IS WRITTEN: `.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_desired_state.py` + `per_user_category_{a,b,c,d}_actions.py` (~1200 LOC, fully unit-tested).
- **None of it is invoked from production.** No background task in `app_server/app.py` calls `build_desired_state()` or `apply_category_*_actions()`. The `catalog_router.reload_catalog` endpoint only runs Phase-1 (the YAML→one-shared-container reconciler).
- Today: ONE shared `oh-mcp-sentinel`, ONE shared `oh-mcp-obsidian`, ONE shared `oh-mcp-mempalace`, ONE shared `oh-mcp-dbmcp`, ONE shared `oh-mcp-playwright`. Per-user isolation depends entirely on the `X-User-Id` HTTP header in each request, which the third-party MCP servers may or may not honor.
- **Two-user race scenarios confirmed possible today:**
  - Two users running Playwright E2E tests → same Chromium tab → race + cross-talk.
  - Two users mining MemPalace → same chroma.sqlite3 → exactly the "Cursor is open, skip" lock pattern we already saw (KNOWLEDGE_HEALTH_EMULATOR_VERIFICATION.md follow-up #2).
  - User A's Sentinel project listing leaks to user B if user B knows / guesses the prefix.
  - User A's DBMCP `.env` credentials are written per-user, but the running container has a shared `DBMCP_TARGETS` from server `.env`.

### Problem D — Marionette MCP is undeployed (REQUIREMENT, MISSING)
- The PRD that introduced Marionette declared per-user Android emulator with cloned AVDs (`pockethands/mcp-catalog/marionette.yml:1-33`, category C).
- Full implementation present: Dockerfile (Dart-SDK + supergateway, builds successfully), Windows-host bridge (`windows_bridge/main.py` — 333-line FastAPI service that clones AVDs + starts emulators), action module `per_user_category_c_actions.py` (handles both Playwright + Marionette with full cleanup + rollback), capacity ceiling enforcement (`marionette.yml:31-32 max_concurrent_users: 3`), and unit tests (`test_marionette_capacity.py` etc.).
- **`docker ps` on WSL today does not show `oh-mcp-marionette`.** It's never been launched in production. The Windows bridge has never been deployed. The AVD template `AVD_TEMPLATE_Pixel6API34` has never been built on the Windows host.
- Net effect: every place the project documentation says "test with Marionette" (e.g. e2e-testing rule, several PRDs) is a no-op.

These four problems combine: a public user opening the catalog today sees private project names ("MVR/Hub2One"), raw docker output, a broken Submit-New tab, no Marionette in the list of MCPs, and — if they actually used any MCP concurrently with another user — would get cross-user data leakage or session collisions. **This PRD fixes all four.**

---

## 2. Scope fences (Ralph: READ CAREFULLY — this PRD spans Flutter, server-overlay Python, Docker, and Windows-host bridge wiring)

### In scope
- **Flutter UI changes** under `pockethands/lib/features/settings/mcp_catalog/**`, `pockethands/lib/features/settings/mcp_community/**` (the broken Submit New form + the catalog row cleanup).
- **Server-side overlay edits** under `.pockethands-patches/v0/openhands/server/mcp_catalog/**` and `.pockethands-patches/v0/openhands/server/app_server/app.py` (the background reconciler task wiring + the API field-stripping for non-admin users).
- **Catalog YAML edits** under `pockethands/mcp-catalog/*.yml` — specifically scrubbing private project names from `description:` fields.
- **Marionette deploy** — wire the Marionette MCP into the running catalog (Phase 3); deploy the Windows bridge as a Windows service (Phase 3); build the AVD template on the Windows host (Phase 3).
- **Per-user reconciler integration** — Phase 4 wires the dormant `apply_category_{a,b,c,d}_actions` modules into a background task in `app.py` so per-user containers/volumes/AVDs actually get provisioned on opt-in. This is the largest piece and ships independently of Phases 1–3.
- **Widget tests** for the new Submit New form + Marionette catalog row.
- **Unit tests** for the new background reconciler-tick task (use the existing `tests/mcp_catalog/test_per_user_*` patterns).
- **Smoke tests only** — per Joseph's standing instruction, full E2E is out of scope inside the Ralph loop. Ralph: curl-test new endpoints; tap-test new UI; verify `docker ps` shows new containers; STOP. Joseph runs the multi-user e2e himself afterward.

### Out of scope (DO NOT TOUCH)
- ❌ **No edits to ANY Python file on the Mac.** Per AGENTS.md rule 1, backend Python is WSL-only. **EXCEPTION:** the overlay patches under `.pockethands-patches/v0/openhands/server/**` ARE the supported "edit on Mac, scp + rebuild image" path — Ralph: that's a normal commit + push, and the image rebuild is a separate Joseph-run deploy task (DEFER deploy to Joseph).
- ❌ **No edits to upstream OpenHands core** outside `.pockethands-patches/v0/openhands/server/` overlay paths.
- ❌ **No new MCPs.** This PRD touches the 6 existing entries (sentinel, obsidian, mempalace, dbmcp, playwright, marionette). Don't add a 7th MCP "while you're in there."
- ❌ **No Riverpod / state-mgmt refactors.** Use existing providers as-is.
- ❌ **No package bumps in pubspec.yaml.**
- ❌ **No PocketHands navigation work.** That's `POCKETHANDS_NAV_OVERHAUL.md` (queued separately). If you find a nav bug, file a follow-up — DON'T fix here.
- ❌ **No OAuth / auth work.** That's `POCKETHANDS_OAUTH_HARDENING.md` (already shipped).
- ❌ **No new dependencies on the Windows host machine.** The Windows bridge already has its setup script; don't add a second one.

### META-FENCE check
If Ralph thinks a scope fence here genuinely prevents legitimate progress (e.g. Phase 4 needs an `app.py` edit Joseph hasn't authorised, or a YAML schema change to support new isolation metadata), follow `loop_body.md`'s meta-fence-check protocol: write the proposed widening to `.ralph/pending_question.md` with `user_blocking`, halt, wait for oracle.

---

## 3. Acceptance criteria (numbered — Ralph checks off each)

### Catalog UI privacy (Phase 1)
- AC-CAT-1. The MCP Catalog list row no longer displays raw `docker ps` `{{.Status}}` strings. Replaced with a curated **`Active` / `Inactive` / `Restarting` / `Disabled`** chip computed server-side from `status.toLowerCase()`.
- AC-CAT-2. The catalog list row no longer displays Joseph-specific project names. Specifically: `dbmcp.yml`'s `description` field is rewritten to `"SQL Server bridge — connect your own SQL Server databases"`. The current substring "MVR / Hub2One" appears nowhere in any catalog YAML's `description:`. Verified via `git grep -E '(MVR|Hub2One|alerc8|MVRAssist)' pockethands/mcp-catalog/*.yml` returning zero hits.
- AC-CAT-3. Admin-only fields (`image`, `port`, raw `status`, `errors`, `last_health` timestamp) are hidden from non-admin users. Add a server-side response-filter that strips these fields based on the `isAdminProbeProvider` semantics (server check `admin_login in OPENHANDS_ADMIN_LOGINS`). Admin users still see the full payload via an `?include_admin=1` query param (or always — Ralph's choice).
- AC-CAT-4. The catalog row shows ONLY: name, one-line user-friendly description, the Active/Inactive chip. No port number, no image hash, no raw docker string, no last-health-timestamp.

### Submit New MCP form (Phase 2)
- AC-SUB-1. `submit_new_screen.dart` renders a real form: name (TextField, regex validated against the catalog schema), description (TextField, max 200 chars), image (TextField — Docker image ref OR "build-locally"), port (TextField, integer validated 1024–65535), category (Dropdown: A/B/C/D with help text), and a "Generate YAML preview" button that runs the existing `YamlFormBuilder.build(...)` and shows the preview below.
- AC-SUB-2. A "Submit" button at the bottom POSTs to `mcpCommunityServiceProvider.create(yamlBody: ...)`. Handles 401/403/409/422/429 with SnackBars per the existing service contract.
- AC-SUB-3. On success, the form clears and a SnackBar shows "Submission received — review pending. View it in 'My Submissions'." Tapping the SnackBar action `pushNamed`s to `MySubmissionsScreen`.
- AC-SUB-4. The standalone `SubmitNewScreen.routePath = '/settings/mcp-community/submit'` is no longer orphaned — at least one in-app surface `pushNamed`s it (Ralph's choice: add a "Request a new MCP" button to the catalog list screen, OR add a "+" FAB on the My Submissions tab).
- AC-SUB-5. Widget test: form validation rejects bad input (empty name, port=80, port=99999, duplicate-name response with mocked 409); valid input calls the service `create()` exactly once.


### Marionette deploy (Phase 3)
- AC-MAR-1. `oh-mcp-marionette` is in the running Phase-1 reconciler output. After `POST /api/v1/admin/mcp-catalog/reload`, `docker ps` on WSL shows `oh-mcp-marionette` either running (if at least one user has opted in) or available-to-launch (if no opt-ins yet). Ralph: it's OK if no container is running until the per-user reconciler from Phase 4 actually provisions one — this AC is satisfied by the YAML being valid + the reconciler not erroring on it.
- AC-MAR-2. `pockethands/mcp-catalog/marionette.yml` validates clean under `tests/mcp_catalog/test_catalog_files.py` (it already does — confirm).
- AC-MAR-3. The Windows bridge service deployment instructions are committed to `docs/MARIONETTE_DEPLOY_RUNBOOK.md` — short doc (≤80 lines) summarising: install `windows_bridge/main.py` as a Windows service via NSSM or scheduled task, generate `WINDOWS_BRIDGE_TOKEN`, build the AVD template `AVD_TEMPLATE_Pixel6API34` once. Joseph executes the deploy himself; Ralph just writes the runbook. **This satisfies the "Marionette is reachable in the catalog" requirement without requiring Joseph to do a separate ad-hoc deploy task.**
- AC-MAR-4. The Marionette catalog row in the Flutter UI renders the same chips/cleanup as every other MCP (no special-casing). Verified via a widget test that pumps the catalog list with a stub entry for Marionette and asserts the row is present + tappable.

### Per-user reconciler wiring (Phase 4 — the big one)
- AC-PU-1. A background async task in `.pockethands-patches/v0/openhands/server/app_server/app.py` (or a sibling module) runs every 60s and does: (a) drains `/data/openhands/reconciler-queue.json` jobs; (b) calls `per_user_desired_state.build_desired_state(settings_dir, catalog_dir)`; (c) calls `apply_category_{a,b,c,d}_actions(...)` with inspected state. Wrapped in a top-level try/except so an exception in one tick can't crash the server. Logs every action taken.
- AC-PU-2. The `SentinelCaller` protocol gets a real implementation (`HttpSentinelCaller`) that POSTs to `oh-mcp-sentinel:8901/v1/projects/{prefix}/ensure` or similar — Ralph: pick the exact Sentinel ensure-prefix endpoint from `sentinel`'s actual API (check `https://github.com/...` or the running container). If Sentinel has no such endpoint, file a follow-up in `docs/follow_ups.md` and stub `HttpSentinelCaller` to no-op.
- AC-PU-3. The `WindowsBridgeCaller` protocol gets a real implementation (`HttpWindowsBridgeCaller`) that POSTs to `${WINDOWS_BRIDGE_URL}/avd/clone` etc. Reads `WINDOWS_BRIDGE_URL` + `WINDOWS_BRIDGE_TOKEN` from env.
- AC-PU-4. End-to-end smoke test: a synthetic 2-user scenario where user A opts into MemPalace and user B opts into Playwright (different categories). After one reconciler tick: (a) user A has a per-user palace dir under `/data/mempalace/${user_safe_id_a}/`; (b) user B has an `oh-mcp-playwright-${user_safe_id_b}` container in `docker ps`; (c) no cross-talk in either direction.
- AC-PU-5. Idempotency: running the reconciler tick 3 times in a row with no opt-in changes results in exactly the same state. Verified by unit test (re-use `test_reconciler_idempotency.py` pattern).
- AC-PU-6. Opt-OUT cleanup works: if a user un-opts a category-C MCP, the tick removes their container + volume. Verified by unit test.

### Code quality (all phases)
- AC-Q1. `flutter analyze` returns zero NEW warnings on touched files.
- AC-Q2. `pytest tests/mcp_catalog/` passes (full module). The Phase-4 work adds ≥3 new tests for the background task + the two new HTTP callers.
- AC-Q3. `flutter test` passes for all touched widget tests.
- AC-Q4. Per the §3.UX checklist from `POCKETHANDS_NAV_OVERHAUL.md`, every screen touched in Phase 1/2 also passes the cheap-fix audit (no overflow, theme colors, tooltips on icon buttons, etc). Apply fixes inline.

---

## 4. Tasks — Phase 1: Catalog UI privacy (~8–12 iters)

### YAML description scrub
- T-MP-1. Rewrite `pockethands/mcp-catalog/dbmcp.yml` `description:` to a public-friendly string. Suggested wording: `"SQL Server bridge — connect your own SQL Server databases."` Remove any reference to "MVR", "Hub2One", "MVRAssist". (1 commit)
- T-MP-2. Audit every other YAML for project-specific names. The recon found none in others, but Ralph: grep all `description:` fields under `pockethands/mcp-catalog/*.yml` and `builds/**/Dockerfile` for the strings `alerc8`, `MVR`, `Hub2One`, `MVRAssist`, `joseph-lewis`, `BIGSMS`. Anywhere they appear, replace with generic equivalents (`your projects`, `connected databases`, etc.). (1 commit)
- T-MP-3. Add a regression test `tests/mcp_catalog/test_no_private_names.py` that fails if any catalog YAML's `description:` contains the substrings from T-MP-2's deny-list. (1 commit)

### Server-side response shaping (admin vs public)
- T-MP-4. Add helper `_strip_admin_fields(entry: dict, *, is_admin: bool) -> dict` to `.pockethands-patches/v0/openhands/server/mcp_catalog/router.py`. Strips `image`, `port`, `errors`, `last_health` and replaces `status` (the raw docker string) with a `status_label` ∈ `{active, inactive, restarting, disabled}` computed by a `_status_label(raw_status: str, disabled: bool) -> str` pure function. Unit-test the pure function with the docker-string cases from the recon. (1 commit)
- T-MP-5. Wire `_strip_admin_fields` into the `GET /api/v1/admin/mcp-catalog` handler. Detect admin by re-using the same `OPENHANDS_ADMIN_LOGINS` check that `mcp_opt_ins/router.py` uses for `is_admin_probe`. Add a regression test that asserts a non-admin JWT sees `status_label='active'` (not `status='Up 4 hours'`). (1 commit)

### Flutter row simplification
- T-MP-6. Update `McpCatalogEntry` (`mcp_catalog_service.dart:27-62`) to add a `String? statusLabel` field. Parser: prefer `status_label` from the server; if absent (back-compat with older server), derive from `status` client-side using the same `active/inactive/restarting/disabled` table. (1 commit)
- T-MP-7. Update `_EntryTile` (`mcp_catalog_screen.dart:486-546`) to: (a) drop the `port` from the subtitle line 1; (b) replace raw `status` with the `statusLabel` chip (Material 3 `Chip` widget, color from theme); (c) drop the `'last health-check'` subtitle line entirely (the user doesn't care). Keep name + description. (1 commit)
- T-MP-8. Widget test `test/mcp_catalog_screen_privacy_test.dart`: pump the screen with a stub entry whose raw `status='Up 4 hours (healthy)'` and `port=8901`; assert the rendered row contains `'Active'` and does NOT contain `'Up 4 hours'` OR `'8901'`. (1 commit)
- T-MP-9. UX audit pass (per `POCKETHANDS_NAV_OVERHAUL.md` §3.UX checklist) on `mcp_catalog_screen.dart` and `mcp_catalog_entry_detail_screen.dart`. Fix cheap items inline; file expensive items to `docs/follow_ups.md`. (1 commit)

---

## 5. Tasks — Phase 2: Submit New MCP form (~10–14 iters)

### Form skeleton
- T-MP-10. Replace `submit_new_screen.dart` body. New layout: `Form(key: _formKey, child: Column([nameField, descField, imageField, portField, categoryDropdown, ...))`. Use existing `CommunityMcpFormData` dataclass (`widgets/yaml_form_builder.dart:11+`) — populate from form state on each change via a `StatefulWidget`. (2 commits — one for the widget skeleton, one for state mgmt)
- T-MP-11. Validators per field:
  - name: regex `^[a-z][a-z0-9-]{1,30}$` (match the existing `catalog_schema.py` rule). Show inline error "lowercase, hyphens, 2-31 chars".
  - description: required, ≤200 chars.
  - image: either `^[a-z0-9./_-]+:[a-zA-Z0-9._-]+$` (Docker image with explicit tag) OR the literal string `built-locally`.
  - port: integer 1024–65535. Hint text under field: "MCP server listen port inside the container".
  - category: dropdown of A/B/C/D with help-text under each: A="shared container, per-user data dir", B="container per user per project (e.g. DB connection)", C="container per user (e.g. browser sessions)", D="reserved".
  (1 commit)
- T-MP-12. Live YAML preview: as the user fills the form, `YamlFormBuilder.build(_formData)` runs and the `YamlPreview` widget below the form re-renders. (1 commit)

### Submit wiring
- T-MP-13. Submit button at the bottom of the form (wrapped in `SafeArea` so it's not under the keyboard). Disabled while form invalid OR while a request is in flight. On press: call `ref.read(mcpCommunityServiceProvider).create(baseUrl: ..., yamlBody: yaml)`. (1 commit)
- T-MP-14. Error handling (`mcp_community_service.dart:202-240`):
  - 401 → SnackBar "Please sign in again." with action `pushReplacementNamed(kSignInRoute)`.
  - 403 → SnackBar "Submissions are temporarily disabled by an admin."
  - 409 → inline error on the name field: "An MCP with this name already exists."
  - 422 → SnackBar "Validation failed: {server message}". Server message comes from response body's `detail` field.
  - 429 → SnackBar "Too many submissions. Try again in a few minutes."
  - 5xx / network → SnackBar with "Try again" action that re-runs the submit.
  (1 commit)
- T-MP-15. On 201 (success): clear form, show SnackBar with action "View" that `pushNamed(MySubmissionsScreen.routeName)`. (1 commit)

### Reachability fix
- T-MP-16. Add a "+ Request a new MCP" `FloatingActionButton` to `MySubmissionsScreen` that `pushNamed(SubmitNewScreen.routeName)`. This makes `SubmitNewScreen.routePath = '/settings/mcp-community/submit'` no longer orphaned (resolves W-class finding). (1 commit)
- T-MP-17. Widget tests:
  - `test/mcp_submit_new_form_test.dart` — invalid input rejected, valid input calls `create()` once, 409 surfaces inline error, 201 clears form.
  - `test/mcp_submit_new_reachability_test.dart` — FAB on `MySubmissionsScreen` pushes to `SubmitNewScreen`. Stack canPop returns true.
  (1 commit)
- T-MP-18. UX audit on `submit_new_screen.dart` + `my_submissions_screen.dart` + `mcp_community_screen.dart` per §3.UX. (1 commit)

---

## 6. Tasks — Phase 3: Marionette deploy (~8–12 iters)

### Catalog reachability
- T-MP-19. Run `pytest tests/mcp_catalog/test_catalog_files.py -k marionette` and confirm `marionette.yml` validates clean. If it doesn't, fix the YAML to validate (do NOT change the schema). (1 commit)
- T-MP-20. Verify `pockethands/mcp-catalog/builds/marionette/Dockerfile` still builds with `docker build pockethands/mcp-catalog/builds/marionette` (Ralph: run this in `dry-run` only — actual build happens on WSL during Joseph's deploy). If `pubspec.lock` is stale or pub.dev tags drift, surface as a task BUT do not bump versions speculatively. (1 commit — note in `docs/follow_ups.md` if drift detected)

### Deploy runbook
- T-MP-21. Write `docs/MARIONETTE_DEPLOY_RUNBOOK.md` (≤80 lines). Sections:
  1. **What you'll deploy** — one paragraph: oh-mcp-marionette docker container on WSL + windows_bridge service on the Windows host + one Pixel-6-API-34 AVD template.
  2. **Windows host prereqs** — Android SDK platform-tools, system-images;android-34;google_apis_playstore;x86_64, AVD Manager.
  3. **Build the AVD template** — exact `avdmanager create avd -n AVD_TEMPLATE_Pixel6API34 ...` command (Ralph: copy from `setup_emulator_host.ps1` if present; otherwise leave a `<TODO confirm exact cmd>` placeholder and file a FOLLOW-UP).
  4. **Install the Windows bridge as a service** — NSSM command + the env vars `WINDOWS_BRIDGE_TOKEN` (generate via `openssl rand -hex 32`) + `WINDOWS_BRIDGE_PORT` (default 6100).
  5. **WSL side** — add `WINDOWS_BRIDGE_URL=http://100.74.102.102:6100` + `WINDOWS_BRIDGE_TOKEN=<same>` to `~/openhands-app.env`. Restart `openhands-app`.
  6. **Smoke test** — `curl -H "Authorization: Bearer $TOKEN" http://100.74.102.102:6100/health` → 200. Then `docker exec openhands-app curl ... oh-mcp-marionette:6100/health` → 200.
  7. **Opt-in flow** — describe how to opt-in via the Flutter app once Phase 4 is shipped.
  (1 commit — the runbook)
- T-MP-22. Optional smoke test on WSL (Ralph: only if the rebuild can happen without requiring Joseph to type a password). `docker build pockethands/mcp-catalog/builds/marionette/` builds locally on WSL. Capture build log to `docs/test-reports/2026-05-27-marionette-build-log.txt`. If anything fails, surface a FOLLOW-UP — DO NOT troubleshoot in this PRD. (1 commit if successful, else skip)
- T-MP-23. Update the Flutter catalog screen to show Marionette as an opt-in-able row (it already does — verify via a screenshot if emulator is available, else screenshot-DEFERRED). (1 commit)
- T-MP-24. UX audit on the catalog row for Marionette per §3.UX. (1 commit)

---

## 7. Tasks — Phase 4: Per-user reconciler wiring (~25–35 iters — THE BIG ONE)

> **Ralph: this is the architectural keystone. The dormant per-user code is already there and tested in isolation. You're wiring it together. If you get stuck on any single sub-task for more than 3 iters, INVOKE THE META-FENCE CHECK rather than guessing.** Joseph's instruction: "make sure it SHOULD work" — meaning unit tests pass + smoke test passes. The full multi-user E2E is Joseph's job afterward.

### 7.1 Background task scaffolding
- T-MP-25. Create `.pockethands-patches/v0/openhands/server/mcp_catalog/background_reconciler.py`. Export `async def reconciler_tick(settings_dir, catalog_dir, queue_path, runners) -> ReconcilerTickReport`. Body: drain queue → build_desired_state → apply_category_a/b/c/d_actions → return a structured report (commits, errors, jobs_processed). Wrap entire body in `try/except Exception as e: log.exception(...)`. (2 commits — scaffold + unit test for happy path)
- T-MP-26. Add `start_background_reconciler(app: FastAPI)` that registers `app.on_event("startup")` to spawn an asyncio task running `while True: await reconciler_tick(...); await asyncio.sleep(60)`. Add `stop_background_reconciler(app)` on `app.on_event("shutdown")` that cancels the task. (1 commit)
- T-MP-27. Wire into `.pockethands-patches/v0/openhands/server/app_server/app.py` — call `start_background_reconciler(app)` after the existing startup hooks. Add an env-var kill-switch `OH_PER_USER_RECONCILER_ENABLED=1` (default `0` for safety; Joseph flips it to `1` during deploy). (1 commit)
- T-MP-28. Test: spin the reconciler in a fixture with an empty queue + empty settings dir; assert it ticks 3 times in <1s without error. Use `pytest-asyncio`. (1 commit)

### 7.2 Real Sentinel + Windows-bridge callers
- T-MP-29. `HttpSentinelCaller` class implementing the `SentinelCaller` protocol in `per_user_category_a_actions.py`. Method `ensure_prefix(prefix: str)` POSTs to `http://oh-mcp-sentinel:8901/v1/projects/ensure-prefix` with body `{"prefix": prefix}`. Reads timeout from env, default 10s. (1 commit)
- T-MP-30. **Sentinel endpoint check** — Ralph: before writing T-MP-29, curl `http://oh-mcp-sentinel:8901/openapi.json` (if running) or read the Sentinel source on its public repo to confirm the exact ensure-prefix endpoint path + body shape. If Sentinel has NO such endpoint, change T-MP-29 to a no-op stub + file a FOLLOW-UP. (Ralph: this is meta-fence-check territory; the right call here is "investigate, then decide"; don't speculate.) (1 commit per decision branch)
- T-MP-31. `HttpWindowsBridgeCaller` class implementing the `WindowsBridgeCaller` protocol in `per_user_category_c_actions.py`. Methods `clone_avd(user_safe_id)`, `delete_avd(user_safe_id)`, `start_emulator(user_safe_id)`, `snapshot(user_safe_id)`. Reads `WINDOWS_BRIDGE_URL` + `WINDOWS_BRIDGE_TOKEN` from env. Each method POSTs to `${URL}/avd/clone` etc. with `Authorization: Bearer ${TOKEN}`. (1 commit)
- T-MP-32. Tests for both new callers using `httpx_mock` or `respx` to fake the upstream HTTP. (1 commit per caller)

### 7.3 Idempotency + opt-out smoke tests
- T-MP-33. Integration test `test_background_reconciler_two_users.py`. Synthetic settings dir with two user JSONs (user A opted into mempalace, user B opted into playwright). Run the tick. Assert: per-user palace dir created for A; per-user playwright container in `docker ps` for B (use a `DockerRunner` stub if real docker isn't available); both idempotent (re-run tick → no new actions). (1 commit)
- T-MP-34. Integration test for opt-OUT: user B un-opts playwright. Tick. Assert: their playwright container is removed + their volume hard-deleted. (1 commit)
- T-MP-35. Integration test for the Sentinel prefix flow: user opts into Sentinel → tick → `HttpSentinelCaller.ensure_prefix` called exactly once with the right user_safe_id. (1 commit)

### 7.4 Production-readiness hardening
- T-MP-36. Audit `apply_category_b_actions._container_name` — confirm the `_`-separator fix is in production (recon found the comment about hyphen-aliasing). Add a regression test. (1 commit)
- T-MP-37. Audit per-user secrets path `${secrets_root}/${user_safe_id}/dbmcp/${project_safe_id}.env` — confirm file permissions are 0600 + the directory is 0700. Add a test that asserts perms after a create. (1 commit)
- T-MP-38. Add a `/api/v1/admin/reconciler/status` admin-only endpoint that returns the last 10 tick reports (in-memory ring buffer; survives a single restart only). This lets Joseph see what the reconciler has been doing. (1 commit)
- T-MP-39. Add metrics: count of `per_user_resources_provisioned_total{category=A|B|C}`, `reconciler_tick_errors_total`, `reconciler_tick_duration_seconds` (histogram). Use the existing Prometheus exporter if `app.py` has one; else log structured JSON. (1 commit)

---

## 8. Tasks — Phase 5: UX audit + release notes (~3–5 iters)

- T-MP-40. Apply the `POCKETHANDS_NAV_OVERHAUL.md` §3.UX checklist to every screen touched in Phases 1–3 that wasn't already audited inline. Save audit notes to `docs/test-reports/2026-05-27-mcp-privacy-ui-audit.md`. (1 commit)
- T-MP-41. Append a `## 2026-05-27 — MCP privacy + isolation + Marionette` section to `docs/CHANGELOG.md`. Bullets: catalog UI cleaned of project-specific names + raw docker strings, Submit-New form now functional, Marionette deploy runbook published, per-user reconciler wired (feature-flagged behind `OH_PER_USER_RECONCILER_ENABLED`). (1 commit)
- T-MP-42. Final pass on `docs/follow_ups.md` — make sure every "expensive" / deferred item from this PRD has a row. Triage them lightly (mark `[high]`/`[medium]`/`[low]` urgency). (1 commit)
- T-MP-43. Smoke summary doc: `docs/test-reports/2026-05-27-mcp-privacy-smoke.md` (≤120 lines) — single-page summary of every smoke test Ralph ran during the PRD, with PASS/FAIL/DEFERRED-to-Joseph for each. Joseph reads this before running his full e2e. (1 commit)

---

## 9. Tasks — Phase 6: Smoke tests (per Joseph's policy — Ralph only does what's cheap inside the loop)

- T-MP-44. Catalog row smoke: curl `GET /api/v1/admin/mcp-catalog` as a non-admin JWT and as an admin JWT. Compare bodies. Assert the non-admin response strips `port`, `image`, `errors`, `last_health`, replaces raw `status` with `status_label`. Capture both responses in the smoke summary doc. (1 commit)
- T-MP-45. Submit-New smoke: from inside the agent (curl), POST a valid submission to `/api/users/me/mcp-community/submissions`. Confirm 201 + can be retrieved via `GET /api/users/me/mcp-community/submissions`. (1 commit)
- T-MP-46. Reconciler smoke (with `OH_PER_USER_RECONCILER_ENABLED=1`): set up a synthetic two-user fixture in a test settings_dir, run a single tick manually via an `await reconciler_tick(...)` call from a pytest, assert state transitions happen. Then turn OFF the flag and confirm zero ticks happen. (1 commit)
- T-MP-47. STOP here. Anything more (multi-user concurrent E2E, real emulator AVD clone, real Sentinel cross-user prefix check) is Joseph's job. Mark `[DEFERRED — Joseph runs E2E]` in the tracker.

---

## 10. Files Ralph WILL touch (whitelist)

Allowed paths:

- `pockethands/mcp-catalog/*.yml` (description scrubs only — DO NOT change `isolation:` blocks without meta-fence-check)
- `pockethands/lib/features/settings/mcp_catalog/**`
- `pockethands/lib/features/settings/mcp_community/**`
- `pockethands/test/mcp_*` + `pockethands/test/features/settings/mcp_*` (new tests)
- `.pockethands-patches/v0/openhands/server/mcp_catalog/**` (router + new `background_reconciler.py`)
- `.pockethands-patches/v0/openhands/server/app_server/app.py` (startup hook + env kill-switch ONLY)
- `.pockethands-patches/v0/openhands/server/mcp_opt_ins/router.py` (admin-vs-public field stripping if needed)
- `.pockethands-patches/v0/openhands/server/tests/mcp_catalog/**` (new + modified tests)
- `docs/MARIONETTE_DEPLOY_RUNBOOK.md` (new file)
- `docs/CHANGELOG.md` (append-only)
- `docs/follow_ups.md` (append-only)
- `docs/test-reports/2026-05-27-mcp-privacy-*.md` (new files)
- `docs/test-reports/2026-05-27-marionette-build-log.txt` (new file IF Marionette built successfully)

Anything outside this list = OUT OF SCOPE → invoke meta-fence-check.

---

## 11. Definition of done

This PRD is done when ALL of:

1. Every AC-* above is provably ✅ (cite the commit hash + how it was verified).
2. `flutter analyze` shows zero NEW warnings on touched files.
3. `flutter test` passes (all widget tests green for touched screens).
4. `pytest tests/mcp_catalog/` passes (incl. new background_reconciler tests).
5. `git grep -E '(MVR|Hub2One|alerc8|MVRAssist)' pockethands/mcp-catalog/*.yml` returns zero hits.
6. `docs/MARIONETTE_DEPLOY_RUNBOOK.md` exists, is ≤80 lines, covers the 7 sections in T-MP-21.
7. `docs/test-reports/2026-05-27-mcp-privacy-smoke.md` exists with PASS/DEFERRED status per AC-* item.
8. The `OH_PER_USER_RECONCILER_ENABLED` env-var kill-switch is defaulted to `0` so Phase-4 wiring is dark by default — Joseph flips it during deploy.
9. `docs/follow_ups.md` contains every DEFERRED item (Sentinel ensure-prefix endpoint shape uncertainty, real-emulator AVD smoke test, multi-user E2E, etc).
10. `.ralph/state.json` shows `status: completed`, `completed_tasks: N/N`.
11. Final commit message: `[POCKETHANDS_MCP_PRIVACY_AND_ISOLATION] done — N tasks across Phase 1–6`.

---

## 12. Oracle notes (standing guidance for Ralph)

If Ralph asks questions during this PRD, these are the answers Joseph wants:

- **"Should I use docker-in-docker per user instead of sibling containers?"** → No. The architecture is sibling containers on the shared `oh-mcp` bridge network with per-user names. DinD is overkill and slower.
- **"Should I gate Phase 4 behind admin opt-in for now?"** → Yes — that's the `OH_PER_USER_RECONCILER_ENABLED=0` default in T-MP-27.
- **"The submit-new form is large — should I split it into a wizard?"** → No, single scrollable form. Wizard is overengineering for v1.
- **"Should I add Apple-style platform check for iOS-specific UX in Submit New?"** → No, Material everywhere.
- **"Sentinel doesn't seem to expose an ensure-prefix endpoint."** → File a FOLLOW-UP in `docs/follow_ups.md`, stub `HttpSentinelCaller.ensure_prefix` as a no-op + log, move on. Don't block the rest of Phase 4.
- **"What about MemPalace per-user — the chroma.sqlite3 lookup ignores `--palace` per request."** → Same answer: file a FOLLOW-UP describing the upstream MemPalace limitation, stub the per-user palace dir creation but accept that the running container still reads the shared `/data/chroma.sqlite3`. Don't block the rest of Phase 4.
- **"Can I rebuild + scp the docker image as part of the PRD?"** → No. Per AGENTS.md rule 1 + Phase scope: Ralph commits + pushes the overlay patch; Joseph rebuilds + redeploys himself. Mark deploy DEFERRED.

---

## 13. Related artifacts

- `docs/POCKETHANDS_NAV_OVERHAUL.md` — sibling PRD; references its §3.UX UI/UX-audit checklist.
- `docs/KNOWLEDGE_HEALTH_EMULATOR_VERIFICATION.md` — documents the MemPalace shared-DB / launchd-lock issue this PRD also touches (mempalace per-user palace dir).
- `docs/RALPH_AP_PROVISIONING_COMPLETE.md` — empirical proof of `/.openhands/users/github:<id>/` per-user dirs (referenced by Q2).
- `pockethands/mcp-catalog/SCHEMA.md` — schema doc (slightly out of date — doesn't document `isolation:` block; do NOT edit in this PRD, file as a FOLLOW-UP).
- `.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_*.py` — the dormant code this PRD wires.
- `.pockethands-patches/v0/openhands/server/mcp_catalog/windows_bridge/main.py` — the Windows-host bridge.

---

*Drafted 2026-05-27 by Claude after a thorough two-agent recon. Ready for Ralph queue.*
