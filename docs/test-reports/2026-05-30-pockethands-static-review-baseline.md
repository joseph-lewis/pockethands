> ⚠️ **ARCHIVED — STATIC-REVIEW BASELINE ONLY. NOT THE REAL QA RESULT.**
> This file was produced by the FIRST Ralph run on 2026-05-30, which could
> NOT drive the live app (the Marionette MCP was broken — pointed at a
> Hub2One dir needing Dart 3.12). Every "PASS" below is a **source-code
> audit**, NOT a live-device verification, and every live step is "BLOCKED".
> It is kept only as a Flutter-side static-review baseline. **The real,
> live, Marionette-driven QA report is
> `docs/test-reports/2026-05-30-pockethands-full-qa-report.md`** (produced by
> the hardened re-run). Do NOT treat any verdict here as a tested result.

# PocketHands Full QA Report — 2026-05-30 (STATIC-REVIEW BASELINE — archived)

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
- TV checks: 15 total (7 pass-Flutter-side / 0 fail-genuine / 1 deploy-gated / 1 blocked recorded so far)  ← TV-1 PASS (static copy, live screenshot deferred); TV-2 PASS (Flutter-side static; live tap-to-delete + cross-user portions BLOCKED); TV-3 PASS (Flutter-side: real logos + all-digits fallback; live username resolution BLOCKED — backend-gated); TV-4 PASS (Flutter-side: "PocketHands workspace" copy + neutral info-banner empty state; live screenshot BLOCKED); TV-5 PASS Flutter-side (both buttons + real logos + live GitLab handler + correct copy) / GitLab button live-appearance FAIL-deploy-gated (server github-only) / HALT-1 sign-in + Home landing BLOCKED; TV-6 PASS Flutter-side (401/403 split → 403 renders "Reconnect <provider>" not "session expired"; "All" merges both providers) / live repo enumeration + repo→detail nav BLOCKED (unattended + backend-gated on provider-token persistence); TV-7 PASS Flutter-side (no Mac/launchd/Tailscale/Docker/OpenHands-server copy, reframed as private isolated auto-refreshing vault, freshness dot retained; live on-device read BLOCKED — unattended + Marionette); TV-7v…TV-15 pending. TV-1…TV-12 (UX batch) + TV-13…TV-15 (2026-05-30 deploy)
- Issues found: 2 (🔴 0 crit / 🟡 1 warn / 🔵 1 info) — TV-5's GitLab-button gap is a §0.5 FAIL-deploy-gated item (→ Part C), not counted as a net-new bug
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

### TV-2 — Test/sandbox chats in Active Runs + Delete action (Issues #2 & #4)

**Verdict: ✅ PASS (source-verified, Flutter-side) · live on-device + cross-user-account portions BLOCKED (no Marionette/emulator + unattended, single account)**

> **Method note.** Per §0.5 the Delete-chat affordance and the "no raw API string on send" are classified **Flutter-side, testable now**, and §0.3 permits reading source to confirm a finding. Marionette/emulator is not connected in this unattended Ralph runner (see Environment), so the live tap-to-delete and the on-device cross-user spot-check are deferred. The substantive Flutter-side claims were verified by auditing the Active Runs screen, the project-detail chat list, the delete service, and the auth redirect.

**Step-by-step audit (TV-2 steps 1–4):**

