# PocketHands — Navigation & UX Overhaul

> **Status:** Draft for Ralph
> **Created:** 2026-05-27
> **Revised:** 2026-05-27 (added §3.UX UI-polish phase and W1-overflow evidence; user-requested)
> **Author:** Joseph (drafted by Claude after E2E QA + emulator audit + user-supplied evidence screenshots)
> **Estimated iters:** 38–52
> **Track:** Polish / UX

---

## 1. Why this PRD exists

After the 2026-05-27 emulator pass and a second user-driven audit we have **photographic evidence** that PocketHands has multiple stacked navigation and UI problems, not a one-screen oversight. The user-visible bugs are bad enough that the app currently looks unfinished on a fresh install. Evidence:

### Evidence-A — Home AppBar visibly overflowing (NEW, 2026-05-27 16:40)

Screenshot at `docs/test-reports/screenshots/2026-05-27-nav-overhaul-evidence/2026-05-27-home-appbar-overflow.png` shows:

- The literal red Flutter debug stripe **"OVERFLOWED BY 1"** painted across the title.
- The "PocketHands" title rendered as `Pock[OVERFLOW]ands` — the action row has stolen all the width.
- 7 things competing for ~360dp of width: `[Online pill]` `PocketHands` `[refresh]` `[shield]` `[archive]` `[avatar]` — and that's WITHOUT the `[Projects]` and `[LLM Profiles]` icons that are also defined in `home_screen.dart:160-180` (presumably scrolled off-screen).
- **`home_screen.dart:144` literally has a code comment acknowledging this bug**: *"// Wrap the title so it yields width to the pill + actions on a tight app bar (RenderFlex 'OVERFLOWED BY 1' on the Medium_Phone_API_34 viewport — E2E QA finding W1). Flexible lets the Text shrink and ellipsize instead of overflowing."* — the Flexible+ellipsis fix made it not throw at runtime, but the overflow is STILL visually present because there are simply too many AppBar items.
- QA report W1 marked this "✅ FIXED" — that was wrong. The fix only suppressed the assert, not the visual.

### Evidence-B — Knowledge Store Health has no back button (2026-05-27 16:38)

