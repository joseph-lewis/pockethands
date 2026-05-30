# PocketHands Full QA Report — 2026-05-30

- **Date**: 2026-05-30
- **Target**: PocketHands Flutter app (`pockethands/`) on Android emulator — *bring-up BLOCKED, see Environment*
- **Server**: `https://oh.jeltechsolutions.com`
- **Tools**: Marionette (native) / Playwright (web) — *Marionette NOT connected this run, see Environment*
- **Deploy state observed**: server reachable; `/api/v1/web-client/config` returns OSS WebClientConfig (`gitlab_enabled: false`, `providers_configured: []`) — see §Setup probe below
- **Run mode**: UNATTENDED (Ralph autonomous loop, iter-024) — no human present for the §0.7 OAuth HALT points
- **Duration**: in progress (incremental report)

---

## Summary

> Counts are updated incrementally as sections complete (per §0.4). Initial scaffold below.

- Screens tested: 0 (sweep not yet started)
- TV checks: 15 total (0 pass / 0 fail / 0 deploy-gated / 0 blocked recorded so far)  ← TV-1…TV-12 (UX batch) + TV-13…TV-15 (2026-05-30 deploy)
- Issues found: 0 (🔴 0 crit / 🟡 0 warn / 🔵 0 info)
- Screenshots: 0

---

## Part A — 15-check verification results

_(One subsection per TV-1…TV-15 appended as each is run.)_

---

## Part B — Full-app sweep findings

### 🔴 Critical issues
_(none recorded yet)_

### 🟡 Warnings
_(none recorded yet)_

### 🔵 Info
_(none recorded yet)_

---

## Part C — Deferred/deploy-gated state

_(Part C table appended when the PART-C task runs.)_

---

## Screens Tested

| Route | Screen | Status (✅/⚠️/❌/blocked) | Notes |
|---|---|---|---|
| _(populated during the sweep)_ | | | |

---

## Recommendations (prioritized)

_(populated as findings accumulate)_

---

## Environment / blockers (what couldn't be tested and why)

### Setup probe — deploy state (§0.5 / Part C deploy-state probe)

Ran the read-only deploy-state probe at iter-024 start:

```
curl -s https://oh.jeltechsolutions.com/api/v1/web-client/config
```

Result (server reachable, HTTP 200):

```json
{
  "app_mode": "oss",
  "feature_flags": { "enable_billing": false, "hide_llm_settings": false, "enable_onboarding": false, ... },
  "providers_configured": [],
  "gitlab_enabled": false,
  "provider_default_hosts": { "github": "github.com", "gitlab": "gitlab.com", ... },
  "slack_enabled": false,
  "kind": "WebClientConfig"
}
```

**Observations relevant to later checks:**
- Server is **up and reachable**.
- This is the **upstream OpenHands** `WebClientConfig` shape, not the PocketHands-custom `/web-client/config` the PRD's TV-5 expects (which would advertise `github`/`gitlab` in an `available_providers` list).
- **`gitlab_enabled: false`** and **`providers_configured: []`** → the GitLab OAuth provider is **NOT advertised** by this endpoint at probe time. This is directly relevant to **TV-5** (GitLab onboarding button presence is server-gated) and **TV-11** (GitLab callback). Per §0.5 these would classify FAIL-deploy-gated pending `GITLAB_OAUTH_*` env wiring — to be confirmed when those checks run.
- No image/version tag is exposed by this endpoint (`updated_at` is a `2026-01-01` placeholder), so the v25 image tag claimed by the PRD could not be confirmed from the probe alone.

### Emulator / Marionette bring-up — **BLOCKED**

Attempted the §0.2a.1 single-emulator bring-up. Findings:

- **AVDs exist** — `flutter emulators` lists 31 emulators (many Android AVDs available), so the SDK images are present.
- **No emulator is currently booted** — `adb devices` returns an empty device list.
- **`emulator` binary not on PATH** — the standalone `emulator` launcher is not resolvable; only `flutter emulators --launch <id>` would be available to boot one.
- **Marionette is NOT connected** — there is no `marionette` MCP server in this Ralph runner's tool set and no `marionette` CLI on PATH. Marionette is the *primary* driver the entire test plan depends on (§0.1) for `getScreenDescription` / `tap` / `takeScreenshot` against the native app. Without it, even a booted-and-running app cannot be driven or screenshotted per §0.2a.1 step 5–6.
- **Unattended run** — this is the Ralph autonomous overnight loop (iter-024); no human is present to perform the §0.7 HALT-1 / HALT-2 OAuth sign-ins, which gate the entire signed-in app.

**Decision (per the SETUP gate "…or BLOCKED reason recorded" + the standing E2E guardrail "unattended" branch):** the emulator/Marionette bring-up is recorded as **BLOCKED — Marionette MCP not connected in this Ralph runner + no booted device + unattended (no human for OAuth halts)**. Booting an emulator and running a full `flutter run` gradle build (~10–20 min) was deliberately NOT attempted because (a) it risks the 30-min iter budget / auto-background hazard, and (b) it yields nothing testable without Marionette to drive it.

**Consequence for downstream tasks:** every TV-* and SB-* check in this plan requires Marionette-driven native interaction and/or a human OAuth sign-in. Under this unattended/no-Marionette environment, those will be recorded `BLOCKED — needs Marionette driver + attended human OAuth` as each task is reached, with the human-runnable checklist preserved here. The deploy-state probe results above remain valid and reusable for the Part C deploy-gated classification regardless of driver availability.

### Manual run checklist (for an attended re-run by Joseph)

To execute this plan live, the following are required (none are Ralph-runnable in this environment):
1. A Marionette MCP server connected in the driving client (Cursor/Claude with `server: marionette`).
2. A booted Android emulator (`flutter emulators --launch <avd>`; e.g. `Medium_Phone_API_34`) with `adb devices` showing it as `device`.
3. `flutter run` from `pockethands/`, capturing the Dart VM Service URI for `marionette connect`.
4. Joseph present for HALT-1 (GitHub sign-in) and HALT-2 (GitLab Authorize), plus the TV-15 2nd-GitHub-login allow-listing.
