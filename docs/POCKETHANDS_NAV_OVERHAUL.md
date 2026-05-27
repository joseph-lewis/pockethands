# PocketHands — Navigation & Settings Hub Overhaul

> **Status:** Draft for Ralph
> **Created:** 2026-05-27
> **Author:** Joseph (drafted by Claude after E2E QA + Knowledge-Health emulator audit)
> **Estimated iters:** 28–38
> **Track:** Polish / UX

---

## 1. Why this PRD exists

After the 2026-05-27 emulator pass we have **confirmed** evidence that PocketHands has a systemic navigation problem, not just a one-screen oversight. Concretely:

1. **Knowledge Store Health has no back button on the emulator** (verified by screenshot today). Looking at the AppBar code it does NOT pass `automaticallyImplyLeading: false` — so the back button SHOULD appear. It doesn't, because the entry point (`home_screen.dart:190`) uses `context.goNamed(KnowledgeHealthScreen.routeName)` which replaces the route stack rather than pushing onto it. `canPop()` is false → no back arrow.
2. **Many settings screens are reached via `goNamed` not `pushNamed`** — `git grep` shows `goNamed(` is used as the dominant navigation primitive across the home screen icons (Knowledge Health, MCP Catalog, Agent Sync, LLM Profiles…). All of these blow away the back-stack. None of them get a back button. Same root cause, repeated ~10 times.
3. **Three screens have no AppBar at all** — `mcp_community/screens/my_submissions_screen.dart`, `mcp_community/screens/submit_new_screen.dart`, `onboarding/onboarding_screen.dart`. Two of those are sub-pushes from the community screen so they need an AppBar with a back button or they trap the user.
4. **Orphaned routes from QA report W3/W4/W6** — `notification_history_screen`, `oauth_logs_screen`, `secret_metadata_screen` are wired into the router but have NO caller. They were added by Ralph in previous iters but the entry-point chrome (a button somewhere) was never added.
5. **No Settings hub** — the AppBar action-icon row has grown to ~6–7 icons (Online pill, P-projects, folder, filter, refresh, shield, archive, avatar). It's running out of room on narrow widths. There's no logical home for `notification_history`, `oauth_logs`, `secret_metadata`, `dbmcp_projects`, `linked_providers` etc. Each new feature has been appended ad-hoc.
6. **No bottom-nav** — the app's mental model is "Home → tap an icon → screen replaces home → press OS-back to return". This works on Android (system back swipe) but breaks on iOS (no system back), and looks unprofessional on Android too because the AppBar is empty where users expect a back arrow.

This PRD fixes ALL of the above in one coherent pass.

---

## 2. Scope fences (Ralph: read carefully)

