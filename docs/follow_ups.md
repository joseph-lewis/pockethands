# Follow-ups

Deferred work spotted while executing PRDs. Append-only. Each entry says what
was observed, why it didn't fit the PRD that found it, and what a future task
would need to do.

---

## POCKETHANDS_NAV_OVERHAUL

### T-NV-S3 — orphaned-route probe: the three PRD-named screens do not exist

**Observed (2026-05-27, iter-013).** T-NV-S3 (and AC-7 / AC-13) instruct Ralph
to probe and wire "the orphaned routes W3/W4/W6 (`notification_history_screen`,
`oauth_logs_screen`, `secret_metadata_screen`)" into Settings hub → Diagnostics.
A full `find` / `grep` of `pockethands/lib/` shows **none of those three files
or classes exist anywhere** (no `NotificationHistory*`, `OauthLogs*`, or
`SecretMetadata*` symbol; no `notifications/`, `auth_diagnostics/`, or
`secrets/` feature dir). They are also absent from the QA report that the PRD
cites as the source of W3/W4/W6
(`docs/test-reports/2026-05-27-pockethands-e2e-mac-report.md`).

**What W3/W4/W6 actually are** (per that QA report §5 — the cited source):
- **W3** — Active Runs (`/active`, `ActiveRunsScreen`). Route registered at
  `lib/app.dart:162`, no in-app caller. Fully implemented (505 lines — NOT a
  skeleton).
- **W4** — System Prompt (`/settings/system-prompt`), Rules — Global
  (`/settings/rules`), MCP — Global (`/settings/mcp`). All registered, no
  callers.
- **W6** — Server / Appearance (`/settings/server`, `ServerSettingsScreen`).
  Registered, no caller.

**What iter-013 did.** W4 and W6 were already wired into the hub by T-NV-H1
(iter-007): System Prompt / Rules — Global / MCP — Global live under
**AI & Agents**; Server & Appearance lives under **Diagnostics**. The only
still-orphaned, real route was **Active Runs (W3)**, so iter-013 wired it into
the **Diagnostics** section of `SettingsHubScreen` (one `_SettingsRow` pushing
`ActiveRunsScreen.routeName`). No skeleton found — Active Runs is fully
implemented and already covered by `test/active_runs_screen_test.dart`, so no
incomplete-screen follow-up is owed for it.

**Why not fixed/created here.** The PRD adds "exactly ONE new screen"
(`SettingsHubScreen`) and forbids new screens otherwise (PRD §2 "Out of scope").
The three PRD-named screens were never built, so there is nothing to probe or
wire; creating them would be out of scope. The file names in T-NV-S3 / AC-7 /
AC-13 appear to be a drafting error (they contradict the QA report the same PRD
cites). Proceeded with the substantive intent — making the real orphaned routes
reachable — per the loop's "proceed with the reasonable, reversible default
guess and document it" guidance.

**Suggested future work (if these features are actually wanted).** Decide
whether a Notification History screen, an OAuth Logs / auth-diagnostics screen,
and a Secret Metadata screen should exist. If yes, spec each as its own task
(screen + route registration + Settings hub Diagnostics row + widget test).
That is a feature addition, not navigation cleanup, so it belongs in a new PRD.

### T-NV-U3 — §3.UX "expensive" bucket (items spotted in the UI/UX audit, deferred)

**Source.** T-NV-U2 (iter-016) ran the PRD §3.UX cheap-fix checklist
(categories 1–14) against all five NAV-touched screens — see
`docs/test-reports/2026-05-27-nav-overhaul-ui-audit.md`. All five were already
compliant (0 cheap fixes owed). The audit surfaced exactly one issue that is
**bigger than a cheap inline fix** (per PRD §3.UX "Expensive" list + AC-UX4),
recorded below as an unchecked task. (A second observation — the Home AppBar
status-pill's `Colors.green`/`Colors.amber` — is **not** expensive deferred work:
it is the explicit §3.UX item-4 *semantic-color exemption*, deliberately kept and
documented in the audit, so it is intentionally NOT listed as a task here.)

