# PocketHands — E2E QA Sweep (Mac / Android Emulator) — 2026-05-27

> **Status:** IN PROGRESS (built incrementally per §7). This pass walks the
> §4 screen tree in batches (oracle Q-20260526T165239Z chunk). This file
> covers **BATCH 1 (§4 screens 1–4)**; batches 2–4 append below in later iters.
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
| 🟡 Warning | 2 |
| 🔵 Info | 2 |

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

---

*BATCH 2–4 findings will be appended below as later iterations walk §4 screens 5–18.*
