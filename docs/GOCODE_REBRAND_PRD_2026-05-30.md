# PRD — Rebrand "PocketHands" → "GoCode" (frontend + branding)

**Codename:** `GOCODE_REBRAND`
**Author:** Claude (Opus 4.8) for Joseph
**Date:** 2026-05-30
**Target loop:** Ralph (queueable)
**Status:** Ready to queue

---

## 0. TL;DR for the runner

Rename the product from **PocketHands** to **GoCode** everywhere the *user*
can see it, plus a full visual rebrand (app icon, splash, adaptive icon,
wordmark) replacing the current **"PH"** teal mark with a new **"GoCode"**
identity. This is a **frontend-only** task: the Flutter app under
`pockethands/` and its branding/asset pipeline. **Do NOT touch the backend
(OpenHands Python server, WSL, Caddy, OAuth).** The public server URL stays
`https://oh.jeltechsolutions.com` for now — a dedicated GoCode domain comes
later, so the rename must NOT hardcode any new domain.

Take your time. Search the **entire** `pockethands/` tree. This must be done
**properly and completely** — no half-renamed strings, no stale "PH" icon
shipped, all tests updated and green.

---

## 1. The name decision (already made — do not re-litigate)

- **Product / display name:** `GoCode` (one word, camel-case G + C).
- **Spoken/marketing:** "GoCode".
- **Monogram / short mark:** `GC` (replaces `PH`).
- **Tagline (where one is needed):** "Code, from anywhere." (optional; only
  use where the old copy had a tagline-shaped slot — do not invent new copy
  slots).

Rationale (for context, not for debate): one word gives a clean `GC`
monogram, reads well as a wordmark, and is domain-ready (`gocode.*`) for the
future custom domain. Do not use "Go Code" with a space anywhere.

---

## 2. Scope & hard boundaries

### IN SCOPE (do all of this)
1. Every **user-visible string** containing "PocketHands" / "Pockethands" /
   "PH" (as a brand mark) in the Flutter app under `pockethands/`.
2. The **app launcher icon**, **adaptive icon** (Android), **splash screen**
   (light + dark), and any in-app logo/wordmark widget.
3. The **branding generator** (`tool/generate_branding.py`) + the committed
   source PNGs + the new SVG master (see §5).
4. Platform **display names**: Android `android:label`, iOS
   `CFBundleDisplayName` / `CFBundleName`.
5. All **tests** that assert on the old name/strings (so the suite stays
   green).
6. Internal **Dart class name** `PocketHandsApp` → `GoCodeApp` (cosmetic but
   user-adjacent via window title; rename consistently across lib + tests).
7. Code comments that name the product, **only where cheap/obvious** — these
   are low priority; do them if easy, never let them block the real work.

### OUT OF SCOPE (do NOT touch)
- The **backend** (OpenHands Python, server endpoints, WSL, Caddy, OAuth,
  systemd). Per AGENTS.md rule 1: never edit backend Python on the Mac.
- The **server URL** `oh.jeltechsolutions.com` — leave every occurrence
  exactly as-is. No new domain. No domain placeholder.
- The **OAuth deep-link scheme** `oh://` — it is wired into Android manifest
  + iOS `CFBundleURLSchemes` + server callback. **DO NOT rename it.**
- The **Android applicationId / namespace** `com.jeltechsolutions.pockethands`
  and iOS bundle id. Renaming the application id breaks OAuth redirect
  registration, FCM, and signing. **Keep the bundle/package identifiers
  unchanged.** (See §7 "Identifiers — leave alone" for the explicit list.)
- The **Dart package name** `pockethands` in `pubspec.yaml` `name:` field and
  every `package:pockethands/...` import. Renaming the pubspec package touches
  hundreds of imports for zero user benefit and is high-risk. **Keep
  `name: pockethands`** — only change the `description:`.
- The repo directory `pockethands/` itself, the `.ralph/` machinery, the
  `docs/` runbooks (except as noted in §8), and `mcp-catalog/`.
- Any `.openhands/microagents/` content (those are agent-config, not user UI).

