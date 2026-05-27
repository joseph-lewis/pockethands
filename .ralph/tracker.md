# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] FIRST_TASK: Populate this tracker with real, independently-verifiable tasks derived from `.ralph/prd.md` (POCKETHANDS_SENTINEL_MULTI_TENANT). DONE in iter-001 — task list below.

### Phase 0 — Pre-flight dependency checks (PRD §4)
- [x] PF1: Verify the sibling Sentinel PRD has shipped — `GET <SENTINEL_BASE_URL>/v1/me/providers` with a test JWT returns `[]` (200), not 404 (PRD §4 PF1, §12). If unreachable/404, apply the skip-forward policy first (server-side code is unit-testable against a MOCKED Sentinel, so implementation tasks remain runnable); only `RALPH_QUESTION` if nothing else is runnable. Acceptance: a journal note recording the probe result.
- [x] PF3: Verify `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart` hosts the "Default Ralph Wiggums Loop Model" tile and exports a reusable `LlmProfile` picker bottom-sheet (PRD §4 PF3, §13 Q5). If the Ralph tile/shared picker is absent, `RALPH_QUESTION` (the picker widget is shared; ordering matters). Acceptance: a journal note naming the picker symbol to reuse, or a raised question.
- [x] PF4: Verify `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` Phase 4 (per-user MCP env reconciler) has shipped — confirm the per-user sandbox env reconciler exists under `.pockethands-patches/v0/openhands/` (PRD §4 PF4, §6.1, §12). If absent, `RALPH_QUESTION`. Acceptance: a journal note naming the reconciler module the Sentinel env keys will join.