- [ ] **`server_settings_screen.dart` — migrate `RadioListTile` off the
  deprecated `groupValue`/`onChanged` API to a `RadioGroup` ancestor.**
  - **Screen:** `pockethands/lib/features/settings/server/server_settings_screen.dart`
    (the three theme-mode radio rows built by `_ThemeModeTile`, ~lines 173–195).
  - **Observed issue:** Three pre-existing `// ignore: deprecated_member_use`
    line directives suppress info-level analyzer warnings: Flutter 3.41+ marks
    `RadioListTile.groupValue` and `.onChanged` deprecated in favour of wrapping
    the radio set in a `RadioGroup<ThemeMode>` ancestor that owns `groupValue` +
    `onChanged`. The deprecated APIs still function; the warnings are suppressed,
    not resolved.
  - **Suggested fix:** Hoist the selected `ThemeMode` + the change handler into a
    `RadioGroup<ThemeMode>` wrapping the three rows, drop the per-tile
    `groupValue`/`onChanged` (and the three `// ignore:` comments), and keep
    `_ThemeModeTile` as a thin `RadioListTile(value:, title:, subtitle:)`. Verify
    the existing `theme_toggle` / `ServerSettingsScreen` widget tests still pass
    and that `flutter analyze` is clean with no remaining ignores.
  - **Why it didn't fit this PRD:** NAV_OVERHAUL's touch on this file was a single
    `goNamed`→`pushNamed` line (T-NV-M2); the deprecation is pre-existing, not
    NAV-introduced. The `RadioGroup` migration is a non-trivial refactor (the new
    API is not a drop-in for one-row-per-tile layouts on this SDK), which the
    §3.UX checklist routes to the "expensive" bucket rather than an inline cheap
    fix. PRD §2 also forbids Riverpod/data-model refactors and theming changes
    beyond the Settings hub, and AC-15 only requires *no NEW* ignores on touched
    files (these three are pre-existing and documented in-code as "future
    polish").

### T-NV-T1 — human-side emulator smoke (post-deploy follow-up)

**Source.** T-NV-T1 (Phase 7, "deferrable") asks for end-to-end screenshots of
every Settings hub destination from a live emulator. Closed satisfied-by-fallback
on 2026-05-27 by human decision (see
`.ralph/questions/answered/Q-20260527T084625Z-iter25-T-NV-T1-emulator-smoke-blocked.md`)
under §AC-17's own "build-time visual review by-user post-deploy" clause. The
visual coverage owed by AC-17 already exists via the goldens + widget tests +
before/after doc + DoD doc + closing Sentinel pass (see tracker T-NV-T1 line for
the full citation list). The smoke run itself remains a nice-to-have:

- [ ] **Run the T-NV-T1 emulator smoke once NAV_OVERHAUL is deployed and at
  least 2 GitHub test accounts are available.**
  - **Setup:** boot an emulator (`adb devices` confirms attach), `flutter run`
    pockethands against a server with at least 2 GitHub test logins available
    (one to sign in with, one held in reserve for T-D2 multi-user gate).
  - **Action:** sign in via GitHub OAuth, navigate to **every** row of the
    Settings hub (Linked Providers, LLM Profiles, System Prompt, Rules-Global,
    MCP-Global, MCP Catalog, Agent Config Sync, Knowledge Store Health, Server
    & Appearance, Active Runs, About → docs link copies URL). For each
    destination, capture a screenshot.
  - **Artifact:** drop the screenshots into
    `docs/test-reports/screenshots/2026-05-27-nav-overhaul/end-to-end/`,
    append a one-line index `README.md` next to them.
  - **Pair opportunity:** while the emulator is set up with 2 accounts, also
    exercise the multi-user isolation gate (T-D2 — see AGENTS.md rule 3 / the
    remaining-work plan) — natural pairing since both need 2 accounts + live
    backend.
  - **Why it didn't fit this PRD:** Phase 7 was labeled `(deferrable)` and
    AC-17 pre-authorized the post-deploy fallback. The auth/GitHub-OAuth flow
    is explicitly out of scope per guardrails. Closing the PRD on the existing
    visual coverage unblocks the next queued PRD
    (POCKETHANDS_MCP_PRIVACY_AND_ISOLATION) without holding it on a
    deferrable.

---

## POCKETHANDS_MCP_PRIVACY_AND_ISOLATION

### T-MP-9 — §3.UX audit of the MCP catalog screens ("expensive" bucket)

**Source.** T-MP-9 (iter-010) ran the NAV_OVERHAUL §3.UX cheap-fix checklist
(categories 1–14) against `mcp_catalog_screen.dart` and
`mcp_catalog_entry_detail_screen.dart`. Two cheap fixes were applied inline in
the same iter: (item 9) a **Retry** button added to the list screen's
`_LoadFailed` error state — previously retry was only reachable via
pull-to-refresh / the AppBar icon, with no explicit affordance; and (item 12)
the detail screen's diagnostic key/value rows (`_kv` image/port, `_mono` build
hash / log-file path) were switched from `RichText` to `SelectableText.rich`
so admins can copy them. The three findings below are larger than a cheap
inline fix and are deferred per the §3.UX "Expensive" list.

- [ ] **[low] Status dot uses hard-coded `Colors.green.shade600` /
  `Colors.red.shade600` (§3.UX item 4).**
  - **Screens:** `mcp_catalog_screen.dart` `_EntryTile` (~line 514) and
    `mcp_catalog_entry_detail_screen.dart` `_HeaderCard` (~line 216).
  - **Observed issue:** the running/stopped dot is colored with raw `Colors.*`
    shades rather than `colorScheme` tokens, so it doesn't adapt to the M3
    theme. This is the §3.UX item-4 **semantic-color exemption** (green=running
    / red=stopped is a traffic-light convention, and the default M3
    `ColorScheme` has no `success`/green token), so it was deliberately NOT
    swapped to `scheme.primary` — that would lose the green semantic and read
    worse. Left as-is, mirroring the Home AppBar status-pill exemption recorded
    under NAV_OVERHAUL T-NV-U3.
  - **Suggested fix:** introduce a `ThemeExtension` carrying semantic
    `success`/`warning` colors (light + dark) and source the dot from it, so the
    green/red are theme-controlled instead of hard-coded. Cross-cutting (touches
    sibling status indicators), hence deferred.
  - **Why it didn't fit this PRD:** a theme-extension is a theming change beyond
    the catalog screens' scope, and the current colors already render
    acceptably in both light and dark mode.

- [ ] **[medium] Container-styled cards instead of M3 `Card` (§3.UX item 14).**
  - **Screens:** `mcp_catalog_screen.dart` (`_ReportSummary`) and
    `mcp_catalog_entry_detail_screen.dart` (`_HeaderCard`, `_Section`).
  - **Observed issue:** these neutral "cards" are built with
    `Container(decoration: BoxDecoration(color: surfaceContainerHighest,
    borderRadius: 8))` rather than the M3 `Card` widget. (The error/validation
    banners deliberately keep `errorContainer` backgrounds — those have a
    semantic reason and are out of this finding.)
  - **Suggested fix:** migrate the three neutral container-cards to
    `Card`/`Card.filled` for consistent elevation + shape tokens.
  - **Why it didn't fit this PRD:** swapping container-cards across two screens
    is a visual change with regression risk against any future golden tests; the
    §3.UX checklist routes a multi-widget restyle to the "expensive" bucket
    rather than an inline cheap fix.