> **Why the identifiers stay:** the *brand* is user-visible; the *identifiers*
> (bundle id, package name, URL scheme, dart package) are plumbing. Renaming
> plumbing is a separate, riskier migration with store/OAuth/FCM
> consequences and **no user benefit**. This PRD deliberately scopes to the
> brand only.

---

## 3. User-visible string inventory (search the whole tree — this is a checklist, NOT the full list)

The runner MUST do its own exhaustive search; these are the **known**
occurrences as of 2026-05-30 so you can verify completeness. Search patterns:
`PocketHands`, `Pockethands`, `pockethands` (display contexts only), and the
standalone brand mark `PH`.

### 3.1 Onboarding (highest visibility — user's first impression)
- `lib/features/onboarding/steps/welcome_step.dart`
  - "Welcome to PocketHands" → "Welcome to GoCode"
  - "A native mobile client for PocketHands. …" → reword to GoCode
- `lib/features/onboarding/steps/server_url_step.dart`
  - "Where's your PocketHands server?" → "Where's your GoCode server?"
  - "Enter your PocketHands server URL. …"
  - "PocketHands is hosted for you. Just sign in — there is no …"
- `lib/features/onboarding/steps/github_signin_step.dart`
  - "Already a PocketHands user? Sign in with …"
- `lib/features/onboarding/steps/default_model_step.dart`
  - "You're signed in as @$who. PocketHands is ready to use."
  - "You're signed in. PocketHands is ready to use."
  - "…and PocketHands auto-detects the available models."
- `lib/features/onboarding/onboarding_controller.dart`
  - "This PocketHands workspace hasn't been opened to $who yet. …"

### 3.2 Home / app shell
- `lib/features/home/home_screen.dart`
  - app-bar title `const Text('PocketHands')` → `const Text('GoCode')`
  - update the header doc-comment lines that say "PocketHands" title
- `lib/app.dart`
  - `title: 'PocketHands'` (MaterialApp title / window title) → `'GoCode'`
  - class `PocketHandsApp` → `GoCodeApp` (+ `_PocketHandsAppState` →
    `_GoCodeAppState`) — see §6 for the rename mechanics.
- `lib/main.dart`
  - `child: const PocketHandsApp()` → `GoCodeApp()`
  - the "PocketHands embeds the OpenHands…" license/notice block: update the
    product name in user-visible notice text.

### 3.3 Settings + feature screens (all user-facing copy)
- `lib/features/settings/settings_hub/settings_hub_screen.dart`
  - "PocketHands Docs" list tile → "GoCode Docs"
  - `applicationName: 'PocketHands'` (about dialog) → `'GoCode'`
  - "PocketHands is built on top of OpenHands (MIT). …"
- `lib/features/settings/memory/memory_screen.dart`
  - "Let the PocketHands agent use your private memory …"
- `lib/features/settings/mcp_catalog/mcp_catalog_screen.dart`
  - "Operational view of MCPs running on your PocketHands server. …"
- `lib/features/settings/mcp/mcp_paste_import_screen.dart`
  - "…which servers can run on PocketHands and …"
- `lib/features/settings/mcp/mcp_block_dialog.dart`
  - "…PocketHands runs …"
- `lib/features/settings/knowledge_health/knowledge_health_strings.dart`
  - three "PocketHands agent" strings
- `lib/features/settings/import/repo_sync_import_screen.dart`
  - "…PocketHands reads its …"
- `lib/features/settings/agent_config_sync/agent_config_sync_screen.dart`
  - "PocketHands workspace. …"
- `lib/features/settings/linked_providers/widgets/merge_dialog.dart`
  - "It already has its own PocketHands account …" (×2)
- `lib/features/settings/llm_profiles/anthropic_oauth_service.dart`
  - `data: {'name': 'PocketHands on ${deviceName …}'}` — this is the OAuth
    **token label** shown in the user's Anthropic console → rename to
    "GoCode on …". (User-visible in a 3rd-party console; in scope.)

### 3.4 Share / file / push (user-facing copy)
- `lib/features/share_intake/share_intake_screen.dart`
  - app-bar "Share to PocketHands" → "Share to GoCode"
  - "No image to share. The share-sheet handed PocketHands an …"
