---
tags: [project-doc, pockethands, autopilot, llm-profiles, frontend, api]
date: 2026-06-10
status: in-progress
---
# Autopilot Per-Role Model Cascade (Oracle Prime / Oracle / Worker)

## Summary

Each Autopilot role (Worker, Oracle, Oracle Prime) now has its **own dedicated
page** where the user picks a **primary model** and builds an **ordered cascade
of fallback models** unique to that role — so if the primary errors,
rate-limits, or spirals, the loop falls through to the next model and never
gets stuck. The three role tiles on the LLM Profiles screen were reordered
**Oracle Prime → Oracle → Worker** (strongest role on top), and the model
**qualification test is now role-aware**: Worker & Oracle Prime require the
strict agentic (tool-call) probe, while the Oracle is an ASK-style advisor and
passes on a non-empty prose completion (no tool call required).

This is **Phase 1** (UI + persistence + role-aware qualification). **Phase 2**
(the server-side runner actually *consuming* the fallback cascade at loop time)
is intentionally not in this change — today only the primary scalar key is read
by the runner; the new fallback arrays are persisted and surfaced but not yet
consumed.

## What Changed

### Flutter (client)
- **NEW** `pockethands/lib/features/settings/llm_profiles/role_cascade_screen.dart`
  (~926 lines): `CascadeRole` enum (oraclePrime/oracle/worker), a
  family-keyed `RoleCascadeController`, and `RoleCascadeScreen`. The page shows:
  a primary-model tile (changeable any time), a reorderable fallback list
  (drag-handle reorder + swipe-to-remove), an "Add fallback model" picker that
  only offers profiles not already in the cascade, a per-row **Test** button
  (role-aware probe), and an effective-order preview (`[primary] → fallbacks`).
- `llm_profiles_screen.dart`: the three role tiles now **navigate** to the
  cascade page on tap; **long-press** keeps the old fast in-place picker (with
  its snappy-save + background verify). The parent Column was reordered to
  **Oracle Prime → Oracle → Worker**.
- `settings_service.dart`: `UserSettings` gained three `List<String>` fields
  (`defaultRalphRunnerFallbackProfiles`, `defaultRalphOracleFallbackProfiles`,
  `defaultRalphOraclePrimeFallbackProfiles`) parsed by a forgiving
  `_parseProfileList` (drops blanks/non-strings, de-dupes first-wins, returns
  an unmodifiable list). The existing scalar primary keys are unchanged.
- `capability_probe_service.dart`: new `AutopilotRole` enum
  (worker/oracle/oraclePrime → `?role=` wire values), a new
  `modelReturnedEmptyCompletion` reason (blocks assignment), and an optional
  `role` param on `probe()` that appends `?role=<wire>`.
- `app.dart`: registered the `/settings/profiles/cascade/:role` route (unknown
  slug falls back to the Worker page).

### Server (overlay patch)
- `.pockethands-patches/v0/openhands/server/routes/llm_capability.py`: the
  capability-probe endpoint gained an **optional `role` query param**. A
  `_normalize_role` helper maps `oracle` → advisor and everything else
  (`worker` / `oracle_prime` / `None` / unknown) → **agentic** — so an old
  client that never sends `role` is byte-for-byte unchanged. The advisor probe
  sends **no tools** and passes on a non-empty prose completion
  (`_classify_2xx_advisor`); the new `REASON_EMPTY_COMPLETION` is the only
  advisor 200-level hard fail.
- `.pockethands-patches/v0/tests/llm_capability/test_capability_probe.py`:
  +7 tests (oracle passes prose-without-tool-call, oracle fails on empty
  completion, oracle passes if it tool-calls anyway, oracle body sends no
  tools, worker still requires a tool call, unknown role defaults to agentic,
  `role=None` is byte-for-byte agentic with tools present).

## Architecture / Design Decisions

