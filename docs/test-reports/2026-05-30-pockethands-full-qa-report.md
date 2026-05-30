# PocketHands Full QA Report — 2026-05-30

**Date:** 2026-05-30 · **Target:** Android emulator `emulator-5554` (sdk gphone64 arm64, debug build) + server `https://oh.jeltechsolutions.com` · **Tools:** Marionette (Flutter native, MCP 0.5.0 / app `marionette_flutter ^0.5.0`) + Playwright (web/OAuth) · **Deploy state observed:** `web-client/config` → `app_mode:oss`, `gitlab_enabled:false`, `providers_configured:[]`, `enable_onboarding:false`, `auth_url:null` (probed SETUP, HTTP 200; re-probed iter-034, still 200) · **Duration:** in-progress (live run started SETUP @ iter-033; app re-attached on fresh VM URI @ iter-034).

> This is the FRESH live report. The earlier source-only pass was archived to
> `2026-05-30-pockethands-static-review-baseline.md` and is NOT a tested result —
> no verdicts are carried over. Every TV/SB verdict below comes from a real
> Marionette `getScreenDescription`/`getInteractiveElements` + a screenshot captured
> this run.

## Summary
- Screens tested: 2 (onboarding Welcome + Sign-in)
- TV checks: 15 (1 pass / 0 fail / 0 deploy-gated / 0 blocked) — _TV-1 ✅; TV-2…TV-15 pending_
- Issues found: 0 (🔴 0 crit / 🟡 0 warn / 🔵 0 info) — _pending sweep_
- Screenshots: 4

## Part A — 15-check verification results
_(One subsection per TV-1…TV-15, appended as each check is driven live.)_

### TV-1 — No "self-hosted" / "OpenHands" in user-facing copy — ✅ PASS (live onboarding copy)

**Driven live (iter-035):** re-attached Marionette to `ws://127.0.0.1:55636/AQAAqLLYNEU=/ws` and read the ACTUAL rendered onboarding screens via `get_interactive_elements` + `take_screenshots` (+ adb `screencap` evidence files).

**Onboarding flow observed (3-step PageView):** Welcome → Sign in → (default-model step, gated behind OAuth). There is **no separate server-URL entry step** — confirms TV-1's "server URL now fixed/hidden" expectation (consistent with the deploy probe `enable_onboarding:false`, `app_mode:oss`).

**Welcome step** — live copy read verbatim from the widget tree:
- Title: `"Welcome to PocketHands"`
- Body: `"A native mobile client for PocketHands. Pick a project, pick a model, talk to an agent that is actually editing real cloned repos in isolated sandboxes — and walk away with your screen locked while it works."`
- ✅ "PocketHands" branding; ✅ "isolated sandboxes" (NOT "Docker sandboxes"); ✅ no "self-hosted"; ✅ no "OpenHands server"; ✅ no subscription/billing wording.
- Screenshot: `screenshots/2026-05-30-TV1-01-welcome.png`

**Sign-in step** — live copy read verbatim:
- Title: `"Sign in"`
- Sub: `"Sign in with the provider you used originally — or link a second provider later from Settings."`
- Hint (`Key: onboarding-signin-hint`): `"Already a PocketHands user? Sign in with the provider you used the first time. You can link a second provider later from Settings → Linked Providers, so next time you can sign in with either one."`
- Buttons: "Sign in with GitHub" (real GitHub mark), "Sign in with GitLab" (real GitLab tanuki) — logo verification belongs to TV-5/TV-3; noted here only because the screen was driven.
- ✅ no "self-hosted"; ✅ no "OpenHands server"; ✅ PocketHands-branded throughout.
- Screenshot: `screenshots/2026-05-30-TV1-02-signin.png`

**Scope note (honest):** the default-model onboarding step and the post-login Settings surfaces (Agent Config Sync, Knowledge Store Health, MCP Catalog, About/Licenses) listed in PRD TV-1 steps 3–4 sit **behind OAuth sign-in (HALT-1)**, which is the human-only step deferred in this unattended iter. Each of those surfaces has its **own dedicated TV check** that drives it live post-HALT-1: TV-4 (Agent Config Sync copy), TV-7 (Knowledge Store Health copy), and the MCP Catalog / About-Licenses copy under SB-6. The "OpenHands (server runtime, MIT)" legal attribution block (which MUST stay) is verified there, not here.

**Verdict:** ✅ **PASS** for all live-reachable onboarding copy — no marketing/UX string says "self-hosted" or "OpenHands server". Post-login copy surfaces tracked under TV-4 / TV-7 / SB-6.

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
| `/onboarding` (welcome) | Onboarding · Welcome to PocketHands | ✅ | SETUP launch screen — live widget tree + screenshots captured (`screenshots/2026-05-30-SETUP-launch-welcome.png` iter-033, `…-iter034.png` iter-034 fresh re-attach). Marionette driving the live app confirmed on URI `…55636…/ws`. TV-1 re-verified copy (iter-035): `screenshots/2026-05-30-TV1-01-welcome.png`. |
| `/onboarding` (sign-in) | Onboarding · Sign in | ✅ | TV-1 (iter-035) — live copy read via `get_interactive_elements`; PocketHands-branded, no "self-hosted"/"OpenHands". GitHub + GitLab buttons present. `screenshots/2026-05-30-TV1-02-signin.png`. |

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
