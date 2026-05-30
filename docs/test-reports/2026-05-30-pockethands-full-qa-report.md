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

- Screens tested: 0 (full sweep not yet started; TV-1 audited copy at the source level)
- TV checks: 15 total (1 pass / 0 fail / 0 deploy-gated / 0 blocked recorded so far)  ← TV-1 PASS (static copy, live screenshot deferred); TV-2…TV-15 pending. TV-1…TV-12 (UX batch) + TV-13…TV-15 (2026-05-30 deploy)
- Issues found: 2 (🔴 0 crit / 🟡 1 warn / 🔵 1 info)
- Screenshots: 0 (on-device capture BLOCKED — no Marionette/emulator this run)

---

## Part A — 15-check verification results

_(One subsection per TV-1…TV-15 appended as each is run.)_

### TV-1 — No "self-hosted" / "OpenHands" in user-facing copy (Issue #1)

**Verdict: ✅ PASS (source-verified static copy audit) · live-screenshot verification BLOCKED (no Marionette/emulator this run)**

> **Method note.** Per §0.5 TV-1 copy is classified *Flutter-side, testable now*, and §0.3 explicitly permits reading source to confirm a finding. Marionette/emulator is not connected in this unattended Ralph runner (see Environment → bring-up BLOCKED), so the live on-device screenshot pass is deferred; the substantive copy verification was done by auditing every rendered string literal in `pockethands/lib`. The forbidden terms are searched across the whole tree and each hit classified as *comment / technical identifier* (not user-facing → OK) vs *rendered string* (user-facing → must comply).

**Forbidden-string audit (`pockethands/lib`, 2026-05-30):**

| Term | Rendered user-facing string? | Evidence |
|---|---|---|
| `self-hosted` | **None.** All 5 hits are code comments. | `main.dart:1`, `memory_screen.dart:16`, `mcp_classify.dart:14`, `anthropic_oauth_service.dart:27`, `llm_profiles_screen.dart:1316` — all `//` comments. |
| `OpenHands server` / `OpenHands deployment` / `your OpenHands` | **None.** Every hit is a `//`/`///` doc comment (≈30 files, all service/auth headers). | e.g. `server_url_step.dart:1` (`// "Where's your OpenHands server?" — formerly step 1…`), `api_client.dart:4`, `logout_service.dart:3`, etc. — comments only. |
| `Docker sandbox` | **None user-facing.** 4 hits all comments (`onboarding_controller.dart:19`, `onboarding_screen.dart:14`, `server_url_step.dart:6`, `app_conversation_start_task.dart:6`). | Welcome copy uses **"isolated sandboxes"** (compliant). |
| `subscription`/`billing`/price wording | **None.** Hits are Dart `StreamSubscription`/`ProviderSubscription` types + an Anthropic-OAuth comment clarifying it is *NOT* a subscription flow. | No marketing/billing copy anywhere. |

**Welcome / onboarding copy (the primary TV-1 surface, `welcome_step.dart:29-48`):**
- `'Welcome to PocketHands'`
- `'A native mobile client for PocketHands. … editing real cloned repos in isolated sandboxes — and walk away …'`
- CTA: `'Get Started'`

→ Matches TV-1 **Expected** verbatim ("A native mobile client for PocketHands…", "isolated sandboxes" not "Docker sandboxes"). No "self-hosted" / "OpenHands server".

**Attribution / licenses block — present & correctly retained (TV-1 requires it to STAY):**
- `main.dart:127` registers `'OpenHands (server runtime, MIT)'` + the MIT notice body (`main.dart:131-142`) for Flutter's built-in `LicensePage`.
- Settings → About: `settings_hub_screen.dart:553` `'Attribution for OpenHands and bundled Dart packages'` and `:563-564` `'PocketHands is built on top of OpenHands (MIT). See "OpenHands (server runtime, MIT)" below…'` — this is the allowed legal-attribution surface.
- Settings → About **Docs row title = `'PocketHands Docs'`** (`settings_hub_screen.dart:516`), subtitle = the docs URL `https://docs.all-hands.dev/`. The string "OpenHands docs" appears only in the `///` comment, not on screen. ✅

