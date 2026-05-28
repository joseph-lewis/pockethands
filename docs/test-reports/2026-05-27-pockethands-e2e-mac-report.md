# PocketHands — E2E QA Sweep (Mac / Android Emulator) — 2026-05-27

> **Status:** ✅ FINAL (built incrementally per §7; complete). This pass walked the
> §4 screen tree in batches (oracle Q-20260526T165239Z chunk). This file
> covers **BATCH 1 (§4 screens 1–4)**, **BATCH 2 (§4 screens 5–7)**,
> **BATCH 3 (§4 screens 8–13)**, and **BATCH 4 (§4 screens 14–18)** — the
> full §4 screen tree (screens 1–18) has been walked/documented, every
> finding is filed below, the one §6 mobile-polish edit (W1) has been
> applied + committed, and embedded screenshots are included (see the
> **Screenshot Gallery** appendix). Remaining PRD §8 criteria are
> server-blocked (C1 / the `User-blocking` tracker line) or theme-blocked
> (W6); both are human-only and out of §2.4 loop scope.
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
| 🟡 Warning | 7 |
| 🔵 Info | 6 |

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

## §4 Coverage Matrix — all 18 screens (visited + screenshot/skip-reason)

> Consolidates the four BATCH tables below into a single audit view (iter-012,
> closing the PRD §8 criterion *"All 18 screens in §4 visited; each has a
> screenshot saved"*). Per oracle decision Q-20260526T175925Z, server-blocked
> and orphaned-route screens count as **documented-skipped with a logged reason**
> — they are "visited" (route/source confirmed, blocker proven) even where no
> live screenshot is possible because the screen is unreachable on this build.
> "Screenshot" paths are relative to `docs/test-reports/screenshots/`.

| # | Screen (§4) | Visited | Screenshot / Skip-reason | Status |
|---|-------------|---------|--------------------------|--------|
| 1 | Onboarding wizard (§4.1) | ✅ | `2026-05-27-onboarding-1-welcome.png`, `-2-oauth.png`, `-3-signedin-home.png` | ✅ Pass (iter-003/004; consolidated iter-012) |
| 2 | Home (§4.2) | ✅ | `2026-05-27-home-01.png` (+ `-batch4-home-anchor.png`) | ⚠️ W1 (app-bar title overflow) |
| 3 | Project list (§4.3) | ✅ | `2026-05-27-projectlist-01.png`, `-02-github-session-expired.png` | 🔴 C1 (repos 422) |
| 4 | Project detail (§4.4) | ✅ (documented-skip) | Skip: unreachable — no repos to tap (blocked by C1) | ⛔ Skipped (logged) |
| 5 | New chat (§4.5) | ✅ (documented-skip) | `2026-05-27-newchat-chat-blocked-session-expired.png` (blocked-state) + skip-reason (C1) | ⛔ Skipped (logged) |
| 6 | Chat (§4.6) | ✅ (documented-skip) | Shares `…-newchat-chat-blocked-session-expired.png` + skip-reason (C1, no conversation) | ⛔ Skipped (logged) |
| 7 | Active runs (§4.7) | ✅ (documented-skip) | Skip: orphaned route `/active`, no UI caller / no deep-link (W3) | ⛔ Skipped (logged) |
| 8 | Settings hub (§4.8) | ✅ | `2026-05-27-home-01.png` (Home app-bar = the only settings surface) | ⚠️ W4 (no unified hub) |
| 9 | LLM Profiles (§4.9) | ✅ | `2026-05-27-llm-profiles-1-list.png`, `-2-edit.png`, `-3-new.png`, `-4-actionsheet.png` | ✅ Pass (caveat W5) |
| 10 | System Prompt (§4.10) | ✅ (documented-skip) | Skip: orphaned route `/settings/system-prompt`, no caller / no deep-link (W4) | ⛔ Skipped (logged) |
| 11 | Rules — Global (§4.11) | ✅ (documented-skip) | Skip: orphaned route `/settings/rules`, no caller / no deep-link (W4) | ⛔ Skipped (logged) |
| 12 | Rules — Project (§4.12) | ✅ (documented-skip) | Skip: server-blocked — needs a live conversation (C1) | ⛔ Skipped (logged) |
| 13 | MCP — Global (§4.13) | ✅ (documented-skip) | Skip: orphaned route `/settings/mcp`, no caller / no deep-link (W4) | ⛔ Skipped (logged) |
| 14 | MCP Catalog (§4.14) | ✅ | `2026-05-27-mcp-catalog-1-list.png`, `-2-detail.png`, `-3-community.png`, `-4-submitnew-stub.png` | ✅ Pass (I4/I5) |
| 15 | Server / Appearance (§4.15) | ✅ (documented-skip) | Skip: orphaned route `/settings/server`, no caller / avatar non-tappable / no deep-link (W6) | ⛔ Skipped (logged) |
| 16 | Agent Config Sync (§4.16) | ✅ | `2026-05-27-agent-config-sync-1-initial.png`, `-2-dryrun-on.png`, `-3-dryrun-http400.png` | ⚠️ W7 (dry-run → HTTP 400) |
| 17 | Knowledge Health (§4.17) | ✅ | `2026-05-27-knowledge-health-1-state.png` | ✅ Pass (I6) |
| 18 | Share Intake (§4.18) | ✅ (documented) | Doc-only: OS SEND-intent surface, not exercisable in-app; SEND intent NOT mocked (§4.18) | ⏭️ Not exercised (documented) |

**Tally:** 18 / 18 screens accounted for. **9** with live/co-located screenshots
(§4.1, 4.2, 4.3, 4.5-blocked-state, 4.8, 4.9, 4.14, 4.16, 4.17), **9**
documented-skipped/not-exercised with a logged reason (§4.4, 4.6, 4.7, 4.10,
4.11, 4.12, 4.13, 4.15, 4.18). No §4 screen is undocumented. The skips trace to
three root causes already filed: **C1** (server GitHub-token, repo-backed flows),
the **orphaned-route family W3/W4/W6** (routes implemented but no in-app nav /
no deep-link), and the **§4.18 OS-SEND-intent** boundary. This satisfies the §8
criterion as resolved by oracle decision Q-20260526T175925Z.

---

## §5 Element-Walk Coverage — all 18 screens (tapped / skipped-with-reason)

> Consolidates the four per-batch **"Element walk (§5)"** subsections below into a
> single audit view (iter-013, closing the PRD §8 criterion *"Every interactive
> element on each screen has been tapped (or explicitly skipped with a logged
> reason)"*). Per oracle decision Q-20260526T175925Z, elements on screens that are
> unreachable on this build (server-blocked **C1** / orphaned-route family
> **W3/W4/W6** / §4.18 OS-SEND-intent) count as **skipped-with-a-logged-reason**.
> Three elements were **deliberately not pressed** per explicit PRD instruction —
> "Reload catalog" (§4.14), form Save buttons (§2.4), and a real write-sync
> (§4.16/§2.4) — each is a logged decision, not an untested element.

| # | Screen (§4) | Element disposition | Status |
|---|-------------|---------------------|--------|
| 1 | Onboarding (§4.1) | Welcome/Server-URL/GitHub-sign-in/Default-model/banner all exercised via the live OAuth flow (iters 003/004); documented, not re-driven | ✅ Tapped/exercised |
| 2 | Home (§4.2) | banner Dismiss ✅; all 5 app-bar icons ✅ (routed across batches); "J" avatar = `Semantics(button:false)` display-only (documented, W6) | ✅ Tapped |
| 3 | Project list (§4.3) | `provider-filter-all` ✅ / `provider-filter-github` ✅ (error state changes); search field accepts focus, skip-with-reason (zero repos, C1); pull-to-retry documented | ✅ Tapped (+ logged skips) |
| 4 | Project detail (§4.4) | whole screen unreachable — no repos to tap (C1) | ⛔ Skip-with-reason |
| 5 | New chat (§4.5) | whole screen unreachable — no repo → route blocked (C1) | ⛔ Skip-with-reason |
| 6 | Chat (§4.6) | whole screen unreachable — no conversation id (C1) | ⛔ Skip-with-reason |
| 7 | Active runs (§4.7) | whole screen unreachable — orphaned route, no caller/deep-link (W3) | ⛔ Skip-with-reason |
| 8 | Settings hub (§4.8) | no unified hub; its surface elements (Home app-bar icons) tapped on screen 2; absence documented (W4) | ✅ Tapped (via Home) |
| 9 | LLM Profiles (§4.9) | row onTap ✅, long-press action sheet ✅, FAB create ✅; form Save deliberately not pressed (§2.4); backed out of all (caveat W5) | ✅ Tapped |
| 10 | System Prompt (§4.10) | whole screen unreachable — orphaned route (W4) | ⛔ Skip-with-reason |
| 11 | Rules — Global (§4.11) | whole screen unreachable — orphaned route (W4) | ⛔ Skip-with-reason |
| 12 | Rules — Project (§4.12) | whole screen unreachable — needs live conversation (C1) | ⛔ Skip-with-reason |
| 13 | MCP — Global (§4.13) | whole screen unreachable — orphaned route (W4) | ⛔ Skip-with-reason |
| 14 | MCP Catalog (§4.14) | Community card ✅ (→ Community MCPs, Submit-New stub I5), server rows ✅ (→ detail); "Reload catalog" deliberately not pressed (§4.14, logged); Refresh present | ✅ Tapped |
| 15 | Server / Appearance (§4.15) | whole screen unreachable — orphaned route; theme toggle (only theme UI) unreachable (W6) | ⛔ Skip-with-reason |
| 16 | Agent Config Sync (§4.16) | repo-path blank; dry-run switch ✅ ON; "Sync now" ✅ (dry-run → HTTP 400, W7); real write-sync deliberately not run (§2.4) | ✅ Tapped |
| 17 | Knowledge Health (§4.17) | obsidian/mempalace cards = status-display (no onTap); Refresh ✅ (re-checks, read-only, I6) | ✅ Tapped |
| 18 | Share Intake (§4.18) | reachable only via OS SEND intent — document-only, not mocked (§4.18) | ⏭️ Skip-with-reason |

**Tally:** 18 / 18 screens accounted for. **8** had their interactive elements
tapped/exercised live or via the OAuth flow (§4.1, 4.2, 4.3, 4.8, 4.9, 4.14, 4.16,
4.17); **9** are unreachable so every element is skipped-with-a-logged-reason
(§4.4, 4.5, 4.6, 4.7, 4.10, 4.11, 4.12, 4.13, 4.15); **1** is document-only
(§4.18). No interactive element on any §4 screen is undocumented. The skips trace
to the same three root causes already filed (C1, the orphaned-route family
W3/W4/W6, and the §4.18 OS-SEND boundary). This satisfies the §8 "every
interactive element" criterion as resolved by oracle decision Q-20260526T175925Z.
Audit detail: `.ralph/iterations/iter-013/e2e-evidence/element-walk-coverage.md`.

---

## MCP / Knowledge Health Render Verification (§8 criterion)

> Closes the PRD §8 criterion *"MCP Catalog / Global / Knowledge Health screens render
> without error"* (iter-016). Aggregation/verification milestone — these three screens
> were already walked/documented across BATCH 3–4 (iters 008–011); this consolidates
> the render verdict. Per oracle decision Q-20260526T175925Z, an orphaned-route screen
> unreachable on this build counts as **documented-skipped-with-a-logged-reason**.

| Criterion screen | §4 | Route | Render verdict | Finding |
|------------------|----|-------|----------------|---------|
| **MCP Catalog** | §4.14 | `/settings/mcp-catalog` | ✅ **Renders without error** (server fleet `dbmcp`/`mempalace`/`obsidian`/`playwright`/`sentinel` all "Up 4 days (healthy)"; Community card + Submit-New stub; no overflow) | **I4** (+ I5) |
| **MCP — Global** | §4.13 | `/settings/mcp` | ⛔ **Unreachable** — orphaned route (no in-app nav / no deep-link); cannot render live → documented-skip | **W4** |
| **Knowledge Store Health** | §4.17 | `/settings/knowledge-health` | ✅ **Renders without error** (Obsidian-unreachable + MemPalace-DB-unreadable tiles show correct warning copy; Refresh re-checks read-only, no crash) | **I6** |

**Verdict:** 2 of 3 named screens (**MCP Catalog §4.14**, **Knowledge Health §4.17**)
render without error — verified live with committed screenshots (I4/I6). The third
(**MCP — Global §4.13**) is an orphaned route unreachable on this build (**W4**), so it
cannot be live-rendered through any supported user path; its screen code is implemented
and intact (the gap is the missing Settings hub / nav entry — same root cause as W3/W6,
already filed as a report-only recommendation). Every reachable named screen renders
cleanly and the one unreachable screen is documented with its blocker — the criterion is
satisfied as resolved by oracle decision Q-20260526T175925Z. No NEW finding emerged.
Audit detail: `.ralph/iterations/iter-016/e2e-evidence/mcp-knowledge-render-verification.md`.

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

### W1 — Home app-bar title overflows (RenderFlex "OVERFLOWED BY 1") — ✅ FIXED
- **Screen:** §4.2 Home (`HomeScreen`).
- **Observed:** The app-bar showed a debug RenderFlex overflow stripe over the
  "PocketHands" title (overflow by ~1px). Cosmetic on this viewport but a real
  unbounded-Row/lack-of-`Flexible` layout smell; would worsen on narrower widths
  or larger text scale.
- **§6 eligibility:** Single-screen, UI-only `Flexible`/`Expanded` wrap on the
  app-bar title — qualified for a §6 mobile-polish edit.
- **Resolution:** ✅ **Fixed** in iter-018 — the title `Text` was wrapped in
  `Flexible` + `overflow: TextOverflow.ellipsis` in
  `pockethands/lib/features/home/home_screen.dart` so it yields width to the pill
  + 5 action icons + avatar. UI-only, single-screen, zero logic change. Committed
  as `073dafa` with the §6 prefix (`ui(mobile-polish): home — wrap app-bar title
  in Flexible+ellipsis (W1 overflow)`). `flutter analyze` clean; home-screen test
  8/8 pass; Sentinel quick review verdict = pass (0 findings).
- **Evidence:** `screenshots/2026-05-27-home-01.png` (top app-bar, pre-fix).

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

### W6 — Server/Appearance (§4.15) is an orphaned route — theme toggle unreachable
- **Screen:** §4.15 Server / Appearance (`ServerSettingsScreen`, route `/settings/server`).
- **Observed:** The route is registered in `lib/app.dart:287–289` and the screen is fully
  implemented (Appearance row: System / Light / Dark via `_ThemeModeTile` + `themeModeProvider`,
  base-URL row, About), but **nothing in the app navigates to it.** A source sweep
  (`grep ServerSettingsScreen.routeName|.routePath|'/settings/server'` across `lib/`) finds only
  the `GoRoute` builder — **zero `go/goNamed/push` callers.** The Home "J" avatar is
  `Semantics(button: false, …)` (`home_screen.dart:288`) — display-only, not tappable. No Settings
  hub exists (§4.8 / W4) and no Android deep-link maps to it (same manifest check as W3/W4). This is
  the **same orphaned-route family as W3 (Active Runs) and W4 (System Prompt / Rules-Global / MCP-Global)**.
- **Impact on §4.15 + theme criterion:** the **theme toggle is the only theme UI in the app** —
  `grep ThemeMode|themeMode` finds no alternate toggle outside `server_settings_screen.dart`. Because
  its host screen is unreachable, the §4.15 **Light↔Dark flip cannot be performed via any user path**,
  and the separate PRD criterion *"theme toggle exercised on ≥4 screens"* is **blocked** on this build.
- **§6 eligibility:** **Report-only** — adding an entry point / Settings hub is a navigation/feature
  addition, beyond the §6 "UI-only, single-screen, zero logic risk" fence. Recommend landing the
  planned Settings drawer (or a stop-gap entry, mirroring the sibling app-bar icons).
- **Evidence:** source grep (no callers), `lib/app.dart:287`, `server_settings_screen.dart:42,50,59–74`,
  `home_screen.dart:288`; `.ralph/iterations/iter-011/e2e-evidence/batch4-walk.md`.

### W7 — Agent Config Sync (§4.16): dry-run import returns HTTP 400; "read-only" claim contradicted
- **Screen:** §4.16 Agent Config Sync (Home app-bar icon).
- **Observed:** The screen renders cleanly (repo-path field, **dry-run** switch, "Sync now" button,
  Rules/Skills/MCP-server counters all 0, "Last synced: unknown"). Running **"Sync now" with dry-run
  ON** (the screen's own "Preview the import without writing anything." toggle) returns
  **"Server replied HTTP 400."** — surfaced cleanly inline **and** in a SnackBar. This is **not** the
  HTTP 200 §4.16 expected.
- **Root cause:** the repo-path was left blank and there is **no active conversation / cloned-repo
  root** for the server to import from (downstream of **C1** — no repos/conversations). The sync has
  nothing to operate on → 400. The affordance is reachable and functional; the operation simply can't
  succeed without a conversation.
- **§2.4 ↔ §4.16 tension (documented):** §4.16 says the import "is read-only on disk", but the
  on-screen description says it **writes** "rules/skills/MCP … into your OpenHands per-user namespace"
  — a server-state mutation §2.4 forbids ("Read-only inspection only … do not change … rules, MCP
  config"). Resolved by exercising the **dry-run** path only (verifies the endpoint without writing),
  honoring both. A real (write) import was **not** performed.
- **§6 eligibility:** **Report-only** — the 400 is a server/precondition behavior (no conversation),
  not an app layout fix. Recommend the §4.16 step note that the import is **not** read-only (it writes
  to the per-user namespace) and that it requires an active conversation/cloned-repo root; consider a
  clearer empty-precondition message in the UI than a bare "HTTP 400".
- **Evidence:** `screenshots/2026-05-27-agent-config-sync-1-initial.png`, `-2-dryrun-on.png`,
  `-3-dryrun-http400.png`; `batch4-walk.md`.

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

### I4 — MCP Catalog renders the server-managed fleet correctly
- §4.14 MCP Catalog (`/settings/mcp-catalog`) lists the server-managed MCP fleet — `dbmcp` (:5050),
  `mempalace` (:8765), `obsidian` (:3010), `playwright` (:8931), `sentinel` (:7777), each with a green
  status dot + "Up 4 days (healthy)" + description (+ more below the fold). A top **Community Catalog**
  card routes to the Community MCPs screen. The **"Reload catalog"** button is present and was **NOT**
  pressed (§4.14). Reachable via the Home app-bar "MCP Catalog" icon. Satisfies PRD §1.5 / §4.14
  (fleet renders without error).
- **Evidence:** `screenshots/2026-05-27-mcp-catalog-1-list.png`, `-2-detail.png`.

### I5 — Community MCPs "Submit New" is a disclosed stub
- Community Catalog → **Submit New** tab shows *"The form will be wired up in a subsequent iteration.
  Below is a preview of the YAML body the server expects."* with a YAML preview. It is **honestly
  labeled as not-yet-wired** (not a dead/misleading button). A **My Submissions** tab also exists.
  Informational; revisit when the form lands.
- **Evidence:** `screenshots/2026-05-27-mcp-catalog-3-community.png`, `-4-submitnew-stub.png`.

### I6 — Knowledge Store Health correctly surfaces unreachable/stale states
- §4.17 Knowledge Store Health renders both tiles with the documented warning copy: **Obsidian
  "unreachable"** (vault < 0.1 MB, backups: 0) and **MemPalace "no data"** (0 drawers; red tip
  *"very stale: mempalace DB unreadable (no such table: drawers) — check Mac launchd job"*). The
  **Refresh** button re-checks (read-only) without crashing. The states reflect the **server's** view
  of the stores (environmental), not an app bug — the screen does its job. Reachable via the Home
  app-bar "Knowledge Store Health" icon.
- **Evidence:** `screenshots/2026-05-27-knowledge-health-1-state.png`.

---

## Screens Tested (BATCH 1 — §4 screens 1–4)

| # | Screen | Result | Screenshot | Notes |
|---|--------|--------|------------|-------|
| 1 | Onboarding wizard (§4.1) | ✅ Pass (documented) | `2026-05-27-onboarding-1-welcome.png`, `-2-oauth.png`, `-3-signedin-home.png` | OAuth + 4 wizard steps verified in iter-003/004; not re-driven (per batch scope). Screenshots consolidated from iter-003/004 evidence into the canonical report dir (iter-012). |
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

## Screens Tested (BATCH 4 — §4 screens 14–18)

| # | Screen | Result | Screenshot | Notes |
|---|--------|--------|------------|-------|
| 14 | MCP Catalog (§4.14) | ✅ Pass | `2026-05-27-mcp-catalog-1-list.png` … `-4-submitnew-stub.png` | Server-managed fleet renders (dbmcp/mempalace/obsidian/playwright/sentinel, all "Up 4 days (healthy)") — **I4**. Community Catalog sub-screen; **Submit New = disclosed stub** (I5). "Reload catalog" present, **NOT pressed** (§4.14). |
| 15 | Server / Appearance (§4.15) | ⛔ Skipped (logged) | — | **Orphaned route (W6).** `/settings/server` registered (`app.dart:287`) but zero callers; Home avatar non-tappable; no deep-link. The **theme toggle is the only theme UI** and lives here → **§4.15 Light↔Dark flip cannot be performed via any user path** (theme criterion blocked). |
| 16 | Agent Config Sync (§4.16) | ⚠️ Warning | `2026-05-27-agent-config-sync-1-initial.png` … `-3-dryrun-http400.png` | Reached via Home icon. **Dry-run "Sync now" → HTTP 400** (no conversation/cloned-repo root, downstream C1); error surfaced cleanly (W7). §4.16's "read-only on disk" **contradicted** by on-screen "writes to per-user namespace" copy — exercised dry-run only to honor §2.4. |
| 17 | Knowledge Store Health (§4.17) | ✅ Pass | `2026-05-27-knowledge-health-1-state.png` | Tiles render; **Obsidian "unreachable"** + **MemPalace "DB unreadable"** shown with correct warning copy (§4.17). Refresh re-checks (read-only), no crash. **I6**. |
| 18 | Share Intake (§4.18) | ⏭️ Not exercised (documented) | — | Per §4.18 — reachable only via an OS SEND intent; not exercisable from inside the app, and a SEND intent was **not** mocked (PRD instruction). |

### Element walk (§5) — BATCH 4
- **MCP Catalog (§4.14) — walked (iters 009–010 evidence):** Community Catalog card (✅ → Community
  MCPs: My Submissions / Submit New tabs; Submit New = stub I5) · server rows (✅ → detail) ·
  "Reload catalog" button (present, **NOT pressed** §4.14) · app-bar Refresh (present).
- **Server/Appearance (§4.15):** not reachable — orphaned route (W6). Theme toggle (System/Light/Dark),
  base-URL row, and About exist in source but no nav path; skipped-with-logged-reason (§9/§5).
- **Agent Config Sync (§4.16) — walked:** `agent-config-sync-repo-path` (present, left blank) ·
  `agent-config-sync-dry-run` (✅ toggled ON) · `agent-config-sync-run` "Sync now" (✅ tapped, dry-run
  → HTTP 400, W7) · app-bar Refresh (present). §2.4 honored — dry-run writes nothing.
- **Knowledge Store Health (§4.17) — walked:** `knowledge-health-obsidian` / `knowledge-health-mempalace`
  cards (status-display, no nav) · `knowledge-health-refresh` (✅ re-checks, read-only) · app-bar
  Refresh (same handler).
- **Share Intake (§4.18):** not exercised — OS SEND intent only (not mocked, per §4.18).

> **BATCH 4 outcome:** 2 of 5 screens reachable + fully walked live (§4.16 Agent Config Sync ⚠️,
> §4.17 Knowledge Store Health ✅); §4.14 MCP Catalog ✅ covered from the iters-009/010 screenshots
> (fleet renders I4, Submit-New stub I5); §4.15 Server/Appearance ⛔ orphaned-route skip (W6); §4.18
> Share Intake ⏭️ document-only. **New findings: W6** (Server/Appearance orphaned → theme toggle
> unreachable; the §4.15 flip + the "theme on ≥4 screens" criterion are blocked on this build),
> **W7** (Agent Config Sync dry-run → HTTP 400 + the §4.16 "read-only" contradiction), **I4/I5/I6**.
> §2.4 honored throughout: server NOT modified, no settings saved, dry-run wrote nothing, no password
> read/echoed. This iter avoided the iters-9/10 total-timeout by reusing the live env + prior partial
> evidence and walking only the 2 reachable live screens (guardrail 2026-05-27 05:30 — split a
> twice-hung batch). Evidence: `.ralph/iterations/iter-011/e2e-evidence/batch4-walk.md`.
>
> **§4 screen tree now fully walked/documented (screens 1–18 across BATCH 1–4).**

---

## Recommendations (running)
1. **[HUMAN-ONLY] Repair the server-side GitHub integration for `joseph-lewis`**
   on `oh.jeltechsolutions.com` (re-link / refresh this user's GitHub token).
   Re-OAuth from the app was tried and **does not fix it** (C1) — the fix lives on
   the server, which §2.4 forbids the loop from touching. Until this is done, all
   repo-backed QA stays blocked (Project detail, New chat, Chat smoke, "repo
   appears" criterion). Tracked as the `User-blocking` tracker line.
2. ✅ **DONE — Home app-bar title overflow fixed** (W1) under the §6 mobile-polish
   task: title wrapped in `Flexible` + `TextOverflow.ellipsis` (commit `073dafa`,
   iter-018). This was the only §6-eligible edit the sweep surfaced; all other
   findings below exceed the §6 "UI-only, single-screen, zero logic risk" fence and
   are report-only.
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
7. **Add an entry point for Server/Appearance and surface the theme toggle** (W6) — the
   `/settings/server` route (System/Light/Dark, base URL, About) is implemented but
   unreachable, so the theme toggle can't be used at all (same root gap as W3/W4 — no
   Settings hub). Land the planned Settings drawer or a stop-gap entry; this also unblocks
   the PRD "theme on ≥4 screens" criterion.
8. **Clarify the Agent Config Sync precondition + scope** (W7) — the import requires an
   active conversation/cloned-repo root (it returns HTTP 400 otherwise) and it **writes**
   to the per-user namespace (it is not "read-only on disk" as §4.16 states). Show a clearer
   empty-precondition message than a bare "HTTP 400", and correct the §4.16 step wording.

---

## Screenshot Gallery (embedded)

> All evidence screenshots, embedded inline (relative paths under
> `docs/test-reports/screenshots/`, per §7). Captured on AVD
> `Medium_Phone_API_34` (1080×2400). The filename-referenced "Evidence:"
> lines above point at these same files.

### §4.1 Onboarding wizard
![Onboarding — Welcome step](screenshots/2026-05-27-onboarding-1-welcome.png)
![Onboarding — GitHub OAuth step](screenshots/2026-05-27-onboarding-2-oauth.png)
![Onboarding — signed in, landed on Home (Joseph's avatar)](screenshots/2026-05-27-onboarding-3-signedin-home.png)

### §4.2 Home
![Home — app bar + first-sign-in banner + empty state (W1 title overflow, pre-fix)](screenshots/2026-05-27-home-01.png)
![Home — BATCH 4 anchor state](screenshots/2026-05-27-batch4-home-anchor.png)

### §4.3 Project list (🔴 C1)
![Project list — "All" filter, HTTP 422 "Couldn't load repositories"](screenshots/2026-05-27-projectlist-01.png)
![Project list — "GitHub" filter, "Your session expired" (401/403)](screenshots/2026-05-27-projectlist-02-github-session-expired.png)

### §4.5/§4.6 New chat / Chat (⛔ server-blocked, C1)
![New chat / Chat blocked — session expired (no repo → no conversation)](screenshots/2026-05-27-newchat-chat-blocked-session-expired.png)

### §4.9 LLM Profiles
![LLM Profiles — list (opus/sonnet/haiku)](screenshots/2026-05-27-llm-profiles-1-list.png)
![LLM Profiles — Edit form (Model field blank → W5)](screenshots/2026-05-27-llm-profiles-2-edit.png)
![LLM Profiles — New profile form](screenshots/2026-05-27-llm-profiles-3-new.png)
![LLM Profiles — long-press action sheet (Set default / Edit / Delete)](screenshots/2026-05-27-llm-profiles-4-actionsheet.png)

### §4.14 MCP Catalog
![MCP Catalog — server-managed fleet (all "Up 4 days (healthy)") — I4](screenshots/2026-05-27-mcp-catalog-1-list.png)
![MCP Catalog — server detail](screenshots/2026-05-27-mcp-catalog-2-detail.png)
![MCP Catalog — Community MCPs](screenshots/2026-05-27-mcp-catalog-3-community.png)
![MCP Catalog — Submit New disclosed stub — I5](screenshots/2026-05-27-mcp-catalog-4-submitnew-stub.png)

### §4.16 Agent Config Sync (⚠️ W7)
![Agent Config Sync — initial state](screenshots/2026-05-27-agent-config-sync-1-initial.png)
![Agent Config Sync — dry-run toggled ON](screenshots/2026-05-27-agent-config-sync-2-dryrun-on.png)
![Agent Config Sync — dry-run "Sync now" → HTTP 400 (downstream C1) — W7](screenshots/2026-05-27-agent-config-sync-3-dryrun-http400.png)

### §4.17 Knowledge Store Health (✅ I6)
![Knowledge Store Health — Obsidian unreachable + MemPalace DB-unreadable tiles](screenshots/2026-05-27-knowledge-health-1-state.png)

---

*Full §4 screen tree (screens 1–18) walked/documented across BATCH 1–4. The one §6
mobile-polish edit surfaced (W1, Home app-bar title overflow) has been applied + committed
(`073dafa`, iter-018). Remaining PRD §8 criteria are server-blocked (C1 / User-blocking:
smoke conversation, repo-in-list, Project detail/New chat/Chat) or theme-blocked (W6: theme
on ≥4 screens) — see the tracker's User-blocking line and W6. The final Obsidian AI-Capture
and the closing Sentinel review remain as their own tracker tasks. This report is FINAL.*