- `lib/features/conversations/file_upload_service.dart`
  - "Ask support to update PocketHands."

### 3.5 Comments / internal-only (LOW priority — do if cheap, never block)
These are NOT user-visible. Update opportunistically, skip if risky:
`new_chat_screen.dart`, `home_body.dart`, `composer_draft_store.dart`,
`settings_service.dart`, various file-header comments, service doc-comments,
`gitlab_link_service.dart`, `linked_providers_screen.dart`,
`background_polling.dart`, `push_notification_service.dart`,
`onboarding_completion_store.dart`, `mcp_catalog_service.dart`,
`mcp_catalog_entry_detail_screen.dart`, `sentinel_sync_chip.dart`,
`knowledge_health_screen.dart`, `knowledge_health_service.dart`,
`onboarding_screen.dart`, `share_intake_service.dart`.

---

## 4. Platform display names (user sees these under the icon)

These are the labels shown beneath the app icon on the home screen / app
list — fully in scope. **Change the display label only; keep the bundle/
package identifiers (§7) untouched.**

### 4.1 Android — `android/app/src/main/AndroidManifest.xml`
```xml
<application
    android:label="GoCode"        <!-- was "pockethands" -->
    android:name="${applicationName}"
    android:icon="@mipmap/ic_launcher">
```
Also check `android/app/src/debug/AndroidManifest.xml` and
`android/app/src/profile/AndroidManifest.xml` — if they override `label`,
align them; if they don't, leave them.

### 4.2 iOS — `ios/Runner/Info.plist`
```xml
<key>CFBundleDisplayName</key>
<string>GoCode</string>     <!-- was "Pockethands" -->
<key>CFBundleName</key>
<string>GoCode</string>     <!-- was "pockethands" -->
```
> `CFBundleName` is also used internally in a couple of places, but for this
> app it is safe to set to `GoCode` (it is not the bundle identifier). If the
> runner is unsure, changing only `CFBundleDisplayName` is the minimum
> required for the user-visible label; do both if the build stays green.

Also update the two mic/speech usage strings that name the product:
- `NSMicrophoneUsageDescription`: "PocketHands records short voice notes…"
  → "GoCode records short voice notes…"
- `NSSpeechRecognitionUsageDescription`: "PocketHands transcribes…"
  → "GoCode transcribes…"

---

## 5. The visual rebrand — NEW LOGO (the headline deliverable)

The current mark is a flat **"PH"** wordmark in deep teal generated by
`tool/generate_branding.py`. Replace it with a distinctive **GoCode** mark.

### 5.1 Design brief (what GoCode should look like)
- **Concept:** a developer/terminal identity. The mark is a stylised
  **terminal prompt arrow + cursor** forming an implied `>` "go" chevron,
  paired with the `GC` monogram. It says "code" (terminal) + "go" (forward
  chevron / play-ish arrow) without being literal.
- **Primary glyph:** a bold rounded **`>` chevron** (the "Go"), followed by a
  blinking-cursor **block** (the "Code"). Optionally the `GC` monogram for the
  adaptive/launcher icon where a single strong glyph reads better at small
  sizes. Pick whichever reads best at 48dp — recommended: **`>_` mark** for
  the icon, full **`GoCode` wordmark** for the in-app header/about.
- **Palette (new — moves away from the old teal so it visibly changes):**
  | Token | Hex | Use |
  |---|---|---|
  | `GOCODE_BG`       | `#0B1020` | Icon background (deep indigo-navy "night terminal") |
  | `GOCODE_ACCENT`   | `#3DDC97` | The `>` chevron / cursor (mint-green "go") |
  | `GOCODE_FG`       | `#E8EEF7` | Wordmark text (cool off-white) |
  | `GOCODE_ACCENT_2` | `#5B8CFF` | Optional secondary (gradient stop / highlight) |
  - This is intentionally a **new** palette (indigo + mint) so the rebrand is
    obviously different from the old teal/cream. If the runner has a strong
    reason to keep teal, it may, but the default is the new palette above.