**Minor copy observations found during the audit:**
- 🔵 **Info** — Add-MCP *Paste/Import* helper text references the **"OpenHands `*_servers`" config shape** in a power-user paste field: `mcp_paste_import_screen.dart:224` and `mcp_global_screen.dart:875`. This is a technical config-format reference (allowed-ish under TV-1's "technical strings" carve-out), not marketing copy, but it *is* a user-visible string containing "OpenHands". **Recommendation:** consider rewording to "a Cursor/Claude `mcpServers` block or a native `*_servers` config" to drop the literal "OpenHands". Low priority.
- 🟡 **Warning (belongs to TV-7 / SB-9, surfaced early)** — user-facing **network-error copy leaks the infra word "Tailscale"**: `'Check Tailscale is up and try again.'` / `'Could not reach the server. Is Tailscale connected?'` appears as rendered error strings in ~25 service files (e.g. `api_client.dart:108,112`, `global_mcps_service.dart:352,356`, `linked_providers_service.dart:516,520`, `ralph_api.dart:2108,2112`, etc.). TV-7/SB-9 forbid infra terms ("Mac", "Tailscale", "Docker") in user copy. Logged here as discovered-during-TV-1; full classification + recommendation will be recorded under **TV-7** and **SB-9** when those sections run. Not a TV-1 (self-hosted/OpenHands) violation per se.

**Screenshots:** _none captured this run_ — on-device screenshots of Welcome/onboarding/Settings-About are **BLOCKED — needs Marionette + emulator** (see Environment). The manual checklist in Environment lists the live re-run steps; source evidence above stands in for the static-copy verdict.

**One-line verdict:** TV-1 **PASS** on static copy — no "self-hosted" / "OpenHands server" marketing or UX strings render; Welcome copy is on-brand; the required OpenHands MIT attribution block is intact. Two minor copy nits filed (🔵 paste-hint wording, 🟡 Tailscale error copy → TV-7/SB-9). Live on-device confirmation deferred to an attended/Marionette re-run.

---

## Part B — Full-app sweep findings

### 🔴 Critical issues
_(none recorded yet)_

### 🟡 Warnings

- **Network-error copy leaks "Tailscale" (infra term) to users** — *(found during TV-1 copy audit; primary owners TV-7 / SB-9)*
  - **Location**: ~25 service files render `'Check Tailscale is up and try again.'` / `'Could not reach the server. Is Tailscale connected?'` as user-facing error strings — e.g. `pockethands/lib/core/api/api_client.dart:108,112`, `features/settings/global_mcps_service.dart:352,356`, `features/settings/linked_providers/linked_providers_service.dart:516,520`, `services/ralph_api.dart:2108,2112`.
  - **Expected** (TV-7/SB-9): no infra terms ("Mac", "Tailscale", "Docker", "launchd") in user-facing copy; network errors should read generically (e.g. "Couldn't reach the server — check your connection and try again.").
  - **Actual**: the literal product/infra word "Tailscale" is shown to the end user on any connect-timeout/unreachable error.
  - **Screenshot**: n/a (source-level finding; not yet reproduced on device — Marionette BLOCKED).
  - **Recommendation**: replace the Tailscale-specific copy with a connectivity-neutral message across the shared error-mapper(s). Severity 🟡 (UX/branding leak, non-blocking). To be re-confirmed and fully scoped under TV-7 + SB-9.

### 🔵 Info

- **Add-MCP paste hint references the "OpenHands `*_servers`" config shape** — *(found during TV-1 copy audit)*
  - **Location**: `pockethands/lib/features/settings/mcp/mcp_paste_import_screen.dart:224`, `features/settings/mcp/mcp_global_screen.dart:875`.
  - **Expected**: TV-1 allows technical strings; this is a developer-oriented paste field describing accepted config formats, so it is within the carve-out — flagged only for completeness.
  - **Actual**: the user-visible helper text contains the word "OpenHands" (as a config-format name, not marketing copy).
  - **Recommendation**: optional reword to "a native `*_servers` config" to fully eliminate the literal "OpenHands" from on-screen copy. Low priority.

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
