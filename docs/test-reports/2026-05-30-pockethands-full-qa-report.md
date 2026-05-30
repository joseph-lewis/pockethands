# PocketHands Full QA Report — 2026-05-30

**Date:** 2026-05-30 · **Target:** Android emulator `emulator-5554` (sdk gphone64 arm64, debug build) + server `https://oh.jeltechsolutions.com` · **Tools:** Marionette (Flutter native, MCP 0.5.0 / app `marionette_flutter ^0.5.0`) + Playwright (web/OAuth) · **Deploy state observed:** `web-client/config` → `app_mode:oss`, `gitlab_enabled:false`, `providers_configured:[]`, `enable_onboarding:false`, `auth_url:null` (probed SETUP, HTTP 200) · **Duration:** in-progress (live run started SETUP @ iter-033).

> This is the FRESH live report. The earlier source-only pass was archived to
> `2026-05-30-pockethands-static-review-baseline.md` and is NOT a tested result —
> no verdicts are carried over. Every TV/SB verdict below comes from a real
> Marionette `getScreenDescription`/`getInteractiveElements` + a screenshot captured
> this run.

## Summary
- Screens tested: 1 (launch / onboarding Welcome)
- TV checks: 15 (0 pass / 0 fail / 0 deploy-gated / 0 blocked) — _pending TV-1…TV-15_
- Issues found: 0 (🔴 0 crit / 🟡 0 warn / 🔵 0 info) — _pending sweep_
- Screenshots: 1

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
| `/onboarding` (welcome) | Onboarding · Welcome to PocketHands | ✅ | SETUP launch screen — live widget tree + screenshot captured (`screenshots/2026-05-30-SETUP-launch-welcome.png`). Marionette driving the live app confirmed. |

## Recommendations (prioritized)
_(appended at FINAL.)_

## Environment / blockers (what couldn't be tested and why)
- **Live run is ATTENDED-mode E2E.** Emulator `emulator-5554` booted, `flutter run -d emulator-5554` (debug) running, VM Service `ws://127.0.0.1:51599/zAbfaFldktY=/ws`, Marionette connected. Serial + URI recorded in `.ralph/notes/emulator.txt` so later iters RE-ATTACH to the SAME app.
- **HALT points** (TV-5 HALT-1 GitHub sign-in, TV-11 HALT-2 GitLab authorize, TV-15 2nd allow-listed GitHub login) require Joseph to enter credentials / press Authorize — those steps are paused for the human per §0.7; everything around them is driven by the agent.

---

## SETUP — live bring-up (iter-033)
- **GATE met (no escape hatch):**
  - Emulator `emulator-5554` showed `device` in `adb devices`.
  - Debug `flutter run -d emulator-5554` built+installed `app-debug.apk`, VM Service at `http://127.0.0.1:51599/zAbfaFldktY=/` (ws `…/ws`).
  - `marionette connect` → **Successfully connected**.
  - `get_interactive_elements` → live widget tree: `RichText` (wave logo glyph), `Text "Welcome to PocketHands"`, body `Text "A native mobile client for PocketHands…"`, `FilledButton` (Get Started). Proves Marionette is driving the live app.
  - Launch screenshot saved: `screenshots/2026-05-30-SETUP-launch-welcome.png` (1080×2400 PNG).
- **§C deploy probe:** `GET https://oh.jeltechsolutions.com/api/v1/web-client/config` → HTTP 200; `gitlab_enabled:false`, `providers_configured:[]`, `enable_onboarding:false`. Recorded for TV-5/TV-6/TV-11/TV-13 deploy-gating context (full Part-C table appended at PART-C).
- **Verdict:** SETUP ✅ — live app under Marionette control; later iters re-attach via `.ralph/notes/emulator.txt`.