- **Shape language:** rounded corners, geometric, high contrast, legible at
  the smallest launcher size (must survive Android adaptive masking — keep the
  glyph inside the 66/108 safe zone, same as the existing pipeline already
  does for the foreground PNG).

### 5.2 Concrete deliverable A — an SVG master (REQUIRED)
Create `assets/branding/gocode_logo.svg` (1024×1024 viewBox) — a clean,
hand-authorable vector master so the brand can be re-exported at any size.
The runner should author real SVG (not a raster trace). A reference
implementation the runner may use verbatim or improve:

```svg
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#0B1020"/>
      <stop offset="1" stop-color="#141B33"/>
    </linearGradient>
  </defs>
  <!-- rounded-square background tile -->
  <rect x="0" y="0" width="1024" height="1024" rx="224" fill="url(#bg)"/>
  <!-- the ">" go-chevron, mint accent -->
  <path d="M360 332 L556 512 L360 692"
        fill="none" stroke="#3DDC97" stroke-width="84"
        stroke-linecap="round" stroke-linejoin="round"/>
  <!-- the cursor block (the "code") -->
  <rect x="600" y="600" width="150" height="84" rx="20" fill="#E8EEF7"/>
</svg>
```
> The runner is encouraged to refine proportions, add the optional `5B8CFF`
> gradient highlight, or tighten the safe-zone fit — but the deliverable is a
> committed, openable SVG that renders the GoCode `>_` mark. It must NOT
> contain a "PH".

### 5.3 Concrete deliverable B — rewrite `tool/generate_branding.py`
The existing script (Pillow, deterministic, offline) draws a "PH" wordmark.
**Rewrite it to draw the GoCode `>_` mark** so the four committed PNGs are
regenerated:
- `assets/branding/icon.png` — 1024×1024 opaque: `GOCODE_BG` tile + mint `>`
  chevron + off-white cursor block.
- `assets/branding/icon_foreground.png` — transparent, mark pre-shrunk into
  the Android adaptive 66/108 safe zone (~0.61 scale, same as today).
- `assets/branding/splash.png` — transparent mark in a dark tone for the
  light-mode (white) splash background.
- `assets/branding/splash_dark.png` — transparent mark in mint/off-white for
  the dark-mode (near-black) splash background.

Requirements for the rewrite:
- Keep it **deterministic + offline** (no network). Pure Pillow drawing
  (lines/polygons/rounded-rects) — do NOT depend on rasterising the SVG (the
  Ralph sandbox may lack `cairosvg`). The chevron is two thick rounded line
  segments; the cursor is a rounded rectangle. This is easily drawn with
  `ImageDraw.line(..., width=…)` + `rounded_rectangle`.
- Update the module docstring (currently says "PocketHands branding") and the
  `BRAND_*` color constants to the new palette names/values in §5.1.
- Keep the same output filenames and sizes so the downstream
  `flutter_launcher_icons` / `flutter_native_splash` config keeps working.

### 5.4 Concrete deliverable C — regenerate platform icon/splash files
After the PNGs are regenerated, the committed per-platform outputs must also
update. The pipeline is documented in `assets/branding/README.md`:
```sh
# from pockethands/
python3 tool/generate_branding.py
dart run flutter_launcher_icons
dart run flutter_native_splash:create
```
This fans the new mark across:
- Android `android/app/src/main/res/mipmap-*/ic_launcher*.png` + the adaptive
  `mipmap-anydpi-v26/ic_launcher.xml` (+ its `drawable`/`values` background).
- iOS `ios/Runner/Assets.xcassets/AppIcon.appiconset/*` and the
  `LaunchImage`/`LaunchBackground` imagesets.
- The Android 12 splash drawables + `values-v31` / `values-night-v31`.

> **Sandbox caveat for Ralph:** if `flutter_launcher_icons` /
> `flutter_native_splash` cannot run in the sandbox (no Flutter toolchain, or
> they need platform SDKs), the runner MUST still: (a) regenerate the four
> source PNGs via the Python script, (b) commit them, and (c) leave a clear
> note in the journal + a `docs/` follow-up that the platform fan-out
> (`dart run flutter_launcher_icons` + `flutter_native_splash:create`) needs
> to be run on a host with the Flutter toolchain before release. Do NOT
> hand-edit the dozens of generated mipmap PNGs. Regenerating the **source**
> PNGs + the SVG master + the generator script is the committed,
> reproducible deliverable; the fan-out is a documented build step.

