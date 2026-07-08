---
tags: [project-doc, pockethands, install-hub, prd, web-install, apk-install, flavors, icons]
date: 2026-07-09
status: planned
---
# GoCode Install Hub — TestFlight-Style Install/Open Page (PRD)

> **Homer PRD.** Test-and-fix contract applies: implement → test → fix → re-test until green.
> Same environment/conventions as `docs/GOCODE_FULL_E2E_TEST_AND_FIX_PRD_2026-07-07.md`
> (physical device `RF8R11D6J9T` preferred, Marionette for live E2E, a/b split convention
> for live-device legs, WSL redeploys are HUMAN steps — done bar for server work is code +
> tests in `.pockethands-patches/v0/`).

## 1. Problem / operator intent (verbatim requirements)

Today the app-bar "Install / Open" action opens a bottom sheet (`WebBuildSheet` /
`ApkBuildSheet`) directly. The operator wants this replaced with a **whole new page**
(the "Install Hub") that works like the **TestFlight / App Store install list**:

- Lists every installable target found in the repo: **websites AND apps** — and for
  apps, **every flavour/variant** as its own row.
- Each row: **app icon on the LEFT** (real launcher icon for apps; favicon for
  websites), **name + short description in the MIDDLE**, and a **button on the
  RIGHT** — `Install` when not installed, `Open` when installed (both may coexist
  over time: after install, `Open` shows but other rows remain installable).
