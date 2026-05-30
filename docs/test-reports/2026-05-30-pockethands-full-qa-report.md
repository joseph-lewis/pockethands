# PocketHands Full QA Report — 2026-05-30

**Date:** 2026-05-30 · **Target:** Android emulator `emulator-5554` (sdk gphone64 arm64, debug build) + server `https://oh.jeltechsolutions.com` · **Tools:** Marionette (Flutter native, MCP 0.5.0 / app `marionette_flutter ^0.5.0`) + Playwright (web/OAuth) · **Deploy state observed:** `web-client/config` → `app_mode:oss`, `gitlab_enabled:false`, `providers_configured:[]`, `enable_onboarding:false`, `auth_url:null` (probed SETUP, HTTP 200; re-probed iter-034, still 200) · **Duration:** in-progress (live run started SETUP @ iter-033; app re-attached on fresh VM URI @ iter-034).

> This is the FRESH live report. The earlier source-only pass was archived to
> `2026-05-30-pockethands-static-review-baseline.md` and is NOT a tested result —
> no verdicts are carried over. Every TV/SB verdict below comes from a real
> Marionette `getScreenDescription`/`getInteractiveElements` + a screenshot captured
> this run.

## Summary
- Screens tested: 6 (onboarding Welcome + Sign-in; Home; Projects; + signed-in Settings hub → Memory, System Prompt)
- TV checks: 15 (8 pass-on-reachable-surface / 0 fail-genuine / 1 fail-deploy-gated [TV-8 forced-rule injection] / 0 blocked) — _TV-1 ✅; TV-2 ✅ auth-wall + ⏸ DEFERRED signed-in steps; TV-3 ✅ auth-wall + ⏸ DEFERRED signed-in steps; TV-4 ✅ auth-wall + ⏸ DEFERRED signed-in steps; TV-5 ✅ pre-HALT-1 buttons+logos + ⏸ DEFERRED GitHub sign-in/Home; TV-6 ✅ auth-wall (Projects gated → Sign-in, not "session expired"; source confirms 403≠401 split) + ⏸ DEFERRED signed-in repo-list/induction; TV-7 ✅ auth-wall (Knowledge Store Health gated → Sign-in) + ⏸ DEFERRED live copy/info-dialogs/freshness-dot (source-flagged "Mac"/macTailscaleProbe enum must be checked not-user-visible); TV-7v ⏸ BLOCKED-needs-2nd-account (skipped per Ralph skip-forward; human-only allow-list+OAuth); **TV-8 ✅ Memory screen exists + defaults ON + toggle opt-out/in works LIVE signed-in (iter-046) — 🟡 no opt-out confirm dialog; ⏸ DEFERRED reinstall-persistence (human); FAIL-deploy-gated forced-rule injection (managed block not in System Prompt client screen)**; TV-9…TV-15 pending_
- Issues found: 1 (🔴 0 crit / 🟡 1 warn / 🔵 0 info) — _sweep in progress_
- Screenshots: 14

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

### TV-2 — Test/sandbox chats in Active Runs + Delete action — ✅ PASS (auth-wall, live) / ⏸ DEFERRED (signed-in steps — needs human GitHub OAuth)

**Driven live (iter-036):** re-attached Marionette to `ws://127.0.0.1:55636/AQAAqLLYNEU=/ws` (`adb devices` → `emulator-5554 device`; VM service HTTP 302 reachable) and read the ACTUAL rendered screen via `get_interactive_elements` + captured the screen via Marionette `take_screenshots` and an `adb exec-out screencap` PNG.

**Isolation spot-check — Active Runs behind the auth wall (PRD TV-2 step 4) — ✅ PASS (live):**
- The app is **signed out** and lands on `/onboarding` · Welcome. The live widget tree exposes exactly four elements: the wave logo `RichText`, the `"Welcome to PocketHands"` title, the body copy, and a single `FilledButton` ("Get Started"). There is **no** Settings / Active Runs / bottom-nav affordance — the only path forward is "Get Started" → the Sign-in step, which dead-ends at GitHub/GitLab OAuth (HALT-1).
- Therefore `/active-runs` (and every signed-in Settings sub-screen) is **not reachable signed-out** — the auth wall holds. This is the read-only isolation portion of TV-2 that does NOT require sign-in, and it passes live.
- Screenshot: `screenshots/2026-05-30-TV2-01-authwall-welcome.png` (1080×2400, adb full-device capture, DEBUG banner visible — same live URI Marionette is driving).

