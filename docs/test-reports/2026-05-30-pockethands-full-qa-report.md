# PocketHands Full QA Report — 2026-05-30

**Date:** 2026-05-30 · **Target:** Android emulator `emulator-5554` (sdk gphone64 arm64, debug build) + server `https://oh.jeltechsolutions.com` · **Tools:** Marionette (Flutter native, MCP 0.5.0 / app `marionette_flutter ^0.5.0`) + Playwright (web/OAuth) · **Deploy state observed:** `web-client/config` → `app_mode:oss`, `gitlab_enabled:false`, `providers_configured:[]`, `enable_onboarding:false`, `auth_url:null` (probed SETUP, HTTP 200; re-probed iter-034, still 200) · **Duration:** in-progress (live run started SETUP @ iter-033; app re-attached on fresh VM URI @ iter-034).

> This is the FRESH live report. The earlier source-only pass was archived to
> `2026-05-30-pockethands-static-review-baseline.md` and is NOT a tested result —
> no verdicts are carried over. Every TV/SB verdict below comes from a real
> Marionette `getScreenDescription`/`getInteractiveElements` + a screenshot captured
> this run.

## Summary
- Screens tested: 1 (launch / onboarding Welcome)
- TV checks: 15 (0 pass / 0 fail / 0 deploy-gated / 0 blocked) — _pending TV-1…TV-15_
- Issues found: 0 (🔴 0 crit / 🟡 0 warn / 🔵 0 info) — _pending sweep_
- Screenshots: 2

## Part A — 15-check verification results
_(One subsection per TV-1…TV-15, appended as each check is driven live.)_

## Part B — Full-app sweep findings
### 🔴 Critical issues
_(none yet)_
### 🟡 Warnings
_(none yet)_
### 🔵 Info
_(none yet)_

## Part C — Deferred/deploy-gated state
_(Table appended at PART-C.)_

## Screens Tested
| Route | Screen | Status (✅/⚠️/❌/blocked) | Notes |
| --- | --- | --- | --- |
| `/onboarding` (welcome) | Onboarding · Welcome to PocketHands | ✅ | SETUP launch screen — live widget tree + screenshots captured (`screenshots/2026-05-30-SETUP-launch-welcome.png` iter-033, `…-iter034.png` iter-034 fresh re-attach). Marionette driving the live app confirmed on URI `…55636…/ws`. |

## Recommendations (prioritized)
_(appended at FINAL.)_

## Environment / blockers (what couldn't be tested and why)
- **Live run is ATTENDED-mode E2E.** Emulator `emulator-5554` booted, `flutter run -d emulator-5554` (debug) running, VM Service `ws://127.0.0.1:55636/AQAAqLLYNEU=/ws` (refreshed iter-034 after the iter-033 run lost the device), Marionette connected. Serial + URI recorded in `.ralph/notes/emulator.txt` so later iters RE-ATTACH to the SAME app (and re-run `flutter run` if the VM port is dead).
- **HALT points** (TV-5 HALT-1 GitHub sign-in, TV-11 HALT-2 GitLab authorize, TV-15 2nd allow-listed GitHub login) require Joseph to enter credentials / press Authorize — those steps are paused for the human per §0.7; everything around them is driven by the agent.

---

## SETUP — live bring-up (iter-033, re-verified live iter-034)
- **GATE met (no escape hatch):**
  - Emulator `emulator-5554` showed `device` in `adb devices`.
  - **iter-034 re-verification:** the iter-033 `flutter run` had lost its device connection (app died; old VM port 51599 went dead — confirmed `pidof com.jeltechsolutions.pockethands` empty + port 51599 refused). iter-034 re-ran `flutter run -d emulator-5554`, which built+installed the debug build and exposed a **fresh** VM Service at `http://127.0.0.1:55636/AQAAqLLYNEU=/` (ws `…/ws`).
  - `marionette connect ws://127.0.0.1:55636/AQAAqLLYNEU=/ws` → **Successfully connected**.
  - `get_interactive_elements` (captured iter-034 against the fresh URI) → live widget tree: `RichText` (wave logo glyph `󰚖` @ 173,100 64×64), `Text "Welcome to PocketHands"` (28sp, centered), body `Text "A native mobile client for PocketHands. Pick a project, pick a model, talk to an agent that is actually editing real cloned repos in isolated sandboxes — and walk away with your screen locked while it works."`, `FilledButton` (Get Started, enabled, 52h). Proves Marionette is driving the live app.
  - Launch screenshots saved: `screenshots/2026-05-30-SETUP-launch-welcome.png` (iter-033, 1080×2400) + `screenshots/2026-05-30-SETUP-launch-welcome-iter034.png` (iter-034 fresh full-device capture incl. status bar `12:57` + DEBUG banner, 1080×2400).
- **§C deploy probe (re-run iter-034):** `GET https://oh.jeltechsolutions.com/api/v1/web-client/config` → HTTP 200; `app_mode:oss`, `gitlab_enabled:false`, `providers_configured:[]`, `enable_onboarding:false`, `slack_enabled:false`; `/api/health` → 200. Recorded for TV-5/TV-6/TV-11/TV-13 deploy-gating context (full Part-C table appended at PART-C).
- **Verdict:** SETUP ✅ — live app under Marionette control on fresh URI `ws://127.0.0.1:55636/AQAAqLLYNEU=/ws`; later iters re-attach via `.ralph/notes/emulator.txt`.
