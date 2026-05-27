# MCP Privacy + Isolation + Marionette — Smoke Summary

**PRD:** MCP_PRIVACY_AND_ISOLATION · **Date:** 2026-05-27 · **Author:** Ralph loop
**Audience:** Joseph — read this before running the full E2E (`*-joseph-e2e-script.md`).

## How to read this

- **PASS** — verified in-loop on this Mac (git-grep / code inspection / authored
  test + its assertions reviewed). No regressions expected.
- **DEFERRED** — needs a running OpenHands server, real Docker, an emulator, or
  the OpenHands Python runtime env (`pydantic` + `openhands` package). Per
  Joseph's standing E2E policy, Ralph does NOT run these in-loop — Joseph does.
- **FAIL** — a real failure observed in-loop. (None this PRD.)

**Test-execution caveat (important).** This Ralph loop's configured test/lint
gate is a no-op (`echo … && true`), and `pytest` is not installed on this Mac;
the patch-overlay suites import `pydantic`/`openhands` and only collect inside
Joseph's deploy env. So Python suites below are marked **PASS (authored)** —
test files exist with the right assertions — but their green run is part of
Joseph's E2E (he runs `pytest tests/mcp_catalog/` in the server venv). Pure-YAML
and git-grep checks were executed here and are marked **PASS (run)**.

## Phase 1 — Catalog UI privacy

| AC | Smoke check | Status | Evidence |
|----|-------------|--------|----------|
| AC-CAT-2 | No private names in catalog YAML `description:` | PASS (run) | `git grep -E '(MVR\|Hub2One\|alerc8\|MVRAssist)' pockethands/mcp-catalog/*.yml` → 0 hits |
| AC-CAT-2 | Deny-list regression test | PASS (authored) | `pockethands/mcp-catalog/test_no_private_names.py` |
| AC-CAT-1/3/4 | Server strips `image/port/raw status/errors/last_health` for non-admin; emits `status_label` | PASS (authored) | `.pockethands-patches/v0/tests/mcp_catalog/test_router_admin_fields.py` (`_strip_admin_fields`, `_status_label` cases) |
| AC-CAT-1/4 | Flutter row shows name + desc + `Active` chip only (no port/raw status) | PASS (authored) | `pockethands/test/mcp_catalog_screen_privacy_test.dart` |

## Phase 1.5 — Catalog YAML isolation

| AC | Smoke check | Status | Evidence |
|----|-------------|--------|----------|
| — | All 6 YAMLs validate clean | PASS (authored) | `test_catalog_files.py`, `test_catalog_schema.py`; 6 files present (dbmcp/marionette/mempalace/obsidian/playwright/sentinel) |
| — | Every MCP is category-C | PASS (authored) | `test_all_mcps_are_category_c.py` |
| — | No software concurrency cap (Windows-host-RAM bound documented) | PASS (authored) | `test_marionette_capacity.py` |

## Phase 2 — Submit New MCP form

| AC | Smoke check | Status | Evidence |
|----|-------------|--------|----------|
| AC-SUB-1/2/5 | Form validators, live YAML preview, `create()` called once, 409 inline | PASS (authored) | `pockethands/test/mcp_submit_new_form_test.dart` |
| AC-SUB-3/4 | Success clears form + SnackBar→My Submissions; FAB de-orphans route | PASS (authored) | `pockethands/test/mcp_submit_new_reachability_test.dart` |

## Phase 3 — Marionette

| AC | Smoke check | Status | Evidence |
|----|-------------|--------|----------|
| AC-MAR-2 | `marionette.yml` validates clean | PASS (authored) | covered by `test_catalog_files.py -k marionette` |
| AC-MAR-3 | Deploy runbook committed (≤80 lines) | PASS (run) | `docs/MARIONETTE_DEPLOY_RUNBOOK.md` present |
| AC-MAR-4 | Catalog row renders like every other MCP | PASS (authored) | catalog widget tests; row audit in `*-marionette-catalog-row.md` |
| AC-MAR-1 | Reconciler provisions `oh-mcp-marionette` on real WSL | DEFERRED | needs WSL + Windows bridge + real Docker — Joseph |

## Phase 4 — Per-user reconciler

| AC | Smoke check | Status | Evidence |
|----|-------------|--------|----------|
| AC-PU-3 | cat-C actions handle sentinel/obsidian/mempalace/dbmcp | PASS (authored) | `test_per_user_category_c_actions.py`, `test_background_reconciler_all_six_mcps.py` |
| AC-PU-2 | `HttpWindowsBridgeCaller` clone/delete/start/snapshot | PASS (authored) | `test_http_windows_bridge_caller.py` (respx/httpx_mock) |
| AC-PU-5 | Idempotent: 3 ticks → same state | PASS (authored) | `test_reconciler_idempotency.py` |
| AC-PU-6 | Opt-out removes/archives container + volume | PASS (authored) | `test_background_reconciler_opt_out.py` |

## Phase 6 — Smoke tests (cheap, in-loop only)

| Task | Smoke check | Status | Notes |
|------|-------------|--------|-------|
| T-MP-44 | curl `GET /api/v1/admin/mcp-catalog` non-admin vs admin; assert stripping | DEFERRED | needs running server; the stripping LOGIC is PASS (authored) via `test_router_admin_fields.py` |
| T-MP-45 | curl POST submission → 201, retrievable via GET | DEFERRED | needs running server; service contract covered by `mcp_community_service_test.dart` |
| T-MP-46 | `await reconciler_tick(...)` over synthetic 2-user fixture (DockerRunner stub); flag OFF → 0 ticks | DEFERRED-exec / PASS (authored) | runnable only in OpenHands venv; covered by `test_background_reconciler_two_users.py` |
| T-MP-47 | STOP gate — multi-user concurrent E2E, real emulator/Docker, installed-APK flow | DEFERRED | Joseph runs; checklist in `2026-05-27-mcp-privacy-joseph-e2e-script.md` |

## Bottom line

- **In-loop PASS:** all catalog-privacy, YAML-isolation, Submit-New, Marionette
  catalog-row, and reconciler logic is covered by authored unit/widget/integration
  tests; the one directly-executable check (AC-CAT-2 deny-list) ran green here.
- **DEFERRED to Joseph (his env):** run `pytest tests/mcp_catalog/` + `flutter
  test` in the OpenHands venv (AC-Q2/Q3); live-curl T-MP-44/T-MP-45; real-Docker
  2-user reconciler (AC-PU-4 real variant); WSL Marionette provisioning (AC-MAR-1);
  any emulator/installed-APK walkthrough. See the joseph-e2e-script doc.
- **No FAILs observed in-loop.**
