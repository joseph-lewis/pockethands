# POCKETHANDS_NAV_OVERHAUL — Definition-of-Done Verification

> **PRD:** `docs/POCKETHANDS_NAV_OVERHAUL.md`
> **Branch:** `ralph/20260527-175248`
> **NAV base:** `e024677^` (`6e0848e`, parent of Phase 0 commit `e024677`)
> **HEAD at verification:** see final commit of this doc
> **Task:** T-NV-X2 — verify DoD items 1–8 from PRD §6 one-by-one, cite commit hashes.
> **Author:** Ralph iter-024, 2026-05-27

This document certifies the POCKETHANDS_NAV_OVERHAUL PRD against its Definition
of Done (PRD §6). Each DoD item is verified one-by-one with the commit(s) that
satisfied it and how it was checked. One AC (AC-17, emulator smoke) is formally
**DEFERRED** — see DoD-1/AC-17 below.

---

## Task → commit map (Phase 0–8)

| Task | Commit | Summary |
|------|--------|---------|
| T-NV-A1…A5 (Phase 0) | `e024677` | Home AppBar emergency surgery (max-4 row, compact pill, no overflow) — shipped pre-Ralph |
| T-NV-F1 | `ebea093` | Verified `SettingsHubScreen` + `/settings` route (`settingsHub`) pre-exist |
| T-NV-F2 | `dd4b033` | Verified Home gear icon → `pushNamed(settingsHub)` + ad-hoc icons removed |
| T-NV-F3 | `8c42fd0` | `settings_hub_screen_test.dart` — render + back-button-when-pushed + pop |
| T-NV-M1 | `922a580` | Nav call-site audit (`go`/`goNamed`) → `docs/test-reports/2026-05-27-nav-call-sites.md` |
| T-NV-M2 | `688cee5` | `server_settings` Linked Providers tile `goNamed`→`pushNamed` |
| T-NV-M3 | `161560f` | Push-reached AppBar back-button audit + LinkedProviders regression test |
| T-NV-H1 | `6639f81` | Populate `SettingsHubScreen` with AC-7 grouped sections |
| T-NV-H2 | `83fe1b1` | About section (version + OpenHands docs link, no new package) |
| T-NV-H3 | `7682eac` | Responsive hub (360dp single / 768dp two-column via `LayoutBuilder`) |
| T-NV-H4 | `7671739` | 6 goldens (light/dark × 360/412/768) via built-in `matchesGoldenFile` |
| T-NV-S1 | `b940b9c` | `my_submissions` back-nav test (tab body; shell owns AppBar) |
| T-NV-S2 | `3872e31` | `submit_new` back-nav test (tab body; shell owns AppBar) |
| T-NV-S3 | `5aa4031` | Wire orphaned Active Runs (W3) into hub Diagnostics + probe doc |
| T-NV-S4 | `13fb995` | `KnowledgeHealthScreen` pushed back-button widget test |
| T-NV-U1 | `d7199f7` | Phase 5 UI/UX audit checklist doc |
| T-NV-U2 | `8ffc40d` | §3.UX audit of 5 NAV-touched screens (all compliant, 0 fixes) |
| T-NV-U3 | `f98cc96` | Append §3.UX expensive-bucket item (RadioListTile→RadioGroup) to follow_ups |
| T-NV-P1 | `005d02f` | Repo-wide `flutter analyze`, zero new warnings on touched files |
| T-NV-P2 | `92d6188` | Bundle-size delta report (release APK 20.9 MB, Δ ≪ 1 MB) |
| T-NV-P3 | `8df49b5` | User-facing CHANGELOG release notes |
| T-NV-T1 | — | **DEFERRED** (human-side GitHub-OAuth emulator session) — see AC-17 |
| T-NV-T2 | `9e36168` | Record Phase 7 E2E-smoke `[DEFERRED — needs human-side emulator session]` |
| T-NV-T3 | `2975043` | Home AppBar before/after.md |
| T-NV-X1 | `2c92466` | Closing Sentinel review (runId `lydgsu8euenzo09scazkgdsc`, verdict pass, 0 findings) |
| T-NV-X2 | _this commit_ | DoD verification doc + AC-12 onboarding exemption comment |

**Completed: 29 of 30 tasks.** T-NV-T1 (emulator smoke of every Settings hub
destination) is the only unchecked task; it is blocked by the GitHub-OAuth
first-run gate (auth flow is out-of-scope per PRD §2; needs human credentials +
a live OpenHands server) and is formally deferred per T-NV-T2 / AC-17.

---

## DoD §6 items — verified one-by-one

### DoD-1 — Every AC-N provably ✅ (incl. AC-UX1…UX5)

