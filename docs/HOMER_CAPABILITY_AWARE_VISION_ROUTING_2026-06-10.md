---
tags: [project-doc, pockethands, homer, vision, multimodal, routing, oracle-prime, bugfix]
date: 2026-06-10
status: complete
---
# Homer Capability-Aware Vision Routing (+ claude-vision repoint)

## Summary

Homer used to route **every** image turn to a hand-configured `vision_models`
chain, even when the **active worker model was itself natively multimodal**
(GPT-5.x, Gemini, Claude Sonnet/Opus/Haiku). That forced image turns through a
separate, often flakier, vision worker — concretely the AI2-bridge
`claude-vision` (`cp/claude-sonnet-4-6`) which had a **0% landing rate** this run
(wedged 31/31, full 120s timeout, never returned a byte). This change makes
vision routing **capability-aware**: an image goes **direct to the active model**
when that model can read images, and only falls to the dedicated `vision_models`
chain when the active model is text-only. It also **repoints** `claude-vision`
off the dead `cp/claude-sonnet-4-6` to `cp/claude-opus-4-8` (141 successful calls
on the *same* bridge this run).

This is a **Homer-only** change — GoCode/Autopilot does NOT need it (see below).

## Root cause (from the live logs)

`claude-vision` = `cp/claude-sonnet-4-6` via the AI2 PTY bridge
(`ai2.jeltechsolutions.com/v1`). In one 36-iteration run:

| Model | Endpoint | Outcome |
|---|---|---|
| `cp/claude-sonnet-4-6` (claude-vision) | AI2 bridge | **26 fellover / 0 ok** — wedged 31×, every wedge a full ~120,000ms timeout |
| `cp/claude-opus-4-8-high` | **same** AI2 bridge, same creds | **141 ok** |

The bridge is healthy (opus works); `cp/claude-sonnet-4-6` specifically can't be
served by it (PTY session hangs instead of returning a clean 404 — a documented
bridge behavior, see `~/.cursor/skills/homer/ORACLE_BRIDGE_FIX.md`). Separately,
there were **0 actual image turns** in the run — the wedges all happened on the
normal text fallback chain; the GUI "Vision chain" panel just renders the shared
`endpoint|model` cooldown, which is why a text-turn wedge reddened the vision
pill.

But the deeper design gap remained: even when a *real* image turn arrives and the
active model is GPT-5.x/Gemini/Claude (all multimodal), Homer would still detour
to the vision chain because it had **no per-model vision-capability knowledge**.

## What Changed (`~/.cursor/skills/homer/`)

### `scripts/homer_runner.py`
- **New `_model_supports_vision(model)`** + two substring tables
  (`_VISION_OK_SUBSTRINGS_DEFAULT`, `_VISION_TEXT_ONLY_SUBSTRINGS_DEFAULT`) and an
  `_env_substrings()` helper for runtime overrides via
  `HOMER_VISION_OK_MODELS` / `HOMER_VISION_TEXT_ONLY_MODELS`.
  - **Vision-capable:** `gpt-4o/4.1/5.x`, `gemini`, `claude-sonnet/opus/haiku/3/4`,
    `glm-4.6v/4.5v/4v`, `-vl`/`qwen-vl`/`pixtral`/`llava`/explicit `vision`.
  - **Text-only (deny):** `glm-4.6/4.5/5`, `deepseek`, `qwen3-coder`/`qwen-coder`,
    `kat-coder`, `nemotron`, `kimi`, `codestral`.
  - **Ordering matters:** vision-capable substrings are checked **first**, because
    the GLM vision variant `glm-4.6v` is a *superstring* of the text-only
    `glm-4.6` — checking text-only first would wrongly deny `glm-4.6v`. Unknown
    models default to **False** (route to the dedicated vision chain — the safe
    choice, since a text-only model silently drops an image).
- **Rewrote the `chat_complete` image-turn branch** into two cases:
  1. **Active model is vision-capable** → build targets from the **active model +
     its normal fallbacks**, then **append the `vision_models` chain as a tail
     fallback** (so a wedge/cooldown on the active model still has a vision-capable
     backstop). The image goes direct; no detour.
  2. **Active model is text-only** → route to the dedicated `vision_models` chain
     (`vision_models[0]` + its fallbacks), exactly as before.
  - Text turns, and image turns with neither a capable active model nor a vision
    chain, fall through to the normal text cascade.

