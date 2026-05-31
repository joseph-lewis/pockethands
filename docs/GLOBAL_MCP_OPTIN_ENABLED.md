---
title: PocketHands — Global "Recommended MCPs" Opt-in Screen ENABLED
status: shipped-with-known-followup
date: 2026-06-01
tags: [pockethands, openhandapp, mcp, isolation, reconciler, opt-in, shipped]
prd: .ralph/prd.md
---

# Global "Recommended MCPs" Opt-in/Opt-out Screen — ENABLED

> One-line summary for future sessions: the **Recommended MCPs** opt-in screen is
> now exposed in the PocketHands app (`kRecommendedMcpsEnabled = true`) on a
> deployed prod build, the per-user isolation reconciler is **functionally live**
> (it sees the real users and the full catalog), and `GET /api/v1/settings`
> returns a readable `mcp_opt_ins`. **One known blocking FOLLOW-UP remains**: the
> opt-in **WRITE** path (`POST/DELETE /api/users/me/mcp_opt_ins/{name}`) returns
> 404 on prod's nested per-user settings layout — so end-to-end Install/Uninstall
> is not yet working. See "Known FOLLOW-UP" below.

This document records the outcome of the PRD
`.ralph/prd.md` ("Enable the Global 'Recommended MCPs' Opt-in/Opt-out Screen")
run by the Ralph autonomous loop (iters 1–11, 2026-06-01).

## What shipped

### 1. Backend — per-user isolation reconciler is functionally live

The three defects from PRD §1 that made the reconciler inert were fixed:

- **DEFECT A (read the wrong settings dir + flat-only glob).**
  - `per_user_desired_state._load_settings_dir` now discovers BOTH the flat
    legacy layout (`settings_dir/*.json`) AND the nested production layout
    (`settings_dir/*/settings.json`), deriving each user's `user_safe_id` from
    the settings **content** (not the colon-form dir name like `github:42229769`).
    (AC-1, AC-2 — iters 1–2.)
  - `background_reconciler._resolve_settings_dir` now uses a 4-rung precedence:
    `OH_USER_SETTINGS_DIR` > `OPENHANDS_USERS_DIR` > `FILE_STORE_PATH/users` >
    `/data/openhands/settings`. (AC-3 — iter 3.) Prod also sets
    `OH_USER_SETTINGS_DIR=/.openhands/users` explicitly (belt + braces).
- **DEFECT B (stale catalog mirror — every MCP skipped).** The prod host catalog
  mirror was synced to the authoritative `category: C` YAMLs so all six MCPs load.
  `_load_catalog_dir` was also hardened to skip non-UTF8 / malformed catalog files
  with a warning instead of crashing the whole tick (FOLLOW-UP AC-4 — iter 5).
- **DEFECT C (the Flutter flag).** Flipped last, gated on the isolation gate — see
  §2 below.

**Prod reconciler tick proof** (image `e3d9abf-patches-v34`, AC-4/AC-8):
```
desired_state_summary users_scanned=2 catalog_entries=6 entries=0 \
  shared_containers=0 skipped_unknown=0 skipped_missing_resources=0
skipping catalog file: 0     reconciler_tick failed: 0
```
`users_scanned=2` (real users `github:42229769`, `github:224364721`),
`catalog_entries=6` (dbmcp, sentinel, obsidian, mempalace, playwright, marionette),
zero skips. Evidence: `docs/test-reports/2026-06-01-ac4-reconciler-gate-1-2.md`,
`docs/test-reports/2026-06-01-ac8-deploy-verify.md`.

### 2. Isolation acceptance gate (AC-GATE) — GREEN