### 5.5 Update `pubspec.yaml` branding config + comments
- `flutter_launcher_icons.adaptive_icon_background: "#0F4C5C"` →
  `"#0B1020"` (new `GOCODE_BG`).
- `flutter_native_splash.color` / `color_dark` stay white / near-black, but if
  the new dark bg differs, align `color_dark` to `#0B1020` for consistency.
- Update the inline comments that say "PH" / "PocketHands" (e.g. the adaptive
  icon comment "the centered 'PH' mark").
- `description:` field → "GoCode - Flutter mobile client for self-hosted
  OpenHands" (keep `name: pockethands` per §7).

### 5.6 Update `assets/branding/README.md`
Rewrite to describe the GoCode mark, the new palette table, and the `>_`
concept. Replace every "PH"/"PocketHands" reference. Keep the regeneration
instructions.

### 5.7 In-app logo widget (if one exists)
Search for any widget that renders the brand mark in-app (e.g. on the welcome
step or about dialog) — `flutter_svg` is already a dependency. If the welcome
/ onboarding screen shows a logo image or draws "PH", point it at the new
`gocode_logo.svg` (add it to `pubspec.yaml` `flutter.assets` if it needs to be
bundled — currently only `assets/brand/` is bundled, not
`assets/branding/`). If no in-app logo widget exists today, do NOT invent
one — just ensure the launcher/splash use the new mark.

---

## 6. The `PocketHandsApp` class rename (do this carefully)

`lib/app.dart` defines `class PocketHandsApp` + `_PocketHandsAppState`. It is
referenced in `lib/main.dart` and ~20 test files (see §9). Rename mechanics:

1. In `lib/app.dart`: `PocketHandsApp` → `GoCodeApp`, `_PocketHandsAppState`
   → `_GoCodeAppState`, and the `createState()` return type.
2. In `lib/main.dart`: update the `child: const PocketHandsApp()` and the
   doc-comment references.
3. In every test file that does `child: const PocketHandsApp()`: update to
   `GoCodeApp()`. (Full list in §9.)
4. Update doc-comments in `push_notification_service.dart`,
   `background_polling.dart`, `onboarding_completion_store.dart` that mention
   `PocketHandsApp` by symbol name — these are now wrong references and will
   confuse future readers, but they're comment-only so they won't break the
   build. Do them for correctness.

> Use a project-wide, symbol-aware replace. Verify with
> `rg 'PocketHandsApp' pockethands/` returning **zero** results when done.

---

## 7. Identifiers — LEAVE ALONE (explicit do-not-touch list)

Renaming any of these is OUT OF SCOPE and risky. Verify they are **unchanged**
at the end:

| Identifier | File | Why it must not change |
|---|---|---|
| `name: pockethands` | `pubspec.yaml` | Renaming breaks every `package:pockethands/...` import (hundreds). |
| `com.jeltechsolutions.pockethands` (applicationId + namespace) | `android/app/build.gradle.kts` | OAuth redirect registration, FCM sender, Play signing all keyed to it. |
| Kotlin package `com.jeltechsolutions.pockethands` | `android/.../MainActivity.kt` + dir path | Must match applicationId. |
| iOS `PRODUCT_BUNDLE_IDENTIFIER` | Xcode project | App Store / OAuth / push. |
| URL scheme `oh` / `oh://` | AndroidManifest + Info.plist `CFBundleURLSchemes` | Server OAuth callback redirects to `oh://`. Renaming breaks login. |
| `oh.jeltechsolutions.com` | onboarding defaults / any hardcoded server URL | Public server URL — unchanged until the future GoCode domain ships. |
| `com.jeltechsolutions.pockethands.oauth` (`CFBundleURLName`) | Info.plist | Just a name label tied to the scheme; leave it. |

> If the runner believes any identifier *must* change to make the rename
> "complete", it must STOP and raise an oracle question rather than changing
> it. The default answer is: **identifiers stay, brand changes.**