### Phase 1 — Server-side settings + sync service (PRD §5)
- [x] P1.1: Add `default_sentinel_review_profile: Optional[str] = None` and `sentinel_sync: Optional[SentinelSyncStatus] = None` (plus the `SentinelSyncStatus` model) to the per-user `UserSettings` schema at `.pockethands-patches/v0/openhands/server/settings/schema.py` (PRD §5.1). Acceptance: new fields default to `None` and round-trip through serialize/deserialize; `pytest` on the settings test covers it.
- [ ] P1.2: Create `.pockethands-patches/v0/openhands/server/sentinel_sync/models.py` with `CreateProviderBody`, `UpdateUserSettingsBody`, `ProviderResponse` Pydantic models using the by-alias field names from PRD §3.1/§5.4/§5.5. Acceptance: `model_dump(by_alias=True)` emits the exact JSON keys Sentinel expects; unit test asserts the wire shape.
- [ ] P1.3: Create `.pockethands-patches/v0/openhands/server/sentinel_sync/jwt.py` with `mint_sentinel_jwt(user_id, login)` (PRD §5.3; precondition PF2 = OH JWT signing key readable). Acceptance: U1 — token decodes with the matching public key and contains `aud="sentinel"`, `sub=user_id`, `login`, `token_use="sentinel_mcp"`, `exp == iat + 30d`.
- [ ] P1.4: Create `.pockethands-patches/v0/openhands/server/sentinel_sync/client.py` with `SentinelClient.upsert_me_provider` + `put_me_settings` (PRD §5.4). Acceptance: U2 — raises on 4xx/5xx, returns parsed `ProviderResponse` on 200/201, sends `Authorization: Bearer <jwt>` (test against a mocked transport).
- [ ] P1.5: Create `.pockethands-patches/v0/openhands/server/sentinel_sync/service.py` with the idempotent `SentinelSyncService.sync_user` orchestrator (PRD §5.5). Acceptance: U3 (no profile → ok, no HTTP), U4 (missing profile → `profile_not_found:<name>`), U5 (real profile → POST then PUT then writes `sentinel_sync`; if PUT-step fails, status write still records the failure and order is preserved).
- [ ] P1.6: Create `.pockethands-patches/v0/openhands/server/sentinel_sync/hooks.py` with `SentinelSyncHooks.on_settings_updated` + `on_profile_updated` (PRD §5.6). Acceptance: U6 (skips when field unchanged, fires async sync when it changes), U7 (skips when edited profile isn't the linked one).
- [ ] P1.7: Create `.pockethands-patches/v0/openhands/server/sentinel_sync/admin_routes.py` with `POST /api/v1/admin/sentinel-sync/run-for/{user_id}` and `GET /api/v1/admin/sentinel-sync/status` behind admin auth (PRD §5.7, §9.3). Acceptance: I2 — run-for triggers a sync and returns the result; status returns aggregate counts; both require admin auth (401 without).
- [ ] P1.8: Register `SentinelSyncHooks` + admin routes in `.pockethands-patches/v0/openhands/server/app_server/app.py` behind server-side flag `kPocketHandsSentinelSyncEnabled=false` (PRD §5.6, §9.1). Acceptance: routes mount when the flag is on; hooks are a no-op when off; a smoke test asserts both states.
- [ ] P1.9: Integration test I1 — end-to-end: `PUT /api/v1/settings` setting `default_sentinel_review_profile` triggers the sync against a MOCKED Sentinel HTTP server that records `/v1/me/providers` + `/v1/me/settings`, and the user's `sentinel_sync` record reflects success (PRD §8.2 I1). Acceptance: the integration test passes via `pytest`.

### Phase 2 — Sandbox env plumbing (PRD §6)
- [ ] P2.1: Extend the per-user sandbox env builder (`build_user_env`, location confirmed in PF4) to inject `SENTINEL_JWT` (minted via §5.3) + `SENTINEL_BASE_URL` when `SENTINEL_BASE_URL` is set, and no-op (with a warning log) when unset (PRD §6.2). Acceptance: I3/AC6 — env includes both keys when configured and the JWT decodes with the user identity; excludes them gracefully when unset (legacy `SENTINEL_API_TOKEN` fallback).

### Phase 3 — Flutter UI tile (PRD §7)
- [ ] P3.1: Add the "Default Sentinel Review Model" tile (key `default_sentinel_review_profile_tile`) directly below the Ralph tile in `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`, reusing the shared picker (settingKey `default_sentinel_review_profile`) and the helper text from PRD §7.1, behind feature flag `feature.sentinel_review_profile_picker=false` (PRD §9.1). Acceptance: `flutter analyze` clean on the touched file.
- [ ] P3.2: Create `pockethands/lib/features/settings/llm_profiles/widgets/sentinel_sync_chip.dart` — a `SentinelSyncChip` (key `sentinel_sync_chip`) rendering 🟢/🟠/🔴 states with tap-to-retry per PRD §7.2 state table. Acceptance: `flutter analyze` clean; widget compiles for all four states.
- [ ] P3.3: Add the six widget tests to `pockethands/test/llm_profiles_screen_test.dart` mirroring the Ralph-tile group (tile opens picker, selection updates the field, picker calls `PUT /api/v1/settings`, chip shows 🟢 on ok / 🔴 on failure, 🔴 tap calls admin retry then 🟠→🟢) per PRD §7.3/§8.3. Acceptance: `flutter test` scoped to that file passes.

### Docs + deferred manual E2E (PRD §8.4, §9, §10)
- [ ] D1: Create/update `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` documenting the `SENTINEL_BASE_URL` env var, the `SENTINEL_JWT_PUBLIC_KEY` distribution step, and the new admin endpoints (PRD §8, §9.3, AC8). Acceptance: runbook section exists and names both env vars + both admin routes.
- [ ] D2: [DEFERRED — Joseph runs E2E] Write the operator manual-smoke runbook (M1–M4: two-account distinct-provider check, key-rotation chip transition, profile-delete 🔴 chip, `SENTINEL_BASE_URL`-unset no-op) to `docs/test-reports/2026-05-28-sentinel-multi-tenant-joseph-e2e-script.md` per the guardrails seed E2E rule (PRD §8.4, AC1–AC5). Acceptance: the script file exists with all four M-steps as a numbered checklist for Joseph; do NOT attempt the live multi-account run from the loop.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
