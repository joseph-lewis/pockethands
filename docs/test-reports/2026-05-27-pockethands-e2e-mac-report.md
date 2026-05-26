# PocketHands — E2E QA Sweep (Mac / Android Emulator) — 2026-05-27

> **Status:** IN PROGRESS (built incrementally per §7). This pass walks the
> §4 screen tree in batches (oracle Q-20260526T165239Z chunk). This file
> covers **BATCH 1 (§4 screens 1–4)**, **BATCH 2 (§4 screens 5–7)**, and
> **BATCH 3 (§4 screens 8–13)**; batch 4 appends below in a later iter.
>
> - **Host:** Mac, AVD `Medium_Phone_API_34` (emulator-5554), Flutter debug + Marionette MCP.
> - **User:** `joseph-lewis` (GitHub OAuth, established iter-003).
> - **Server:** `https://oh.jeltechsolutions.com` (root reachable, HTTP 200).
> - **Viewport:** 1080×2400 (not resized, per §9).

---

## Summary (running)

| Severity | Count (so far) |
|----------|----------------|
| 🔴 Critical | 1 |
| 🟡 Warning | 5 |
| 🔵 Info | 3 |

**Headline:** Home renders and OAuth identity (Joseph's avatar) is intact, but
the **Project list cannot load repositories** — `/api/v1/git/repositories`
returns **HTTP 422** (and the GitHub-scoped query reports *"Sign-in required —
Your session expired"*). A full **re-OAuth was executed and DISPROVED as a fix**
(iter-006): a freshly-minted GitHub sign-in still hits 422/401/403, so the root
cause is **server-side** — `oh.jeltechsolutions.com` is not holding a usable
GitHub token for `joseph-lewis`. This is **out of §2.4 scope** (loop must not
modify the server) and is now tracked as a **human-only / User-blocking** item.
It blocks all repo-dependent flows (Project detail, New chat, Chat, smoke
conversation, "repo appears in list").

---

## 🔴 Critical

### C1 — Project list cannot load repositories (server GitHub session expired)
- **Screen:** §4.3 Project list (`Projects`).
- **Observed:** With the **All** filter, the screen shows *"Couldn't load
  repositories — Server replied with HTTP 422. Pull down to retry."* Tapping the
  **GitHub** filter chip re-queries and shows *"Sign-in required — Your session
  expired. We'll send you back to sign in."*
- **Root cause (CONFIRMED server-side):** The OpenHands server is not holding a
  usable GitHub token for `joseph-lewis` to enumerate repos. **Re-OAuth was tried
  and disproved** (iter-006): the client was reset (`pm clear`, client-only — server
  untouched), onboarding was re-driven, and GitHub OAuth re-authorized **instantly**
  via Joseph's saved Chrome session (no password) → *"You're signed in as
  @joseph-lewis."* → Home. With that **fresh** session: Project list **still 422**,
  pull-to-refresh **still 422**, GitHub chip **still 401/403** ("session expired").
  Completing the OAuth dance mints a fresh app JWT but does **not** repair the
  server-side GitHub token. Server root itself is healthy (HTTP 200) — this is a
  GitHub-integration/token problem, not an outage.
- **Impact:** `joseph-lewis/OpenHandApp` does **NOT** appear in the project list
  (PRD §8 / §4.3 criterion unmet). **Project detail (§4.4) is unreachable** — no
  repos to tap. **New chat (§4.5)**, **Chat (§4.6)**, and the **smoke conversation
  (§2.3)** are all blocked (no repo to start a conversation against).
- **Action:** Per §2.4 the OpenHands server is NOT modified. Per §9/§2.5/§5 the
  repo-backed screens are **documented and skipped-with-reason**, and the sweep
  continues on all non-repo work. The fix is **human-only** (re-link/refresh this
  user's GitHub token on the server) — tracked on a `User-blocking` tracker line
  (oracle decision Q-20260526T175925Z). The original FOLLOW-UP "re-auth" remedy is
  marked RESOLVED-as-disproven; it must **not** be re-driven in any loop iter.
- **Evidence:** `screenshots/2026-05-27-projectlist-01.png` (422 / All filter),
  `screenshots/2026-05-27-projectlist-02-github-session-expired.png` (session expired / GitHub filter);
  iter-006 disproof writeup: `.ralph/iterations/iter-006/e2e-evidence/reauth-finding.md`.

---

## 🟡 Warning

### W1 — Home app-bar title overflows (RenderFlex "OVERFLOWED BY 1")
- **Screen:** §4.2 Home (`HomeScreen`).
- **Observed:** The app-bar shows a debug RenderFlex overflow stripe over the
  "PocketHands" title (overflow by ~1px). Cosmetic on this viewport but a real
  unbounded-Row/lack-of-`Flexible` layout smell; would worsen on narrower widths
  or larger text scale.
- **§6 eligibility:** Likely a single-screen, UI-only `Flexible`/`Expanded` wrap
  on the app-bar title Row — a candidate mobile-polish edit, deferred to the §6
  polish task (one fix per commit, separate from this QA walk).
- **Evidence:** `screenshots/2026-05-27-home-01.png` (top app-bar).

### W2 — "Your session expired" copy promises a redirect that never happens
- **Screen:** §4.3 Project list (`Projects`), GitHub provider filter.
- **Observed:** On the GitHub-scoped 401/403, the screen shows *"Sign-in required —
  Your session expired. We'll send you back to sign in."* but the app **never
  redirects** to sign-in.
- **Root cause:** `git_repositories_service.dart` sets `validateStatus: (_) => true`,
  which suppresses the `AuthInterceptor`'s normal 401 → `markSignedOut` →
  `/onboarding` redirect for this endpoint. The copy advertises an automatic
  redirect that the code path doesn't perform.
- **§6 eligibility:** **Report-only** — not a pure layout/visual fix (it touches
  error-handling/auth-redirect logic), so it exceeds the §6 "UI-only, zero logic
  risk" fence. Recommend either softening the copy or wiring the redirect; out of
  scope for this read-only QA sweep.
- **Evidence:** `.ralph/iterations/iter-006/e2e-evidence/reauth-finding.md` (secondary finding).

### W3 — Active Runs (§4.7) is an orphaned route — no UI affordance reaches it
- **Screen:** §4.7 Active Runs (`ActiveRunsScreen`, route `/active`, name `active-runs`).
- **Observed:** The route is registered in `lib/app.dart:162` and the screen
  (`lib/features/active_runs/active_runs_screen.dart`) is fully implemented, but
  **nothing in the app navigates to it.** A full source sweep (`grep` for
  `ActiveRunsScreen.routeName` / `.routePath` / `go('/active')` / `goNamed(active-runs)`)
  finds only the route *definition* in `app.dart` — zero callers. The Home app-bar
  exposes Projects, LLM Profiles, Agent Config Sync, Knowledge Store Health, and
  MCP Catalog icons only (`lib/features/home/home_screen.dart`), with code comments
  stating these are stop-gaps "until a full Settings drawer/sidebar lands." Active
  Runs was not given an equivalent stop-gap entry, so it is unreachable by a user.
- **Deep-link check:** Not reachable via Android deep link either —
  `AndroidManifest.xml` declares only MAIN/LAUNCHER, a SEND intent (Share Intake),
  and the `oh://` OAuth-callback scheme; there is no generic VIEW/app-link filter
  mapping URLs onto GoRouter, and `flutter_deeplinking_enabled` is not set.
- **Impact:** §4.7's "list renders even when empty" cannot be exercised on this
  build through any supported path. Screen logic is intact; the gap is purely
  navigation surface (the same "Settings drawer not yet landed" gap noted for its
  siblings, which at least got temporary app-bar icons).
- **§6 eligibility:** **Report-only for this QA pass.** Adding a nav entry point is
  a feature/navigation addition (new affordance + wiring), not a single-screen
  layout/visual polish fix, so it exceeds the §6 "UI-only, zero logic risk,
  single-screen" fence. Recommend adding an app-bar/Settings entry to `/active`
  (mirroring the sibling stop-gap icons) or landing the planned Settings drawer.
- **Evidence:** source grep (no caller for `/active`), `lib/app.dart:162`,
  `lib/features/home/home_screen.dart` app-bar actions; iter-007 walk writeup
  `.ralph/iterations/iter-007/e2e-evidence/batch2-walk.md`.

### W4 — System Prompt / Rules-Global / MCP-Global are orphaned routes (no Settings hub)
- **Screens:** §4.10 System Prompt (`/settings/system-prompt`), §4.11 Rules-Global
  (`/settings/rules`), §4.13 MCP-Global (`/settings/mcp`).
- **Observed:** All three routes are registered in `lib/app.dart`
  (`:188` SystemPromptScreen, `:198` RulesGlobalScreen, `:222` McpGlobalScreen) and
  fully implemented, but **nothing in the app navigates to them.** A source sweep
  (`grep` for each screen's `.routeName`/`.routePath` and literal path) finds only
  the route *definitions* + the screens' own `static const` — **zero `goNamed/go/push`
  callers.** Each screen's own header comment says it "mounts standalone … so deep
  links work … until a full Settings drawer lands."
- **Root cause — no Settings hub (§4.8):** PocketHands has **no unified Settings
  screen/drawer.** Settings are exposed only as a fixed set of Home app-bar
  IconButtons (Projects, LLM Profiles, Agent Config Sync, Knowledge Store Health,
  MCP Catalog — `home_screen.dart` actions). System Prompt, Rules-Global, and
  MCP-Global were never given a stop-gap entry, so they are unreachable — the same
  root gap as **W3** (Active Runs).
- **Misleading copy:** the first-sign-in banner says *"Tap Settings → Global MCPs to
  opt in"*, but there is **no Settings menu and no path to MCP-Global** in the UI.
- **Deep-link check:** not reachable via Android deep link either —
  `AndroidManifest.xml` declares only MAIN/LAUNCHER, a SEND intent, and the `oh://`
  OAuth-callback scheme; no generic VIEW/app-link filter maps URLs onto GoRouter.
- **Impact:** §4.10/§4.11/§4.13 cannot be exercised through any supported path on
  this build; their live element-walk is **skipped-with-logged-reason** (§9/§5).
  Screen logic is intact; the gap is navigation surface.
- **§6 eligibility:** **Report-only** — adding entry points / a Settings hub is a
  navigation/feature addition, beyond the §6 "UI-only, single-screen, zero logic
  risk" fence. Recommend landing the planned Settings drawer (or stop-gap entries),
  and fixing the banner's "Settings → Global MCPs" copy.
- **Evidence:** source grep (no callers), `lib/app.dart:188/198/222`,
  `lib/features/settings/{system_prompt,rules,mcp}/…` header comments;
  `.ralph/iterations/iter-008/e2e-evidence/batch3-walk.md`.

### W5 — LLM Profiles "Edit profile" form does not pre-fill the Model field
- **Screen:** §4.9 LLM Profiles → Edit profile (`/settings/profiles`, row onTap).
- **Observed:** Opening **Edit** on the existing `opus` profile pre-fills **Name**
  ("opus") and **Base URL** ("https://ai2.jeltechsolutions.com/v1"), but the
  **Model field is blank** (`get_interactive_elements`: `llm-profile-edit-model`
  carries no Text, while `-name` and `-base-url` do). The API Key field is
  intentionally blank with helper *"A key is already saved. Leave blank to keep it."*
  — the Model field has **no** equivalent "leave blank to keep" affordance, only an
  example helper, so a blank Model on edit is inconsistent with the populated siblings.
- **Impact (not verified by saving):** if the form submits the visible (empty) Model,
  pressing **Save** on an otherwise-unchanged edit could blank/clear the profile's
  model id. **Not tested** — saving is forbidden (§2.4 server-state change). Flagged
  for code review of the Edit form's initial-value binding.
- **§6 eligibility:** **Report-only** — pre-fill binding is form-state/logic, not a
  pure layout/visual fix; exceeds the §6 fence. Recommend binding the Model field's
  initial value from the loaded profile (mirroring Name/Base URL).
- **Evidence:** `screenshots/2026-05-27-llm-profiles-2-edit.png` (Model field empty),
  `…-3-new.png` (New form, expected empty); `batch3-walk.md`.

---

## 🔵 Info

### I1 — Home empty state + first-sign-in banner render correctly
- §4.2 Home shows the **first-sign-in banner** ("Want to use Obsidian, Sentinel,
  or test apps in a browser? Tap Settings → Global MCPs to opt in.") with a
  working **Dismiss** (`first-sign-in-banner-dismiss`) that removes the banner.
  Below it: the **"No chats yet"** empty state with helper copy and a green
  **Online** server-status pill. OAuth identity confirmed — Joseph's GitHub
  avatar ("J") is present in the app bar.

### I2 — Project list filter chips + search are live
- §4.3 Project list exposes **All** / **GitHub** `FilterChip`s (keys
  `provider-filter-all`, `provider-filter-github`) that toggle and re-query
  (the error message changes between filters), and a **"Search your
  repositories"** `TextField` (`TextInputAction.search`). Filter chips behave;
  search could not be meaningfully exercised with zero repos loaded.

### I3 — LLM Profiles renders cleanly and its element walk passes
- §4.9 LLM Profiles lists three profiles (`opus`/`sonnet`/`haiku`) with model ids,
  no overflow on the 1080×2400 viewport. Row **onTap** opens an Edit form; row
  **long-press** opens a "Set as default / Edit / Delete" action sheet (the §4.9
  select-default affordance); the **Create profile** FAB opens a New form. All
  affordances respond; backed out of every form/sheet without saving, activating,
  or deleting (§2.4 honored). One caveat — see **W5** (Edit form Model not pre-filled).
- **Evidence:** `screenshots/2026-05-27-llm-profiles-1-list.png`,
  `…-2-edit.png`, `…-3-new.png`, `…-4-actionsheet.png`.

---

## Screens Tested (BATCH 1 — §4 screens 1–4)

| # | Screen | Result | Screenshot | Notes |
|---|--------|--------|------------|-------|
| 1 | Onboarding wizard (§4.1) | ✅ Pass (documented) | iter-003 evidence | OAuth + 4 wizard steps verified in iter-003; not re-driven (per batch scope). |
| 2 | Home (§4.2) | ⚠️ Warning | `2026-05-27-home-01.png` | Renders; app-bar title overflow (W1). Banner dismiss works (I1). |
| 3 | Project list (§4.3) | 🔴 Critical | `2026-05-27-projectlist-01.png`, `-02-github-session-expired.png` | Screen renders; repos fail to load — server session expired (C1). Filter chips live (I2). |
| 4 | Project detail (§4.4) | ⛔ Skipped (logged) | — | **Unreachable** — no repos in the list to tap (blocked by C1). Per §8 "explicitly skipped with a logged reason" + §9 server-unhealthy → document & continue. |

### Element walk (§5) — BATCH 1
- **Home:** `first-sign-in-banner-dismiss` (✅ dismisses banner) · app-bar
  `Projects` icon (✅ routes to Project list) · app-bar `LLM Profiles`,
  `Agent Config Sync`, `Knowledge Store Health`, `MCP Catalog` icons (present +
  enabled; route to Settings screens — **deferred to BATCH 3/4** where those
  screens are walked) · `J` avatar (present; account affordance — exercise in a
  Settings batch).
- **Project list:** `provider-filter-all` (✅ toggles) · `provider-filter-github`
  (✅ toggles, changes error state) · search `TextField` (present, accepts focus;
  not exercised — zero repos) · pull-to-retry affordance documented (RefreshIndicator;
  retry will not succeed until session re-auth — C1).

---

## Screens Tested (BATCH 2 — §4 screens 5–7)

| # | Screen | Result | Screenshot | Notes |
|---|--------|--------|------------|-------|
| 5 | New chat (§4.5) | ⛔ Skipped (logged) | `2026-05-27-newchat-chat-blocked-session-expired.png` | **Server-blocked (C1).** New chat's only entry is Project detail → Project list, which returns 422 ("session expired"). No repo exists to start a conversation against, so the New-chat route (`/new-chat?repo=…`) cannot be reached with a real repo. Per §9/§2.5/§5 → documented + skipped-with-reason. |
| 6 | Chat (§4.6) | ⛔ Skipped (logged) | `2026-05-27-newchat-chat-blocked-session-expired.png` | **Server-blocked (C1).** The chat screen requires a created conversation (`/conversations/:id`); a conversation cannot be created without a repo + New chat. Smoke-prompt round-trip (§2.3) is likewise blocked. Documented + skipped-with-reason. |
| 7 | Active runs (§4.7) | ⛔ Skipped (logged) | — | **No UI entry point (W3).** Route `/active` is registered but has no caller anywhere in `lib/` and no deep-link; the screen is unreachable on this build. Empty-state render could not be exercised through any supported path. Documented + skipped-with-reason. |

### Element walk (§5) — BATCH 2
- **New chat (§4.5) / Chat (§4.6):** not reachable — both gated by the C1 server
  422 (no repo → no conversation). No interactive elements exercisable; skipped
  with logged reason per §5 ("explicitly skipped with a logged reason"). The
  iter-007 screenshot confirms the blocking state persists (Projects → "Sign-in
  required — Your session expired").
- **Active runs (§4.7):** not reachable — orphaned route, no navigation affordance
  (W3). No interactive elements exercisable from any user-facing path; skipped with
  logged reason. (The screen's own widgets — status filter, poll/refresh — are
  implemented per source but cannot be driven without first reaching the route.)

> **BATCH 2 outcome:** All three screens resolve to logged skips — two server-blocked
> (C1, repo-dependent) and one navigation-blocked (W3, orphaned route). No screen in
> this batch was reachable for a live element walk; this matches the oracle decision
> Q-20260526T175925Z (document repo-backed screens as skipped-with-reason and keep
> the sweep productive). The §2.4 server "do-not-touch" fence was honored throughout;
> no settings changed; no password read or echoed.

---

## Screens Tested (BATCH 3 — §4 screens 8–13)

| # | Screen | Result | Screenshot | Notes |
|---|--------|--------|------------|-------|
| 8 | Settings hub (§4.8) | ⚠️ Warning | `2026-05-27-home-01.png` | **No unified Settings hub/drawer.** Settings = Home app-bar IconButtons only (Projects, LLM Profiles, Agent Config Sync, Knowledge Health, MCP Catalog). Subset coverage; root of W4. |
| 9 | LLM Profiles (§4.9) | ✅ Pass | `2026-05-27-llm-profiles-1-list.png`, `-2-edit.png`, `-3-new.png`, `-4-actionsheet.png` | Reached via Home `tune` icon. List + Edit + New + long-press action sheet all walked; backed out of all without saving (§2.4). Model-prefill caveat = W5. |
| 10 | System Prompt (§4.10) | ⛔ Skipped (logged) | — | **Orphaned route (W4).** `/settings/system-prompt` registered (`app.dart:188`) but zero UI callers + no deep-link filter. Unreachable; skipped-with-reason (§9/§5). |
| 11 | Rules — Global (§4.11) | ⛔ Skipped (logged) | — | **Orphaned route (W4).** `/settings/rules` registered (`app.dart:198`), zero callers, no deep-link. Skipped-with-reason. |
| 12 | Rules — Project (§4.12) | ⛔ Skipped (logged) | — | **Server-blocked (C1).** Route `/conversations/:id/rules` reached only from the chat overflow; chat needs a conversation, blocked by the 422 (no repo). Skipped-with-reason. |
| 13 | MCP — Global (§4.13) | ⛔ Skipped (logged) | — | **Orphaned route (W4).** `/settings/mcp` registered (`app.dart:222`), zero callers, no deep-link. The banner's "Tap Settings → Global MCPs" has no matching path. Skipped-with-reason. |

### Element walk (§5) — BATCH 3
- **LLM Profiles (§4.9) — walked:** `llm-profiles-row-opus|sonnet|haiku` (✅ onTap →
  Edit form; ✅ long-press → Set-as-default/Edit/Delete sheet) · `llm-profiles-fab-create`
  (✅ → New profile form) · Edit/New forms `llm-profile-edit-{name,model,base-url,api-key,save}`
  (present; **not submitted** — §2.4). Select-default affordance verified visually,
  **default not changed**; **nothing activated/edited/deleted**. Finding W5 (Model
  not pre-filled on Edit).
- **System Prompt (§4.10) / Rules-Global (§4.11) / MCP-Global (§4.13):** not reachable —
  orphaned routes (W4), no UI affordance and no Android deep-link. No interactive
  elements exercisable from any user-facing path; skipped with logged reason (§5).
- **Rules-Project (§4.12):** not reachable — server-blocked (C1, needs a live
  conversation). Skipped with logged reason.

> **BATCH 3 outcome:** 1 of 6 screens reachable + fully walked (§4.9 LLM Profiles, ✅);
> §4.8 documented (no Settings hub); 3 orphaned/deep-link-only (§4.10/§4.11/§4.13 → W4)
> and 1 server-blocked (§4.12 → C1) skipped-with-reason. New findings: **W4** (orphaned
> settings routes / missing Settings hub) and **W5** (Edit form Model not pre-filled).
> §2.4 honored: no server setting saved/changed; no profile activated or deleted; no
> password read or echoed. Env recovery (OAuth Custom Tab dismissal + one reconnect)
> documented in `batch3-walk.md`; OAuth was **not** completed.

---

## Recommendations (running)
1. **[HUMAN-ONLY] Repair the server-side GitHub integration for `joseph-lewis`**
   on `oh.jeltechsolutions.com` (re-link / refresh this user's GitHub token).
   Re-OAuth from the app was tried and **does not fix it** (C1) — the fix lives on
   the server, which §2.4 forbids the loop from touching. Until this is done, all
   repo-backed QA stays blocked (Project detail, New chat, Chat smoke, "repo
   appears" criterion). Tracked as the `User-blocking` tracker line.
2. **Fix the Home app-bar title overflow** (W1) under the §6 mobile-polish task.
3. **Fix the misleading "session expired" copy / missing redirect** (W2) — report-only,
   exceeds §6 (logic change); soften the copy or wire the `AuthInterceptor` redirect
   for the repositories endpoint.
4. **Add a navigation entry point for Active Runs (§4.7)** (W3) — the `/active`
   route is implemented but unreachable; add an app-bar/Settings affordance
   (mirroring the sibling stop-gap icons) or land the planned Settings drawer.
5. **Land the Settings hub/drawer and wire System Prompt, Rules-Global, MCP-Global**
   (W4) — these `/settings/*` routes are implemented but have no in-app entry point
   (same root gap as W3). Also fix the first-sign-in banner's "Tap Settings → Global
   MCPs" copy, which points at a path that doesn't exist.
6. **Pre-fill the Model field on the LLM Profiles Edit form** (W5) — Name + Base URL
   load from the profile, but Model is blank; bind its initial value so an unchanged
   edit-save can't clear the model id.

---

*BATCH 4 findings (§4 screens 14–18) will be appended below in a later iteration.*