- **One flavour → no questions asked**, just install it. **2+ flavours → list them
  ALL on the page**, each with its own icon + install button (NO extra "pick a
  flavour" dialog).
- Pressing Install shows progress **on the same page** (inline slider/dialog), but it
  MUST be **dismissable/hideable** — the user can navigate away, use other features,
  even background the whole phone app (open YouTube etc.) and the install/deploy
  **keeps running** (server-side jobs keep going; Android client work continues via
  the existing background-jobs pattern; iOS can't install apps — web-only there).
- Returning to the page (or tapping the obvious in-progress indicator) re-attaches
  to live progress **instantly**. When done, the row flips to `Open` immediately.

## 2. Prior art to REUSE (do not reinvent)

- **Background jobs**: `pockethands/lib/features/web_install/background_jobs_provider.dart`
  (drift-backed, survives restart) + `resumeDeployId`/`resumeBuildId` re-attach in
  `WebBuildSheet` / `ApkBuildSheet`. The Hub reuses these; it must NOT invent a second
  job registry.
- **Deploy/build sheets**: keep `WebBuildSheet`/`ApkBuildSheet` as the inline progress
  UI (they are being made dismissible + stall-aware + cancellable by the current run's
  BUGA-1/2/3 tasks). The Hub embeds/opens them per row.
- **Server SSE + deploy endpoints**: `web_build_service.dart`, `web_deploy.py`,
  `apk_build_flow.py` — unchanged contracts; extend only where §4 says so.
- **Fastlane project reference logic** (read these files before designing —
  `/Users/bigsms/src/Projects/Fastlane/backend/src/icon.ts` and `flavours.ts`; they are
  battle-tested):
  - **Flavour detection (Flutter)**: source of truth `shorebird.yaml` `flavors:` keys
    cross-checked against `lib/main_<key>.dart` existence (filters junk schemes);
    fallback = union of Android `productFlavors` (regex-parsed from
    `android/app/build.gradle[.kts]`, brace-walking, capturing per-flavour
    `applicationId`/`versionName`/`versionCode`) and shared Xcode schemes with a
    matching entrypoint; no flavours → single synthetic `default` variant.
  - **Flavour detection (native Android)**: `productFlavors` from `app/build.gradle[.kts]`.
  - **Flavour detection (native iOS)**: shared `.xcscheme` names, junk-filtered
    ("* copy", "Runner"); ≤1 scheme → default variant.
  - **Icon extraction**: pick the **largest PNG by pixel area read from the IHDR
    header only** (never decode pixel data; byte-size tiebreak). Launcher-name-aware:
    `ic_launcher` > `ic_launcher_round` > `ic_launcher_foreground` (foreground layer
    renders cropped — last resort), so splash art in mipmap buckets can never
    masquerade as the icon. Per-flavour: `assets/<TitleCaseFlavour>/AppIcon*.png`
    first (flutter_flavorizr convention), then `android/app/src/<flavour>/res/mipmap-*`
    (flavour source set OVERRIDES main), then `ios/Runner/Assets.xcassets/<flavour>AppIcon.appiconset`,
    then the main launcher. Native Android with productHint: match hint tokens
    (longest first) against `app/src/<flavour>/` source sets.
  - **Websites**: favicon — try `<repo web root>/favicon.ico|png`, `public/favicon.*`,
    `web/favicon.png` (Flutter web), then parse `index.html` `<link rel="icon">`;
    fallback = monogram avatar of the site name.

## 3. Scope split — server vs client

**Server (python overlays in `.pockethands-patches/v0/`, tests = done bar):**
- S1. `GET /api/v1/install/targets?repo=...&git_provider=...&ref=...` — scan the
  (already-cloned or shallow-cloned) repo and return the install-target manifest:
  `[{kind: web|apk, moduleDir, name, description?, flavours: [{key,label,applicationId?,entrypoint?}], iconToken?}]`.
  Port the Fastlane detection strategy (shorebird→entrypoint cross-check, gradle
  productFlavors brace-walk parser, xcscheme scan, junk filter, default variant).
  Reuse `make_command_runner` (which now has `GIT_TERMINAL_PROMPT=0` + closed stdin).
- S2. `GET /api/v1/install/icon?repo=...&flavour=...&moduleDir=...` — resolve + return
  the icon PNG (or 404). Port the Fastlane icon resolution order + largest-PNG-by-IHDR
  rule. Cache per repo+sha. For websites return the favicon (or 404 → client monogram).
- S3. APK build endpoint accepts `flavour` + `entrypoint` params
  (`--flavor <key> -t lib/main_<key>.dart` for Flutter; `assemble<Flavour>Release`/Debug
  for native) so each flavour row installs ITS binary with ITS applicationId.

**Client (Flutter):**
- C1. New route `InstallHubScreen` (per §4). App-bar Install/Open action navigates
  HERE instead of opening a sheet/dialog directly.
- C2. Row model + providers: fetch targets manifest, join with `installed_targets`
  drift table (exists) + `background_jobs` (exists) to compute per-row state:
  `installable | installing(progress) | installed(open) | update-available`.
- C3. Icons: `Image.network` against S2 with disk cache; graceful monogram fallback.
- C4. Inline progress: tapping Install opens the (now-dismissible) build sheet for
  that row; dismiss = auto-background (BUGA-1 behaviour); the row shows a live
  progress badge driven by `runningBackgroundJobsForRepoProvider`; page re-entry
  re-attaches instantly.
- C5. Android backgrounding: verify install/deploy continues while app is backgrounded
  (server does the work; on return the job row + SSE re-attach). For the APK
  device-install step, if the app was backgrounded mid-install-prompt, surface a
  notification/affordance to complete it. iOS: web targets only; hide APK rows.

## 4. UX spec — the Install Hub page

- Header: repo name + ref + a subtle "what's installable" refresh action.
- Sections: **Websites** first, then **Apps** (one row per flavour; single default
  flavour renders ONE row with the app's plain name).
- Row layout (TestFlight-style): 56dp rounded-square icon | name (flavour label
  appended when ≥2 flavours: "BusMinder — Parent") + one-line description/module dir
  | trailing button `Install` / `Open` / progress ring with % when installing.
- In-progress affordance is GLOBAL: while any job runs for the repo, the app-bar
  action shows an animated badge from anywhere in the project; tapping returns to the
  Hub and auto-scrolls to the running row.
- Instant feedback: button press → row flips to progress state in <100ms (optimistic)
  while the server call happens.
- After success: web rows → `Open` launches the live URL; APK rows → `Open` launches
  the installed app (intent by applicationId — per-flavour!). Other rows stay
  installable.
- Failures: row shows error chip; tap → existing "Send to AI" self-heal card.

## 5. Task list (tracker seeds — keep each independently verifiable)

- [ ] T1 — Server: targets manifest endpoint (S1) + unit tests (fixture repos:
  flutter+shorebird 3-flavour, native android 2-flavour, plain web, mixed).
- [ ] T2 — Server: icon endpoint (S2) + unit tests (largest-PNG IHDR rule,
  launcher-name preference, flavour override beats main, favicon fallback, 404 path).
- [ ] T3 — Server: flavour-aware APK build params (S3) + tests.
- [ ] T4 — Client: InstallHubScreen skeleton + navigation rewire from the app-bar
  action + widget tests (sections render from a scripted manifest).
- [ ] T5 — Client: row state machine (C2) + widget tests (installable/installing/
  installed/update; single-flavour = one row, no dialog; 2+ flavours = N rows).
- [ ] T6 — Client: icons with cache + monogram fallback (C3) + widget tests.
- [ ] T7 — Client: inline progress + dismiss/background/re-attach on the Hub (C4)
  + widget tests (reuses BUGA-1/2/3 behaviours — do NOT duplicate them).
- [ ] T8 — Client: global in-progress badge + auto-scroll (C4) + widget tests.
- [ ] T9 — Android background-continuation verification (C5) — a/b split: code-path
  widget/unit tests (a) + live-device Marionette leg (b, HUMAN class if budget-bound).
- [ ] T10 — E2E on device: real repo with ≥2 flavours installs the CORRECT flavour
  binary (applicationId assert via `adb shell pm list packages`), web row deploys +
  opens. (HUMAN class allowed per convention.)

## 6. Non-goals / guardrails

- iOS app installs (impossible) — web targets only on iOS.
- Do NOT break the existing sheets' contracts (`WebDeployOutcome`, resume ids,
  background job registry) — the Hub composes them.
- No new job registry, no polling loops where SSE exists.
- Server scans are STRICTLY read-only on the cloned tree (Fastlane guardrail D9).
- Icon endpoint must never decode full PNG pixel data (IHDR header reads only).