### `templates/config.json.tmpl`
- Repointed the `glm-cascade` preset's `claude-vision` entry
  `cp/claude-sonnet-4-6` → `cp/claude-opus-4-8` (with a `_repoint_comment`
  recording the 0%-landing evidence). Updated the `_vision_models_comment`
  example to match. `glm-4.6v` remains the **primary** vision target.

### `tests/vision_routing_test.py` (NEW — 7 cases)
- Capability-map assertions (vision vs text-only; the `glm-4.6` vs `glm-4.6v`
  deny-list edge).
- **Routing proof** observed via the FIRST attempted target, with
  `urllib.request.urlopen` monkeypatched (zero network):
  - image + `cx/gpt-5.5` → first target is **`cx/gpt-5.5`** (direct), NOT the
    vision chain.
  - image + `glm-4.6` (text-only) → first target is **`glm-4.6v`** (vision chain).
  - text turn → active model regardless of vision config.
  - image + capable model + no vision chain → still direct (no crash).

### Live running loop
- The running loop's `.homer/config.json` had its `claude-vision` entries
  repointed to `cp/claude-opus-4-8` (2 entries: `runner.vision_models` + the
  `glm-cascade` preset), so the current run benefits immediately.

## Testing / Verification (proof)

- **Full `tests/` suite: 11/11 PASS** — the new `vision_routing_test.py` (7/7)
  plus 10 pre-existing suites including `backward_compat_regression_test.py` and
  `per_target_call_test.py` → **no regression**.
- `python3 ast.parse homer_runner.py` → OK.
- The two decisive routing tests prove the exact behavior change: a capable
  active model now keeps the image (GPT example), while a text-only active model
  still uses the vision chain (GLM example).
- Sentinel review submitted (run `srwrm6ri8…`); reviewer model hit a transient
  **429 usage-limit** on 8/8 modules (same upstream quota as earlier this
  session, ~8 min reset) — non-blocking, not a code defect. Re-run when quota
  recovers.

## Deployment

- Homer changes live in the **global** `~/.cursor/skills/homer/` and are
  **committed** there (`a417a8a`). The running loop executes the global
  `homer_runner.py`, so the **next image turn** uses capability-aware routing
  immediately; the live config repoint is already in effect.
- No WSL deploy involved — this is Homer (Mac-only), not Autopilot.

## Does GoCode/Autopilot need the same fix? — NO

Verified by inspection:
- The Homer gap lives in Homer's **own** per-turn model router
  (`homer_runner.chat_complete` → `_messages_have_image` → `vision_models`).
- **Autopilot's runner (`ralph_runner_openhands.sh`) has no such router.** It
  POSTs plain user-turns to the OpenHands conversation API and swaps whole
  **profiles** via `switch_profile`; the actual LLM call (image content included)
  is made **server-side by OpenHands/litellm** using the user's active profile.
  There is no `vision_models` chain, no `_messages_have_image`, no per-turn vision
  routing to be wrong.
- So if a GoCode user's selected profile is multimodal (GPT-5.x, Gemini, Claude),
  OpenHands/litellm already sends the image straight to it natively — the very
  behavior this fix gives Homer. GoCode's only adjacent concern is a UX one
  (surface vision-capability in the profile picker so a user is warned if they
  pick a text-only model and then send an image), which is separate from this
  routing fix.

## Dependencies / Side Effects

- **Behavior change (intended):** image turns on a vision-capable active model no
  longer detour to the dedicated vision worker; they hit the active model, with
  the vision chain as a backstop.
- **Tuning:** teach Homer a new model without code edits via
  `HOMER_VISION_OK_MODELS` / `HOMER_VISION_TEXT_ONLY_MODELS` (comma-separated
  substrings, appended to the defaults).
- **Infra limits unchanged (not fixable in Homer):** free 9router vision routes
  are still broken (`kr/glm-4.6v` → 400), and vision payloads are larger so a
  capable model behind a flaky PTY bridge can still wedge — the change reduces
  reliance on the dedicated vision worker but doesn't make vision free everywhere.
- The repoint only changes the **Claude** vision backstop; `glm-4.6v` (z.ai,
  HTTP 200) remains the primary vision target.
