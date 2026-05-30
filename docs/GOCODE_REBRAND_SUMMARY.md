# GoCode Rebrand — Summary (PocketHands → GoCode, frontend-only)

**Status:** Complete (Ralph loop, branch `ralph/20260530-222925`)
**PRD:** [`docs/GOCODE_REBRAND_PRD_2026-05-30.md`](./GOCODE_REBRAND_PRD_2026-05-30.md)
**Scope:** `pockethands/` Flutter mobile client only
**Date completed:** 2026-05-31

---

## 0. TL;DR

The user-visible product **brand** was renamed from **PocketHands** (and the old
"PH" mark) to **GoCode** across the Flutter app — titles, onboarding, settings,
share sheet, launcher/adaptive icon, and splash. Every wire-level identifier
(package name, bundle id, applicationId, deep-link scheme, server domain) was
left **byte-for-byte unchanged** so sign-in, deep links, imports, and push keep
working for existing testers. This was a cosmetic/brand pass only — no backend or
OpenHands Python changes.

---

## 1. What changed (user-visible brand surfaces)

All of the following now read **GoCode** instead of PocketHands:

- **App-bar / screen titles** across the app.
- **Onboarding / welcome copy** and the **server-URL onboarding step**.
- **Settings "About" dialog**.
- The **"GoCode Docs"** tile (formerly "PocketHands Docs").
- The **share-intake screen title**.
- **`pubspec.yaml` `description:`** — updated to the GoCode tagline. Branding
  comments no longer reference "PH".
- **`pubspec.yaml` `adaptive_icon_background`** — updated to the new GoCode
  background color.
- **Android** `android:label="GoCode"` (AndroidManifest).
- **iOS** `CFBundleDisplayName = GoCode` (Info.plist).
- **Launcher / adaptive icon source art** — new `assets/branding/gocode_logo.svg`
  renders a `>_`-style GoCode mark and contains **no "PH"**.
- **`tool/generate_branding.py`** — rewritten to produce the GoCode mark (no "PH"
  in the generated PNGs); the four source PNGs were regenerated and committed.

Verification baked into the tracker / acceptance checklist:

- `rg -i 'pockethands' pockethands/lib pockethands/test` leaves **no user-visible
  string or symbol** naming the old product (only the intentional
  `package:pockethands/` imports and `name: pockethands` remain — see §2).
- `rg 'PocketHandsApp' pockethands/` → **zero** results.
- `flutter analyze` clean; `flutter test` **green** (assertions updated to the new
  brand strings).

---

## 2. What intentionally did NOT change (identifiers — off-limits)

These were deliberately left **byte-identical**. Renaming any of them would
silently break login / deep links / imports / push, and there is no sandbox test
that would catch it:

| Identifier | Where | Why it must stay |
| --- | --- | --- |
| `name: pockethands` | `pubspec.yaml` | Dart package name; renaming breaks every `package:` import. |
| `package:pockethands/…` | all Dart imports | Same package-name dependency. |
| `com.jeltechsolutions.pockethands` | Android applicationId + namespace + Kotlin package + dir path | Changing it orphans existing installs / signing. |
| `PRODUCT_BUNDLE_IDENTIFIER` | iOS (Runner) | Same — identity of the app on the store. |
| `oh://` | deep-link URL scheme (AndroidManifest + iOS `CFBundleURLSchemes`) | The server OAuth callback redirects to `oh://`; renaming breaks sign-in. |
| `oh.jeltechsolutions.com` | server domain (everywhere) | The live backend. A GoCode domain ships later, separately. |
| `android/app/src/main/kotlin/com/jeltechsolutions/pockethands/` | Kotlin package dir | Tied to the applicationId/namespace above. |

The **OpenHands Python backend** was not touched at all — this rebrand is the
Flutter app under `pockethands/` only.

---

## 3. Remaining manual release steps (post-loop, human / Flutter host)

The in-sandbox loop regenerated the SVG, the source PNGs, and the generator, but
the full platform icon/splash fan-out needs a real Flutter toolchain host. Before
the next release, a human must:

1. **Run the launcher-icon + splash fan-out on a Flutter host** — e.g.
   `dart run flutter_launcher_icons` and `dart run flutter_native_splash:create`
   from the regenerated source art — then verify the icon and splash on a real
   device. (Do **not** hand-edit generated mipmap PNGs.)
2. **Update the App Store / Google Play listing** copy and screenshots to GoCode.
3. **Submit the next TestFlight / Play build.**

---

## 4. Pointers

- Spec: [`docs/GOCODE_REBRAND_PRD_2026-05-30.md`](./GOCODE_REBRAND_PRD_2026-05-30.md)
  (§2 scope, §3 identifier verification list, §6 manual steps).
- Acceptance checklist + per-task history: `.ralph/tracker.md`, `.ralph/journal.md`.
- Standing identifier guardrail: the `GOCODE_REBRAND` seed rule in
  `.ralph/guardrails.md`.