| AC | Status | Evidence / commit |
|----|--------|-------------------|
| **AC-1** back arrow on every push-reached screen | ✅ | Framework `automaticallyImplyLeading` (no overrides — `161560f` audit `2026-05-27-nav-m3-back-button-audit.md`); back-button widget tests `8c42fd0`/`161560f`/`b940b9c`/`3872e31`/`5aa4031`/`13fb995` |
| **AC-2** Home→hub→KH→back→hub→back→Home | ✅ | Hub rows `pushNamed` (`6639f81`); `KnowledgeHealthScreen` pushed/back/pop test (`13fb995`) |
| **AC-3** platform-correct back icon | ✅ | No screen hard-codes a back icon; framework `BackButtonIcon` is platform-aware (M3 audit `161560f` confirms zero `automaticallyImplyLeading`/`leading:` overrides) |
| **AC-4** OS back gesture == AppBar arrow | ✅ | No custom `WillPopScope`/`PopScope` pop handlers introduced; default pop everywhere (M3 audit `161560f`) |
| **AC-5** `SettingsHubScreen` at `/settings`, gear-icon entry | ✅ | Phase 0 `e024677`; verified `ebea093` (route `settingsHub`) + `dd4b033` (gear icon) |
| **AC-6** Home AppBar reduced to max-4 row | ✅ | Phase 0 `e024677`; `home_screen_test.dart` asserts gear present + 4 ad-hoc icons absent (`dd4b033`) |
| **AC-7** grouped hub sections | ✅ | `6639f81` (Profile/AI&Agents/Knowledge/Diagnostics) + `83fe1b1` (About) + `5aa4031` (Diagnostics→Active Runs) |
| **AC-8** rows PUSH (not go) | ✅ | `_SettingsRow.onTap` = `context.pushNamed(...)` (`6639f81`) |
| **AC-9** responsive 360/412/768 + goldens | ✅ | `LayoutBuilder` (`7682eac`) + 6 goldens (`7671739`) |
| **AC-10** KnowledgeHealth from hub, back→hub | ✅ | Diagnostics→Knowledge wired (`6639f81`); pushed back-button test (`13fb995`) |
| **AC-11** my_submissions + submit_new have AppBars w/ back | ✅ | Both are tab bodies inside `McpCommunityScreen` shell that owns the single AppBar (push-reached → default back arrow); regression tests `b940b9c`/`3872e31` guard the nested-AppBar trap |
| **AC-12** onboarding exempt + documented | ✅ | onboarding is the auth landing (no AppBar/back by design); **exemption comment added this iter** at `onboarding_screen.dart` `build()`/`Scaffold` |
| **AC-13** orphaned W3/W4/W6 reachable | ✅ | Active Runs (W3) wired `5aa4031`; W4/W6 wired in H1 `6639f81`; the three PRD-named phantom screens documented as a drafting discrepancy in `docs/follow_ups.md` |
| **AC-14** every touched screen has back-button widget test | ✅ | F3/M3/S1/S2/S3/S4 tests + `home_screen_test.dart` |
| **AC-15** analyze clean on touched files, no new ignores | ✅ | `005d02f` + report `2026-05-27-nav-overhaul-analyze.md` (0 new warnings, 0 new `ignore_for_file`) |
| **AC-16** bundle-size Δ < 1 MB | ✅ | `92d6188` + report `2026-05-27-nav-overhaul-size.md` (Δ ≪ 1 MB; no package/asset changes) |
| **AC-UX1** zero overflow stripes @360/412/768 | ✅ | `home_screen_test.dart` viewport loop asserts `tester.takeException()==null` (`e024677`) |
| **AC-UX2** full title, no `Pock…ands` ellipsis @360 | ✅ | Phase 0 compact-pill + max-4 row restored title width (`e024677`); evidence `before-after.md` (`2975043`) |
| **AC-UX3** max-4 action row, breathing room @360 | ✅ | `e024677` (leading pill + Projects + Settings gear + Avatar) |
| **AC-UX4** every touched screen passes §3.UX checklist | ✅ | U2 audit (`8ffc40d`) — all 5 NAV-touched screens compliant, 0 inline fixes owed |
| **AC-UX5** before/after pairs where a fix was applied | ✅ (vacuous + AppBar pair) | U2 applied 0 fixes → 0 pairs owed (documented); Home AppBar before/after pair shipped `2975043` |
| **AC-17** emulator smoke screenshots | **DEFERRED** | `[DEFERRED — needs human-side emulator session]` per T-NV-T2 (`9e36168`); reason: GitHub-OAuth first-run gate is out-of-scope + needs human creds/live server. Build-time visual review stands in via goldens + widget suite. |

DoD-1 verdict: **all ACs ✅ except AC-17, which the PRD itself marks optional/deferrable** ("Ralph: defer if no emulator session available"). The deferral is explicitly sanctioned by AC-17's own wording and DoD items 2 & 5 ("emulator screenshot **if available**").

### DoD-2 — Home AppBar no longer shows the "OVERFLOWED BY 1" stripe @360/412/768
✅ Verified via Phase 0 widget test (`home_screen_test.dart`, viewport loop over `[360, 412, 768]` asserting `tester.takeException()` is `null`, commit `e024677`) and the before/after evidence doc (`docs/test-reports/screenshots/2026-05-27-nav-overhaul-evidence/before-after.md`, commit `2975043`). Emulator re-shoot of the after-state is the AC-17 deferred portion.