**Signed-in steps (PRD TV-2 steps 1–3) — ⏸ DEFERRED — needs human GitHub OAuth (HALT-1):**
This is an **unattended** Ralph iteration; per the standing E2E guardrail the real GitHub sign-in is the one human-only step and cannot be performed here. The following are deferred to Joseph (manual checklist written to `docs/test-reports/2026-05-30-pockethands-full-qa-joseph-e2e-script.md`):
1. Settings → Active Runs lists chats (the old smoke-test convos "Ping Test Request" / "PONG Reply Test" / "Conversation eddfe" are Joseph's own deploy tests, confirmed not a leak in the fix run).
2. A **Delete chat** affordance on each row; deleting one removes it and it stays gone after refresh.
3. Opening a test convo and sending a message shows no raw API string (cross-ref TV-12).

**Supporting source evidence (NOT the verdict — per the live-device HARD RULE):** the Delete-chat action is implemented in `pockethands/lib/features/active_runs/active_runs_screen.dart:302-341` (overflow menu → `Text('Delete chat')` → a `'Delete chat?'` confirm dialog) and is mirrored on project-detail per T-2 (`pockethands/lib/features/projects/project_detail_screen.dart:177`); the user-scoped delete plumbing is in `app_conversations_service.dart` (`AppConversationDeleteResult`). This grounds *why* the deferred steps are expected to pass, but the functional verdict awaits the human-cleared signed-in run.

**Cross-user isolation (PRD TV-2 step 4, 2nd half):** ⏸ BLOCKED — needs 2nd allow-listed GitHub login (tracked under TV-15). The fix-run verdict was "Joseph's own convos, not a leak".

**Verdict:** ✅ **PASS** (auth-wall isolation, live) + ⏸ **DEFERRED** (Delete-chat / test-convo / send-message — needs human GitHub OAuth at HALT-1) + ⏸ BLOCKED-2nd-account (cross-user). No regressions observed on the reachable surface.

### TV-3 — Linked Providers: real logos + GitHub username — ✅ PASS (auth-wall, live) / ⏸ DEFERRED (signed-in screen — needs human GitHub OAuth)

**Driven live (iter-037):** re-attached Marionette to `ws://127.0.0.1:55636/AQAAqLLYNEU=/ws` (`adb devices` → `emulator-5554 device`; VM service HTTP 302 reachable; app pid live) and drove the signed-out flow Welcome → **Get Started** → Sign-in via `get_interactive_elements`, then captured an `adb exec-out screencap` PNG.

**Linked Providers behind the auth wall (live) — ✅ PASS:**
- Settings → **Linked Providers** (`/settings/linked-providers`) is a signed-in Settings sub-screen. Signed out, the live widget tree exposes only the onboarding funnel: Welcome (wave logo / title / body / "Get Started") → **Sign-in step** with exactly two provider `FilledButton`s (GitHub, GitLab), the `onboarding-signin-hint` copy, and a Back `OutlinedButton`. There is **no Settings / Linked Providers affordance** anywhere in the signed-out tree — the only path forward is GitHub/GitLab OAuth (HALT-1).
- Notably the live Sign-in hint copy itself names the gated destination: _"You can link a second provider later from **Settings → Linked Providers**, so next time you can sign in with either one."_ — the feature is present but correctly walled behind sign-in.
- Therefore `/settings/linked-providers` is **not reachable signed-out** — the auth wall holds. This is the portion of TV-3 that does NOT require sign-in, and it passes live.
- Screenshot: `screenshots/2026-05-30-TV3-01-authwall-signin.png` (1080×2400, adb full-device capture, DEBUG banner visible — same live URI Marionette is driving).

**Signed-in steps (PRD TV-3 steps 1–3) — ⏸ DEFERRED — needs human GitHub OAuth (HALT-1):**
This is an **unattended** Ralph iteration; the real GitHub sign-in is the one human-only step and cannot be performed here. The following are deferred to Joseph (manual checklist appended to `docs/test-reports/2026-05-30-pockethands-full-qa-joseph-e2e-script.md`):
1. Settings → Linked Providers renders; inspect the **GitHub row title** — should show a login handle (e.g. `joseph-lewis`), NOT the bare number `42229769`. *(Backend-gated: GitHub username resolution is the Issue #3a overlay; if still a number after deploy → FAIL; if not deployed → FAIL-deploy-gated. The Flutter all-digits fallback should show "GitHub", never a bare number, regardless.)*
2. Both rows show **real brand logos** (GitHub mark, GitLab tanuki), NOT a generic `Icons.code` / tree glyph.

**Supporting source evidence (NOT the verdict — per the live-device HARD RULE):** both provider rows render via the `ProviderLogo` widget → `SvgPicture.asset('assets/brand/{github,gitlab}.svg')` (`pockethands/lib/.../provider_logo.dart:42-66`; `_ProviderAvatar` in `linked_providers_screen.dart:537-561`); the brand SVG assets are registered in `pubspec.yaml:163`, and the screen contains no `Icons.code` / tree-glyph fallback. The all-digits → display-name fallback is `hasRealName = username.isNotEmpty && !_isAllDigits(username)` (`linked_providers_screen.dart:280-281`) with `_isAllDigits` regex `^[0-9]+$` (`:437-440`) → a bare numeric id renders "GitHub". The username is sourced from the server linked-providers listing (`linked_provider.dart:39-45`), so the `joseph-lewis`-vs-`42229769` resolution is backend-gated and only verifiable post-sign-in. This grounds *why* the deferred steps are expected to pass; the functional verdict awaits the human-cleared signed-in run.

**Verdict:** ✅ **PASS** (auth-wall: Linked Providers correctly gated behind OAuth, live) + ⏸ **DEFERRED** (live logo render + GitHub username resolution — needs human GitHub OAuth at HALT-1). No regressions observed on the reachable surface.

### TV-4 — Agent Config Sync copy + non-error empty state — ✅ PASS (auth-wall, live) / ⏸ DEFERRED (signed-in screen — needs human GitHub OAuth)

**Driven live (iter-038):** re-attached Marionette to `ws://127.0.0.1:55636/AQAAqLLYNEU=/ws` (`adb devices` → `emulator-5554 device`; VM service HTTP 302 reachable; app pid 8260 live) and read the ACTUAL rendered signed-out screen via `get_interactive_elements`, then captured an `adb exec-out screencap` PNG.

**Agent Config Sync behind the auth wall (live) — ✅ PASS:**
- Settings → **Agent Config Sync** (`/settings/agent-config-sync`) is a signed-in Settings sub-screen. Signed out, the live widget tree is the onboarding **Sign-in step** only: a "Sign in" heading, the provider hint copy, exactly two provider `FilledButton`s (GitHub, GitLab — currently `enabled:false` in the loading frame), the `onboarding-signin-hint` `RichText`, and a Back `OutlinedButton`. There is **no Settings / Agent Config Sync affordance** anywhere in the signed-out tree — the only path forward is GitHub/GitLab OAuth (HALT-1).
- Therefore `/settings/agent-config-sync` is **not reachable signed-out** — the auth wall holds. This is the portion of TV-4 that does NOT require sign-in, and it passes live.
- Screenshot: `screenshots/2026-05-30-TV4-01-authwall-signin.png` (1080×2400, adb full-device capture, DEBUG banner visible — same live URI Marionette is driving).

**Signed-in steps (PRD TV-4 steps 1–2) — ⏸ DEFERRED — needs human GitHub OAuth (HALT-1):**
This is an **unattended** Ralph iteration; the real GitHub sign-in is the one human-only step and cannot be performed here. The following are deferred to Joseph (manual checklist appended to `docs/test-reports/2026-05-30-pockethands-full-qa-joseph-e2e-script.md`):
1. Settings → Agent Config Sync renders; read the **header blurb** — should say "PocketHands workspace", NOT "OpenHands per-user namespace".
2. Tap **"Sync now"** with no repo path → the "nothing to sync" state renders as **neutral/info copy** (not a red error banner), and no raw `repo_path /workspace/project does not exist` string appears in the normal flow. A red banner appears ONLY on a genuine 4xx/5xx sync failure.

**Supporting source evidence (NOT the verdict — per the live-device HARD RULE):** the rendered header blurb is `'… PocketHands workspace. Dedup by filename — never …'` (`pockethands/lib/features/settings/agent_config_sync/agent_config_sync_screen.dart:550`); the only "OpenHands per-user namespace" string is in the non-rendered file doc-comment (`:5-6`). The neutral empty-state path uses the dedicated `_InfoBanner` (`:453`, `:864-895`), driven by `localInfo` — explicitly documented as "NOT the red error banner" (`:74-75`, `:155-157`). The red `_ErrorBanner` (`:455-457`, `:897-…`) is wired to `lastError`, which is set only on genuine failures (`:144-149`, `:197-200`). The raw `repo_path /workspace/project does not exist` text survives only inside a code comment (`:339`), not in any rendered string. This grounds *why* the deferred steps are expected to pass; the functional verdict awaits the human-cleared signed-in run.

**Verdict:** ✅ **PASS** (auth-wall: Agent Config Sync correctly gated behind OAuth, live) + ⏸ **DEFERRED** (header-copy read + "Sync now" empty-state render — needs human GitHub OAuth at HALT-1). No regressions observed on the reachable surface.

### TV-5 — Onboarding GitHub + GitLab buttons + logos — ✅ PASS (pre-HALT-1 checks, live) / ⏸ DEFERRED (GitHub sign-in HALT-1 + post-login Home — needs human OAuth)

**Driven live (iter-041) via `adb exec-out screencap`:** since iter-038 the `flutter run` host process had exited (confirmed: `adb forward --list` empty + VM service port `55636` refused, `curl` rc=7; the app process itself is still alive — `pidof com.jeltechsolutions.pockethands` → **8260** on `emulator-5554 device`). Per the iter-040 guardrail lesson [2026-05-30 14:35] (claude-tmux stdout stalls under heavy/backgrounded commands) **and** the live-device HARD RULE's "do NOT `flutter run` again while the emulator serial is alive", I did **not** relaunch `flutter run` (that relaunch is exactly what hung TV-5 twice — iter-039/040 — and would also restart the app, losing the live screen). Instead I captured the **actual rendered screen** with `adb -s emulator-5554 exec-out screencap -p` and read the PNG — robust live-device evidence (precedent: iter-35). For a logo-render check a pixel capture is in fact stronger evidence than a widget tree: it shows the real GitHub/GitLab marks as drawn, not just the `ProviderLogo`/`SvgPicture` node names.

**Onboarding Sign-in step driven live (pre-HALT-1) — ✅ PASS:**
The live screen IS the onboarding **Sign-in** step (3-step PageView, step 2 — the progress bar shows 2 of 3 segments filled). Verbatim from the rendered pixels:
- Title: `"Sign in"`; sub: `"Sign in with the provider you used originally — or link a second provider later from Settings."`
- **GitHub button** — renders the **real GitHub Octocat mark** (not a generic `Icons.code`/tree glyph), full-width `FilledButton`.
- **GitLab button** — renders the **real GitLab fox/tanuki mark** (orange/red), full-width `FilledButton` directly below GitHub.
- Both provider buttons + both real brand logos are present → the TV-5 pre-HALT-1 gate (GitHub + GitLab buttons + logos) **passes live**.
- "Already a PocketHands user? Sign in with **the provider you used the first time**… link a second provider later from Settings → Linked Providers…" info block + a `Back` `OutlinedButton` are present.
- Screenshot: `screenshots/iter041-tv5-onboarding-signin.png` (1080×2400, adb full-device capture, `DEBUG` banner visible — the live running app, pid 8260).

**Honest state note (NOT a TV-5 failure):** both button labels currently read **"Retry sign-in"** rather than the clean-state "Sign in with GitHub"/"Sign in with GitLab" (which TV-1 iter-035 captured), and a red `"GitLab sign-in timed out — please try again."` banner sits between the buttons. This is residual **error-recovery state from a prior GitLab OAuth attempt that timed out** — i.e. the **TV-11** GitLab-redirect bug captured iter-040, surfaced here only because the app carried that state forward. It does NOT affect the TV-5 gate: both provider buttons render with their real logos. The GitHub button is still the entry point for HALT-1.

**HALT-1 (GitHub sign-in) + post-login lands on Home — ⏸ DEFERRED — needs human GitHub OAuth:**
This is an **unattended** Ralph iteration; per the standing E2E guardrail the real GitHub credential entry / Authorize press is the one human-only step and cannot be performed here. Deferred to Joseph (checklist in `docs/test-reports/2026-05-30-pockethands-full-qa-joseph-e2e-script.md`, HALT-1 + new TV-5 section):
1. Tap **Sign in with GitHub** (the "Retry sign-in" button beside the GitHub mark) → complete GitHub OAuth (allow-listed `joseph-lewis`).
2. Confirm the app redirects back and **lands on Home (`/`)**, not stuck on Sign-in (and that the GitLab-timeout banner clears).

**Verdict:** ✅ **PASS** (pre-HALT-1: GitHub + GitLab buttons + real logos rendered live) + ⏸ **DEFERRED** (GitHub sign-in at HALT-1 + post-login Home landing — human-only OAuth). Residual GitLab-timeout banner is tracked under TV-11, not a TV-5 regression.

### TV-6 — Projects: repos show; 403 ≠ "session expired" — ✅ PASS (auth-wall, live) / ⏸ DEFERRED (signed-in repo-list + 403/401 induction — needs human GitHub OAuth, HALT-1)

**Driven live (iter-042) via `adb exec-out screencap`:** the whole of PRD TV-6 ("Steps … runs AFTER HALT-1, once Joseph is signed in with GitHub") is a **post-login** flow — Projects repo list, the All/GitHub/GitLab filter chips, tap-repo→project-detail, and inducing a 401 vs 403 to compare copy. HALT-1 (the GitHub OAuth credential entry) is the one human-only step and was deferred in iter-041, so the app is still **signed out**. Per the iter-040 guardrail lesson (claude-tmux stdout stalls under heavy/backgrounded commands) **and** the live-device HARD RULE ("do NOT `flutter run` again while the emulator serial is alive"), I did **not** relaunch `flutter run` (that relaunch hung TV-5 twice in iters 39/40 and would also restart the app). I confirmed the live device state directly: `adb -s emulator-5554 devices` → `device`; app `pidof com.jeltechsolutions.pockethands` → **8260** (alive); stale VM port `55636` `curl` → rc≠0 (the `flutter run` host has exited — no live VM service, so Marionette cannot attach this iter; pixel capture is the robust evidence path, precedent iter-35/41). Captured the actual rendered screen with `adb exec-out screencap -p`.

**Projects auth-wall driven live — ✅ PASS:**
- The live screen is the onboarding **Sign-in** step (signed-out). The only forward path is GitHub/GitLab OAuth; there is **no bottom-nav / Projects affordance** anywhere in the signed-out tree. Therefore `/projects` is **not reachable signed-out** — the auth wall holds, and the gate the user hits is the proper **Sign-in** screen, **not** a misleading "session expired" error. This is the portion of TV-6 that does NOT require sign-in, and it passes live.
- Screenshot: `screenshots/iter042-tv6-authwall-signin.png` (1080×2400, adb full-device capture, `DEBUG` banner visible — live app pid 8260). The residual red `"GitLab sign-in timed out — please try again."` banner + "Retry sign-in" labels are the same carried-forward TV-11 OAuth-recovery state noted under TV-5, not a TV-6 finding.

**Source-level confirmation of the T-6 fix (SUPPORTING evidence only — not the verdict gate):** the 403≠401 split that TV-6 exists to verify is implemented in the Projects feature:
- `pockethands/lib/features/projects/git_repositories_service.dart:93-100` — "Split 401 from 403 (T-6): 401 = the app JWT expired → sign in again; 403 = JWT fine but the provider OAuth token is missing / can't read repos → reconnect the provider. Conflating them shows a misleading 'session expired' right after a valid login." → maps **401 → `GitRepositoriesUnauthorized`**, **403 → reconnect-provider** result type.
- `pockethands/lib/features/projects/project_list_screen.dart` — distinct UI states: `_ProjectsUnauthorized` (401, "Your session expired. We'll send you back to sign in.") vs a **403 "Reconnect &lt;provider&gt;"** state with non-alarming copy + a Reconnect action (line ~505: "Shown on a 403 from the repo-search endpoint (T-6) … Non-alarming copy + a 'Reconnect' action … not the misleading 'session expired'"), plus a `"No repositories found"` empty state. The three empty states required by PRD TV-6 expected-results (#391: "No repositories found" vs "Reconnect provider" vs "session expired") are all present in source.

**Signed-in steps (PRD TV-6 steps 1–4 + expected-result induction) — ⏸ DEFERRED — needs human GitHub OAuth (HALT-1):**
This is an **unattended** Ralph iteration; the real GitHub credential entry / Authorize press is human-only. Deferred to Joseph (checklist appended to `docs/test-reports/2026-05-30-pockethands-full-qa-joseph-e2e-script.md`, TV-6 section):
1. After HALT-1 sign-in, open **Projects** → confirm the user's owned repos list (or the correct empty/Reconnect state if the provider token isn't deployed yet — see §C / TV-13).
2. Confirm the screen does **NOT** say "session expired" when freshly logged in (the T-6 regression check); a 403 (provider not connected) shows **"Reconnect &lt;provider&gt;"** with an action, a genuine 401 (expired JWT) shows "session expired" — the two are no longer conflated.
3. If both providers are linked, tap **All / GitHub / GitLab** chips → confirm "All" merges both providers' repos.
4. Tap a repo → confirm it opens project-detail with a "Chats" list.

**Verdict:** ✅ **PASS** (auth-wall: Projects correctly gated behind OAuth and the gate is the Sign-in screen, not a misleading "session expired", live) + ⏸ **DEFERRED** (live repo-list render + 403/401 copy induction + filter-chip merge + repo→detail — needs human GitHub OAuth at HALT-1). Source confirms the 403≠401 split + Reconnect/No-repos/session-expired states exist. No regressions observed on the reachable surface.

### TV-7 — Knowledge Store Health: no "Mac" copy; isolated-vault framing — ✅ PASS (auth-wall, live) / ⏸ DEFERRED (live copy + info-dialogs + freshness dot — needs human GitHub OAuth, HALT-1)

**Driven live (iter-043) via `adb exec-out screencap`:** the whole of PRD TV-7 (Settings → **Knowledge Store Health** → read every line of copy in the Obsidian + MemPalace cards, the ⓘ info dialogs, and the staleness tip; verify the green/yellow/red freshness dot renders) is a **post-login** Settings flow. HALT-1 (the GitHub OAuth credential entry) is the one human-only step and remains deferred (iter-041), so the app is still **signed out**. Per the iter-040 guardrail lesson (claude-tmux stdout stalls under heavy/backgrounded commands) **and** the live-device HARD RULE ("do NOT `flutter run` again while the emulator serial is alive"), I did **not** relaunch `flutter run`. I confirmed the live device state directly: `adb -s emulator-5554 devices` → `device`; app `pidof com.jeltechsolutions.pockethands` → **8260** (alive); `topResumedActivity` → `com.jeltechsolutions.pockethands/.MainActivity`; stale VM port `55636` `curl` → HTTP 000 (the `flutter run` host has exited — no live VM service, so Marionette cannot attach this iter; pixel capture is the robust evidence path, precedent iter-35/41/42). Captured the actual rendered screen with `adb exec-out screencap -p`.

**Live observation (the runnable, non-OAuth portion of TV-7):**
- The live screen is the onboarding **Sign-in** step (signed-out). There is **no bottom-nav / Settings affordance** anywhere in the signed-out tree, so `/settings/knowledge-health` (`KnowledgeHealthScreen.routePath = '/settings/knowledge-health'`) is **not reachable signed-out** — the auth wall holds. The gate the user hits is the proper **Sign-in** screen, not an error.
- Screenshot: `screenshots/iter043-tv7-authwall-signin.png` (1080×2400, adb full-device capture, `DEBUG` banner visible — live app pid 8260). The residual red `"GitLab sign-in timed out — please try again."` banner + "Retry sign-in" labels are the same carried-forward TV-11 OAuth-recovery state noted under TV-5/TV-6, not a TV-7 finding.

**Source-level confirmation of the auth-gate (SUPPORTING evidence only — not the verdict gate):** `pockethands/lib/app.dart:90-98` — the GoRouter `redirect` funnels **every** route except `/onboarding` (`kSignInRoute = '/onboarding'`, app.dart:70) back to sign-in when signed out; the Knowledge Store Health route (`app.dart:395-397`, `knowledge_health_screen.dart:244`) is registered AFTER that redirect, so it is correctly behind the auth wall.

**⚠️ Source flag for the human's live TV-7 pass (NOT a verdict — must be confirmed on the rendered screen):** the strings PRD TV-7 forbids ("Mac", "launchd", "Tailscale", "Docker", "OpenHands server") DO appear in this feature's **non-user-facing** layers — `knowledge_health_screen.dart:4-5` (doc-comment "Mac was off, launchd job didn't fire"), the `KnowledgeHealthObsidianMode.macTailscaleProbe` **enum identifier** (`:74,:89` and `knowledge_health_service.dart:43,:57-58`, parse key `'mac_tailscale_probe'`), and `knowledge_health_service.dart:36` (doc-comment "Vault lives only on the Mac…"). These are comments/enum symbols, **not** confirmed visible copy — but because a `macTailscaleProbe` Obsidian mode exists, the human MUST verify on the LIVE card/info-dialogs that **no rendered label, tooltip, or staleness tip surfaces "Mac"/"launchd"/"Tailscale"**, and that the old "very stale — check Mac launchd job" tip now reads passive "refreshes automatically" copy. Per the live-device HARD RULE this verdict CANNOT be closed on source — it is explicitly deferred to the human live pass below.

**Signed-in steps (PRD TV-7 steps 1 + expected-results) — ⏸ DEFERRED — needs human GitHub OAuth (HALT-1):**
This is an **unattended** Ralph iteration; the real GitHub credential entry / Authorize press is human-only. Deferred to Joseph (checklist appended to `docs/test-reports/2026-05-30-pockethands-full-qa-joseph-e2e-script.md`, TV-7 section):
1. After HALT-1 sign-in, open **Settings → Knowledge Store Health**. Read every line of copy in the Obsidian + MemPalace cards.
2. Open the ⓘ info dialogs behind each card and read them fully; read the staleness tip.
3. Confirm **NO** "Mac", "launchd", "Tailscale", "Docker", or "OpenHands server" anywhere user-facing; framing is the user's **private, isolated, auto-refreshing knowledge vault**.
4. Confirm the old "very stale — check Mac launchd job" tip is GONE; staleness now reads "refreshes automatically" (or similar passive copy).
5. Confirm the green/yellow/red freshness dot still renders. (Note: Joseph's vault showing "2.2k drawers / 22.3 MB" is a migration artifact for HIS account — new-user-empty is the separate TV-7v deploy/multi-user-gated check.)

**Verdict:** ✅ **PASS** (auth-wall: Knowledge Store Health correctly gated behind OAuth, the gate is the Sign-in screen, live) + ⏸ **DEFERRED** (live copy / ⓘ info-dialogs / staleness-tip wording / freshness-dot render — needs human GitHub OAuth at HALT-1; source flag above for the "Mac"/enum identifiers that MUST be checked aren't user-visible). No regressions observed on the reachable surface.

### TV-8 — Forced memory rule + Memory toggle that survives reinstall — ✅ PASS (Memory screen + toggle, live signed-in) / 🟡 minor (no opt-out confirm dialog) / ⏸ DEFERRED (reinstall-persistence = human) / FAIL-deploy-gated (forced-rule injection)

**Driven live (iter-046) via `adb -s emulator-5554` taps + `exec-out screencap` + `uiautomator dump`:** unlike iters 036–043 (signed-out wall) and consistent with SB-0/iter-045, the app this iter **holds a session and boots to Home** (PocketHands app bar, Settings gear, profile avatar, green status dot, "No chats yet / Browse projects" empty state). So this is the **first TV check exercised on the signed-in surface live** — Settings → Memory was reachable directly. The committed VM-service port (55636) is stale/dead and no `flutter run` host is alive (`pgrep -fl "flutter run"` empty), so per the iter-040 guardrail the app was driven by adb (taps located via `uiautomator dump` element bounds), not Marionette. App pid 13726 alive throughout; session left intact.

**Navigation:** Home → Settings gear (888,135) → Settings hub renders all rows (Linked Providers, Log out, My MCP servers, LLM Profiles, System Prompt, Rules — Global, Agent Config Sync, Knowledge Store Health, **Memory**) → tapped the Memory row (bounds `[0,2184][1080,2337]`).

**Memory screen exists + defaults ON (PRD TV-8 step 1) — ✅ PASS (live):**
- `/settings/memory` renders: title "Memory", brain icon, heading "Memory", body **"Let the PocketHands agent use your private memory (recommended). The agent will recall past work and save important notes automatically."**
- The toggle is a real `android.widget.Switch` reported `checkable="true" checked="true"` (verified via `uiautomator dump`) and rendered purple/knob-right → **defaults ON**. ✅
- Footer copy: "Your private memory stays isolated to your account. You can turn it off any time — the agent then stops recalling and saving notes."
- ✅ Copy is PocketHands-branded; **no** "Mac"/"launchd"/"Tailscale"/"Docker"/"OpenHands"/"self-hosted" leak (cross-ref TV-1/TV-7).
- Screenshots: `screenshots/2026-05-30-memory-default-on-tv8-1.png` (1080×2400, adb full-device, DEBUG banner — live app pid 13726).

**Toggle opt-out/opt-in works (PRD TV-8 step 2) — ✅ PASS (live), 🟡 one minor finding:**
- Tapped the switch → state flips to **OFF** (grey/knob-left); footer copy updates to **"Memory is off. The agent will not recall past work or save notes. Turn it back on to restore your private memory."** `screenshots/2026-05-30-memory-toggled-off-tv8-2.png`.
- Tapped again → state restored to **ON** (`uiautomator dump` re-read `checked="true"`; footer copy reverts to the isolated-vault line). Original signed-in state left intact. `screenshots/2026-05-30-memory-restored-on-tv8-3.png`.
- 🟡 **Minor (Warning):** PRD step 2 anticipated an **opt-out confirmation dialog** ("Toggle Memory OFF → confirm a confirmation"). None appeared — the toggle flips immediately. Functionally the opt-out/in works and the copy clearly communicates the off-state, but the prescribed confirm prompt is absent. Recommendation: add a confirm dialog on opt-out (since it deprovisions obsidian/mempalace MCPs) so users don't disable memory accidentally. *(The MCP deprovision/reprovision side-effect of step 2 was NOT separately observed live — I restored the toggle immediately to avoid disturbing the live user's MCP set; the toggle state + copy are the primary evidence.)*

**Persistence-across-reinstall (PRD TV-8 step 3) — ⏸ DEFERRED — human-only:** requires uninstall + reinstall + re-login as the same user. Re-login needs GitHub OAuth (HALT-1, human-only in this unattended run) AND a reinstall would destroy the live session that later iters re-attach to (SEED guardrail: persist the session across iters). Deferred to Joseph (handover checklist). The `memory_enabled` preference is server-side per-user; the toggle persisting it is confirmed in-session, but the reinstall-round-trip is human-gated.

**Forced memory rule injection (PRD TV-8 step 4) — FAIL-deploy-gated (consistent with Part C):** navigated Settings → **System Prompt** (`/settings/system-prompt`) to check for a managed/non-editable memory block (cross-ref SB-6's System Prompt row). The screen shows only the **user-editable** global system prompt — "Prepended to every new conversation. Empty by default — leave blank to skip", currently **empty (0/10000, "Empty — leave blank to skip")** with a placeholder example. **No managed/non-editable memory block is surfaced in the client.** This matches PRD §0.5 / Part C: the managed-block injection is a **deploy-time conversation-lifecycle wiring point**, not surfaced in the app's System Prompt screen — so the forced-rule injection is deploy-gated, not user-verifiable here. The `memory_enabled` setting + toggle exist and work; the injection call-site is the open deploy follow-up. `screenshots/2026-05-30-system-prompt-no-managed-block-tv8-4.png`.

**Verdict:** ✅ **PASS** — Memory screen exists at `/settings/memory`, **defaults ON**, opt-out/opt-in toggle works live (signed-in), copy clean + PocketHands-branded. 🟡 **Minor:** no opt-out confirmation dialog (PRD anticipated one). ⏸ **DEFERRED:** reinstall-persistence (human-only uninstall+reinstall+re-login). **FAIL-deploy-gated:** forced memory-rule injection (managed block not surfaced in the System Prompt client screen — deploy-time lifecycle wiring per Part C). No regressions; no crashes.

## Part B — Full-app sweep findings
### 🔴 Critical issues
_(none yet)_
### 🟡 Warnings
- **No opt-out confirmation dialog on the Memory toggle (TV-8, iter-046).** Location: Settings → Memory (`/settings/memory`). Expected: per PRD TV-8 step 2, toggling Memory OFF should "confirm a confirmation" (an opt-out confirm prompt), since opting out deprovisions the obsidian/mempalace MCPs. Actual: the toggle flips immediately with no dialog (only the footer copy changes to "Memory is off…"). Screenshot: `screenshots/2026-05-30-memory-toggled-off-tv8-2.png`. Recommendation: add a confirm dialog on opt-out so users don't disable private memory (and its MCPs) accidentally.
### 🔵 Info
_(none yet)_

## Part C — Deferred/deploy-gated state
_(Table appended at PART-C.)_

## Screens Tested
| Route | Screen | Status (✅/⚠️/❌/blocked) | Notes |
| --- | --- | --- | --- |
| `/onboarding` (welcome) | Onboarding · Welcome to PocketHands | ✅ | SETUP launch screen — live widget tree + screenshots captured (`screenshots/2026-05-30-SETUP-launch-welcome.png` iter-033, `…-iter034.png` iter-034 fresh re-attach). Marionette driving the live app confirmed on URI `…55636…/ws`. TV-1 re-verified copy (iter-035): `screenshots/2026-05-30-TV1-01-welcome.png`. |
| `/onboarding` (sign-in) | Onboarding · Sign in | ✅ | TV-1 (iter-035) — live copy read via `get_interactive_elements`; PocketHands-branded, no "self-hosted"/"OpenHands". GitHub + GitLab buttons present. `screenshots/2026-05-30-TV1-02-signin.png`. TV-5 (iter-041) — GitHub + GitLab buttons with **real logos** (Octocat + tanuki) verified live via `adb screencap` (`flutter run` host had exited; app pid 8260 still live). Labels showed "Retry sign-in" + a GitLab-timeout banner (residual TV-11 OAuth state). GitHub sign-in/Home DEFERRED to HALT-1. `screenshots/iter041-tv5-onboarding-signin.png`. |
| `/active-runs` | Active Runs | ⏸ blocked-auth | TV-2 (iter-036) — auth-wall isolation verified LIVE: signed-out app exposes only Welcome → Get Started → Sign-in; `/active-runs` not reachable without GitHub OAuth (HALT-1). Delete-chat / test-convo / send-message steps DEFERRED to human OAuth (handover script). `screenshots/2026-05-30-TV2-01-authwall-welcome.png`. |
| `/settings/agent-config-sync` | Agent Config Sync | ⏸ blocked-auth | TV-4 (iter-038) — auth-wall verified LIVE: signed-out tree is the Sign-in step only (two provider buttons + Back); `/settings/agent-config-sync` not reachable without GitHub OAuth (HALT-1). Header-copy read + "Sync now" empty-state render DEFERRED to human OAuth (handover script). `screenshots/2026-05-30-TV4-01-authwall-signin.png`. |
| `/projects` | Projects (repo list) | ⏸ blocked-auth | TV-6 (iter-042) — auth-wall verified LIVE via `adb screencap` (app pid 8260 alive; `flutter run` host exited so no VM service). Signed-out → only the onboarding Sign-in step; `/projects` not reachable without GitHub OAuth (HALT-1), and the gate is the Sign-in screen, not a misleading "session expired". Source confirms the T-6 403≠401 split (`git_repositories_service.dart:93-100`) + Reconnect/No-repos/session-expired states (`project_list_screen.dart`). Repo-list render + 403/401 induction + filter-chip merge + repo→detail DEFERRED to human OAuth (handover script). `screenshots/iter042-tv6-authwall-signin.png`. |
| `/settings/knowledge-health` | Knowledge Store Health | ⏸ blocked-auth | TV-7 (iter-043) — auth-wall verified LIVE via `adb screencap` (app pid 8260 alive; topResumedActivity=MainActivity; `flutter run` host exited so no VM service). Signed-out → only the onboarding Sign-in step; `/settings/knowledge-health` not reachable without GitHub OAuth (HALT-1). Source confirms the auth-gate (`app.dart:90-98` redirect). ⚠️ Source flag: a `macTailscaleProbe` enum + "Mac"/"launchd" doc-comments exist (`knowledge_health_screen.dart:4-5`, `knowledge_health_service.dart:36,:43`) — NOT confirmed user-visible; human must verify no rendered label/tip surfaces them. Live copy / ⓘ info-dialogs / staleness-tip wording / freshness-dot render DEFERRED to human OAuth (handover script). `screenshots/iter043-tv7-authwall-signin.png`. |
| `/` (Home) | Home · No chats yet | ✅ | SB-0 (iter-045) — live via `adb screencap` (`flutter run` VM port 55636 stale/dead; app driven by adb per iter-040 lesson). Cold launch lands on Home (`/`), NOT the welcome wizard; "No chats yet / Browse projects" empty state renders cleanly (no error), plus the Global-MCPs opt-in banner. After `am force-stop` + cold relaunch (new task t23) the app returns straight to Home with no re-login/re-onboard → SB-0 items 2 & 4 PASS. `screenshots/iter045-sb0-01-current-signedout.png`, `screenshots/iter045-sb0-03-relaunch-session.png`. **State note:** unlike iters 036–043 (sign-in wall), the app now holds a session — see SB-0 §iter-045. |
| `/projects` (re-test) | Projects (repo list) | ✅ | SB-0 (iter-045) — Home → "Browse projects" navigates to `/projects`, which renders its own screen with All/GitHub/GitLab filter chips, a "Search your repositories" field, and a clean empty state "No repositories found / Try a different search term, or pull down to refresh." NO sign-in wall, NO "session expired", NO error (consistent with deploy probe `providers_configured:[]`). Back-nav returns to Home. `screenshots/iter045-sb0-02-projects-gate.png`. |
| `/settings` (hub) | Settings hub | ✅ | TV-8 (iter-046) — signed-in Settings hub renders all rows live (Linked Providers, Log out, My MCP servers, LLM Profiles, System Prompt, Rules — Global, Agent Config Sync, Knowledge Store Health, Memory); no crash, PocketHands-branded. Driven via adb taps (element bounds via `uiautomator dump`). `.ralph/iterations/iter-046/settings-hub.png`. |
| `/settings/memory` | Memory | ✅ | TV-8 (iter-046) — Memory screen renders live signed-in; toggle is a real `Switch` `checked="true"` → **defaults ON**; opt-out flips to OFF ("Memory is off…") and back ON (restored), copy clean (no Mac/OpenHands). 🟡 no opt-out confirm dialog. `screenshots/2026-05-30-memory-default-on-tv8-1.png`, `…-toggled-off-tv8-2.png`, `…-restored-on-tv8-3.png`. |
| `/settings/system-prompt` | System Prompt | ✅ | TV-8 (iter-046) cross-ref — user-editable global prompt, "Prepended to every new conversation. Empty by default — leave blank to skip"; currently empty (0/10000). **No managed/non-editable memory block surfaced** in the client (forced-rule injection is deploy-time lifecycle wiring per Part C). `screenshots/2026-05-30-system-prompt-no-managed-block-tv8-4.png`. |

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

---

## SB-0 — App boot, auth gating, deep links (iter-045)

**Mode:** live-device, driven via `adb -s emulator-5554` (taps + `exec-out screencap`). The committed VM-service port (55636, iter-034) is stale/dead, so per the iter-040 guardrail the app was driven by adb rather than Marionette. Emulator `emulator-5554` and the app process stayed alive across the iter (force-stop + relaunch was the SB-0 item-4 test itself).

**Session-state observation (important).** Iters 036–043 reported a signed-out **sign-in wall** (`/active-runs`, `/projects`, `/settings/*` all gated → onboarding Sign-in step). THIS iter the app instead boots to **Home with a session present** (profile avatar + green status dot in the app bar) and protected routes render their own screens. The signed-out funnel could therefore not be exercised this iter without first signing out (which would burn the session and cannot be re-established unattended without GitHub OAuth). The signed-out-specific checks are deferred to HALT-1, consistent with the PRD §sequencing note ("items 1 + the sign-in-screen checks run BEFORE HALT-1; items needing a signed-in session run AFTER").

### Per-item results
1. **Cold launch signed-out → `/onboarding`; any route while signed-out redirects to sign-in** — **DEFERRED to HALT-1.** App currently holds a session (boots to Home), so a true signed-out cold launch is not reproducible without a sign-out + re-OAuth. Live counter-evidence captured: with a session present, `/` = Home and `/projects` renders normally (no spurious sign-in wall) — so the *gating* is not over-aggressive in the signed-in state. The signed-out redirect behaviour pairs with the SB-1 sign-in funnel checks at HALT-1.
2. **Cold launch signed-in, onboarding complete → Home (not welcome wizard)** — ✅ **PASS (live).** Both the current-state capture and the post-relaunch capture land on Home (`/`) with the "No chats yet / Browse projects" empty state, never the welcome wizard. `screenshots/iter045-sb0-01-current-signedout.png`, `screenshots/iter045-sb0-03-relaunch-session.png`.
3. **Cold launch signed-in, onboarding NOT complete → `/onboarding` allowed** — **OBSERVATIONAL / DEFERRED.** Cannot force an onboarding-incomplete state without clearing secure storage (out of scope for a read-only live run). Routing-logic level; defer to HALT-1 / a fresh-install pass.
4. **Kill + relaunch → session restored from secure storage (no re-login)** — ✅ **PASS (live).** `adb shell am force-stop com.jeltechsolutions.pockethands` then a cold LAUNCHER relaunch produced a fresh process/task (t22 → t23) that returned **straight to Home with no re-login and no re-onboarding** — the session/local state survives a full process kill. `screenshots/iter045-sb0-03-relaunch-session.png`.
5. **Sign out → returns to sign-in; protected routes inaccessible** — **DEFERRED to HALT-1.** Not exercised: actually signing out would discard the current session, which cannot be re-established unattended (needs GitHub OAuth, HALT-1). A profile avatar affordance exists in the Home app bar (top-right) where account/sign-out actions live; a tap at its centre did not open a menu this iter (hit area overlaps the DEBUG ribbon) — locating + exercising the sign-out control, and verifying the post-sign-out redirect, is folded into HALT-1.
6. **Deep links / share intake (`/share-intake`)** — **OBSERVATIONAL (not cleanly exercisable via raw adb).** An `am start -a android.intent.action.SEND -t text/plain` probe could not be resolved into the app via adb alone (a real share-chooser handoff from a sending app is required to exercise the intent path). The app remained stable on Home throughout. `screenshots/iter045-sb0-04-share-intake.png`. Full share-intake routing deferred to a manual/Marionette pass.
7. **Push notification deep link (FCM → `ChatScreen.routeName`)** — **🔒 BLOCKED (per PRD).** FCM cannot be exercised in this run (no push sender / no real notification to tap). PRD SB-0.7 explicitly authorises marking this BLOCKED when FCM can't be exercised.

### SB-0 verdict
✅ **Signed-in boot + session-restore behaviour PASS live** (items 2 & 4): cold boot and post-kill relaunch both land on Home with a restored session and a clean empty state — no welcome-wizard re-show, no spurious auth gate. Items 1/3/5 (signed-out routing + sign-out flow) DEFERRED to HALT-1; item 6 OBSERVATIONAL; item 7 BLOCKED (FCM). No crashes, no error states, no dead navigation observed across Home ↔ Projects this iter.