- [ ] **[low] Detail header shows the raw docker status + admin fields without
  the curated chip.**
  - **Screen:** `mcp_catalog_entry_detail_screen.dart` `_HeaderCard`
    (status ~line 240; image/port/last-health ~lines 251–254).
  - **Observed issue:** the catalog **list row** was changed in T-MP-7 to show
    the curated `Active`/`Inactive`/`Restarting`/`Disabled` chip, but the
    **detail header** still renders the raw `entry.status` docker string plus
    `image` / `port` / `last health-check`. For the admin audience of this
    diagnostics screen that is intentional and correct (AC-CAT-3 keeps the full
    payload for admins). The visual inconsistency with the curated list chip is
    cosmetic.
  - **Suggested fix:** if a non-admin can ever reach this screen, render the
    same `statusLabel` chip the list row uses and gate the raw status / admin
    fields behind the admin check; otherwise add the chip alongside the raw
    string purely for visual consistency.
  - **Why it didn't fit this PRD:** changing what data the detail screen shows
    re-opens the Phase-1 admin/non-admin field-stripping decision (T-MP-4/5),
    which is beyond a §3.UX cosmetic pass; recorded so the consistency question
    is not lost.

### T-MP-17 — standalone Submit-New route renders the form without a Scaffold

**Observed (2026-05-27, iter-023).** While writing the T-MP-17 reachability
test I found that the standalone deep-link route for the Submit-New form is
registered as `builder: (context, state) => const SubmitNewScreen()`
(`pockethands/lib/app.dart:249`). `SubmitNewScreen` is a tab BODY — it returns a
bare `Form`/`ListView` with **no `Scaffold`** (by design, since the
`McpCommunityScreen` shell owns the Scaffold when it's hosted as a tab). So when
the new "Request a new MCP" FAB on `MySubmissionsScreen` (T-MP-16) calls
`context.pushNamed(SubmitNewScreen.routeName)`, GoRouter pushes the bare form
with no `Material`/`Scaffold` ancestor → its `TextFormField`s would throw
"No Material widget found" at runtime. The FAB de-orphans the route (the W-class
finding T-MP-16 targeted) but the route's own builder is incomplete.

**What iter-023 did.** Left the production route as-is (PRD §2 forbids
PocketHands navigation work — "if you find a nav bug, file a follow-up, DON'T
fix here"). The `mcp_submit_new_reachability_test.dart` harness therefore wraps
the destination in `Scaffold(body: SubmitNewScreen())` — matching how every
other test in `mcp_community/screens/` hosts this tab body — so it exercises the
FAB→push→canPop contract without asserting on the (broken) production builder.

- [ ] **[medium] Wrap the standalone `SubmitNewScreen` GoRoute builder in a
  `Scaffold` (with an AppBar so the deep-link/FAB target has a back affordance).**
  - **File:** `pockethands/lib/app.dart:247-250` (the `SubmitNewScreen.routePath`
    `GoRoute`).
  - **Suggested fix:** change the builder to
    `(context, state) => Scaffold(appBar: AppBar(title: const Text('Submit New MCP')), body: const SubmitNewScreen())`
    (or route the FAB to `McpCommunityScreen` on the Submit-New tab instead, so
    the shell provides the Scaffold). Add a widget test that pumps the real
    route and confirms the form renders without a Material assertion.
  - **Why it didn't fit this PRD:** route registration / navigation wiring is
    `POCKETHANDS_NAV_OVERHAUL` territory, explicitly out of scope here (PRD §2).

### T-MP-18 — Community MCPs TabBar crowds on a 360dp viewport when admin

**Observed (2026-05-27, iter-024).** During the T-MP-18 §3.UX audit of
`mcp_community_screen.dart` I found the shell's `TabBar` is fixed-width
(non-scrollable). With two tabs ("My Submissions", "Submit New") it fits a
360dp phone fine. But for an admin session a third tab ("Admin Review") appears
and the three labels — the longest being "My Submissions" — compress into a
narrow third each, risking awkward truncation / two-line wrap on the smallest
supported width. Non-admin (the common case) is unaffected.

- [ ] **[low] Make the Community MCPs `TabBar` scrollable when ≥3 tabs are
  shown (admin sessions).**
  - **File:** `pockethands/lib/features/settings/mcp_community/mcp_community_screen.dart:42-43`
    (the `TabBar(tabs: tabs)`).
  - **Suggested fix:** when `tabs.length >= 3`, pass
    `isScrollable: true` + `tabAlignment: TabAlignment.start`; keep the fixed
    layout for the 2-tab case so the common non-admin view is unchanged. Add a
    360dp viewport golden/widget test covering the admin 3-tab path.
  - **Why it didn't fit this PRD:** a responsive TabBar switch needs
    verification across the 2-tab and 3-tab cases at multiple viewports (more
    than a one-line cheap fix), and it only affects the admin-only path, so it's
    low priority. Filed per §3.UX "expensive" bucket.

### T-MP-20 — Marionette Dockerfile dry-run verification (no drift detected)

**Observed (2026-05-28, iter-026).** T-MP-20 asks to verify
`pockethands/mcp-catalog/builds/marionette/Dockerfile` builds (dry-run only on
Mac — the real build runs on WSL during Joseph's deploy) and to note any
pub.dev / lockfile drift here without bumping versions.

**What iter-026 ran (dry-run only, no full build):**
- `DOCKER_BUILDKIT=1 docker build --check .` on the marionette build dir →
  *"Check complete, no warnings found."* (exit 0). The Dockerfile is
  structurally valid, the `dart:stable-sdk` base-image metadata resolves, and
  all three `COPY` sources (`pubspec.yaml`, `pubspec.lock`, `entrypoint.sh`)
  exist in the context.
- `GET https://pub.dev/api/packages/marionette_mcp` → latest published version
  is **`0.5.0`**, identical to the pin in both `pubspec.yaml`
  (`marionette_mcp: 0.5.0`) and `pubspec.lock` (`version: "0.5.0"`, all
  transitive deps pinned). The lockfile SDK constraint (`dart: >=3.6.0 <4.0.0`)
  matches the latest package's published `environment.sdk`.

**Drift status: NONE.** The pinned direct dependency equals pub.dev's current
latest, the lockfile is internally consistent (one `direct main` + resolved
transitives), and the dry-run linter is clean. **No version bump and no
follow-up remediation task is owed.** This entry exists only to record that the
T-MP-20 check ran and found nothing.

**Deferred to Joseph (out of Ralph's loop scope per PRD §9 / standing E2E
policy):** the *actual* `docker build` (pulls ~900 MB `dart:stable-sdk`, runs
`apt-get`, `npm install -g supergateway@3.4.3`, and `dart pub get
--enforce-lockfile`) happens on WSL during deploy. The optional WSL build-log
capture is its own tracker line, T-MP-22. If `dart pub get --enforce-lockfile`
ever fails on WSL because pub.dev yanked/changed a transitive sha256, that is
the drift this note would otherwise flag — re-run this check then.

### T-MP-22 — optional WSL Marionette build smoke (skipped in-loop, deferred to Joseph)

**Observed (2026-05-28, iter-028).** T-MP-22 is an *optional* smoke that runs
`docker build pockethands/mcp-catalog/builds/marionette/` **on WSL** and captures
the log to `docs/test-reports/2026-05-27-marionette-build-log.txt`, with an
explicit `(1 commit if successful, else skip)` clause. iter-028 took the **skip**
path for three reasons:

1. **Wrong host/platform.** The Ralph loop runs on Joseph's Mac (`Darwin arm64`,
   Docker Desktop reporting `aarch64`). The Marionette image's deploy target is
   **WSL x86_64**. Building here would either fail on arch-specific base-image
   layers or produce a log that does not represent the real WSL deploy build —
   so the captured artifact would be misleading, not useful.
2. **Outside Ralph's allowed runtime-check set.** Per the standing E2E guardrail
   (2026-05-27) Ralph performs only code / curl smoke / unit tests /
   `flutter build apk` (build-only) / golden / widget tests. A full image build
   (~900 MB `dart:stable-sdk` pull + `apt-get` + `npm install -g supergateway` +
   `dart pub get --enforce-lockfile`) is a heavy, multi-minute operation that
   risks the iter auto-background/30-min-budget hazard and is not on that list.
3. **Deploy is Joseph's job.** PRD §9 + §12 ("Can I rebuild + scp the docker
   image as part of the PRD? → No") and the T-MP-20 note above all route the
   real build to Joseph's WSL deploy. T-MP-20 already dry-run-verified the
   Dockerfile (structural check clean, no pub.dev/lockfile drift), so the
   build's *content* is already validated short of an actual run.

- [ ] **[low] Run the Marionette image build on WSL during deploy and capture
  the log.**
  - **Where:** WSL (Ubuntu) host where `openhands-app` runs, NOT the Mac.
  - **Command:** `docker build pockethands/mcp-catalog/builds/marionette/
    2>&1 | tee docs/test-reports/2026-05-27-marionette-build-log.txt`
  - **When:** as part of the `docs/MARIONETTE_DEPLOY_RUNBOOK.md` deploy (the
    runbook's §6 smoke test assumes the image exists locally on WSL).
  - **If it fails:** do NOT troubleshoot under this PRD — file a fresh
    follow-up. The most likely failure is `dart pub get --enforce-lockfile`
    rejecting a transitive sha256 that pub.dev changed (see the T-MP-20 note).
  - **Why it didn't fit this PRD:** the build is a deploy-environment (WSL)
    runtime operation; the Ralph loop runs on a Mac and only does cheap in-loop
    smoke per PRD §9. The dry-run validation (T-MP-20) is the in-loop ceiling.

---

## POCKETHANDS_MCP_PRIVACY_AND_ISOLATION

### T-MP-27 — verify `on_event` lifecycle hooks fire under the app's custom `lifespan`

**Observed (2026-05-28, iter-033).** T-MP-27 wires
`start_background_reconciler(app)` / `stop_background_reconciler(app)` into
`.pockethands-patches/v0/openhands/app_server/app.py`, gated behind
`OH_PER_USER_RECONCILER_ENABLED` (default `0`). Those two functions (T-MP-26)
register their work via `@app.on_event("startup")` / `@app.on_event("shutdown")`.
But `app.py` constructs the FastAPI app with an explicit
`lifespan=combine_lifespans(...)` (line ~54). In Starlette, when a custom
`lifespan` context is supplied, the `on_startup`/`on_shutdown` handler lists
(which `on_event` appends to) are **only consulted by the default lifespan** —
a custom lifespan can therefore bypass them, so the reconciler loop may never
actually spawn at runtime even with the flag set to `1`.

**Why it didn't fit this PRD.** T-MP-27 is a narrowly-scoped wiring task; the
`on_event`-based design lives in T-MP-26, which is already merged + unit-tested
(against a fake app that fires its registered handlers directly, so the test
does not exercise the real custom-lifespan path). The feature is dark by
default (`OH_PER_USER_RECONCILER_ENABLED=0`), so nothing ships active. Rewriting
T-MP-26 to register the loop via a lifespan-context (so it composes with
`combine_lifespans`) would exceed T-MP-27's scope.

- [ ] **[medium] Confirm the reconciler loop actually starts under the custom
  lifespan, or migrate `start_/stop_background_reconciler` to a lifespan-context
  that `combine_lifespans` can stack.**
  - **Where:** `.pockethands-patches/v0/openhands/server/mcp_catalog/background_reconciler.py`
    (the `@app.on_event` hooks) + `app_server/app.py` (`combine_lifespans`).
  - **Verify:** with `OH_PER_USER_RECONCILER_ENABLED=1`, boot the real app on
    WSL and confirm the `background reconciler task spawned` log line appears
    on startup and `background reconciler task cancelled` on shutdown. If it
    does NOT, refactor the hooks into an `@asynccontextmanager` lifespan and add
    it to the `lifespans` list before `FastAPI(lifespan=...)` is constructed.
  - **When:** before Joseph flips the kill-switch to `1` during deploy.

---

## T-MP-30 — `HttpWindowsBridgeCaller` (Marionette AVD lifecycle over REST)

Adding the real `WindowsBridgeCaller` (`per_user_category_c_actions.py`) surfaced
two gaps between the caller contract and the deployed windows-bridge
(`windows_bridge/main.py`). Both are out of THIS PRD's whitelist (the bridge dir
is not in §10) and are dark by default (`OH_PER_USER_RECONCILER_ENABLED=0`), so
they ship inert; flagged here so opt-out cleanup + port allocation are sound
before Joseph flips the kill-switch.

- [ ] **[medium] Add a `POST /avd/delete {user_safe_id}` endpoint to the
  windows-bridge.** `HttpWindowsBridgeCaller.delete_avd` POSTs to `/avd/delete`
  (mirroring `/avd/clone`), but the bridge has no such route today — so opt-out
  of Marionette removes the container yet leaves the per-user AVD + snapshots on
  the Windows host (a storage leak; RC3c records the delete failure as
  non-fatal). Add the route (rmtree the `AVD_<uid>_Pixel6API34.avd` dir + `.ini`,
  idempotent — 200 if already absent).
  - **Where:** `windows_bridge/main.py` (out of MCP_PRIVACY whitelist — separate PR).
  - **When:** before relying on Marionette opt-out reclaiming Windows-host disk.

- [ ] **[medium] Let the windows-bridge own adb console-port allocation and
  return it from `/avd/clone`.** The clone response carries only
  `{avd_name, cloned}`, so `HttpWindowsBridgeCaller.clone_avd` derives a
  deterministic even port in [5554, 5680] from a sha256 of `user_safe_id`
  (64 slots → birthday-bound collision risk). The client already prefers a
  server-supplied `adb_port` field if present — add it to `AvdCloneResponse` and
  allocate authoritatively (track in-use ports, pick the lowest free even slot).
  - **Where:** `windows_bridge/main.py` `AvdCloneResponse` + clone handler.
  - **When:** before >~16 concurrent Marionette users (collision odds climb).

---

## POCKETHANDS_MCP_PRIVACY_AND_ISOLATION — T-MP-42 final triage pass

**Source.** T-MP-42 (2026-05-28, iter-047) is the PRD's closing pass over this
file (PRD §8, Definition-of-Done #9). It does two things: (a) confirms every
deferred/"expensive" item surfaced while executing the PRD already has a
triaged `[high]`/`[medium]`/`[low]` row, and (b) adds rows for the items DoD #9
names by hand that did not yet have one. No new engineering was done here — this
is documentation triage only.

### Triage index (every deferred item this PRD produced)

| Urgency | Item | Filed under |
| --- | --- | --- |
| medium | Reconciler loop must start under the custom `combine_lifespans` (T-MP-27) | §…ISOLATION → "T-MP-27" above |
| medium | Add `POST /avd/delete` to the windows-bridge (Marionette opt-out AVD reclaim) | §"T-MP-30" above |
| medium | Windows-bridge owns adb console-port allocation, returns it from `/avd/clone` | §"T-MP-30" above |
| medium | Standalone `SubmitNewScreen` GoRoute needs a `Scaffold` wrapper (T-MP-17) | §…ISOLATION → "T-MP-17" above |
| medium | Container-styled cards → M3 `Card` on the two catalog screens (T-MP-9) | §…ISOLATION → "T-MP-9" above |
| medium | **Real-emulator AVD clone smoke** (Joseph E2E) | NEW — below |
| medium | **Multi-user concurrent E2E** (Joseph E2E) | NEW — below |
| low | Status-dot semantic colors via a `ThemeExtension` (T-MP-9, §3.UX item-4 exemption) | §…ISOLATION → "T-MP-9" above |
| low | Detail-header still shows raw docker status for admins (T-MP-9) | §…ISOLATION → "T-MP-9" above |
| low | Community MCPs `TabBar` crowds at 360dp when admin (3 tabs) (T-MP-18) | §…ISOLATION → "T-MP-18" above |
| low | Run the Marionette image build on WSL + capture the log (T-MP-22) | §…ISOLATION → "T-MP-22" above |
| low | **Sentinel ensure-prefix endpoint shape uncertainty** (obsolete under cat-C) | NEW — below |
| low | **Delete the now-orphaned `capacity.py`** (dead after the A→C promotion) | NEW — below |

> Note: T-MP-20 (Marionette Dockerfile dry-run) recorded **no follow-up owed**
> — the dry-run was clean and there was no drift, so it is intentionally not a
> row above.

### NEW rows added by this final pass

- [ ] **[low] Sentinel `ensure_prefix` endpoint shape uncertainty — RESOLVED /
  obsolete under cat-C (recorded for DoD #9 completeness, no action owed).**
  - **Background:** the original MCP-isolation design routed Sentinel through a
    shared cat-A container and an `HttpSentinelCaller.ensure_prefix(...)` call to
    namespace each user's projects by a `github-<id>` prefix. The endpoint's
    request/response shape was never finalised, so it was carried as an open
    question. The 2026-05-27 Joseph directive promoted **all 6 MCPs to category
    C** (one container per opt-in user — PRD Problem C / §7.2 note / T-MP-31).
  - **Why no action is owed:** under cat-C every user gets their OWN Sentinel
    container with its OWN SQLite DB, so there is nothing to "prefix" — isolation
    is by construction. PRD AC-PU-2 and T-MP-31 both retire the caller
    explicitly ("the Sentinel `ensure_prefix` caller is no longer needed"). No
    `HttpSentinelCaller` was built; `per_user_category_c_actions._sentinel_config`
    just runs a plain per-user container. This row exists only so DoD #9's named
    item is traceable to its resolution.
  - **If cat-A ever returns** (PRD §12 says it won't): re-spec the endpoint shape
    on `sentinel_proxy/` before wiring a caller.

- [ ] **[medium] Real-emulator AVD clone + boot smoke for Marionette (Joseph E2E,
  post-deploy).**
  - **Why deferred:** Ralph's standing E2E policy (guardrails 2026-05-27) bars it
    from `flutter install`, ADB taps, live emulator boots, and real Windows-host
    AVD clones. T-MP-23 verified the catalog row in code (screenshot-DEFERRED);
    the AVD lifecycle itself can only be exercised against the deployed
    windows-bridge with a built `AVD_TEMPLATE_Pixel6API34`.
  - **Action (Joseph, after the `MARIONETTE_DEPLOY_RUNBOOK.md` deploy):** with the
    bridge up and the template AVD built, opt one user into Marionette, confirm
    the bridge clones `AVD_<uid>_Pixel6API34`, the emulator boots, and
    `oh-mcp-marionette-<uid>` reaches `/health`; then opt out and confirm the AVD
    + container are reclaimed (this is also gated by the `/avd/delete` gap filed
    under "T-MP-30" above).
  - **Where the checklist lives:** the step-by-step is written for Joseph in
    `docs/test-reports/2026-05-27-mcp-privacy-joseph-e2e-script.md` (produced by
    T-MP-47).

- [ ] **[medium] Multi-user concurrent end-to-end run of the per-user reconciler
  against real docker (Joseph E2E, post-deploy).**
  - **Why deferred:** PRD §9 + standing E2E policy keep real-docker provisioning
    and multi-user concurrency out of the Ralph loop. In-loop coverage is the
    synthetic two-user `DockerRunner`-stub smoke (T-MP-33/34/35/46, AC-PU-4) plus
    the `OH_PER_USER_RECONCILER_ENABLED=0`-by-default kill-switch — nothing ships
    active until Joseph flips it.
  - **Action (Joseph, after deploy):** flip `OH_PER_USER_RECONCILER_ENABLED=1`,
    have ≥2 real users opt into overlapping MCP sets, and confirm per-user
    containers + named volumes appear with no cross-talk, the tick is idempotent
    across 3 cycles, and opt-out reclaims resources per each YAML's
    `cleanup_on_optout.strategy`.
  - **Where the checklist lives:** `docs/test-reports/2026-05-27-mcp-privacy-joseph-e2e-script.md`
    (T-MP-47).

- [ ] **[low] Delete the orphaned `capacity.py` (dead after the cat-A→cat-C
  promotion).**
  - **Where:** `.pockethands-patches/v0/openhands/server/mcp_catalog/capacity.py`
    (`enforce_capacity` / `apply_capacity_statuses` / `load_capacity_ceilings`).
  - **Observed (T-MP-9d, iter-021):** the `max_concurrent_users` ceiling was
    removed from every YAML, and T-MP-9d rewrote `test_marionette_capacity.py` to
    assert *no* software cap. `git grep` confirms `capacity.py` now has **zero
    real importers** — the only remaining reference is a docstring mention in the
    rewritten test. The module is dead code.
  - **Why it didn't fit this PRD:** deleting a module (vs. the YAML/test edits
    T-MP-9d was scoped to) is a separate cleanup, and leaving it in tree for one
    cycle keeps git-blame archaeology intact. Low urgency — it ships inert.
  - **Suggested fix:** delete `capacity.py` and the docstring reference in
    `test_marionette_capacity.py`; confirm `pytest tests/mcp_catalog/` stays
    green.

- [ ] **[low] Orphan sandbox container archival + GC on account merge
  (LOGIN_WITH_EITHER §4.1 / §10).**
  - **Background:** `POST /api/v1/auth/linked-providers/merge` with
    `strategy=migrate_into_current` (T-LE-S23) migrates the orphan account's
    on-disk data (chats / settings / profiles / rules / MCP opt-ins /
    notifications / audit trees) into the canonical user's dir and preserves the
    orphan dir at `<orphan>.merged-<ts>/`. Per PRD §4.1 the orphan's **sandbox
    container is deliberately NOT migrated** — the canonical user's sandbox
    stays; the orphan's must be stopped + archived (`docker rename` to
    `<name>.merged-<ts>` and left exited, never re-started).
  - **Why deferred:** sandbox lifecycle touches a running container the orphan
    device might still be connected to, so it is a separate PRD (PRD §4.1
    explicit: "out of scope for this PRD — docs/follow_ups.md entry instead").
    The migrate code touches only the per-user state dir, never docker.
  - **Action (future PRD):** (a) on merge, `docker rename`/stop the orphan's
    sandbox to `<name>.merged-<ts>`; (b) add a weekly admin command
    `--gc-merged-orphans-older-than 90d` to reclaim archived dirs + containers
    (PRD §4.2). Until then archived orphan dirs accumulate (preserved by
    design — never auto-deleted).

- [ ] **[low] Unlink endpoints should delete the identity-alias row, not just
  the provider-token block (LOGIN_WITH_EITHER §0 Scenario D).**
  - **Background (T-LE-S27, iter-028).** `DELETE /api/v1/auth/linked-providers/github`
    was implemented "symmetric to the existing `DELETE /gitlab`" — both remove
    only the provider's block from `provider_tokens.json` (via
    `provider_token_store.delete_provider_token`). The pre-alias-era `DELETE
    /gitlab` predates the identity-alias table and never touched it, so for
    symmetry `DELETE /github` matches that behaviour and leaves any alias row in
    place.
  - **Observed gap.** PRD §0 Scenario D specifies that unlinking a secondary
    provider should ALSO "delete the alias row" so a later sign-in with that
    provider creates a fresh account instead of silently auto-relinking into the
    canonical. Today, unlinking a secondary (e.g. a GitLab-primary user unlinks
    their linked GitHub) removes the token block but keeps the alias row
    `github:<id> → gitlab:<canonical>`, so re-signing-in via GitHub still
    resolves back into the same canonical account. This is a per-account
    UX/semantics gap, NOT a cross-user isolation bug — the stale alias only ever
    points to the user's own canonical.
  - **Why it didn't fit this PRD task.** T-LE-S27's directive is "symmetric to
    the existing `DELETE /gitlab`", and adding alias-row removal to only
    `/github` would make the two endpoints asymmetric. The correct fix touches
    BOTH endpoints together (and is its own behavioural change with its own
    tests), so it is deferred rather than bolted onto one side here.
  - **Suggested fix (future task).** In BOTH `unlink_github` and `unlink_gitlab`,
    after deleting the token block, call `identity_aliases.unlink(<provider>:<id>)`
    for the alias row whose key matches the unlinked provider AND whose canonical
    is the caller's own `sub` (never another user's). Add tests asserting the row
    is gone and a subsequent sign-in via that provider mints a fresh self-canonical
    JWT (PRD §0 Scenario D). Keep the primary-provider refusal (§1.2) intact.

- [ ] **[low] Flutter "Link GitHub" affordance for a GitLab-primary user
  (LOGIN_WITH_EITHER §5.4 / AC-F4).**
  - **Background (T-LE-F4, iter-035).** The symmetric Linked-Providers screen now
    renders either provider as the primary. For a GitLab-primary user whose GitHub
    is NOT yet linked, the GitHub row shows "Not linked" but has **no Link button**:
    the Flutter side only has a `GitlabLinkService` (`linkGitlab()`), there is no
    `github_link_service.dart` / `linkGithub()` yet. The server side already ships
    the symmetric `POST /auth/github/link/start` + `/auth/github/link/callback`
    (T-LE-S17), so the gap is purely client-side.
  - **Why it didn't fit this PRD task.** T-LE-F4 is scoped to the screen
    (symmetric rows + primary marker + unlink rules). Building a full GitHub OAuth
    link flow (a `flutter_web_auth_2` service mirroring `gitlab_link_service.dart`
    plus a controller `linkGithub()`) is its own task with its own tests, not a
    screen change.
  - **Suggested fix (future task).** Add `github_link_service.dart` mirroring
    `gitlab_link_service.dart` (point at `/auth/github/link/start`), a
    `linkGithub()` on `LinkedProvidersController`, and wire a "Link GitHub" button
    into the not-linked GitHub secondary row in `linked_providers_screen.dart`
    (`_ProviderRow._buildTrailing`).

- [ ] **[high] Onboarding "Sign in with GitLab" button is rendered but
  permanently disabled (LOGIN_WITH_EITHER §0 / AC-F1 / AC-F2).**
  - **Observed (T-LE-P5 UI audit, iter-044).** In
    `pockethands/lib/features/onboarding/steps/github_signin_step.dart` the
    GitLab `_SignInButton` is built with `status: SignInStatus.idle` and
    `onPressed: null` (a hard-coded stub from T-LE-F1), so the button shows but
    can never be tapped. Meanwhile `OnboardingController.signInWithGitLab()`
    **already exists** (`onboarding_controller.dart:317`, added by T-LE-F2). The
    two halves were never connected, so the headline "sign up / sign in with
    GitLab from onboarding" path is unreachable from the UI even though both the
    server endpoint (`/auth/gitlab/login`, T-LE-S10) and the client handler
    exist.
  - **Why it didn't fit this PRD task.** T-LE-P5 is a §3.UX *visual* audit pass
    whose charter is explicitly "small/contained changes only — no logic
    changes"; wiring a button's `onPressed` to a controller method is a logic
    change. T-LE-F1 (render buttons) and T-LE-F2 (add the controller method)
    are both already checked, so neither can be reopened here. The gap falls
    between them.
  - **Suggested fix (future task / one-line wiring + test).** In
    `github_signin_step.dart`, pass the GitLab button `status: state.signInStatus`
    and `onPressed: state.signInStatus == SignInStatus.signingIn ? null :
    controller.signInWithGitLab` (mirroring the GitHub button at lines 56-64).
    Add a widget test asserting the GitLab button is enabled when the provider
    is configured and that tapping it invokes `signInWithGitLab`.

- [ ] **[medium] `oauth_hardening` suite has 4 reds caused by the
  out-of-band OAuth-success-interstitial fix + a missing test dep
  (discovered during LOGIN_WITH_EITHER T-LE-X2 DoD verification, iter-046).**
  - **Observed (iter-046).** Running
    `pytest .pockethands-patches/v0/tests/oauth_hardening/` under `.venv-ralph`
    gives `4 failed, 55 passed`. These are NOT in the LOGIN_WITH_EITHER §5 file
    whitelist (they belong to the separate OAuth-hardening / T-OH effort), and
    they are NOT caused by login-with-either code — they reproduce independently
    of the auth_aliases changes. Two distinct root causes:
    - **Stale `302`→`200` assertions (×2):**
      `test_refresh_tokens.py::test_callback_returns_refresh_in_redirect` and
      `test_state_ttl.py::test_github_login_uses_configured_ttl` both still
      `assert resp.status_code == 302` on the GitHub *login callback*. Commit
      `6f7a275` ("fix(auth): OAuth callback success interstitial") deliberately
      changed that callback to a **200 HTML interstitial** (deeplink moved from
      the `Location` header into the `<meta http-equiv="refresh">` body) to fix
      an Android-Chrome orphaned-tab bug. That commit added the new
      `test_success_interstitial.py` but did not update these two sibling
      oauth_hardening tests. (The same staleness in this PRD's *own*
      `tests/auth_aliases/` login-callback tests WAS fixed in T-LE-X2 / iter-046
      — 6 tests updated to parse the deeplink from the interstitial body.)
    - **Missing `python-multipart` dep (×2):**
      `test_friendly_retry.py::test_restart_good_redirect_302s_to_login` and
      `::test_restart_validates_redirect` fail with
      `AssertionError: The python-multipart library must be installed to use
      form parsing` from Starlette — an environment gap in `.venv-ralph`, not a
      code defect.
  - **Why it didn't fit this PRD task.** T-LE-X2 is the LOGIN_WITH_EITHER
    closing task; its DoD-binding suite is `tests/auth_aliases/` (now 95/95
    green). Editing the T-OH suite's tests or installing test deps from a
    closing task is cross-PRD scope creep — the T-LE-X1 closing review likewise
    scoped strictly to the §5 whitelist and excluded cross-PRD drift.
  - **Suggested fix (future task).** Mirror the T-LE-X2 fix on the two stale
    oauth_hardening callback tests (assert `200` + parse the deeplink from the
    `<meta refresh>`, HTML-unescaped). Separately, add `python-multipart` to the
    test/dev dependency set used by `.venv-ralph` (Starlette `TestClient` form
    parsing needs it).

- [ ] **[low] Pre-existing `gitlab_oauth` isolation test failure
  (T-GL effort, not LOGIN_WITH_EITHER).**
  - **Observed (iter-046, also logged in `.ralph/guardrails.md` 2026-05-28
    11:52).** `tests/gitlab_oauth/test_linked_providers_isolation.py::
    test_full_audit_link_a_link_b_get_each_delete_a_get_b` fails with a
    `FileNotFoundError` on `users/github:222/provider_tokens.json`
    (`1 failed, 291 passed, 1 skipped`). It reproduces identically with all
    login-with-either files removed, so it is a pre-existing T-GL router test
    un-skipped only because `fastapi` is present in `.venv-ralph`.
  - **Why it didn't fit this PRD task.** Out of the LOGIN_WITH_EITHER §5
    whitelist and not caused by this PRD; flagged as a separate follow-up per
    the standing guardrail rather than blocking the close.
  - **Suggested fix (future task).** Investigate the fixture/seed gap in the
    T-GL `linked_providers` audit test (the test expects a
    `provider_tokens.json` that its own setup does not create).

### 2026-05-28 — WSL deploy v22 follow-ups (post-deploy)

- [ ] **Rotate `GITHUB_OAUTH_CLIENT_SECRET`** — leaked during a Cursor session inventory probe (Claude's mistake — should have filtered `cut -d= -f1`). Regenerate at https://github.com/settings/applications → paste into `/home/claude/openhands-app.env` → `systemctl --user restart openhands-app`.
- [ ] **Rotate `OPENHANDS_JWT_SECRET`** — leaked same incident. `openssl rand -hex 64` → paste → restart. All users re-sign-in.
- [ ] **Run T-DV-P8B checklist** at `docs/test-reports/2026-05-28-wsl-deploy-v22-joseph-smoke-script.md`.
- [ ] **Build + install Flutter release-APK** — `cd pockethands && flutter build apk --release --split-per-abi`. Bump `version: 0.x.y+(N+1)` in `pubspec.yaml` first.
- [ ] **Multi-user gate T-D2** (per `POCKETHANDS_REMAINING_WORK_PLAN.md`) — requires 2 accounts; pair with the §5 multi-user step in T-DV-P8B.
- [ ] **Anthropic Console OAuth client registration** — when ready, register at https://console.anthropic.com, set `kAnthropicConsoleOauthEnabled=true` in the Flutter source, rebuild APK.