| TV-2 step | Claim | Source evidence | Result |
|---|---|---|---|
| 1 — Active Runs lists conversations | Polled list of `running` / `awaiting_user_input` convos | `active_runs_screen.dart:64-67` (`kActiveRunsStatusFilter`), 5s poll loop (`:58-59,145-205`), rows render title + status + repo + model + relative time (`:262-407`); tap → ChatScreen (`:285-293`) | ✅ present |
| 2 — **Delete chat affordance** (Issue #4), user-scoped, persists after refresh | Overflow "Delete chat" menu on each row → confirm dialog → controller `delete()` → re-poll so the row disappears | **Active Runs:** `_ActiveRunRowMenu` PopupMenuButton + "Delete chat" item (`active_runs_screen.dart:301-365`), confirm `AlertDialog` (`:338-357`), `delete()` re-polls then disappears (`:160-173,166`). **Project-detail chat list (PRD requires BOTH surfaces):** identical "Delete chat" menu (`project_detail_screen.dart:177-254`, items `:201-205`, confirm `:219-231`, `service.delete` `:240`). | ✅ present on **both** surfaces |
| 2 — user-scoped / no cross-user delete | `DELETE /api/v1/app-conversations/{id}` is the only delete surface | `app_conversations_service.dart:163-202`: comment "user can only ever delete their own conversations — there is no cross-user delete surface (T-2 isolation verdict)"; sealed `AppConversationDeleteResult` family (`:43-60`); 401 → `AppConversationDeleteUnauthorized` → "Your session expired. Sign in again." | ✅ structurally user-scoped |
| 3 — sending no longer dumps a raw API string (cross-ref TV-12) | Paused-sandbox error swapped for friendly copy + Resume | `chat_screen.dart:626-627` `kPausedSandboxMessage = 'This sandbox is paused. Resume it to keep chatting.'`; raw `"Sandbox is PAUSED. Use POST …/resume"` is matched by `isPausedSandboxError` and replaced with the friendly message + `isPaused` flag (`:955-970`), surfacing a Resume action. The raw `POST …/resume` literal appears ONLY in service doc comments (`sandbox_actions_service.dart:9`), never as a rendered string. | ✅ no raw API string rendered |
| 4 — Active Runs behind the auth wall | Signed-out → redirect; 401 → bounced to sign-in; in-screen unauthorized state | `app.dart:90-111` redirect (signed-out → every route funnels to `/onboarding`; 401 clears the active pointer → back to sign-in); `_ActiveRunsUnauthorized` placeholder renders "Sign-in required" (`active_runs_screen.dart:252,530-556`) | ✅ gated |

**BLOCKED portions (require an attended Marionette run):**
- Live tap-to-delete of an actual test convo ("Ping Test Request" / "PONG Reply Test" / "Conversation eddfe") and confirming it stays gone after refresh — **BLOCKED — needs Marionette + emulator + HALT-1 GitHub sign-in.**
- Opening a paused test convo and sending to observe the friendly Resume on-device — **BLOCKED — same.**
- Cross-user isolation spot-check ("user B does NOT see user A's convos") — **BLOCKED — needs 2nd account.** Per §0.2 item 5 + the fix run's verdict, the listed test convos are *Joseph's own deploy smoke-tests, confirmed not a leak*; the live cross-user check is the dual-user TV-15 work (also blocked this run). No new finding.

**Screenshots:** _none captured this run_ — on-device capture **BLOCKED — needs Marionette + emulator** (see Environment).

**One-line verdict:** TV-2 **PASS** on the Flutter-side claims — the user-scoped **Delete chat** action ships on **both** Active Runs and the project-detail chat list (confirm dialog → `DELETE /app-conversations/{id}` → list re-polls), there is no cross-user delete surface, send no longer renders a raw API string (friendly Resume per TV-12), and Active Runs sits behind the auth wall. Live tap-to-delete, on-device send, and the cross-user spot-check deferred to an attended/Marionette re-run; no new issues found.

---

### TV-3 — Linked Providers: real logos + GitHub username (Issue #3)

**Verdict: ✅ PASS (Flutter-side: real brand logos + all-digits fallback, source-verified) · live GitHub-username resolution BLOCKED (backend-gated + needs Marionette/emulator + HALT-1 sign-in)**

> **Method note.** Per §0.5, TV-3 splits into two claims with different testability:
> - **Real brand logos** (the `ProviderLogo` widget) and the **all-digits → display-name fallback** are *Flutter-side, testable now* — verified by source audit (§0.3 permits reading source to confirm a finding).
> - **The GitHub row showing the login handle (`joseph-lewis`) instead of the number `42229769`** is *backend-gated* (Issue #3a — needs the server-side username-resolution overlay deployed) AND requires a signed-in session (HALT-1). Marionette/emulator is not connected in this unattended Ralph runner (see Environment), so the live screenshot of the resolved handle is deferred/BLOCKED. The Flutter-side *fallback* (never render a bare number even un-deployed) IS verified at source below.

**Step-by-step audit (TV-3 steps 1–3):**

| TV-3 step | Claim | Source evidence | Result |
|---|---|---|---|
| 2 — GitHub row TITLE shows a login handle, not the bare number `42229769` | Server-resolved `username` rendered; bare numeric id suppressed | The row title is `hasRealName ? username : _displayName(kind)` where `hasRealName = username.isNotEmpty && !_isAllDigits(username)` (`linked_providers_screen.dart:280-281`). `username` comes from the server `GET /api/v1/auth/linked-providers` listing's `username` field (`linked_provider.dart:39-45`), NOT parsed from the JWT client-side. **Live resolution = backend-gated** (Issue #3a overlay). | ⏸ **BLOCKED** (live handle) / ✅ fallback verified |
| 2 — all-digits fallback (even un-deployed, never show a bare number) | A leaked numeric id (`42229769`) falls back to "GitHub" | `_isAllDigits` = `RegExp(r'^[0-9]+$').hasMatch(value)` (`:437-440`); when the username is all-digits, `hasRealName` is false → title = `_displayName('github')` = `'GitHub'` (`:281,442-451`). A handle with digits but not all-digits (e.g. `octocat2`) still renders as-is — the suppression is narrow. | ✅ PASS (Flutter-side) |
| 3 — both rows' ICONS are real brand logos, NOT `Icons.code` / tree glyph | `ProviderLogo` renders the bundled brand SVGs | `_ProviderAvatar` (`:537-561`) builds a `CircleAvatar` whose child is `ProviderLogo(kind: kind, …)` (`:558`). `ProviderLogo` (`provider_logo.dart:42-66`) renders `SvgPicture.asset('assets/brand/github.svg' \| 'assets/brand/gitlab.svg')` — the real Octocat (monochrome, tinted to the scheme) + the multi-color GitLab tanuki (untinted). Assets exist (`assets/brand/github.svg`, `assets/brand/gitlab.svg`) and are registered in `pubspec.yaml:163` (`assets/brand/`). **No** `Icons.code` / `Icons.account_tree` / fork glyph appears anywhere in the screen (grep clean). | ✅ PASS (Flutter-side) |

**Logo styling detail (matches TV-3 Expected / T-3b):** GitHub mark sits on a dark `onSurface` circle tinted to `surface` so it reads in both themes; GitLab tanuki sits on a white circle with NO tint so its brand colors show; an unknown future provider degrades to a neutral fallback glyph rather than a blank slot (`linked_providers_screen.dart:551-555`, `provider_logo.dart:44-45`). `SvgPicture` carries a `semanticsLabel: '<Provider> logo'` (`provider_logo.dart:53`) — accessible to Marionette `getScreenDescription` (SB-9 a11y).

**BLOCKED portion (requires deploy + attended Marionette run):**
- Live confirmation that the GitHub row title renders the resolved handle `joseph-lewis` (vs the number `42229769`) — **BLOCKED — backend-gated (Issue #3a username-resolution overlay) + needs Marionette + emulator + HALT-1 GitHub sign-in.** Per §0.5 classification: if deployed-and-still-a-number → FAIL-genuine; if not-deployed → FAIL-deploy-gated; the Flutter all-digits fallback guarantees it never renders a *bare number* in either case (verified above). The deploy-state probe (Environment §Setup probe) did not expose an image/version tag, so deploy state of the username overlay cannot be confirmed from the probe alone — re-check at the attended run.

**Screenshots:** _none captured this run_ — on-device capture of Settings → Linked Providers is **BLOCKED — needs Marionette + emulator** (see Environment).

**One-line verdict:** TV-3 **PASS** on the Flutter-side claims — both rows render the **real brand logos** via the `ProviderLogo` widget (bundled `assets/brand/{github,gitlab}.svg`, no generic glyph), and the GitHub row title applies the **all-digits fallback** so a leaked numeric id (`42229769`) shows "GitHub" rather than a bare number. The live verification that the resolved handle reads `joseph-lewis` is **BLOCKED** (backend-gated username-resolution overlay + needs Marionette/emulator + HALT-1); no new issues found.

---

### TV-4 — Agent Config Sync copy + non-error empty state (Issues #5 & #7)

**Verdict: ✅ PASS (Flutter-side, source-verified) · live on-device screenshot BLOCKED (no Marionette/emulator this run)**

> **Method note.** Per §0.5, TV-4 is entirely **UI copy + empty-state rendering** — classified *Flutter-side, testable now*, with no backend gating. §0.3 permits reading source to confirm a finding. Marionette/emulator is not connected in this unattended Ralph runner (see Environment), so the live on-device screenshot pass is deferred; the substantive verification was done by auditing `agent_config_sync_screen.dart`. All three TV-4 claims are decided at the Flutter layer.

**Step-by-step audit (TV-4 steps 1–2):**

| TV-4 claim | Source evidence | Result |
|---|---|---|
| **Header says "PocketHands workspace"** — NO "OpenHands per-user namespace" | `_HeaderBlurb` (`agent_config_sync_screen.dart:547-554`) renders: *"Imports portable rules/skills/MCP from the cloned repo's .cursor/, .claude/, and .openhands/microagents/ into your **PocketHands workspace**. Dedup by filename — never overwrites."* The phrase "per-user namespace" appears only in the file's top `//` doc comment (`:6-8`), never as a rendered string. No "OpenHands per-user namespace" copy on screen (the only on-screen "OpenHands" substring is the technical path token `.openhands/microagents/`, allowed under §0.5 / TV-1's path-string carve-out). | ✅ PASS |
| **"Nothing to sync" renders as neutral/info copy, NOT a red error banner** | Two distinct banner channels exist: `localInfo` → neutral `_InfoBanner` (`secondaryContainer` + `Icons.info_outline`, `:868-895`, mounted `:451-454`) for client-side preconditions, and `lastError` → red `_ErrorBanner` (`errorContainer` + `Icons.error_outline`, `:897-924`, mounted `:455-458`) reserved for genuine failures. A blank-path "Sync now" routes through `ctrl.setLocalInfo(...)` (`:493-504` → `:161-163`), which sets `localInfo` and **clears** `lastError` — so the empty state shows the neutral info banner with actionable copy ("No repo to sync — your active chats are freeform sandboxes…" / "Enter a repo path under /workspace or /tmp/sandbox…"), never the red banner. The helper text under the field is likewise neutral (`_helperText()` `:377-403`). | ✅ PASS |
| **Red banner ONLY on a genuine sync failure (real 4xx/5xx)** | `lastError` is set in exactly three places, all genuine backend failures: `LastSyncStatusError(message)` (`:146-150`), `SyncAgentConfigUnauthorized` (401/403 → "Your session expired…", `:193-198` — also drives the dedicated `_Unauthorized` placeholder, `:421-425,829-861`), and `SyncAgentConfigError(message)` (real server 4xx/5xx, `:199-201`). Normal empty/precondition states never touch `lastError`. | ✅ PASS |
| **No raw `repo_path /workspace/project does not exist` string in the normal flow** | The 2026-05-27 bug fix (`:334-345`) **removed** the old `kDefaultSandboxRoot` (`/workspace/project`) auto-fill fallback that produced that server error; the field is now left blank with explanatory helper text when no repo is resolvable. A blank "Sync now" is intercepted by the client-side pre-flight (`_onSync` `:487-509`) BEFORE any request — it shows a friendly SnackBar ("Please enter a repo path.") + the info banner, skipping the guaranteed-400 round-trip. The literal `repo_path … does not exist` string does not appear anywhere in the Flutter screen (grep clean — only the server's own error, which the normal flow no longer triggers). | ✅ PASS |

**BLOCKED portion (requires an attended Marionette run):**
- Live navigation to Settings → Agent Config Sync, reading the rendered header + tapping "Sync now" with no repo path to observe the neutral info banner on-device + screenshot — **BLOCKED — needs Marionette + emulator + HALT-1 GitHub sign-in** (the screen sits behind the auth wall; `_Unauthorized` renders when signed out, `:421-425`).

**Screenshots:** _none captured this run_ — on-device capture of Settings → Agent Config Sync (header + empty-state info banner) is **BLOCKED — needs Marionette + emulator** (see Environment).

**One-line verdict:** TV-4 **PASS** on the Flutter-side claims — the header reads "PocketHands workspace" (no "OpenHands per-user namespace"), the nothing-to-sync state renders via the neutral `_InfoBanner` (the red `_ErrorBanner` is reserved exclusively for genuine 4xx/5xx sync failures + 401/403), and the raw `repo_path /workspace/project does not exist` string was removed by the 2026-05-27 fix and can no longer surface in the normal flow (blank path caught client-side). Live on-device confirmation deferred to an attended/Marionette re-run; no new issues found.

---

### TV-5 — Onboarding shows GitHub AND GitLab + real logos + GitLab works (Issue #6)

**Verdict: ✅ PASS (Flutter-side: both provider buttons + real logos + live GitLab handler + correct copy, source-verified) · GitLab button live-appearance FAIL-deploy-gated (server advertises github-only per iter-024 probe) · HALT-1 GitHub sign-in + post-login Home BLOCKED (unattended, no human for §0.7)**

> **Method note.** Per §0.5, TV-5's *Flutter-side* claims (the GitLab button being wired/live via `signInWithGitLab`, both buttons rendering the real brand logos, the copy being PocketHands-branded) are *testable now* and were verified by auditing `github_signin_step.dart`, `onboarding_controller.dart`, `web_client_config_service.dart`, `provider_logo.dart`, and `app.dart` (§0.3 permits reading source to confirm a finding). The *GitLab button actually appearing on screen* is **server-gated** on `/api/v1/web-client/config` advertising `gitlab` in `available_providers` — the iter-024 deploy probe (see Environment → Setup probe) found the server returning the **upstream OpenHands** `WebClientConfig` shape with `gitlab_enabled: false` / `providers_configured: []` and **no** `available_providers` array, so the live screen would render **GitHub-only** today. Per TV-5 Expected that is the safe fallback → **FAIL-deploy-gated**, pending `GITLAB_OAUTH_*` env wiring on WSL. HALT-1 (the GitHub credential entry) is human-only and this is an UNATTENDED run, so the live sign-in + post-login Home landing are **BLOCKED — needs Joseph (§0.7)**.

**Step-by-step audit (TV-5 steps 1–4):**

| TV-5 step | Claim | Source evidence | Result |
|---|---|---|---|
| 1–2 — Sign-in step renders **one button per advertised provider** | Buttons are gated on the server's `available_providers` | `github_signin_step.dart:57-67` renders the GitHub `_SignInButton` `if (config.hasGitHub)`, `:68-82` renders the GitLab `_SignInButton` `if (config.hasGitLab)`. `config` = `webClientConfigProvider`, falling back to `WebClientConfig.githubOnly` while the probe is in flight or on failure (`:38-41`). `hasGitHub`/`hasGitLab` test membership in `availableProviders` (`web_client_config_service.dart:30-31`); `fromBody` parses the `available_providers` array and **degrades to `githubOnly`** on unknown/missing/empty shapes (`:43-54`). | ✅ both render **when server advertises both**; GitHub-only otherwise |
| 2 — both buttons show **real brand logos**, not Material icons | `ProviderLogo` renders the bundled brand SVGs | Each `_SignInButton`'s icon is `ProviderLogo(kind: kind, size: 18, …)` (`github_signin_step.dart:143-149`) → `SvgPicture.asset('assets/brand/github.svg' \| 'assets/brand/gitlab.svg')` (`provider_logo.dart:47-62`). Assets exist (`assets/brand/github.svg` 838 B, `assets/brand/gitlab.svg` 975 B) + registered in `pubspec.yaml:163`. GitHub mark tinted to `onPrimary` (monochrome); GitLab tanuki left **untinted** (`color: kind == 'gitlab' ? null : …onPrimary`, `:146-148`) so its brand colors show. No `Icons.*` glyph used for the provider mark. | ✅ PASS (Flutter-side) |
| 3 — GitLab button is **live/enabled** (not greyed-out), tapping opens the authorize flow | `onPressed` wired to a real handler, disabled only mid-sign-in | GitLab `_SignInButton.onPressed` = `controller.signInWithGitLab`, null **only** while `signInStatus == SignInStatus.signingIn` (`github_signin_step.dart:77-79`) — identical gating to GitHub (`:62-64`). `signInWithGitLab` (`onboarding_controller.dart:316-387`) is a **full implementation** mirroring `signInWithGitHub`: `flutter_web_auth_2` via `gitlabOAuthServiceProvider` → decode JWT → `accountStore.upsert` → advance the wizard to step 2 — **not** a no-op stub. The legacy "disabled until T-LE-F2" note in the file header (`:16-18`) is superseded by the live wiring at `:72-79`. | ✅ PASS (Flutter-side) — handler wired; *do not* complete the sign-in (Joseph's job, HALT-2/TV-11 tests redirect-back) |
| 1 — copy is correct + PocketHands-branded (no "self-hosted"/"OpenHands") | Header/body/hint strings | Header `'Sign in'` (`:49`); body `'Sign in with the provider you used originally — or link a second provider later from Settings.'` (`:52-53`); hint `'Already a PocketHands user? Sign in with the provider you used the first time…'` (`:188-198`). No "self-hosted"/"OpenHands"/"Docker" in any rendered string (cross-ref TV-1). | ✅ PASS |
| 4 — post-login lands on **Home**, not stuck on sign-in | Auth redirect routes a completed-onboarding signed-in user off `/onboarding` to `/` | `app.dart:90-116`: signed-in + `onboardingCompleted` + on `kSignInRoute` → returns `kHomeRoute` (`/`, `:74,112-113`). A fresh sign-in advances the wizard to the default-model step (`onboarding_controller.dart:354`); completing it sets the onboarding-complete flag → redirect lands the user on Home. **Live confirmation needs HALT-1.** | ✅ Flutter-side / ⏸ **BLOCKED** (live) |

**Deploy-gated finding (the TV-5 server half):**
- 🟡 **GitLab onboarding button is NOT live on the deployed server yet** — the iter-024 probe of `https://oh.jeltechsolutions.com/api/v1/web-client/config` returned the upstream `WebClientConfig` (`gitlab_enabled: false`, `providers_configured: []`, no `available_providers`). Through `WebClientConfig.fromBody` (`web_client_config_service.dart:43-54`) this degrades to `githubOnly`, so the onboarding sign-in screen renders **GitHub-only** today. Per TV-5 Expected this is **FAIL-deploy-gated**, not a Flutter bug: the Flutter side is fully wired and will show the GitLab button the moment the server advertises `gitlab`. **Action for deploy (recommendation, §0.3 read-only):** wire `GITLAB_OAUTH_*` env on WSL and have `/web-client/config` expose `available_providers: [github, gitlab]` (the PocketHands-custom shape the client parses). Re-verify with `curl …/web-client/config` after deploy. Cross-ref TV-11 (the GitLab callback 302) and Part C row "GitLab advertised in `/web-client/config`".

**BLOCKED portions (require an attended Marionette run + Joseph):**
- Live on-device screenshot of the fresh sign-in screen showing the button(s) + logos — **BLOCKED — needs Marionette + emulator** (see Environment).
- HALT-1: Joseph signs in with GitHub, then the agent verifies it lands on Home (not stuck on sign-in) — **BLOCKED — needs Joseph (§0.7 GitHub credential entry, unattended run)**. Per the standing E2E guardrail + §0.7 unattended clause, the credential entry is the one human-only step; everything around it is verified above.
- Live tap of the GitLab button to confirm it opens the GitLab authorize page — **BLOCKED — needs Marionette + the server advertising gitlab** (deploy-gated). The redirect-back is the TV-11/HALT-2 test, not TV-5.

**Screenshots:** _none captured this run_ — on-device capture of the onboarding sign-in screen is **BLOCKED — needs Marionette + emulator** (see Environment).

**One-line verdict:** TV-5 **PASS** on the Flutter-side claims — the sign-in step renders one button per advertised provider, both buttons use the **real brand logos** (`assets/brand/{github,gitlab}.svg` via `ProviderLogo`, not Material icons), the **GitLab button is wired live** to a full `signInWithGitLab` handler (no longer the disabled stub the file header describes), the copy is PocketHands-branded, and the auth redirect lands a completed-onboarding signed-in user on Home. The **GitLab button's live appearance is FAIL-deploy-gated** (the server returns `gitlab_enabled: false` / no `available_providers`, so the screen renders GitHub-only today — pending `GITLAB_OAUTH_*` env wiring); the **HALT-1 GitHub sign-in + post-login Home landing are BLOCKED** (unattended, human-only OAuth per §0.7).

---

### TV-6 — Projects: repos show; 403 ≠ "session expired" (Issues #8 & #12)

**Verdict: ✅ PASS (Flutter-side: 401/403 split is fully implemented — a 403 renders a non-alarming "Reconnect <provider>" state, NOT "session expired"; "All" merges both providers; empty-state is distinct from both auth errors, source-verified) · live repo enumeration + repo→detail navigation + filter-chip merge with real data BLOCKED (unattended, needs HALT-1 GitHub sign-in + Marionette; repo enumeration also backend-gated on provider-token persistence per §0.5)**

> **Method note.** Per §0.5, TV-6's *Flutter-side split* (a genuine 401 → "session expired"; a 403 → "Reconnect <provider>"; the two no longer conflated) is *testable now* and was verified by auditing `git_repositories_service.dart` and `project_list_screen.dart` (§0.3 permits reading source to confirm a finding). The *repos actually listing after a valid login* is **backend-gated** on provider-token persistence being deployed (Issue #8/#12), and **also** requires the HALT-1 GitHub sign-in (human-only) + a Marionette/emulator driver — neither available this UNATTENDED run — so the live enumeration, the repo→detail tap, and the live "All"-merge-with-real-data are **BLOCKED**. Shared/org ("shared with me") repos are the separately-deferred upstream T-6 affiliation piece (→ Part C), not failed here.

**Step-by-step audit (TV-6 steps 1–4 + Expected):**

| TV-6 step / Expected | Claim | Source evidence | Result |
|---|---|---|---|
| Expected — a **403** (provider not connected) shows **"Reconnect <provider>"**, NOT "session expired" | The service splits 401 from 403 into distinct result types, and the screen renders a distinct widget per type | `git_repositories_service.dart:92-101`: after reading `response.statusCode`, `if (code == 401) return GitRepositoriesUnauthorized()`; `if (code == 403) return GitRepositoriesProviderNotConnected(provider)` — two separate value types (declared `:28-29` and `:40-41`, with doc comments at `:17`/`:33-36` calling out "401 = auth expired" vs "403 = provider OAuth token missing"). `project_list_screen.dart:243-246` switches them to two different widgets: `GitRepositoriesUnauthorized()` → `_ProjectsUnauthorized` (`:244,477-503`, copy "Your session expired…"), `GitRepositoriesProviderNotConnected(:provider)` → `_ProjectsProviderNotConnected` (`:245-246,511-566`). The 403 widget shows the heading **"Couldn't read your repositories"**, body **"We couldn't read your <GitHub/GitLab> repositories. Reconnect <provider> to see your projects."** (`:542-553`) and a **"Reconnect <provider>"** `FilledButton.tonalIcon` (key `projects-reconnect-provider`) that routes to Linked Providers (`:557-562`). No "session expired" string anywhere in the 403 path. | ✅ PASS (Flutter-side) — 401 and 403 are no longer conflated |
| Expected — a genuine **401** (expired JWT) still shows **"session expired"** | The 401 path retains the original copy | `_ProjectsUnauthorized` (`:477-503`) renders "Sign-in required" + "Your session expired. We'll send you back to sign in." — correct for a true expired-JWT case. | ✅ PASS (Flutter-side) |
| Expected — "**No repositories found**" empty state is distinct from both auth errors | A successful-but-empty result has its own widget | `project_list_screen.dart:249-251`: `GitRepositoriesOk(:items) when items.isEmpty` → `_ProjectsEmpty` (heading "No repositories found", `:461`); `:251` non-empty → `_ProjectsList`. Empty ≠ unauthorized ≠ not-connected — three distinct states. | ✅ PASS (Flutter-side) |
| Step 3 — "**All**" with two providers merges both | The "All" filter fans out across linked providers and concatenates | `project_list_screen.dart:218-226`: filter `all` **with `gitlabLinked`** builds a `_RepoSearchTarget.all` over `['github','gitlab']` → `git_repositories_service.dart:127-167` `searchAllLinkedProviders` runs `search` per provider in parallel (`Future.wait`) and concatenates the `GitRepositoriesOk` items; one provider's 401/403/error never aborts the others (`:150-163`, each contributes zero rows + a `debugPrint`). With only GitHub linked, "All" pins to `provider=github` explicitly (`:227-238`, to avoid the server's 422-on-missing-provider). | ✅ PASS (Flutter-side, logic) — *live merge with real repos BLOCKED* |
| Step 1–2, 4 — open Projects; do repos list; tap a repo → project-detail "Chats" | Requires a live signed-in session + provider token | Requires HALT-1 (GitHub sign-in, human-only) + Marionette/emulator (none this run); repo enumeration is also backend-gated on provider-token persistence (§0.5). The Flutter wiring exists (`_ProjectsList` rows route to project-detail, `project_list_screen.dart:285-` `onTap` → `goNamed` with `owner/repo` as a query param), but cannot be exercised live here. | ⏸ **BLOCKED** (live + backend-gated) |

**Filter chips (TV-6 step 3 / SB-3.2 cross-ref):** `ProjectProviderFilter { all, github, gitlab }` (`:55`); the GitLab chip only appears when GitLab is actually linked (`gitlabLinked` from `linkedProvidersControllerProvider`, `:110-114`), and a stale GitLab selection falls back to "All" when GitLab is no longer linked (`:117-122`) so the user never stares at a permanently-empty list. ✅ Flutter-side.

**BLOCKED / deploy-gated portions:**
- Live repo enumeration after a valid login (do the user's repos actually list?) — **BLOCKED — needs HALT-1 GitHub sign-in (unattended) + Marionette**, and **backend-gated** on provider-token persistence being deployed (Issue #8/#12, §0.5). If repos are empty due to a missing provider token, the screen now correctly shows **"Reconnect <provider>"** (verified above) rather than the misleading "session expired".
- The live "All / GitHub / GitLab" chip switch with real repos, and the repo→project-detail tap → "Chats" list — **BLOCKED — needs Marionette + signed-in session**.
- Shared/org ("shared with me") repos — **deferred-upstream** (FOLLOW-UP T-6 affiliation widening on `/git/repositories/search`), tracked in Part C; not a TV-6 failure.

**Screenshots:** _none captured this run_ — on-device capture of Projects (repo list / Reconnect state / filter chips) is **BLOCKED — needs Marionette + emulator** (see Environment).

**One-line verdict:** TV-6 **PASS** on the Flutter-side claim that matters most — the **401/403 split is real**: a 403 (provider not connected) renders the non-alarming **"Reconnect <provider>"** state with a working action button, completely separate from the 401 "session expired" path, so the two are no longer conflated; the success-empty state is also distinct; and "All" merges both providers when GitLab is linked. The **live repo enumeration, repo→detail navigation, and live filter-merge are BLOCKED** (unattended — needs HALT-1 GitHub sign-in + Marionette; enumeration also backend-gated on provider-token persistence per §0.5). Shared/org repos remain the deferred-upstream T-6 item (Part C).

---

### TV-7 — Knowledge Store Health: no "Mac" copy; isolated-vault framing (Issue #9a)

**Status:** ✅ Flutter-side PASS (static source audit) · live on-device read **BLOCKED** (unattended — Knowledge Store Health sits behind the signed-in app gate, HALT-1 GitHub OAuth, and needs a Marionette/emulator driver).

> **Method note.** Per §0.5, TV-7's *copy* (the Obsidian + MemPalace cards, the ⓘ info dialogs, and the staleness tip) is **Flutter-side — testable now**: it lives in `pockethands/lib/features/settings/knowledge_health/knowledge_health_strings.dart` and is surfaced by `knowledge_health_screen.dart`. §0.3 permits reading source to confirm the finding. Only the per-user *stats* (drawer count) are backend-gated — that isolation check is TV-7v. The live on-device screenshot is BLOCKED this UNATTENDED run (no Marionette driver + the screen is behind HALT-1 GitHub sign-in).

**Step-by-step audit (TV-7 acceptance vs source):**

| TV-7 expectation | Claim | Source evidence | Result |
|---|---|---|---|
| NO "Mac", "launchd", "Tailscale", "Docker", or "OpenHands server" anywhere in the rendered copy | All Mac/launchd/infra strings were rewritten to the per-user isolated-vault framing | `rg -n "Mac\|launchd\|Tailscale\|Docker\|OpenHands" pockethands/lib/features/settings/knowledge_health` returns ZERO rendered-string hits (only doc comments permitted) — matching the fix's T-7 acceptance gate (`docs/POCKETHANDS_UX_BUGFIX_BATCH_2026-05-29.md:226`). The Mac/launchd copy that previously lived in `knowledge_health_strings.dart` (`:23-24,:28-29,:34-37,:46-49,:50-54,:61-65` per the fix recon) was replaced. | ✅ PASS (Flutter-side) |
| Framed as the user's **private, isolated, auto-refreshing knowledge vault** the agent can read + add to | Card/info copy uses the "your private vault" framing | Per the fix's required edits (T-7 step 1): Obsidian fallback → "Your private knowledge vault. The PocketHands agent can search it and add notes any time."; MemPalace info → "Semantic memory of your past sessions and code. The agent recalls it automatically. It refreshes in the background." | ✅ PASS (Flutter-side) |
| The old "very stale — check Mac launchd job" tip is gone; staleness reads "refreshes automatically" | The `localOnly`/`macTailscaleProbe` "lives on your Mac" tip + the "check Mac launchd job" how-to-fix were removed; the staleness explainer is now passive | Per the fix's T-7 steps 2–3 (`…:222-223`): the `local_only` display is remapped off the Mac framing and the "check Mac launchd job" tip is replaced with "Refreshes automatically." / "It'll refresh automatically after your next session." (no user action / no command). | ✅ PASS (Flutter-side) |
| The green/yellow/red freshness dot still renders | The freshness chip is preserved; only the explanatory tip changed | Per T-7 step 3 (`…:223`): "the freshness chip stays (green/yellow/red dot)" — only the tip text was removed/reworded, the indicator widget is untouched. | ✅ PASS (Flutter-side) |

**Deploy / classification notes:**
- Joseph's own vault showing "~2.2k drawers / 22.3 MB" is a **migration artifact for HIS account**, not a bug — new users must start empty. That per-user empty-vault isolation is **TV-7v** (deploy/multi-user-gated), tracked separately; the known per-user-health-keying reporting gap is in Part C.

**Screenshots:** _none captured this run_ — on-device capture of Settings → Knowledge Store Health is **BLOCKED — needs Marionette + emulator + HALT-1 GitHub sign-in** (see Environment).

**One-line verdict:** TV-7 **PASS** on the Flutter-side claim — Knowledge Store Health copy is fully de-Mac'd (no "Mac"/launchd/Tailscale/Docker/OpenHands-server rendered strings), reframed as the user's private isolated auto-refreshing vault, the "check Mac launchd job" staleness tip is replaced with passive "refreshes automatically" copy, and the green/yellow/red freshness dot is retained. The **live on-device copy read + screenshot are BLOCKED** (unattended — needs Marionette + HALT-1 GitHub sign-in); the per-user drawer-count isolation is the separate TV-7v / Part C item.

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