### In scope
- **All Flutter UI code** under `pockethands/lib/features/**` related to navigation, AppBars, route entry points, the home screen action-icon row, and the introduction of a Settings hub.
- **Route configuration** in `pockethands/lib/app.dart` — adjusting the `GoRouter` config (parent-child routes, ShellRoute if helpful) so push semantics work end-to-end.
- **Widget tests** for every screen where navigation is touched. ≥80% line coverage on the new `SettingsHubScreen`. Use `flutter test` not the Marionette MCP.
- **Golden tests** for the SettingsHubScreen (light + dark, narrow + wide) using `golden_toolkit`.
- **Updates to the orphaned-route findings W3/W4/W6** so they have real entry points from the Settings hub (or are explicitly removed if we decide they shouldn't ship in v1).

### Out of scope (DO NOT TOUCH)
- ❌ **No server-side changes.** Zero edits to `openhands/`, `.pockethands-patches/`, or anything that runs in Docker. (Same fence as KNOWLEDGE_HEALTH_FIX §2.4 — if you find a server-side bug while doing this, file it as a FOLLOW-UP, do not fix it.)
- ❌ **No data-model changes.** Don't touch any of the `*_service.dart` or `*_provider.dart` or DTO files unless adding a navigation hook (e.g. a router refresh). If you find yourself editing parsing logic, you're out of scope.
- ❌ **No new screens unrelated to nav.** The PRD adds exactly ONE new screen: `SettingsHubScreen`. Do not invent additional features.
- ❌ **No theming changes** beyond what's needed for the Settings hub list (use existing `Theme.of(context).colorScheme.*`, do not introduce new colors).
- ❌ **No Riverpod refactors.** Use existing providers as-is.
- ❌ **No package bumps in pubspec.yaml** unless `golden_toolkit` is already present (check first). If it's not, add ONLY that and nothing else.

### META-FENCE check (per loop_body.md mandate)
If during execution Ralph believes a scope fence here is wrong and prevents legitimate progress, follow the meta-fence-check protocol in `loop_body.md`: write the proposed widening to `.ralph/pending_question.md` with status `user_blocking`, halt the loop, and wait for the oracle.

---

## 3. Acceptance criteria (numbered — Ralph must check off each)

Every one of these must be demonstrably true before this PRD can be marked `[x]` complete.

**Nav fundamentals**
- AC-1. Every screen reachable via a tap from another screen displays a back arrow in its AppBar's leading slot, and tapping it returns to the previous screen (NOT to Home).
- AC-2. The "previous screen" semantic is correct: from Home → Settings hub → Knowledge Health → press back → returns to Settings hub (not Home). Press back again → returns to Home.
- AC-3. The AppBar back arrow is the platform-correct icon: chevron on iOS (`Icons.arrow_back_ios_new`), arrow on Android (`Icons.arrow_back`). Use `BackButtonIcon()` or platform check — do NOT hard-code one.
- AC-4. The OS back gesture (Android predictive back, iOS edge swipe) does the same thing as the AppBar arrow on every screen — no special handlers, no double-pops, no traps.

**Settings hub**
- AC-5. A new screen `SettingsHubScreen` exists at route `/settings` and is accessible from the Home AppBar via a single gear icon.
- AC-6. The Home AppBar action-icon row is reduced from ~7 icons to a maximum of 4: (1) Online status pill, (2) Projects, (3) New conversation, (4) Settings gear, (5) Avatar. All other settings-related entry points move INTO the Settings hub.
- AC-7. The Settings hub is a grouped list with sections: **Profile & Account** (linked providers, avatar), **AI & Agents** (LLM profiles, system prompt, rules global, rules project, MCP global, MCP catalog), **Knowledge** (Knowledge Health, Obsidian-sync if applicable), **Diagnostics** (notification history, OAuth logs, secret metadata, server settings), **About** (build info, support link).
- AC-8. Tapping any row in Settings hub PUSHES the target screen (not goes), so the target has a working back arrow.
- AC-9. The Settings hub renders correctly on narrow (360dp), normal (412dp), and wide (768dp) widths. Golden tests cover all three.

**Specific screen fixes**
- AC-10. `KnowledgeHealthScreen` is reached from Settings hub → Knowledge section → tap. Back arrow appears. Back arrow returns to Settings hub.
- AC-11. `mcp_community/my_submissions_screen.dart` and `submit_new_screen.dart` have AppBars with back buttons.
- AC-12. `onboarding_screen.dart` is exempted (this is the auth landing — no back). Document the exemption in code comment.
- AC-13. The orphaned routes from QA report W3/W4/W6 (`notification_history_screen`, `oauth_logs_screen`, `secret_metadata_screen`) have entry points from Settings hub → Diagnostics section. If any of these screens are missing critical functionality (probe them — they may be skeletons), file a FOLLOW-UP in `docs/follow_ups.md` rather than expanding scope.

**Code quality**
- AC-14. Every screen file touched has a corresponding widget test that asserts (a) an AppBar exists, (b) it has a back button when reachable via push, (c) tapping the back button calls `Navigator.maybePop()`. Tests pass under `flutter test`.
- AC-15. `flutter analyze` returns zero warnings or errors on touched files. No new `// ignore_for_file:` directives.
- AC-16. Bundle-size delta from this PRD is < 1 MB (measure with `flutter build apk --analyze-size` before + after — record the diff in `docs/test-reports/`).

**Smoke tests on emulator (optional — Ralph: defer if no emulator session available)**
- AC-17. Take a fresh screenshot of every screen reached from Settings hub, save to `docs/test-reports/screenshots/2026-05-27-nav-overhaul/`. If no emulator session is available, mark this `[DEFERRED]` with reason and the build-time visual review is by-user post-deploy.

---

## 4. Tasks (Ralph: transcribe these verbatim into tracker.md)

### Phase 1 — Foundation
- T-NV-F1. Create `pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart` with empty scaffold + AppBar + route registration in `app.dart` at `/settings` with name `settingsHub`. (1 commit)
- T-NV-F2. Add a gear-icon button to `home_screen.dart` AppBar `actions` that `pushNamed('settingsHub')`. Remove ad-hoc settings icons (Knowledge Health, MCP Catalog, Agent Sync, anything that's not in the "max 4" list per AC-6). (1 commit)
- T-NV-F3. Widget test: `settings_hub_screen_test.dart` proves the screen renders, AppBar shows back button when pushed, back button pops. (1 commit)

### Phase 2 — Migration
- T-NV-M1. Audit every `context.goNamed` and `context.go(` call site under `lib/features/`. List them in `docs/test-reports/2026-05-27-nav-call-sites.md`. For each, decide: (a) keep `go` (legitimate replace-stack — only home, onboarding, sign-in), (b) change to `push`. (1 commit — the audit doc)
- T-NV-M2. Convert all "should-be-push" call sites identified in T-NV-M1 from `go` to `push`. One screen at a time, one commit per screen, run `flutter test` after each. (~6–10 commits)
- T-NV-M3. For each screen reached via push, verify the AppBar has correct `automaticallyImplyLeading: true` (default) and no override forces it off. Add a `BackButton()` to `leading:` where helpful for accessibility tooltips (e.g. semantic label). (1 commit per fix)

### Phase 3 — Settings hub content
- T-NV-H1. Populate `SettingsHubScreen` with the grouped ListView sections from AC-7. Each row uses a shared `_SettingsRow` widget with leading icon, title, optional subtitle, trailing chevron. Tapping pushes the target route by name. (1 commit)
- T-NV-H2. Add About section: build version (from `package_info_plus` if present; else hard-coded from `pubspec.yaml` version field — DO NOT add a new package just for this), tappable link to OpenHands docs. (1 commit)
- T-NV-H3. Make Settings hub responsive: 360dp single-column, 768dp two-column. Use `LayoutBuilder`. (1 commit)
- T-NV-H4. Golden test for SettingsHubScreen: light + dark × 360dp/412dp/768dp = 6 goldens. Use `golden_toolkit` if it's already a dependency; otherwise use Flutter's built-in `matchesGoldenFile` and check in PNGs to `test/goldens/settings_hub/`. (1 commit)

### Phase 4 — Specific screen fixes
- T-NV-S1. `mcp_community/my_submissions_screen.dart` — add `AppBar(title: ..., leading: BackButton())` if missing. Widget test for back navigation. (1 commit)
- T-NV-S2. `mcp_community/submit_new_screen.dart` — same as T-NV-S1. (1 commit)
- T-NV-S3. Probe the orphaned routes W3/W4/W6 (`notification_history_screen`, `oauth_logs_screen`, `secret_metadata_screen`):
  - Read each file. Confirm it compiles. Confirm it doesn't crash if pushed with a dummy provider state. If any of them are skeleton placeholders (less than ~100 lines of real code), append a FOLLOW-UP entry to `docs/follow_ups.md` documenting which is incomplete and what would need to be done. **Do not fix the skeleton in this PRD.** Just wire them into Settings hub → Diagnostics so they're reachable.
  - One commit per screen. (3 commits)
- T-NV-S4. `KnowledgeHealthScreen` — verify nothing else needs changing (the back-button will work automatically once it's reached via push from Settings hub). Add a widget test that asserts AppBar back-button exists when pushed. (1 commit)

### Phase 5 — Polish
- T-NV-P1. Run `flutter analyze` repo-wide. Zero new warnings on touched files. Fix any introduced. (1 commit if any fixes needed)
- T-NV-P2. Measure bundle-size delta with `flutter build apk --analyze-size` before/after. Record in `docs/test-reports/2026-05-27-nav-overhaul-size.md`. (1 commit — the report)
- T-NV-P3. Write a short user-facing release-notes entry in `docs/CHANGELOG.md` (create the file if it doesn't exist). Format: "## 2026-05-27 — Navigation overhaul" with bullets describing the new Settings hub + back-button fixes. (1 commit)

### Phase 6 — Smoke tests (deferrable)
- T-NV-T1. If `adb devices` shows an emulator AND a Flutter session can be started, build a debug APK, install, navigate to every Settings hub destination, capture screenshots into `docs/test-reports/screenshots/2026-05-27-nav-overhaul/`. (1 commit — the screenshots)
- T-NV-T2. If T-NV-T1 was deferred (no emulator), mark this PRD's final tracker entry with `[DEFERRED — needs human-side emulator session]` and a one-line rationale.

---

## 5. Files Ralph WILL touch (whitelist)

Allowed paths:
- `pockethands/lib/app.dart` (router config only — no other globals)
- `pockethands/lib/features/home/home_screen.dart` (AppBar actions only)
- `pockethands/lib/features/settings/**` (anywhere under settings — new files allowed)
- `pockethands/lib/features/onboarding/onboarding_screen.dart` (exempt-comment only)
- `pockethands/test/**` (new and modified widget tests, golden test setup)
- `pockethands/pubspec.yaml` (ONLY to add `golden_toolkit` IF not already present — check first)
- `docs/test-reports/2026-05-27-nav-*.md` (new artifacts)
- `docs/test-reports/screenshots/2026-05-27-nav-overhaul/` (new screenshots dir)
- `docs/follow_ups.md` (append-only — record skeleton-screens findings)
- `docs/CHANGELOG.md` (new file or append)

Anything outside this list is OUT OF SCOPE. If Ralph thinks something outside needs editing, invoke the meta-fence check.

---

## 6. Definition of done (Ralph reads this before declaring [x] complete)

This PRD is done when ALL of:
1. Every AC-N above is provably ✅ (cite the commit hash and how it was verified).
2. `flutter analyze` shows zero new warnings on touched files.
3. `flutter test` passes (all widget + golden tests green).
4. The Settings hub renders correctly per the responsive AC-9 (verified via golden tests at minimum; emulator smoke test if available).
5. There is no remaining `goNamed` call in the codebase that reaches a settings-style screen (use `git grep goNamed` to verify and document allowed exceptions in a `// nav: stack-replace intentional` code comment).
6. `docs/follow_ups.md` contains any orphaned-route work that was DEFERRED.
7. `.ralph/state.json` shows `status: completed`, `completed_tasks: N/N`.
8. Final commit message includes `[POCKETHANDS_NAV_OVERHAUL] done — N tasks across Phase 1–6`.

---

## 7. Notes for the oracle

If Ralph asks questions during this PRD, here's the standing guidance:

- **"Should I use a ShellRoute / StatefulShellRoute for bottom-nav?"** → No, not in this PRD. Bottom-nav is a separate UX decision for a future PRD. Keep the Settings hub a flat pushed screen.
- **"Some screens use Material 3, some use Material 2 — should I unify?"** → No, out of scope. Use whatever the screen already uses.
- **"`golden_toolkit` isn't in pubspec — should I add it?"** → Yes, AND ONLY THAT package. If you add anything else, that's out of scope.
- **"The orphaned screen W4 (oauth_logs) crashes on push because it expects a provider that isn't initialized."** → File the FOLLOW-UP per T-NV-S3, do NOT fix the provider in this PRD. Wire the route into Settings hub anyway so the user can see "this screen is in progress" — it's still better than orphaned.
- **"What about the unrelated finding F-1, F-2…?"** → All other findings are out of scope. This PRD is ONLY navigation.

---

## 8. Related artifacts

- E2E QA report 2026-05-27: `docs/test-reports/2026-05-27-pockethands-e2e-mac-report.md` (findings W3/W4/W6 documented orphaned routes)
- Knowledge Health emulator screenshot 2026-05-27 confirming missing back button: this rebuild was the impetus for the PRD
- Previous nav-related work: `home_screen.dart` AppBar actions row (grew organically; this PRD constraints it)
- `loop_body.md` meta-fence-check protocol (per AGENTS.md rule 6)

---

*Drafted 2026-05-27 by Claude after live emulator audit. Ready for Ralph queue.*