- **Primary stays in the existing scalar key; fallbacks go in a new array key.**
  Decided with the user (2026-06-10). The runner already reads
  `default_ralph_runner_profile` / `default_ralph_oracle_profile` /
  `default_ralph_oracle_prime_profile`; we keep those as the editable
  primary/default and add a sibling ordered-array key per role
  (`default_ralph_<role>_fallback_profiles`). Effective cascade =
  `[primary] + fallbacks` with the primary de-duped out of the tail. Empty
  array = today's behaviour exactly. This is fully back-compatible — old loops
  and old settings docs keep working, and the user can still change the
  primary/default at any time.
- **Role-aware qualification (Worker/Prime = agentic, Oracle = advisor).**
  Mirrors the Homer role split. The Oracle is an ASK-style overseer that only
  reasons in prose and never tool-calls, so requiring a tool call would
  wrongly reject good reasoning-only models. The advisor probe therefore omits
  tools and passes on any non-empty completion. Worker & Oracle Prime keep the
  strict agentic gate (they drive the loop / fix code, so a non-tool-caller
  wedges the loop). The `_normalize_role` default is **agentic** (the strict,
  safe default) so anything unrecognised fails closed.
- **Tap = full page, long-press = quick pick.** Rather than rip out the
  existing rich snappy-save + deferred-capability-verify UX on the three
  tiles, tapping a tile opens the new cascade page while long-press preserves
  the fast in-place primary picker. The old picker/verify code is retained and
  still reachable.
- **Optimistic writes with rollback.** Reorder/add/remove update local state
  immediately for a snappy feel, then persist the whole array via
  `updateField`. On a real save failure (`SaveSettingsError` /
  `SaveSettingsUnauthorized`) the optimistic change is rolled back to the
  previous list.
- **Display order Prime → Oracle → Worker** is a *suggestion* reflecting role
  strength (Oracle Prime intercepts spirals + does the final review and makes
  code changes itself), but each role is configured independently — the user
  can set any model/order they like for any role.

## Key Files

- `pockethands/lib/features/settings/llm_profiles/role_cascade_screen.dart` (NEW)
- `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`
- `pockethands/lib/features/settings/llm_profiles/capability_probe_service.dart`
- `pockethands/lib/features/settings/system_prompt/settings_service.dart`
- `pockethands/lib/app.dart`
- `.pockethands-patches/v0/openhands/server/routes/llm_capability.py`
- `.pockethands-patches/v0/tests/llm_capability/test_capability_probe.py`

## Testing / Verification

- `flutter analyze` on all five touched Dart files → **No issues found**.
- `pytest tests/llm_capability/test_capability_probe.py` → **32 passed**
  (25 pre-existing, unchanged + 7 new role tests). The legacy `role=None`
  path is asserted byte-for-byte identical (tools + `tool_choice:auto`
  present), so existing Worker/Prime probes are unaffected.

## Dependencies / Side Effects

- **Phase 2 (runner consumption) is still required** for the fallbacks to take
  effect at loop time. Today `ralph_runner_openhands.sh` only resolves the
  primary scalar key. The new `default_ralph_<role>_fallback_profiles` keys are
  written to the user's `settings.json` and surfaced in the UI, but the runner
  does not yet read them. When implementing Phase 2, read
  `[primary] + fallbacks` and cascade on error/rate-limit/spiral down to the
  last (most reliable) entry.
- The server route change is an **overlay patch** — it must be redeployed to
  WSL (rebuild the Docker image baking `.pockethands-patches/v0/...`) before
  the `?role=oracle` advisor probe is live on the server. Until then the
  Oracle Test button still works but runs the strict agentic probe (the server
  ignores the unknown query param and defaults to agentic).
- The per-project Autopilot override surface
  (`project_settings_screen.dart` "Autopilot models" ExpansionTile) is NOT
  yet cascade-aware — it still edits single profiles per role. A future pass
  could extend it the same way.