---

## 8. Docs touch-ups (low priority, in scope only if cheap)

- `pockethands/README.md`, `pockethands/DISTRIBUTION.md`,
  `pockethands/assets/branding/README.md` — update the product name in
  user-facing prose. (`assets/branding/README.md` is required by §5.6; the
  other two are nice-to-have.)
- Do NOT rewrite the deploy runbooks, AGENTS.md, the `.ralph/` files, or any
  `docs/POCKETHANDS_*.md` historical PRDs — those are historical/operational
  records, not user-facing, and renaming them loses provenance. Leave them.
- Per the project-docs-generation rule: when done, the runner should add a
  `docs/GOCODE_REBRAND_SUMMARY.md` capturing what changed (see §11).

---

## 9. Tests that MUST be updated (suite must stay green)

These tests assert on the old name or instantiate the old class. Update each:

**String assertions (change expected text to "GoCode"):**
- `test/widget_test.dart`
  - `find.text('Welcome to PocketHands')` → "Welcome to GoCode"
  - `find.text("Where's your PocketHands server?")` → GoCode
  - `find.text('PocketHands')` (home title) → 'GoCode'
  - the `findsNothing` assertion for the welcome string → update string
- `test/home_screen_test.dart`
  - `find.text('PocketHands')` (×several) → 'GoCode'
  - the title-visibility assertion `titleWidget.data == 'PocketHands'` →
    'GoCode'
  - `find.text('Welcome to PocketHands')` → GoCode
  - header doc-comment "the 'PocketHands' title"
- `test/features/settings/settings_hub/settings_hub_screen_test.dart`
  - `find.text('PocketHands Docs')` (×2) → 'GoCode Docs'

**Class instantiation (`const PocketHandsApp()` → `const GoCodeApp()`):**
`test/model_badge_test.dart`, `test/llm_profiles_screen_test.dart`,
`test/optimistic_ui_test.dart`, `test/project_list_screen_test.dart`,
`test/pending_messages_test.dart`, `test/mcp_global_screen_test.dart`,
`test/system_prompt_screen_test.dart`, `test/composer_test.dart`,
`test/widget_test.dart`, `test/active_runs_screen_test.dart`,
`test/project_detail_screen_test.dart`, `test/image_picker_composer_test.dart`,
`test/rules_project_screen_test.dart`, `test/clipboard_paste_composer_test.dart`,
`test/file_picker_composer_test.dart`, `test/share_intake_test.dart` (×2),
`test/mcp_catalog_screen_privacy_test.dart`, `test/new_chat_screen_test.dart`,
`test/global_mcps_screen_test.dart`, `test/mcp_admin_screen_test.dart`,
`test/chat_screen_test.dart`, `test/rules_global_screen_test.dart`.

**Comment-only (update for correctness, non-blocking):**
`test/project_detail_screen_test.dart`,
`test/project_list_screen_provider_filter_test.dart`,
`test/mcp_community_routes_gone_test.dart`,
`test/mcp_catalog_screen_privacy_test.dart`.

> The runner MUST run `flutter test` (or `flutter analyze` + `flutter test`)
> and get a green suite before declaring done. If a string assertion is found
> that this PRD didn't list, fix it too — the §3/§9 lists are a floor, not a
> ceiling.

---

## 10. Step-by-step execution plan (suggested order)

1. **Branding first (the headline):**
   1. Author `assets/branding/gocode_logo.svg` (§5.2).
   2. Rewrite `tool/generate_branding.py` for the `>_` mark + new palette
      (§5.3).
   3. Run the Python script → regenerate the four source PNGs. Commit.
   4. Update `pubspec.yaml` branding config + comments (§5.5),
      `assets/branding/README.md` (§5.6).
   5. Attempt the platform fan-out (`dart run flutter_launcher_icons` +
      `flutter_native_splash:create`). If it can't run, document per §5.4
      caveat. Commit whatever regenerated.
2. **Platform display names** (§4): Android `label`, iOS `CFBundleDisplayName`
   / `CFBundleName`, mic/speech usage strings.
