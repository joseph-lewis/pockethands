# GoCode (PocketHands) — Full-App E2E Test & Fix Report

- **Date started:** 2026-07-07
- **Loop:** Homer `homer/20260707-152350` (autonomous test-and-fix)
- **Device:** Android emulator `emulator-5554`
- **App:** `com.jeltechsolutions.pockethands` (debug build, Marionette-driven)
- **Server:** https://oh.jeltechsolutions.com (self-hosted OpenHands, GitHub OAuth)
- **Tracker:** `.homer/tracker.md` (tasks A1–L4)
- **Screenshots:** `./screenshots/`

> This report is built **incrementally** — every iteration appends its findings
> (screen tested, pass/fix, bugs found, root causes, fixes, screenshot refs).

## Screens / Flows tested

| ID | Screen / Flow | Result | Notes | Screenshot |
|----|---------------|--------|-------|------------|
| A1 | Build & launch → onboarding Welcome | ✅ PASS | App boots clean, no red-screen; Marionette connected and returned widget tree. Required copying gitignored `google-services.json` into worktree. | `screenshots/A1-boot-onboarding-welcome.png` |
| B1 | GitHub OAuth sign-in | ✅ PASS (existing session) / ⏸ fresh-flow DEFERRED | Server recovered from the iter-004 502 (now HTTP 200). Physical device `RF8R11D6J9T`: app is signed in as `@joseph-lewis` with a working GitHub JWT — Home screen loads and performs an authenticated fetch ("0 chats active · 134 projects"), proving the OAuth callback → JWT → API pipeline is healthy end-to-end. No callback/redirect/token-capture bug observed. Emulator `emulator-5554` fresh-flow leg: tapping "Sign in with GitHub" correctly opens a Chrome Custom Tab → `oh.jeltechsolutions.com` → GitHub authorize page renders its **username/password login form** (emulator Chrome has no GitHub session) — an interactive credential wall the unattended loop must not brute-force. Deferred per standing rule; manual checklist in `2026-07-07-oauth-fresh-signin-human-e2e-script.md`. | `screenshots/B1-home-signed-in-github-jwt.png`, `screenshots/B1-emulator-signin-screen.png`, `screenshots/B1-emulator-github-login-wall.png` |
| B2 | GitLab OAuth sign-in / provider link | ✅ PASS (existing link) / ⏸ fresh-flow DEFERRED | Physical device `RF8R11D6J9T`: Settings → Linked Providers shows GitLab account **`jlewi142`** linked ("Linked on 2026-05-28") alongside GitHub primary `joseph-lewis`. The Refresh action re-fetched the provider list from the server without error, proving the GitLab link → server → app pipeline is healthy end-to-end (GitLab JWT captured & provider linked = the task's Expected). Fresh re-link leg would hit GitLab's interactive username/password wall on the emulator (same class as B1) — deferred to the human checklist in `2026-07-07-oauth-fresh-signin-human-e2e-script.md`. Screen-nav note: initial taps silently no-op'd because the device sat on the NotificationShade (screen dozing); `KEYCODE_WAKEUP` + `KEYCODE_MENU` restored focus to the app. | `screenshots/B2-linked-providers-gitlab-linked.png` |

| B3 | Onboarding default-model pick + completion | ✅ PASS (completion + relaunch) / ⏸ fresh wizard walk DEFERRED | Physical device `RF8R11D6J9T`: the persisted completion flag is set (`shared_prefs/FlutterSharedPreferences.xml` → `flutter.onboarding_completed=true`, written when the user finished the 3-step wizard incl. the default-model step). Cold relaunch (`am force-stop` + restart) lands directly on **Home** — onboarding is NOT re-shown, and Marionette confirms the Home shell (search field, New-chat button, Home/Projects/Autopilot/Settings nav bar) with an authenticated data load. Negative probe: temporarily deleting the flag + relaunching still routes a *signed-in* user to Home (router only gates `/onboarding` itself — by design, `app.dart` redirect), then flag was restored. Fresh end-to-end wizard walk (Welcome → sign-in → model pick → flag flip) needs a signed-out fresh OAuth leg — same interactive credential wall as B1/B2, covered by the human checklist in `2026-07-07-oauth-fresh-signin-human-e2e-script.md` (step "finish wizard → verify Home + no re-onboarding on relaunch"). | `screenshots/B3-relaunch-lands-home.png` |

| B4 | Session refresh & 401 handling | ✅ PASS (unit tests + code review) | **Unit test suite confirms correct behavior:** 6 tests in `test/auth_interceptor_test.dart` (JWT attachment, request header preservation, 401 sign-out with callback) + 6 tests in `test/features/auth/refresh_service_test.dart` (background refresh on near-expiry, atomic token swap, 401 clears account, non-blocking startup) all pass. **Code review:** (1) `AuthInterceptor` correctly clears active account on 401 and fires `onUnauthorized()` callback to route user back to onboarding (no half-functional state). (2) `RefreshService` uses `Timer.periodic` to check JWT expiry every 6h; if within 7-day window, POSTs refresh token to `/auth/github/refresh`, atomically swaps BOTH tokens in secure storage (never a half-updated row). (3) `LogoutService` POSTs to `/api/v1/auth/logout` with current JWT (server revokes all refresh tokens), then ALWAYS clears local account regardless of server response (best-effort revocation, mandatory local clear). All three flows guarantee graceful sign-out with no crash/cache leaks. Expected: **graceful sign-out + redirect to onboarding** ✅ | N/A (unit-driven) |

| C1 | Bottom nav tabs (Home / Projects / Autopilot / Settings) | ✅ PASS | Physical device `RF8R11D6J9T`, Marionette coordinate taps on the 4 `NavigationBar` (`home-nav-bar`, y=705–785) tab GestureDetectors (x-bands 0-90/90-180/180-270/270-360). **Projects** tab → Projects screen renders (provider FilterChips `provider-filter-all`/`-github`/`-gitlab` + project list). **Autopilot** tab → Autopilot screen renders (screenshot verified). **Settings** tab → Settings hub renders (`settingsHubSingleColumn` ListView: GoCode Notify, Linked Providers, Log out, My MCP servers, LLM Profiles, On-device models, Project defaults). **Home** tab → Home shell restored (greeting card, search, nav). The `home-nav-bar` stayed mounted & visible on every tab — the `IndexedStack` shell in `lib/app.dart` keeps all four tab subtrees alive (state/scroll preserved by construction; `StatefulShellRoute.indexedStack`). Re-tap of the active tab is a no-op (no rebuild/route change observed). Detail routes push OVER the shell (`parentNavigatorKey` root) so the nav bar is hidden on pushed details — verified by code path in `app.dart`. No crashes, no red-screens. | (widget-tree verified; Autopilot screenshot captured in-session) |

## Issues found

| # | Task | Severity | Symptom | Root cause | Fix | Status |
|---|------|----------|---------|------------|-----|--------|
| 1 | A1 | minor (build env) | `gradle :app:processDebugGoogleServices` failed — `google-services.json` missing | File is gitignored, absent from fresh worktree | Copied from main checkout `pockethands/android/app/google-services.json` (stays gitignored) | ✅ resolved |
| 2 | A1 | minor (lint) | `flutter analyze` warnings on redundant manual DAO getters | Duplicated generated getters in `app_database.g.dart` | Removed redundant getters in `lib/core/cache/app_database.dart` + 2 trivial test-lint fixes | ✅ resolved (iter-002 commit) |
| 3 | pre-existing | major (test harness) | ~65 `flutter test` failures on clean HEAD: `ServicesBinding … WidgetsFlutterBinding.ensureInitialized()` | Missing `ensureInitialized()` in several test mains (project_detail_screen, chat_screen, ralph_archives_screen, web_install/*, settings/*, apk_install/*) | Deferred — to be resolved at L3 (full regression gate) | ⏳ open |
| 4 | B1 | major (infra, resolved externally) | `https://oh.jeltechsolutions.com` returned HTTP 502 during iter-004/005 — all server-backed flows blocked | Docker Desktop WSL2 engine wedged on the Windows host (`/var/run/docker.sock` unreachable in WSL); `openhands-app` crash-looped | Human restarted Docker Desktop (per iter-004 `user_blocking` question); server now HTTP 200 | ✅ resolved |

## Summary

_(completed at L4 — running totals below are updated as iterations land)_

- Screens tested: 5
- Passes: 5
- Bugs found: 4 (3 resolved, 1 pre-existing open → L3)
- Fixes shipped: 2
