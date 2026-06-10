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

---

# Phase 2 — Runner consumption (the cascade actually fires)

**Status:** ✅ implemented + bin-deployed to WSL. (Overlay `.py` redeploy =
Docker image rebuild, see "Deploy" below.)

Phase 1 persisted + surfaced the per-role fallback arrays but the runner only
read the primary scalar. Phase 2 wires the **Worker** cascade end-to-end so a
failing worker model never dead-ends — it falls through the user's ordered
fallback list (cheap/free → … → the reliable bottom entry) until one makes
progress. Oracle + Prime fallback lists are persisted + projected on
`GET /settings` (so the UI round-trips them) but their *runtime* consumption is
a deliberate fast-follow — only the Worker list is plumbed into the loop here.

## How the cascade decides to advance

The Oracle-Prime takeover already handles **repeated-identical-action
spirals**. The cascade handles a *different* failure class: **"this model is the
wrong tool / is failing."** A turn triggers a cascade hop only when it ends in a
genuine model-capability failure:

- **non-tool-caller wedge** — `RALPH_BLOCKED: model emitted a reply but no tool
  call` (the agentic-capability marker `oh_idle_marker` already emits).
- **context-window overflow** — `RALPH_BLOCKED: context too long for model …`.
- **provider/API error this turn** — any `RALPH_API_OFFLINE: …`.

A clean `RALPH_ITER_OK` / `RALPH_ALL_DONE` / `RALPH_QUESTION`, or a
human-gating `RALPH_BLOCKED` (jwt expired, total timeout, wrong branch) is
**NOT** a capability failure — the cascade must never mask a success or a
human-gate. This is the pure classifier `oh_marker_is_capability_fail`.

## The mechanism (reuses Prime's `switch_profile`)

On a capability-fail turn with fallbacks remaining, the runner:

1. `switch_profile`s the **same conversation** to the next fallback NAME
   (server resolves base_url/api_key — identical to a Prime takeover; only the
   model changes, files/shell/MCP/history all persist).