3. **String rename sweep** (§3): all user-visible Dart strings.
4. **Class rename** (§6): `PocketHandsApp` → `GoCodeApp` across lib + tests.
5. **Tests** (§9): update assertions + instantiations; run `flutter analyze`
   + `flutter test` until green.
6. **Docs** (§8): branding README (required), README/DISTRIBUTION
   (nice-to-have), write `docs/GOCODE_REBRAND_SUMMARY.md` (§11).
7. **Final verification** (§12).

---

## 11. Required completion doc

Write `docs/GOCODE_REBRAND_SUMMARY.md` with: the name decision (GoCode), the
new palette/logo concept, the list of files touched, the test status, and an
explicit note that (a) identifiers were intentionally left unchanged and
(b) whether the platform icon/splash fan-out was run in-sandbox or deferred
to a host with the Flutter toolchain.

---

## 12. Acceptance criteria (Definition of Done)

The task is DONE only when ALL of these are true:

- [ ] `rg -i 'pockethands' pockethands/lib pockethands/test` returns **no
      user-visible string or symbol** still naming the old product. (Remaining
      hits, if any, are only in: comments the PRD marked low-priority, OR the
      `package:pockethands/` imports + `name: pockethands` which are
      intentionally kept.)
- [ ] `rg 'PocketHandsApp' pockethands/` → **zero** results.
- [ ] App-bar title, onboarding welcome, server-url step, settings about
      dialog, "GoCode Docs" tile, share-intake title all read **GoCode**.
- [ ] Android `android:label="GoCode"`; iOS `CFBundleDisplayName` =
      `GoCode`.
- [ ] `assets/branding/gocode_logo.svg` exists, opens, renders a `>_`-style
      GoCode mark, and contains **no "PH"**.
- [ ] `tool/generate_branding.py` produces the GoCode mark (no "PH" in the
      generated PNGs); the four source PNGs are regenerated + committed.
- [ ] `pubspec.yaml` `adaptive_icon_background` updated to the new bg; branding
      comments no longer say "PH".
- [ ] Identifiers in §7 are **unchanged** (package name, bundle id,
      applicationId, `oh://` scheme, `oh.jeltechsolutions.com`).
- [ ] `flutter analyze` clean; `flutter test` **green** (all assertions
      updated).
- [ ] `docs/GOCODE_REBRAND_SUMMARY.md` written.

---

## 13. Risk / gotcha notes for the runner

1. **Do not rename `oh://` or the bundle id** — it silently breaks OAuth login
   and there's no test that will catch it in the sandbox. This is the #1 way
   to "complete" the task while shipping a broken login. Re-read §7.
2. **Do not run flutter test against the live server** — tests pump
   `GoCodeApp` with Riverpod overrides; they don't hit the network. If a test
   tries to reach `oh.jeltechsolutions.com`, that's a pre-existing harness
   issue, not something to "fix" by changing URLs.
3. **Adaptive icon safe zone:** keep the `>` mark inside the 66/108 zone or
   Android will clip it under the launcher mask. The existing 0.61 scale in
   `build_icon_foreground()` already handles this — preserve that logic.
4. **`remove_alpha_ios: true`** in `flutter_launcher_icons` means the iOS icon
   must be fully opaque — the `icon.png` (opaque bg) is the right source, do
   not feed it a transparent PNG.
5. **Don't hand-edit generated mipmaps** — regenerate from source per §5.4.
6. **Commit incrementally** (AGENTS.md rule 5) — branding commit, strings
   commit, tests commit — so nothing is lost to a stash/pop cycle.
7. **Backend is off-limits** (AGENTS.md rule 1) — this is a pure-frontend
   rebrand. If you think you need a server change, you've misread the task.

---

## 14. One-line summary for the queue

> Rebrand the Flutter app from **PocketHands** to **GoCode** — every
> user-visible string, the Android/iOS display names, and a full new logo
> (`>_` mint-on-navy mark replacing the teal "PH"), including a committed SVG
> master + a rewritten deterministic branding generator + regenerated icon/
> splash assets. Frontend only. Keep all identifiers and the
> `oh.jeltechsolutions.com` URL unchanged. Tests green.