Screenshot at `docs/test-reports/screenshots/2026-05-27-nav-overhaul-evidence/2026-05-27-kh-no-back-button-after-rebuild.png` (taken after today's APK rebuild — server-side fix works, but nav is still broken):

- AppBar shows `"Knowledge Store Health"` + a refresh icon. No back arrow.
- Even after a fresh `flutter build apk --debug` with all of today's commits including iter-008/009, the back arrow is absent.
- Root cause: `home_screen.dart:190` uses `context.goNamed(KnowledgeHealthScreen.routeName)` which uses `go` semantics — replaces the route stack. `canPop()` returns false → AppBar's `automaticallyImplyLeading` short-circuits.
- The same `goNamed` pattern repeats ~10 times across the Home AppBar icons. Universal fix needed.

### Evidence-C — Three orphaned routes (QA findings W3/W4/W6, confirmed 2026-05-27)

From `docs/test-reports/2026-05-27-pockethands-e2e-mac-report.md` §5:

- **W3 — Active Runs (`/active`):** route registered, "nothing in the app navigates to it."
- **W4 — System Prompt / Rules-Global / MCP-Global (`/settings/system-prompt`, `/settings/rules`, `/settings/mcp`):** four orphaned routes, no caller anywhere in `lib/`.
- **W6 — Server/Appearance (`/settings/server`):** orphaned + the avatar that should open it is rendered with `Semantics(button: false)` — display-only by accident.

QA explicitly classified all three as "report-only for this QA pass — adding nav surface is a navigation/feature addition beyond §6 single-screen UI-only scope." That's the work this PRD does.

### Evidence-D — Settings AppBars and back navigation

- Three screens have NO AppBar: `mcp_community/screens/my_submissions_screen.dart`, `mcp_community/screens/submit_new_screen.dart`, `onboarding/onboarding_screen.dart`. The community sub-screens trap the user.
- "Until a full Settings drawer/sidebar lands" is a code comment that appears 4 times in `home_screen.dart` — every previous PR knew this hack was temporary. That hub is what this PRD builds.

### Evidence-E — General UI polish across screens (user request, 2026-05-27)

User followup ("review the pages UI and UX … make note of anything wrong and fix it as you go") — this PRD now includes a **per-screen UI/UX audit checklist** in §3.UX. Ralph is expected to apply it to every screen it touches in this PRD and **fix what's broken inline**, with screenshots-before-after committed to evidence.

This PRD fixes ALL of the above in one coherent pass.

---

## 2. Scope fences (Ralph: read carefully)

### In scope
- **All Flutter UI code** under `pockethands/lib/features/**` related to navigation, AppBars, route entry points, the home screen action-icon row, and the introduction of a Settings hub.
- **Route configuration** in `pockethands/lib/app.dart` — adjusting the `GoRouter` config (parent-child routes, ShellRoute if helpful) so push semantics work end-to-end.
- **Widget tests** for every screen where navigation is touched. ≥80% line coverage on the new `SettingsHubScreen`. Use `flutter test` not the Marionette MCP.
- **Golden tests** for the SettingsHubScreen (light + dark, narrow + wide) using `golden_toolkit`.
- **Updates to the orphaned-route findings W3/W4/W6** so they have real entry points from the Settings hub (or are explicitly removed if we decide they shouldn't ship in v1).
- **UI/UX-polish audit on every screen Ralph touches in this PRD** — see §3.UX for the checklist. Fixes inline (small/contained changes only — no new screens, no logic changes), screenshots before/after committed to `docs/test-reports/screenshots/2026-05-27-nav-overhaul/ui-polish/`. Anything bigger than a "this row needs more padding" goes into `docs/follow_ups.md` instead.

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

**UI/UX polish (see §3.UX checklist)**
- AC-UX1. The Home AppBar shows **zero** `RenderFlex OVERFLOWED` debug stripes on a 360dp (Android narrow), 412dp (Pixel 7), and 768dp (tablet) viewport. Verified by widget test (`tester.takeException()` returns null after a frame on each viewport).
- AC-UX2. The Home AppBar visibly shows the full "PocketHands" title without truncation on a 360dp viewport. If width is genuinely tight, the title may be replaced with a logo-only mark (`Image.asset('assets/wordmark.png')` or similar) — but it must NOT be ellipsized into `Pock…ands`. Capture a 360dp golden test that asserts the title content.
- AC-UX3. The Home AppBar action row is reduced to MAX 4 items: server-status pill, projects, settings gear, avatar. All other entry points relocated to Settings hub per AC-6. The reduced row has 8px+ of breathing room between every item on 360dp.
- AC-UX4. Every screen touched by this PRD passes the §3.UX checklist. Where the checklist surfaces a fixable problem (overflow, tiny tap target, missing tooltip, hard-coded color, illegible contrast in dark mode), Ralph fixes it inline. Where it surfaces a bigger issue (a whole screen needs redesign, a feature is half-implemented), Ralph appends to `docs/follow_ups.md` and does NOT fix in this PRD.
- AC-UX5. Before/after screenshot pairs exist in `docs/test-reports/screenshots/2026-05-27-nav-overhaul/ui-polish/` for every screen where a UX fix was applied. Filenames: `<screen-name>-before.png` / `<screen-name>-after.png`.

**Code quality**
- AC-14. Every screen file touched has a corresponding widget test that asserts (a) an AppBar exists, (b) it has a back button when reachable via push, (c) tapping the back button calls `Navigator.maybePop()`. Tests pass under `flutter test`.
- AC-15. `flutter analyze` returns zero warnings or errors on touched files. No new `// ignore_for_file:` directives.
- AC-16. Bundle-size delta from this PRD is < 1 MB (measure with `flutter build apk --analyze-size` before + after — record the diff in `docs/test-reports/`).

**Smoke tests on emulator (optional — Ralph: defer if no emulator session available)**
- AC-17. Take a fresh screenshot of every screen reached from Settings hub, save to `docs/test-reports/screenshots/2026-05-27-nav-overhaul/`. If no emulator session is available, mark this `[DEFERRED]` with reason and the build-time visual review is by-user post-deploy.

---

## 3.UX. UI/UX audit checklist (Ralph: apply to every screen touched in this PRD)

For each screen file you edit in this PRD, run through this checklist. Fix the cheap problems inline (committed with the same iter's change), append the expensive ones to `docs/follow_ups.md`. Keep this lightweight — UI polish is high-signal; agonising over pixel perfection is not.

### Cheap fixes (DO inline)
1. **No RenderFlex overflows.** Run the widget test on 360dp / 412dp / 768dp viewports. If anything overflows, fix with `Flexible`, `Expanded`, `LayoutBuilder`, or reduce content density.
2. **Tap targets ≥ 48×48 logical pixels** for every interactive item (Material a11y minimum). Wrap small icons in `IconButton` (which already does this) — but if you've used a bare `GestureDetector` around a small widget, add padding.
3. **Tooltip on every IconButton.** `Tooltip` AND `Semantics(label: ...)` for icon-only buttons. The QA report W6 already found one button missing semantics — same class of bug.
4. **Hard-coded colors → theme colors.** Replace `Colors.red`/`Colors.green`/`Color(0xFF…)` with `Theme.of(context).colorScheme.error` / `.primary` / etc., UNLESS the color is semantic (e.g. a brand color for a third-party logo). Hard-coded colors break dark mode and look amateur.
5. **Hard-coded `EdgeInsets.all(8)` etc. → consistent spacing tokens.** Use `EdgeInsets.symmetric(horizontal: 16)` where appropriate, prefer multiples of 4 or 8. Avoid magic numbers like 13, 17, 23 — those are bugs.
6. **AppBar title** doesn't ellipsize on 360dp narrow viewport. If it does, either shorten the title text or use a logo-only mark.
7. **Empty state** copy is helpful + actionable (e.g. "No conversations yet — tap + to start one"), not just "No items."
8. **Loading state** uses `CircularProgressIndicator` (or `LinearProgressIndicator` for top-of-screen progress), centered, with a label if the load takes > 500ms. No bare spinner.
9. **Error state** is friendly + actionable: "Couldn't load. [Retry]" — not a raw `Exception: NetworkError at ...` blob.
10. **Form fields** have visible labels (`InputDecoration.labelText`) and helper text where helpful. No mystery text fields.
11. **Buttons** with destructive actions (Delete, Remove, Logout) use `colorScheme.error` styling AND require confirmation (an `AlertDialog`).
12. **Long text** (vault paths, JWT tokens, API URLs) is selectable (`SelectableText`) or has a copy-to-clipboard button.
13. **Body padding** between AppBar and first content is ≥ 16dp. Body horizontal padding is ≥ 16dp.
14. **Cards** use `Card(elevation: 1)` or the M3 equivalent. Don't reinvent card styling with `Container(decoration: ...)` unless you have a reason.

### Expensive (file to docs/follow_ups.md, do NOT fix here)
- Whole-screen redesigns
- Animation polish (page transitions, hero animations)
- Empty-state illustrations (no SVGs in this PRD)
- Onboarding flow rewrites
- iOS-platform-specific styling (Cupertino widgets)
- Internationalization / RTL support

### Workflow per screen touched
1. Open the screen file. Skim it for the cheap-fix categories above.
2. Take a `before` screenshot if the screen is reachable on the emulator (skip if not).
3. Fix the cheap items in the same commit that does the nav-fix work for that screen. Keep the commit message clear: `feat(nav): X-screen — push semantics + UX polish (overflow, theme colors)`.
4. Take an `after` screenshot. Save both to `docs/test-reports/screenshots/2026-05-27-nav-overhaul/ui-polish/`.
5. If you spot an expensive issue, append a line to `docs/follow_ups.md` like: `- [ ] LLM Profiles edit form: Model field is a free-text TextField; should be a dropdown of known model IDs. (Spotted during NAV_OVERHAUL 2026-05-27.)`

**Cap:** if a single screen's polish work takes more than 30 minutes / 2 iters, STOP and append the rest to follow-ups. The point is "incremental polish while we're already in this file," not "rewrite the whole screen."

---

## 4. Tasks (Ralph: transcribe these verbatim into tracker.md)

### Phase 0 — Home AppBar emergency surgery (✅ DONE 2026-05-27 by Claude pre-Ralph; commit `TBD`)
- T-NV-A1. [x] ~~Open `home_screen.dart`. Document the current AppBar layout~~ — Done. Comment block added to the AppBar in `home_screen.dart`.
- T-NV-A2. [x] ~~Reduce the AppBar `actions:` list to the MAX-4 set~~ — Done. New layout: `leading: ServerStatusPill(compact)`, `title: 'PocketHands'`, `actions: [Projects, Settings, Avatar]`.
- T-NV-A3. [x] ~~Move the `ServerStatusPill` out of the title Row~~ — Done. Compact dot-only variant (`ServerStatusPill(compact: true)`) added; placed in `leading:` slot with 24px footprint. Label survives in Tooltip + Semantics.
- T-NV-A4. [x] ~~Widget test on 360dp/412dp/768dp viewports~~ — Done. `test/home_screen_test.dart` adds three viewport tests (`AppBar does not overflow on 360dp/412dp/768dp`) — all pass. They also assert the LLM Profiles / Agent Config Sync / Knowledge Health / MCP Catalog tooltips have been removed from the Home AppBar.
- T-NV-A5. [x] ~~Build, install on emulator, capture screenshot~~ — Done. Evidence: `docs/test-reports/screenshots/2026-05-27-nav-overhaul-evidence/2026-05-27-home-appbar-after-fix.png` shows clean AppBar, no overflow stripe, full "PocketHands" title. Plus three companion screenshots: settings-hub-placeholder.png, system-prompt-with-back-button.png, back-pop-returns-to-hub.png. The Settings hub placeholder screen (`SettingsHubScreen` at `/settings`) was also created with `pushNamed` semantics into every settings destination — verified working end-to-end on emulator-5554.

> **Note to Ralph:** Phase 0 was completed manually before this PRD was queued because the overflow was user-visible right now. Ralph: confirm the work held (run the tests + screenshot the AppBar on emulator if available) and then proceed to Phase 1 — the proper Settings hub replaces the placeholder body of `SettingsHubScreen`.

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

### Phase 5 — UI/UX audit pass (per §3.UX checklist)
- T-NV-U1. Build a checklist of every screen file touched in Phases 0–4 (you should have a list — run `git diff --name-only ralph/main..HEAD | grep '_screen.dart\|_page.dart'`). Save to `docs/test-reports/2026-05-27-nav-overhaul-ui-audit.md`. (1 commit — the checklist)
- T-NV-U2. For each screen in the checklist: run the §3.UX cheap-fix categories 1–14. Apply fixes inline. For each screen where you DID apply a fix, capture before/after screenshots (if emulator available) and append a one-line summary to the audit doc. (1 commit per screen-with-fixes; ~3-8 commits expected)
- T-NV-U3. Append everything that fell into the §3.UX "expensive" bucket to `docs/follow_ups.md` as unchecked task items. Each entry must include: screen name, observed issue, suggested fix, why it didn't fit this PRD. (1 commit)

### Phase 6 — Polish
- T-NV-P1. Run `flutter analyze` repo-wide. Zero new warnings on touched files. Fix any introduced. (1 commit if any fixes needed)
- T-NV-P2. Measure bundle-size delta with `flutter build apk --analyze-size` before/after. Record in `docs/test-reports/2026-05-27-nav-overhaul-size.md`. (1 commit — the report)
- T-NV-P3. Write a short user-facing release-notes entry in `docs/CHANGELOG.md` (create the file if it doesn't exist). Format: "## 2026-05-27 — Navigation & UX overhaul" with bullets describing the new Settings hub + back-button fixes + AppBar overflow fix. (1 commit)

### Phase 7 — End-to-end smoke tests (deferrable)
- T-NV-T1. If `adb devices` shows an emulator AND a Flutter session can be started, build a debug APK, install, navigate to every Settings hub destination, capture screenshots into `docs/test-reports/screenshots/2026-05-27-nav-overhaul/end-to-end/`. (1 commit — the screenshots)
- T-NV-T2. If T-NV-T1 was deferred (no emulator), mark this PRD's final tracker entry with `[DEFERRED — needs human-side emulator session]` and a one-line rationale.
- T-NV-T3. Capture a "final state" screenshot of the new Home AppBar showing zero overflow + visible title + the 4-icon row. Pair it with the original `2026-05-27-home-appbar-overflow.png` in a single `before-after.md` markdown doc. (1 commit — the before/after doc + screenshot)

---

## 5. Files Ralph WILL touch (whitelist)

Allowed paths:
- `pockethands/lib/app.dart` (router config only — no other globals)
- `pockethands/lib/features/home/home_screen.dart` (AppBar actions only)
- `pockethands/lib/features/settings/**` (anywhere under settings — new files allowed)
- `pockethands/lib/features/onboarding/onboarding_screen.dart` (exempt-comment only)
- `pockethands/test/**` (new and modified widget tests, golden test setup)
- `pockethands/pubspec.yaml` (ONLY to add `golden_toolkit` IF not already present — check first)
- `docs/test-reports/2026-05-27-nav-*.md` (new artifacts: nav call-sites audit, size delta, UI audit checklist)
- `docs/test-reports/screenshots/2026-05-27-nav-overhaul/` (new screenshots dir — sub-folders `ui-polish/`, `end-to-end/`)
- `docs/test-reports/screenshots/2026-05-27-nav-overhaul-evidence/` (existing dir — Phase 0 after-fix screenshot lands here)
- `docs/follow_ups.md` (append-only — record skeleton-screens findings AND §3.UX "expensive" items)
- `docs/CHANGELOG.md` (new file or append)

Anything outside this list is OUT OF SCOPE. If Ralph thinks something outside needs editing, invoke the meta-fence check.

---

## 6. Definition of done (Ralph reads this before declaring [x] complete)

This PRD is done when ALL of:
1. Every AC-N above is provably ✅ (cite the commit hash and how it was verified). This includes AC-UX1 through AC-UX5.
2. The Home AppBar **no longer shows the red "OVERFLOWED BY 1" debug stripe** on any of 360dp / 412dp / 768dp viewports (verified via Phase 0's widget test AND Phase 0's emulator screenshot if available).
3. `flutter analyze` shows zero new warnings on touched files.
4. `flutter test` passes (all widget + golden tests green).
5. The Settings hub renders correctly per the responsive AC-9 (verified via golden tests at minimum; emulator smoke test if available).
6. There is no remaining `goNamed` call in the codebase that reaches a settings-style screen (use `git grep goNamed` to verify and document allowed exceptions in a `// nav: stack-replace intentional` code comment).
7. `docs/follow_ups.md` contains: (a) orphaned-route DEFERRED work from Phase 4, AND (b) every §3.UX "expensive" item Ralph spotted but didn't fix.
8. `docs/test-reports/2026-05-27-nav-overhaul-ui-audit.md` exists and lists every screen audited under §3.UX with what was found + fixed.
9. `.ralph/state.json` shows `status: completed`, `completed_tasks: N/N`.
10. Final commit message includes `[POCKETHANDS_NAV_OVERHAUL] done — N tasks across Phase 0–7`.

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