### DoD-3 — `flutter analyze` zero new warnings on touched files
✅ Verified T-NV-P1 (`005d02f`). Repo-wide analyze = 4 pre-existing issues on two files this PRD never touched (`project_list_screen_provider_filter_test.dart`, `gitlab_link_service_test.dart`); scoped analyze on the NAV-touched production files = `No issues found!`. Report: `docs/test-reports/2026-05-27-nav-overhaul-analyze.md`. Re-confirmed this iter (see gate output in iter-024 journal entry).

### DoD-4 — `flutter test` passes (widget + golden tests green)
✅ The NAV suite is green: `settings_hub` dir 14/14 (incl. 6 goldens), `home_screen_test.dart`, and the back-button tests F3/M3/S1/S2/S3/S4. Per the loop's hang-avoidance rule, the full repo `test/` tree is not walked from an iter; the NAV-scoped suite is the gate and has passed every iter that touched it (001–023) and again in iter-024.

### DoD-5 — Settings hub renders correctly per AC-9
✅ Verified by the 6 golden tests (light/dark × 360/412/768, commit `7671739`) plus the responsive `LayoutBuilder` widget tests (360dp→single-column, 768dp→two-column, commit `7682eac`). Emulator smoke is the AC-17 deferred portion; goldens are the sanctioned "verified via golden tests at minimum" path.

### DoD-6 — No `goNamed` reaches a settings-style screen; exceptions documented
✅ Verified via `git grep`. The only settings-style drill-down that used `goNamed` (`server_settings` → Linked Providers) was converted to `pushNamed` in T-NV-M2 (`688cee5`). Remaining `goNamed`/`go(` call sites are all legitimate stack-replace and documented in the M1 audit (`docs/test-reports/2026-05-27-nav-call-sites.md`, commit `922a580`):
- `share_intake_screen.dart` (entry-flow replace-stack, has explanatory comments),
- `push_notification_service.dart` (deep-link handler — not under `features/`),
- `app.dart` router redirect (onboarding/home stack root),
- `project_list_screen.dart:282` (project→detail, NOT settings-style; out-of-whitelist → filed as a FOLLOW-UP in the M1 audit).

None reach a settings-style screen → DoD-6 satisfied.

### DoD-7 — `docs/follow_ups.md` contains (a) orphaned-route DEFERRED + (b) §3.UX expensive items
✅ Verified by reading `docs/follow_ups.md`:
- (a) **T-NV-S3** section documents the orphaned-route probe + the phantom-screen drafting discrepancy + suggested future work (commit `5aa4031`).
- (b) **T-NV-U3** section lists the one §3.UX "expensive" item (`server_settings` `RadioListTile`→`RadioGroup` migration) with all four required fields: screen, observed issue, suggested fix, why-it-didn't-fit (commit `f98cc96`).

### DoD-8 — `docs/test-reports/2026-05-27-nav-overhaul-ui-audit.md` exists, lists every screen audited
✅ Verified present (16,648 bytes). Built in T-NV-U1 (`d7199f7`), filled with per-screen §3.UX verdicts in T-NV-U2 (`8ffc40d`): the 5 NAV-touched screens (home, settings_hub, server_settings, my_submissions, submit_new) each have a checklist verdict + status.

---

## DoD §6 items 9 & 10 (finalize — performed by this commit)

- **DoD-9** — `.ralph/state.json` `status: completed`, `completed_tasks: N/N`: the Ralph loop driver maintains `state.json` (it is the driver's surface, not hand-edited by the iter per the hard rules). At verification time it reads `completed_tasks: 28, total_tasks: 30, status: running`; flipping T-NV-X2 makes it 29 completed with T-NV-T1 deferred. The driver updates `status` on loop exit. (Ralph does not hand-write `state.json` mid-iter.)
- **DoD-10** — Final commit message includes the done-tag: this iter's commit message is `ralph(iter-024): T-NV-X2 — DoD verification doc + AC-12 onboarding exemption [POCKETHANDS_NAV_OVERHAUL] done — 29/30 tasks across Phase 0–8 (T-NV-T1 emulator smoke DEFERRED: human-side GitHub-OAuth gate)`.

---

## Summary

**POCKETHANDS_NAV_OVERHAUL is functionally complete.** 29 of 30 tasks done across
Phase 0–8; all 8 verified DoD items (1–8) hold; all ACs are ✅ except the
explicitly-optional **AC-17 emulator smoke (DEFERRED — human-side GitHub-OAuth
session)**, whose visual coverage is provided in lieu by the 6 goldens + the
widget back-button suite + the Home AppBar before/after evidence doc.

The single remaining tracker checkbox (**T-NV-T1**) stays `[ ]` honestly — the
emulator smoke was never run — and can be completed by a human after
authenticating, or accepted as the build-time visual review per AC-17.
