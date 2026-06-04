---
tags: [project-doc, pockethands, llm-profiles, performance, ux]
date: 2026-06-04
status: complete
---
# LLM Profile Picker — Snappy Save Fix (capability probe no longer blocks)

## Summary
Picking a model for the Autopilot **Worker / Oracle / Oracle Prime** roles
took **~8 seconds and usually *failed*** (showed an "inconclusive" result).
Root cause: the pre-save **capability probe** made a blocking LLM call to a
reasoning model that genuinely takes 8–28 s. Fix: **save first, probe in the
background** — the pick now persists in **~0.6 s** and verification happens
non-blocking.

## Root cause (proven with live timing)
The model picker called `_runAgenticCapabilityGate` **before** saving. That
gate hit `POST /api/v1/llm-profiles/<name>/capability-probe`, which issues a
real `/chat/completions` round-trip to validate the model can tool-call.

Live server-side timing (via `docker exec openhands-app python3` + `httpx`):

| Model | Probe time | Result |
|---|---|---|
| **haiku** (non-reasoning) | 3.6 s | ✅ `ok` |
| **opus** (reasoning, AI2 `cp/` bridge) | 8.0 s → ReadTimeout | ❌ `provider_error` |
| **sonnet** (reasoning) | 8.0 s → ReadTimeout | ❌ `provider_error` |

Direct httpx timing of opus/sonnet **5× sequential**: `8s, 9s, 11s, 13s, 14s,
28s` — wildly variable. These are **reasoning models** that "think" before
answering even a trivial probe. So:

- An **8 s** server timeout is **doomed** for reasoning models.
- A **30 s** timeout "works" but is a terrible UX (you wait half a minute to
  save a dropdown).
- The real bug was **blocking the save on the probe at all.**

## What changed
- **`llm_profiles_screen.dart`** — replaced the blocking pre-save gate with a
  **save-first / probe-after** (optimistic write) pattern for all three picker
  tiles:
  1. The pick saves **immediately** via `controller.pick(profileName)`.
  2. The success snackbar shows instantly.
  3. A **background** probe runs via `unawaited(_verify*InBackground / _warnOracleInBackground)`.
  4. On a *deterministic* hard-fail, a **deferred** "Keep it / Switch back"
     dialog appears (Worker / Oracle Prime), or a warning snackbar (Oracle).
- Deleted the now-dead `_runAgenticCapabilityGate` + `_showAgenticCapabilityBlockDialog`
  + the `_probing` spinner field from all three tiles (tiles always show a
  chevron and are always tappable).
- **`capability_probe_service.dart`** — bumped `receiveTimeout` 12 s → **35 s**.
  Since the probe is now in the background, a generous budget is free and stops
  reasoning models from false-negativing.

## Sentinel review fixes (pass_with_warnings, 6 findings)
Two real findings were fixed; the rest dismissed with reasons:
- **Revert-save failures were silent** → added `_revertAgenticProfile` which
  inspects the `SaveSettingsResult` and shows a *"Couldn't switch back — still
  on the new model"* snackbar on failure.
- **Reverting could lose the previous model's force override** → on revert,
  `_revertAgenticProfile` restores the force flag (`previous == null` clears it,
  `previous != null` sets `true`, which is a safe no-op for capable models).
- **No probe observability** → added `debugPrint('[capability-probe] profile=…
  took=…ms outcome=…')` so a future timeout/latency regression isn't invisible.

## Architecture / design decisions
- **Optimistic write** is the right pattern: the gate's *purpose* (warn about a
  model that can't tool-call) is preserved, it just happens *after* the save
  instead of blocking it. An **unreachable/timeout** probe returns
  `_BgProbeAction.none` and **never nags** (PRD §3.5).
- **Oracle never reverts** (it only reasons) — a hard-fail is a soft warning.
  **Worker / Oracle Prime** are agentic, so a hard-fail offers a revert.

## Key files
- `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`
- `pockethands/lib/features/settings/llm_profiles/capability_probe_service.dart`
- `pockethands/test/llm_profiles_screen_test.dart`

## Testing / verification
- `flutter analyze` → clean; `flutter test llm_profiles_screen_test.dart` → 46/46.
- **Live on emulator-5554**: tapped **opus** (the model that used to freeze 8 s)
  → picker closed + *"Autopilot will use opus"* snackbar + *"Currently: opus"*
  in **~0.6 s**. Waited 11 s → **no spurious** background-probe dialog.

## Dependencies / side effects
- **Server still runs the stale 8 s probe budget.** The overlay
  (`.pockethands-patches/v0/openhands/server/routes/llm_capability.py`) already
  has a **30 s** default (`_DEFAULT_PROBE_TIMEOUT_SEC = 30.0`, env-overridable
  via `POCKETHANDS_CAPABILITY_PROBE_TIMEOUT_SEC`) but **is not deployed**. The
  snappy save works **regardless** of the server timeout; the redeploy only
  affects whether opus/sonnet get a *real* background verdict (vs. silently
  passing on the 8 s `provider_error`). Deploy per runbook §2.5 when convenient.
- **Future optimization (ties into Issue 14 caching):** cache the probe verdict
  per profile so we don't re-probe (and re-bill) a model we've already verified.
