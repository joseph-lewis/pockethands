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
| 🟡 Warning | 1 |
| 🔵 Info | 2 |

**Headline:** Home renders and OAuth identity (Joseph's avatar) is intact, but
the **Project list cannot load repositories** — the server-side GitHub session
has **expired**, so `/api/v1/git/repositories` returns **HTTP 422** (and the
GitHub-scoped query reports *"Sign-in required — Your session expired"*). This
blocks repo-dependent flows (Project detail, smoke conversation) until the
session is re-authenticated.

---

## 🔴 Critical

### C1 — Project list cannot load repositories (server GitHub session expired)
- **Screen:** §4.3 Project list (`Projects`).
- **Observed:** With the **All** filter, the screen shows *"Couldn't load
  repositories — Server replied with HTTP 422. Pull down to retry."* Tapping the
  **GitHub** filter chip re-queries and shows *"Sign-in required — Your session
  expired. We'll send you back to sign in."*
- **Root cause (inferred):** The per-user GitHub OAuth session/token held by the
  OpenHands server (the one established in iter-003) has expired; the git
  provider endpoints reject the request. Server root itself is healthy (HTTP 200).
- **Impact:** `joseph-lewis/OpenHandApp` does **NOT** appear in the project list
  (PRD §8 / §4.3 criterion unmet). **Project detail (§4.4) is unreachable** — no
  repos to tap. Downstream **smoke conversation (§2.3)** is also blocked.
- **Action:** Per §2.4 the OpenHands server is NOT modified. Per §9 the screen is
  documented and the sweep continues. **Re-auth is required** before repo-backed
  screens can be exercised — filed as a FOLLOW-UP tracker line. (Re-auth is
  expected to be autonomous: iter-003 showed instant OAuth via the saved Chrome
  Custom Tab session, no password.)
- **Evidence:** `screenshots/2026-05-27-projectlist-01.png` (422 / All filter),
  `screenshots/2026-05-27-projectlist-02-github-session-expired.png` (session expired / GitHub filter).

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
1. **Re-authenticate the GitHub session** (FOLLOW-UP filed) before continuing
   repo-backed QA (Project detail, New chat, Chat smoke, "repo appears" criterion).
2. **Fix the Home app-bar title overflow** (W1) under the §6 mobile-polish task.

---

*BATCH 2–4 findings will be appended below as later iterations walk §4 screens 5–18.*