The crux (PRD rule #3): two users opting into the SAME MCP must get TWO separate
per-user containers, never a shared one. Proven at the `build_desired_state` level
by the T-BE4 unit test
`.pockethands-patches/v0/tests/mcp_catalog/test_two_user_same_mcp_isolation.py`
(iter 7): two users → same `category: C` MCP (playwright) → two distinct
`PerUserContainerEntry`, zero `SharedContainerEntry`; both opt-out → zero entries /
no orphan; one opt-out leaves only the other. The test also asserts the real prod
nested colon-form layout yields `SAFE_ID_RE`-valid sanitized content ids (AC-5).

### 3. Flutter — the menu item is exposed

`pockethands/lib/features/settings/mcp/recommended_flag.dart`:
```dart
const bool kRecommendedMcpsEnabled = true; // was false — flipped per §2 AC-GATE green
```
Flipped in iter 8 with a full WHY header recording that the AC-GATE was green
(AC-4 reconciler + AC-5 two-container isolation). `flutter analyze` is clean and
`flutter test` is green including `test/global_mcps_screen_test.dart` and
`test/mcp_global_screen_test.dart` (61 tests, AC-7 — iter 9). Evidence:
`docs/test-reports/2026-06-01-ac7-test-suite-green.md`.

### 4. Deploy + health (AC-8)

Backend image `e3d9abf-patches-v34` is deployed and `openhands-app` is healthy
(systemd `active`; public `https://oh.jeltechsolutions.com/` → HTTP 200; container
Up). `GET /api/v1/settings` → HTTP 200 for both real users with a readable
`agent_settings.mcp_opt_ins` (empty/omitted for a user with no opt-ins — the
correct representation of "no opt-ins"; the Flutter `GlobalMcpsService` renders all
six MCPs as not-installed). Evidence:
`docs/test-reports/2026-06-01-ac8-deploy-verify.md`.

## How Joseph uses it

Settings → AI & Agents → **My MCP servers** → tap the ★ **"Browse recommended"**
icon in the AppBar → **Recommended MCPs** screen → per-MCP Install / Uninstall +
live status dots (green = active, orange = provisioning, red = failed, gray = off).

> The Flutter "deploy" is the flag flip landed on the branch + green
> analyze/test/build. Joseph installs the resulting build on his phone per PRD §5.3.

## Known FOLLOW-UP (blocks end-to-end opt-in) — opt-in WRITE path 404 on nested layout

**Symptom.** BOTH the opt-in `POST /api/users/me/mcp_opt_ins/playwright` AND the
opt-out `DELETE` of the same route return `HTTP 404
{"detail":"no settings file for this user"}` on prod. So tapping "Install" — and
"Uninstall" — on the Recommended MCPs screen currently fails for the active user:
the screen is visible and the GET (read) path works, but the opt-in/opt-out (write)
round-trip does NOT. End-to-end Install/Uninstall is therefore not yet working.
(Because the `POST` 404s, no per-user container is ever created, so there is no
orphan to clean up — i.e. the system is left in a consistent "nothing provisioned"
state by the failure, NOT because opt-out/uninstall succeeded.)

**Root cause.** `mcp_opt_ins/router.py` resolves the per-user settings file as
`_settings_dir() / f'{user_safe_id}.json'` — a FLAT, safe-id-named path — at 5
call sites (lines ~581/718/1112/1339/1536). Production stores per-user settings in
the NESTED, colon-form layout `/.openhands/users/github:<id>/settings.json`. The
flat path does not exist → 404. This is the **same DEFECT-A class** the reconciler
READ path was fixed for (nested-glob, iters 1–3); the opt-in WRITE path was never
taught the nested layout. PRD §8.3's assumption ("the opt-in router's POST/DELETE
routes already work") is falsified for the nested prod layout.

**Fix (tracked as the `FOLLOW-UP (AC-8)` tracker line).** Teach the router's
settings-path resolver the nested layout (resolve `<dir>/settings.json` keyed by
content-derived `user_safe_id`, mirroring `_load_settings_dir` /
`_detect_user_safe_id`), update all 5 call sites, add structured logging/metrics on
the write-path settings-resolution failure (keyed by `user_safe_id`, MCP name,
operation, resolution mode/path-layout — never the JWT/secret) so a future
regression is observable by alert instead of manual round-trip, add a nested-layout
opt-in test, redeploy. Because PRD §8.3 explicitly fenced the opt-in router
out-of-scope, this fix needs an explicit scope-fence authorization (the Ralph loop
raises it as an oracle `blocking` question once it is the only remaining task).
Evidence + precise root cause: `docs/test-reports/2026-06-01-ac8-deploy-verify.md`.

## Status summary

| Capability | State |
| --- | --- |
| Per-user reconciler sees real users + full catalog | ✅ live (`users_scanned=2`, `catalog_entries=6`) |
| Two-user same-MCP isolation (no shared container) | ✅ proven (T-BE4 unit test, AC-5) |
| Flutter "Browse recommended" entry point exposed | ✅ `kRecommendedMcpsEnabled = true` (AC-6) |
| Backend + Flutter deployed; app healthy | ✅ image v34, HTTP 200 (AC-8) |
| `GET /api/v1/settings` returns readable `mcp_opt_ins` | ✅ HTTP 200, readable (AC-8) |
| End-to-end opt-in (Install/Uninstall) write round-trip | ⚠ **blocked** — opt-in WRITE path 404 on nested layout (FOLLOW-UP) |
