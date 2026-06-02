---
date: 2026-06-02
topic: GoCode Home UX overhaul — navigation regression sweep
prd: GOCODE_HOME_UX
ralph_iter: iter-012
tags: [test-report, regression, navigation, flutter, gocode]
---

# Navigation Regression Sweep — GoCode Home UX Overhaul

**Task (tracker):** _No regression in the existing navigation (ChatScreen, ProjectDetail, Settings, onboarding)._

The home-screen overhaul (iters 001–011) added a `NavigationBar` to `HomeScreen`
and rewired the top-bar Projects/Settings affordances plus the new search bar.
The risk is that the four primary navigation destinations the home screen pushes
to — **ChatScreen**, **ProjectDetailScreen**, **Settings**, and **onboarding** —
still resolve and render. This sweep confirms they do.

## Gates run

| Gate | Command | Result |
|---|---|---|
| Static analysis | `flutter analyze` (whole `pockethands` package) | **No issues found** (ran in 2.1s) |
| Nav test set A | `flutter test --timeout=60s chat_screen_test project_detail_screen_test ralph_routes_test onboarding_completion_test home_screen_test` | **91/91 passed** |
| Nav test set B | `flutter test --timeout=60s settings_hub_screen_test github_signin_step_test default_model_step_test new_chat_screen_test` | **42/42 passed** |

Total: **133 tests green**, 0 failures, 0 skips in the navigation surface.

## Coverage map

- **ChatScreen** — `chat_screen_test.dart` (status-pill integration, event-controller
  polling) + `new_chat_screen_test.dart` (new-conversation flow, stream/error surfacing).
- **ProjectDetail** — `project_detail_screen_test.dart` (screen render, delete-chat
  dialog cancel path).
- **Ralph routes** — `ralph_routes_test.dart` (`/ralph/archives`, `/ralph-stream`
  real-navigation pushes via `goRouterProvider`).
- **Home navigation** — `home_screen_test.dart` (NavigationBar present with
  Home/Projects/Ralph/Settings tabs; signed-out redirect `/` → `/onboarding`;
  AppBar no-overflow at 360/412/768dp; greeting + Ralph-strip helpers).
- **Settings** — `settings_hub/settings_hub_screen_test.dart` (Settings hub render +
  tile navigation).
- **Onboarding** — `onboarding_completion_test.dart` + `steps/github_signin_step_test.dart`
  + `steps/default_model_step_test.dart` (completion flow and individual steps).

## Verdict

No regression detected. The new bottom-nav + search-bar wiring on `HomeScreen`
does not break navigation to ChatScreen, ProjectDetail, Settings, or onboarding.
The signed-out `/` → `/onboarding` redirect still fires, and all Ralph route
registrations resolve.

## Scope note

Per the Ralph loop hazard rule (never walk the full ~120-file `test/` tree inside
a 30-min iter), this sweep is scoped to the navigation-relevant test files rather
than the entire suite. The PRD's broader green-suite acceptance was satisfied in
iter-011 (PRD §8).
