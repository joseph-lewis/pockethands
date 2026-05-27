# Tracker — POCKETHANDS_NAV_OVERHAUL

Transcribed verbatim from PRD §4. Phase 0 already shipped manually pre-Ralph
(commit `e024677`, marked `[x]` per PRD's own annotation). All other tasks
pending. Ralph picks the FIRST unchecked task each iter.

Read `.ralph/prd.md` §3 (Acceptance criteria), §5 (file whitelist), §6
(Definition of done), and §7 (oracle guidance) **before** starting any task.

---

## Phase 0 — Home AppBar emergency surgery (✅ DONE pre-Ralph; commit `e024677`)

- [x] T-NV-A1. Open `home_screen.dart`. Document the current AppBar layout — Done. Comment block added.
- [x] T-NV-A2. Reduce the AppBar `actions:` list to the MAX-4 set — Done. `leading: ServerStatusPill(compact)`, `title: 'PocketHands'`, `actions: [Projects, Settings, Avatar]`.
- [x] T-NV-A3. Move the `ServerStatusPill` out of the title Row — Done. Compact dot-only variant in `leading:` slot, label survives in Tooltip + Semantics.
- [x] T-NV-A4. Widget test on 360dp / 412dp / 768dp viewports — Done. `test/home_screen_test.dart` covers all three.
- [x] T-NV-A5. Build, install on emulator, capture screenshot — Done. Evidence in `docs/test-reports/screenshots/2026-05-27-nav-overhaul-evidence/`.

> **Ralph note:** PRD §4 explicitly says Phase 0 was completed manually. Ralph
> should NOT redo any of A1–A5. The first real work is Phase 1 (T-NV-F1).
> However, Ralph SHOULD as a first iter run `flutter test` to confirm Phase 0
> tests still pass — if any of them fail, fix the regression before proceeding.

## Phase 1 — Foundation

- [x] T-NV-F1. Create `pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart` with empty scaffold + AppBar + route registration in `app.dart` at `/settings` with name `settingsHub`. — Satisfied by Phase 0 (commit `e024677`): file exists with `Scaffold`+`AppBar(title: 'Settings')`, route registered in `app.dart:311-313` (`routePath='/settings'`, `routeName='settingsHub'`). Verified iter-001 (analyze clean, `home_screen_test.dart` 11/11 green). Real hub body lands in Phase 3 (T-NV-H1).
- [x] T-NV-F2. Add a gear-icon button to `home_screen.dart` AppBar `actions` that `pushNamed('settingsHub')`. Remove ad-hoc settings icons (Knowledge Health, MCP Catalog, Agent Sync, anything not in the "max 4" list per AC-6). — Satisfied by Phase 0 (commit `e024677`): `home_screen.dart:163-167` has the gear `IconButton(tooltip: 'Settings')` calling `context.pushNamed(SettingsHubScreen.routeName)` where `routeName == 'settingsHub'`. The four ad-hoc icons (LLM Profiles, Agent Config Sync, Knowledge Health, MCP Catalog) are already removed — only comments reference them. AppBar actions = [Projects, Settings, Avatar] + leading status pill, within AC-6 max-4. Verified iter-002: analyze clean on home_screen/settings_hub/app.dart, `home_screen_test.dart` 11/11 green (incl. asserts that gear exists + the four icons are absent). Real hub body lands in Phase 3 (T-NV-H1).
- [x] T-NV-F3. Widget test: `settings_hub_screen_test.dart` proves the screen renders, AppBar shows back button when pushed, back button pops. — Done iter-003. New file `test/features/settings/settings_hub/settings_hub_screen_test.dart` (3 cases: renders Scaffold+AppBar('Settings') no-exception; no BackButton at root; pushed → BackButton appears + tapping pops). All 3 green, analyze clean on touched file, Sentinel pass (runId a2hexaij76rbrsgosmmj168r, 0 findings). Bare ProviderScope+MaterialApp harness — no GoRouter/provider overrides needed (tiles not tapped).

## Phase 2 — Migration

- [x] T-NV-M1. Audit every `context.goNamed` and `context.go(` call site under `lib/features/`. List them in `docs/test-reports/2026-05-27-nav-call-sites.md`. For each, decide: (a) keep `go` (legitimate replace-stack — only home, onboarding, sign-in), (b) change to `push`. — Done iter-004. New audit doc `docs/test-reports/2026-05-27-nav-call-sites.md`. Findings: 5 sites under `lib/features/` → only `server_settings_screen.dart:110` (Linked Providers tile) is a settings drill-down AND in the §5 whitelist → **convert in T-NV-M2**; `project_list_screen.dart:282` (project→detail) should be push but is OUT of whitelist → FOLLOW-UP; 3 `share_intake_screen.dart` sites legitimately KEEP `go` (entry-flow replace-stack). Plus 2 out-of-features sites (app.dart router redirect, push_notification_service deep-link) = KEEP `go`. Net: T-NV-M2 converts exactly 1 site. Lint clean, settings_hub test 3/3 (after `flutter clean` cleared a stale kernel), Sentinel pass (runId oipuxali7ngrf2do26qjewe4, 0 findings).
- [x] T-NV-M2. Convert all "should-be-push" call sites identified in T-NV-M1 from `go` to `push`. One screen at a time, one commit per screen, run `flutter test` after each. — Done iter-005. T-NV-M1 audit identified exactly 1 in-scope conversion: `server_settings_screen.dart:110` (Linked Providers tile) `goNamed`→`pushNamed`. One-line change so the drill-down pushes & gets a back arrow returning to Server Settings (was replace-stack → no back button). Other 4 `lib/features/` sites legitimately keep `go` (share-intake entry flow) or are out-of-whitelist (`project_list_screen` → FOLLOW-UP). Lint clean on touched file; scoped `flutter test` (theme_toggle ServerSettingsScreen group + linked_providers + settings_hub) 61/61 green; Sentinel pass (runId hhto5vb9c4ue2dtd7cs6hxj1, 0 findings). T-NV-M3 (verify pushed-screen AppBars) next.
- [x] T-NV-M3. For each screen reached via push, verify the AppBar has correct `automaticallyImplyLeading: true` (default) and no override forces it off. Add a `BackButton()` to `leading:` where helpful for accessibility tooltips. — Done iter-006. Verify-and-document task. `grep -rn automaticallyImplyLeading lib/features/` → ZERO hits; read every `AppBar(` under `lib/features/settings/` (settings_hub, linked_providers, server, mcp_catalog, mcp_community, agent_config_sync, llm_profiles, knowledge_health + the rest) — none override `automaticallyImplyLeading` or the AppBar `leading:` slot (the only `leading:` hits are ListTile/row leadings + the Home root status-pill + share_intake's entry-flow close). So every push-reached screen already renders the platform back arrow via the framework default, which carries the localized "Back" tooltip + semantic label → **0 production edits, no explicit `BackButton()` needed** (redundant; adding one would risk suppressing the implicit one). Out-of-whitelist `projects/*` push targets grep-checked too (clean), left untouched. Deliverables: audit doc `docs/test-reports/2026-05-27-nav-m3-back-button-audit.md` + new regression test `test/features/settings/linked_providers/linked_providers_screen_test.dart` (the screen T-NV-M2 newly push-reachable) modeled on the F3 hang-free Navigator.push harness, fake-controller override (no network). Lint clean on touched file (4 repo issues all pre-existing untouched), scoped test 5/5 (new + settings_hub), Sentinel pass (runId wn5w37aaor8r85hzlr9box73, 0 findings). T-NV-H1 (populate hub) next.

## Phase 3 — Settings hub content

- [x] T-NV-H1. Populate `SettingsHubScreen` with the grouped ListView sections from AC-7. Each row uses a shared `_SettingsRow` widget with leading icon, title, optional subtitle, trailing chevron. Tapping pushes the target route by name. — Done iter-007. Replaced the Phase-0 placeholder body with the real grouped index: **Profile & Account** (Linked Providers), **AI & Agents** (LLM Profiles, System Prompt, Rules-Global, MCP-Global, MCP Catalog, Agent Config Sync), **Knowledge** (Knowledge Store Health), **Diagnostics** (Server & Appearance). Shared `_SettingsRow` (renamed from `_SettingsTile`): leading icon + title + nullable subtitle + trailing chevron + `onTap: context.pushNamed(routeName)` (AC-8 back-arrow returns to hub). All route names are already-registered consts. Scope splits documented in code: **About** section (build info/support link) → T-NV-H2; orphaned Diagnostics routes (notification history, OAuth logs, secret metadata) → T-NV-S3 (no registered route yet — pushing by name would throw); **Rules-Project** omitted (route needs `:id` conversation param → conversation-scoped, not a global setting). Lint clean on touched file, settings_hub test 3/3, Sentinel pass (runId qejdhnk7p1n4e6n103xq9h7m, 0 findings). A foreign concurrent out-of-scope edit to `docs/POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED.md` (different PRD, not on NAV whitelist) was EXCLUDED from the commit. T-NV-H2 (About section) next.
- [x] T-NV-H2. Add About section: build version (from `package_info_plus` if present; else hard-coded from `pubspec.yaml` version field — DO NOT add a new package just for this), tappable link to OpenHands docs. — Done iter-008. Added an **About** section (Divider + header) to `SettingsHubScreen` with two new rows. `_AboutVersionRow`: non-interactive ListTile showing `Version` / `1.0.0 (build 1)` — string hand-mirrored from `pubspec.yaml version: 1.0.0+1` (package_info_plus is NOT a dep and PRD §7/whitelist forbids adding packages; new file-scope consts `_kAppVersionName`/`_kAppBuildNumber` carry a keep-in-sync comment). `_AboutDocsRow`: ListTile (book icon, `OpenHands Docs`, subtitle = the URL, `open_in_new` trailing) whose `onTap` copies `https://docs.all-hands.dev/` to the clipboard via `flutter/services` `Clipboard` + confirms with a SnackBar — `url_launcher` is only transitive (declaring it = forbidden pubspec bump + `depend_on_referenced_packages`), so clipboard-copy is the package-free path and also satisfies §3.UX item 12 (URLs copyable). Messenger captured before the await (no `use_build_context_synchronously`). Lint clean on both touched files; scoped `flutter test settings_hub_screen_test.dart` 5/5 (3 pre-existing + 2 new About cases, incl. mock-platform-channel clipboard assertion); Sentinel pass (runId y8v75t69shg08wm7zj73hpp3, verdict pass, 0 findings). T-NV-H3 (responsive 360/768dp hub via LayoutBuilder) next.
- [x] T-NV-H3. Make Settings hub responsive: 360dp single-column, 768dp two-column. Use `LayoutBuilder`. — Done iter-009. Extracted the inline ListView children into a single `const _kSections` data list (one `_Section` per AC-7 group) so both layouts render identical content. `SettingsHubScreen` body is now a `LayoutBuilder`: `constraints.maxWidth >= 768` (const `_kTwoColumnBreakpoint`) → `_TwoColumnBody` (keyed `settingsHubTwoColumn`: SingleChildScrollView + Row of two Expanded `_SectionColumn`s, sections greedily balanced by row count); else `_SingleColumnBody` (keyed `settingsHubSingleColumn`: ListView). Each section rendered by self-contained `_SectionBlock` (leading Divider between consecutive sections + `_SectionHeader` + rows); columns use MainAxisSize.min so they stay bounded in the scroll view. No row/tap behavior change, no new packages, no theming/provider edits. Added 2 widget tests (360dp→single, 768dp→two via `tester.view.physicalSize`+reset). Scoped `flutter test settings_hub_screen_test.dart` 7/7 (5 pre-existing + 2 new); analyze clean on both touched files (4 repo issues all pre-existing untouched); Sentinel pass (runId kih8vkayzze0ow4p06qzakbr, verdict pass, 0 findings). T-NV-H4 (6 goldens light/dark × 360/412/768) next.
- [ ] T-NV-H4. Golden test for SettingsHubScreen: light + dark × 360dp/412dp/768dp = 6 goldens. Use `golden_toolkit` if already a dependency; otherwise Flutter's built-in `matchesGoldenFile` and check PNGs into `test/goldens/settings_hub/`.

## Phase 4 — Specific screen fixes

- [ ] T-NV-S1. `mcp_community/my_submissions_screen.dart` — add `AppBar(title: ..., leading: BackButton())` if missing. Widget test for back navigation.
- [ ] T-NV-S2. `mcp_community/submit_new_screen.dart` — same as T-NV-S1.
- [ ] T-NV-S3. Probe the orphaned routes W3/W4/W6 (`notification_history_screen`, `oauth_logs_screen`, `secret_metadata_screen`): read each, confirm it compiles, confirm it doesn't crash if pushed with a dummy provider state. If skeleton (<~100 lines of real code), append a FOLLOW-UP entry to `docs/follow_ups.md`. Wire them into Settings hub → Diagnostics. **Do not fix skeletons here.** One commit per screen.
- [ ] T-NV-S4. `KnowledgeHealthScreen` — add a widget test asserting the AppBar back-button exists when pushed.

## Phase 5 — UI/UX audit pass (per §3.UX checklist)

- [ ] T-NV-U1. Build a checklist of every screen file touched in Phases 0–4 (`git diff --name-only ralph/main..HEAD | grep '_screen.dart\|_page.dart'`). Save to `docs/test-reports/2026-05-27-nav-overhaul-ui-audit.md`.
- [ ] T-NV-U2. For each screen in the checklist: run the §3.UX cheap-fix categories 1–14. Apply fixes inline. Capture before/after screenshots (if emulator available) and append a one-line summary to the audit doc.
- [ ] T-NV-U3. Append everything that fell into the §3.UX "expensive" bucket to `docs/follow_ups.md` as unchecked task items. Each entry must include: screen name, observed issue, suggested fix, why it didn't fit this PRD.

## Phase 6 — Polish

- [ ] T-NV-P1. Run `flutter analyze` repo-wide. Zero new warnings on touched files. Fix any introduced.
- [ ] T-NV-P2. Measure bundle-size delta with `flutter build apk --analyze-size` before/after. Record in `docs/test-reports/2026-05-27-nav-overhaul-size.md`.
- [ ] T-NV-P3. Write a short user-facing release-notes entry in `docs/CHANGELOG.md` (create the file if it doesn't exist). Format: `## 2026-05-27 — Navigation & UX overhaul` with bullets describing the new Settings hub + back-button fixes + AppBar overflow fix.

## Phase 7 — End-to-end smoke tests (deferrable)

- [ ] T-NV-T1. If `adb devices` shows an emulator AND a Flutter session can be started: build a debug APK, install, navigate to every Settings hub destination, capture screenshots into `docs/test-reports/screenshots/2026-05-27-nav-overhaul/end-to-end/`.
- [ ] T-NV-T2. If T-NV-T1 was deferred (no emulator), mark this entry `[DEFERRED — needs human-side emulator session]` with a one-line rationale.
- [ ] T-NV-T3. Capture a "final state" screenshot of the new Home AppBar showing zero overflow + visible title + 4-icon row. Pair with original `2026-05-27-home-appbar-overflow.png` in a single `before-after.md`.

---

## §8 closing tasks (Definition of Done — Ralph runs these at the end)

- [ ] T-NV-X1. Sentinel closing review of the full PRD-scoped diff (`git diff ralph/main..HEAD` for THIS branch). Address criticals; dismiss FPs with reason; record any `record_feedback`. Document the runId + verdict in the final commit.
- [ ] T-NV-X2. Verify DoD items 1–8 from PRD §6 one-by-one; write a verification doc at `docs/POCKETHANDS_NAV_OVERHAUL_DONE.md` citing commit hashes. Final commit message includes `[POCKETHANDS_NAV_OVERHAUL] done — N tasks across Phase 0–7`.