2. Re-sends the **same prompt** turn.
3. Re-polls. Stops at the first turn that does *not* end in a capability fail.
4. Walks the **whole list once**; if exhausted, the last turn's marker stands
   (today's behaviour for the primary). The driver's `grep … | tail -1` reads
   the final marker, so intermediate failed-turn markers never poison the
   outcome.

Suppressed during a **loop-level Prime RESCUE** (`OH_RESCUE_PROFILE` set) —
there the worker *is* Prime, so cheapening it would be wrong.

## The plumbing path (settings → config.json → runner)

```
settings.json (per-user)
  agent_settings.default_ralph_runner_fallback_profiles : ["sonnet","opus"]
        │  read by
        ▼
ralph_runner_profile.read_user_runner_fallback_profiles()   (rrp, new)
        │  resolved in
        ▼
ralph_supervisor._resolve_ralph_profiles()  → (worker, oracle, prime, fallbacks)
        │  passed as
        ▼
ralph_init.sh --worker-fallback-profiles "sonnet,opus"
        │  stamped into
        ▼
.ralph/config.json  runner.openhands.fallback_profiles : ["sonnet","opus"]
        │  read at loop time by
        ▼
ralph_runner_openhands.sh  (cascade advance loop in oh_main)
```

## Key files (Phase 2)

- `.pockethands-patches/v0/openhands/app_server/ralph_runner_profile.py` —
  `normalize_profile_list`, `get_profile_list_from_settings`, the three
  `read_user_*_fallback_profiles` accessors, and
  `project_ralph_fallback_profiles_get_response` (all read-only; the Flutter
  client owns writes).
- `.pockethands-patches/v0/openhands/server/settings/schema.py` — the three
  `default_ralph_*_fallback_profiles: list[str]` schema fields.
- `.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py` —
  `_resolve_ralph_profiles` now returns the worker fallback list;
  `_build_init_argv` passes `--worker-fallback-profiles`.
- `.cursor/skills/ralph/scripts/ralph_init.sh` — accepts
  `--worker-fallback-profiles` and stamps `runner.openhands.fallback_profiles`.
- `.cursor/skills/ralph/scripts/ralph_runner_openhands.sh` — `OH_WORKER_FALLBACKS`
  load, `oh_marker_is_capability_fail`, `_oh_pl_emit` (records `OH_TURN_MARKER`),
  and the cascade advance loop in `oh_main`.
- `.pockethands-patches/v0/tests/settings/test_ralph_fallback_profiles_setting.py`
  — 34 tests (normalize / get / file-read / isolation / projection).
- `.cursor/skills/ralph/scripts/tests/test_worker_fallback_cascade.sh` —
  28 assertions (classifier truth table + cascade advance / exhaust / stop /
  empty-list / failed-switch-skip).

## Testing / Verification (Phase 2)

- `pytest tests/settings/test_ralph_fallback_profiles_setting.py` → **34 passed**.
- `pytest tests/settings/ tests/ralph/` → the only failures (14) are
  **pre-existing** on this bare host (JWT/token harness `401`s) — verified
  identical with the Phase-2 changes stashed (same 14 fail at HEAD). Phase 2
  adds 34 passing tests and breaks none.
- `bash test_worker_fallback_cascade.sh` → **28 ok / 0 fail**.
- Existing Oracle-Prime bash tests still green (takeover/handback 22,
  spiral-detection 14, disabled-parity 19) — the cascade reuses but doesn't
  disturb the Prime path.
- `bash -n` clean on `ralph_init.sh` + `ralph_runner_openhands.sh` locally AND
  on WSL after deploy.

## Deploy (Phase 2)

- **Bin scripts** (`ralph_init.sh`, `ralph_runner_openhands.sh`): ✅ deployed to
  `/home/claude/openhands-ralph/bin/` (base64-stream tarball), `bash -n` clean
  on the far side. WSL pre-deploy sizes matched repo HEAD exactly (no WSL-only
  drift to clobber).
- **Overlay `.py`** (`ralph_runner_profile.py`, `ralph_supervisor.py`,
  `schema.py`): these are **baked into the OpenHands Docker image at build**
  (AGENTS.md §2.5) — NOT hot-deployable. They require a Docker image rebuild +
  OpenHands server restart on the live box. Until that rebuild runs, a new loop
  start will stamp an **empty** `fallback_profiles` (the supervisor that reads
  the fallback list lives in the un-rebuilt image), so the cascade is dormant.
  Once rebuilt, the worker cascade is live end-to-end.

  **✅ DONE — rebuilt + deployed `:patches-v71` (2026-06-10).** Built `FROM`
  the live `:patches-v70` via the standard vNN-stage flow in
  `/home/claude/openhands-build/current/` (`Dockerfile.v71` +
  `v71-stage/…` mirror; checked into the repo at
  `.pockethands-patches/v0/Dockerfile.v71`). The in-container import smoke
  (`v71-stage/smoke_check_v71.py`) asserts all three overlays import with the
  right symbols — **10/10 OK** at build time. Flipped `POCKETHANDS_IMAGE=` in
  `/home/claude/openhands-app.env` (prior v70 line commented as rollback +
  `.bak-<ts>` backup) and `systemctl --user restart openhands-app`. Verified:
  `is-active=active`, `Application startup complete` + Uvicorn on :3000 with no
  Traceback/ImportError, the live container's three overlay files md5-match the
  repo (`f872f85a…` / `dba887f3…` / `8812bca7…`), the three
  `default_ralph_*_fallback_profiles` fields are present in the running
  `schema.py` (lines 100–102), `read_user_runner_fallback_profiles` is callable
  in-container, and `https://oh.jeltechsolutions.com/ → 200`. **Rollback:** set
  `POCKETHANDS_IMAGE=` back to the commented `:patches-v70` (or the `.bak-*`
  backup) and restart.

  > Drift note: the live tag was already at `:patches-v70` while the repo /
  > build-dir topped out at `Dockerfile.v69` — v70 (the `agent_config_import
  > DELETE /last-sync-status` batch) was built on WSL but its `Dockerfile.v70`
  > was never checked back in. v71 was therefore authored `FROM` the live v70
  > **tag** directly (the correct base), and its Dockerfile IS checked in to
  > stop the drift compounding.


---

# Phase 2.1 — Cooldowns + error taxonomy (ported from Homer)

**Why:** Phase 2's cascade was correct but *thin* — it advanced through fallbacks
*within a single turn* but had **no cross-iteration memory**. A model that died on
a quota/429 would be re-tried as the lead worker on the **very next iteration**,
burn the turn failing, then cascade again — every iter, forever. Homer solved this
long ago with a **cooldown / circuit-breaker** (`homer_runner.py` `_classify_error`
+ `_save_cooldowns`; `homer_cooldowns.sh`). The user's directive was explicit:
*"REFER TO HOMER — we already do this."* Phase 2.1 ports Homer's behaviour into
the OpenHands runner so a quota/wedge-dead profile is **skipped across iters**.

## What it does

1. **Error taxonomy** — `oh_classify_marker_reason <marker>` maps a turn's
   terminal marker to one of Homer's reason words:
   - `quota` — HTTP 429, `rate limit`, `quota`, `insufficient balance`,
     `concurrency`, or a GLM z.ai numeric code `1302..1313`. **Cool 5h.**
   - `wedge` — non-tool-call wedge, context-overflow, or read/connect timeout.
     **Cool 20m** (payload-specific, may clear — short, like Homer's `wedge_min`).
   - `transient` — 5xx server error. **No cooldown** (Homer same-target-retries
     these; here the cascade just advances without cooling).
   - `none` — success / question / human-gate / permanent. **No cooldown.**

2. **Cooldown persistence** — `oh_cooldown_set <profile> <reason>` writes to **two**
   files, exactly mirroring Homer's shared-global + per-project split:
   - SHARED `~/.openhands/cooldowns.json` — quota is an account-wide fact, true
     for every project, so it's global (Homer: `~/.homer/cooldowns.json`).
   - PER-PROJECT `<workspace>/.ralph/cooldowns.json` — local inspection / back-compat.
   Merge-on-write — never clobbers another key, and a **longer existing `until`
   wins** (never un-cool early). Keyed by `profile:<name>` (the OH runner switches
   by saved-profile NAME, not by `endpoint|model` like Homer).

3. **Skip-cooled on advance** — `oh_cooldown_active <profile>` reads BOTH files
   (a hit in either ⇒ cooling). When the cascade picks the next hop it **skips any
   fallback currently cooling** and lands on the first live one; if all remaining
   are cooling, the list is exhausted and the last marker stands.

4. **Cool-and-advance** — on each failed turn the just-failed profile (primary or
   fallback) is cooled by reason, then the next un-cooled fallback is tried. If the
   whole cascade ends on a capability failure, the final profile is cooled too so
   the next iter doesn't lead with a known-dead model.

## Durations (env-overridable)

- `OH_COOLDOWN_QUOTA_SEC` — default **18000** (5h). Matches the global 24h→5h
  change made to Homer's recheck window.
- `OH_COOLDOWN_WEDGE_SEC` — default **1200** (20m). Matches Homer's `wedge_min`.

## Key files (Phase 2.1)

- `.cursor/skills/ralph/scripts/ralph_runner_openhands.sh` — the cooldown helpers
  (`oh_cooldowns_*_path`, `oh_classify_marker_reason`, `oh_cooldown_active`,
  `oh_cooldown_set`) and the cool-and-skip wiring inside `oh_main`'s cascade loop.
- `.cursor/skills/ralph/scripts/tests/test_worker_fallback_cascade.sh` — extended
  to **55 assertions** (was 28): taxonomy truth table, persistence to both files,
  no-op on transient/none, expired-cooldown handling, cascade-skips-a-cooling
  fallback (case F), cascade-cools-the-failed-primary (case G).

## Testing / Verification (Phase 2.1)

- `bash test_worker_fallback_cascade.sh` → **PASS=55 FAIL=0**. Cooldown cases use
  isolated `OPENHANDS_HOME` + `WORKSPACE` temp dirs so they never touch the real
  `~/.openhands/cooldowns.json`.
- `bash -n` clean on the runner + test.
- The pre-existing `test_loop_fallback_models_plumbing.sh` failure
  (`PROJECT_ROOT: unbound variable` when `_loop_inner.sh` is sourced bare) is
  **unrelated** — verified identical with these changes stashed.

## Inspecting / clearing cooldowns (ops)

The OH runner reuses the same on-disk shape Homer's `homer_cooldowns.sh` prints,
so a quota'd profile is visible as a `profile:<name>` entry with `reason` +
`until` in `~/.openhands/cooldowns.json` (shared) and the project's
`.ralph/cooldowns.json`. Delete either file (or the specific key) to un-cool early;
entries self-expire at `until` regardless.

## Still a fast-follow (unchanged from Phase 2)

Oracle & Oracle-Prime fallback lists are persisted + plumbed through config, but
their **runtime consumption** (Prime takeover walking its own fallback+cooldown
chain) remains a fast-follow. Only the **Worker** cascade is wired end-to-end.

---

# Homer ↔ OpenHands-runner cascade parity (verified 2026-06-10)

The user's directive was *"refer to Homer — we already do this."* This table maps
each behaviour in Homer's proven cascade (`homer_runner.py` +
`homer_cooldowns.sh`) to its OpenHands-runner (`ralph_runner_openhands.sh`)
equivalent, so a reviewer can confirm they match. The one structural difference:
Homer drives raw `endpoint|model` HTTP calls and keys cooldowns by
`endpoint|model`; the OH runner drives a server-managed conversation via
`switch_profile` and keys by saved-profile NAME (`profile:<name>`).

| Behaviour | Homer (`homer_runner.py`) | OH runner (`ralph_runner_openhands.sh`) |
|---|---|---|
| Advance trigger | model-capability failure in a turn (wedge / ErrorEvent / context-overflow); transient 5xx retried first | `oh_marker_is_capability_fail` (no-tool-call / context-overflow / API-offline) |
| Same conversation on advance | re-sends same prompt to next target | `oh_switch_profile` + `oh_send_message` re-sends same prompt, same conv |
| Walk the whole list | iterates fallback targets until one works or exhausted | `while … OH_CASCADE_IDX < #fallbacks` |
| Error taxonomy | `_classify_error` → quota / auth / transient / wedge / permanent | `oh_classify_marker_reason` → quota / wedge / transient / none |
| quota signals | 429, GLM 1302-1313, "insufficient balance", "rate limit", "quota", "concurrency" | same set (429 / GLM 1302-1313 / insufficient-balance / rate-limit / quota / concurrency) |
| Cooldown on quota | cool model 5h (was 24h) | `oh_cooldown_set … quota` → 5h (`OH_COOLDOWN_QUOTA_SEC`) |
| Cooldown on wedge | short ~20m so the same big payload doesn't re-wedge every round | `oh_cooldown_set … wedge` → 20m (`OH_COOLDOWN_WEDGE_SEC`) |
| transient 5xx | no cooldown, same-target retry budget | classified `transient` → no cooldown (cascade just advances) |
| Cooldown files | shared `~/.homer/cooldowns.json` + per-project `.homer/cooldowns.json`, merged (longest `until` wins) | shared `~/.openhands/cooldowns.json` + per-project `.ralph/cooldowns.json`, merged (longest `until` wins) |
| Skip cooled targets | skips cooled model/group when choosing next hop | `oh_cooldown_active` skip in the advance loop |
| Self-expiry | entries expire at `until`; `--clear` wipes | entries expire at `until`; delete file/key to clear early |
| Spiral handling (separate) | repeated-identical-action spirals → Oracle/Prime takeover, NOT the cascade | same — `oh_spiral_*` + Prime takeover; cascade only fires on capability-fail |

**Not yet at parity (fast-follow):** Homer's cascade also walks fallbacks for the
**Oracle** and **Prime** roles; the OH runner currently wires only the **Worker**
cascade end-to-end (Oracle/Prime fallback lists are persisted + plumbed through
config but their runtime consumption is deferred — see "Still a fast-follow").
