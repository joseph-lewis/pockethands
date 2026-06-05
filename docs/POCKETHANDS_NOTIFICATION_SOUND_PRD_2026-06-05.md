---
tags: [project-doc, openhandapp, gocode, notifications, push, fcm, branding, prd]
date: 2026-06-05
status: planned
issue: "GOCODE — custom global notification sound ('rising bubble')"
owner_note: "Author backend Python overlays on the Mac (in git), deploy to WSL (AGENTS.md rule 1). Commit before any Ralph op (rule 5)."
---

# PocketHands — Custom Global Notification Sound PRD ("rising bubble")

> **Origin.** The operator wants a **single, branded notification sound** that
> plays **by default for every user** of the GoCode app — a deep "blop blop blop"
> that continuously rises in pitch like an air bubble surfacing in a fish tank.
> The sound asset is **already produced, committed, and in the repo** (see §3) —
> this PRD is ONLY the wiring to make it the global default across both the
> Android + iOS foreground paths AND the server-side FCM payload (background path).
>
> **Author convention.** Each task (T-S1 … T-Sn) is independently shippable, has a
> concrete verification step, and is ordered so the app is never left broken.
> Mobile OSes do NOT play arbitrary MP3 for notifications — sounds must be
> **bundled at build time** in platform-native formats and referenced by name.
> That's exactly why "global by default" works: the asset ships *in the app*, no
> per-user config, no over-the-wire audio.

---

## 1. Problem statement (verbatim user ask, distilled)

> "How can we set a custom notification for our GoCode app … if I have an mp3 file
> to apply globally to every user who uses the app by default? A short blop blop
> blop, sounds like a fish tank getting high pitch."

Requirements:

1. **One global default sound** for every user — not a per-user setting (at least
   for v1). When any GoCode notification fires, it plays the branded "rising
   bubble" sound instead of the OS default chime.
2. Must work in **all three notification delivery states**:
   - **Foreground** (app open) — `ForegroundPushPresenter` draws a local
     heads-up banner via `flutter_local_notifications`.
   - **Background** (app minimised) — OS renders the FCM `notification` block.
   - **Cold-start** (app killed) — OS renders the FCM `notification` block.
3. **No regression** to the existing push pipeline (deep-linking, source labels,
   emoji-decorated titles, cross-source dedup all keep working).
4. The sound asset stays **100% ours** (synthesized locally, no license risk).

### Non-goals (v1)
- **Per-user / per-kind custom sounds.** A future PRD can add a Notify-settings
  picker (different sound for `error` vs `finished`, or user-uploaded). Out of
  scope here — v1 is ONE global default.
- **Changing the sound over-the-wire without an app update.** Bundled assets
  require a rebuild; that is an accepted, deliberate platform constraint.
- **Web push sound.** `flutter_local_notifications` heads-up + custom sound is
  Android/iOS/macOS only (`foregroundBannersSupported()` already excludes web).

---

## 2. Current architecture — ground truth (audited 2026-06-05)

Real file:line references the implementer must work with.

### 2.1 Foreground path (app open)
- `lib/services/foreground_push_presenter.dart` owns the Android channel
  `gocode_foreground_alerts` (`kForegroundChannelId`, line 50) created in
  `_doInitialize()` (line 99) with `playSound: true` and **NO custom sound** —
  so it currently uses the OS default. The `present()` method (line 144) builds
  `AndroidNotificationDetails` + `DarwinNotificationDetails` with
  `presentSound: true` but again **no custom sound** specified.
- This is the file that draws the banner when a push lands while the app is
  foregrounded (Android/iOS both suppress their own banner in that case — see the
  file header).

### 2.2 Background / cold-start path (app minimised or killed)
- The **server** builds the FCM message in
  `.pockethands-patches/v0/openhands/server/push/dispatcher.py` →
  `build_payload()` (line 401). Today it emits `{ target, data, notification }`
  with NO platform-specific `android` / `apns` blocks — so the OS plays its
  default sound for the rendered `notification`.
- To make the OS play our bundled sound on the background path, `build_payload`
  must add:
  - `message["android"] = {"notification": {"sound": "gocode_notify"}}`
    (Android FCM resolves `sound` against `res/raw/<name>` — **no extension**).
  - `message["apns"] = {"payload": {"aps": {"sound": "gocode_notify.caf"}}}`
    (iOS resolves against the app bundle — **WITH extension**).
- This overlay edit must be authored on the Mac in git, then deployed to WSL and
  baked into the Docker image (AGENTS.md rule 1 + deploy runbook §2.5).

### 2.3 Asset delivery formats (already produced — see §3)
- **Android** notification channel sounds live in `res/raw/`. Recommended format
  is **OGG** (or WAV). Resource name MUST be lowercase, no caps, referenced
  WITHOUT extension. → `android/app/src/main/res/raw/gocode_notify.ogg`.
- **iOS** notification sounds must be a bundled **CAF / AIFF / WAV ≤ 30s** and
  referenced WITH extension. CAF (IMA4 ADPCM) is Apple's recommended short-sound
  format. → bundled `ios/Runner/gocode_notify.caf`, added to the Xcode "Copy
  Bundle Resources" build phase.

---

## 3. The asset (DONE — committed, do not regenerate unless asked)

The sound is **already synthesized and placed in the repo**. Source of truth:

| File | Location | Role |
|---|---|---|
| `gocode_notify.wav` | `brand-assets/notification_sound/` | Lossless master |
| `gocode_notify.mp3` | `brand-assets/notification_sound/` | Preview / compressed source |
| `gocode_notify.ogg` | `brand-assets/notification_sound/` | Android master copy |
| `gocode_notify.caf` | `brand-assets/notification_sound/` | iOS master copy |
| `_synthesis_recipe.sh` | `brand-assets/notification_sound/` | Reproduces all formats |
| `README.md` | `brand-assets/notification_sound/` | Asset docs |
| `gocode_notify.ogg` | `android/app/src/main/res/raw/` | **Android delivery copy (placed)** |
| `gocode_notify.caf` | `ios/Runner/` | **iOS delivery copy (placed)** |

- **Character:** deep "blop blop blop", 180→620 Hz continuous rise, tremolo
  "glug" wobble, low-passed at 2.2 kHz. ~0.52s, mono, 48 kHz.
- **Provenance:** 100% synthesized locally (sox + ffmpeg + afconvert). No
  third-party audio — zero license encumbrance.

> **The binaries are in git already.** The implementer's job is the *wiring*
> below, NOT re-creating the sound. If a format is somehow missing, re-run
> `brand-assets/notification_sound/_synthesis_recipe.sh`.

---

## 4. Tasks

### T-S1 — Android: wire the custom sound on the foreground channel
**File:** `pockethands/lib/services/foreground_push_presenter.dart`

1. Confirm `android/app/src/main/res/raw/gocode_notify.ogg` exists (it does —
   committed by this PRD's prep). If absent, copy from
   `brand-assets/notification_sound/gocode_notify.ogg`.
2. In `_doInitialize()`, change the `AndroidNotificationChannel` to use the
   bundled sound. Android requires `sound:` on the **channel** (channel sound is
   immutable after first creation — see T-S3 note):
   ```dart
   await androidImpl?.createNotificationChannel(
     const AndroidNotificationChannel(
       kForegroundChannelId,
       kForegroundChannelName,
       description: kForegroundChannelDescription,
       importance: Importance.high,
       playSound: true,
       sound: RawResourceAndroidNotificationSound('gocode_notify'),
       enableVibration: true,
     ),
   );
   ```
   (`RawResourceAndroidNotificationSound` takes the raw resource name WITHOUT
   extension — it resolves `res/raw/gocode_notify.ogg`.)
3. In `present()`, set the same sound on `AndroidNotificationDetails` for
   pre-O devices / defensive parity:
   ```dart
   sound: const RawResourceAndroidNotificationSound('gocode_notify'),
   playSound: true,
   ```

**Verify:** Build a debug APK, foreground the app, fire a test push
(Settings → "Send test notification", which hits
`/api/v1/push/device-tokens/test`). The heads-up banner plays the rising-bubble
sound, not the default chime.

> **⚠️ Android channel-sound immutability.** Android **caches a channel's sound at
> first creation** and ignores later changes to the SAME channel id. Because
> `gocode_foreground_alerts` already exists on installed devices with the default
> sound, the new sound will NOT take effect on an upgrade unless the channel is
> recreated. T-S3 handles this with a channel-id bump.

### T-S2 — iOS: bundle the CAF + wire foreground sound
**Files:** `pockethands/ios/Runner/` (Xcode project) + `foreground_push_presenter.dart`

1. Confirm `ios/Runner/gocode_notify.caf` exists (committed by prep).
2. Add `gocode_notify.caf` to the Xcode **"Copy Bundle Resources"** build phase
   so it ships inside `Runner.app`. Edit `ios/Runner.xcodeproj/project.pbxproj`:
   add a `PBXBuildFile` + `PBXFileReference` for `gocode_notify.caf` and include
   it in the `Resources` build phase. (If using Xcode UI: drag the file in,
   tick "Runner" target.)
3. In `present()`'s `DarwinNotificationDetails`, set the bundled sound:
   ```dart
   const darwinDetails = DarwinNotificationDetails(
     presentAlert: true,
     presentBanner: true,
     presentSound: true,
     sound: 'gocode_notify.caf',  // WITH extension; resolves in app bundle
   );
   ```
   (Note: this `darwinDetails` is currently `const` and shared between iOS +
   macOS — keep it shared; the same CAF is bundled for both.)

**Verify:** Build to an iOS device/simulator, foreground the app, fire a test
push → the banner plays the rising-bubble sound.

### T-S3 — Android: bump the channel id so the new sound applies on upgrade
**File:** `pockethands/lib/services/foreground_push_presenter.dart`

Because Android caches the channel's sound at first creation, existing installs
won't pick up the new sound on the SAME channel id. Fix:

1. Bump the channel id constant once: `gocode_foreground_alerts` →
   `gocode_foreground_alerts_v2` (`kForegroundChannelId`).
2. (Optional, tidy) Delete the old channel on init so the app's channel list
   doesn't show a stale silent entry:
   ```dart
   await androidImpl?.deleteNotificationChannel('gocode_foreground_alerts');
   ```
   Do this BEFORE creating the v2 channel. Guard it so a fresh install (no old
   channel) is a harmless no-op.

**Verify:** Upgrade-install over a build that had the old channel → the new
sound plays (not the default). Channel list in Android Settings shows only the
v2 "Live alerts" channel.

### T-S4 — Server: add the FCM sound to the background payload
**File:** `.pockethands-patches/v0/openhands/server/push/dispatcher.py` →
`build_payload()`

Add platform blocks so the OS-rendered (background/cold-start) notification
plays the bundled sound. This rides the existing `notification`-present branch
(only meaningful when a `notification` block is emitted):

```python
# After building message["notification"] = notification ...
if title is not None or body is not None:
    # Android resolves `sound` against res/raw/<name> (no extension).
    message.setdefault("android", {}).setdefault("notification", {})[
        "sound"
    ] = "gocode_notify"
    # iOS resolves against the app bundle (WITH extension).
    message.setdefault("apns", {}).setdefault("payload", {}).setdefault(
        "aps", {}
    )["sound"] = "gocode_notify.caf"
```

Keep it inside the `if title is not None or body is not None:` block — a
data-only push (no `notification`) has nothing for the OS to render, so no sound
applies. Do NOT touch the `data` dict (string-only contract). Do NOT alter the
reserved-key guard, dedup, or retry logic.

**Verify:** Unit test in `.pockethands-patches/v0/tests/push/` asserting
`build_payload(..., title="x")` returns `message["android"]["notification"]
["sound"] == "gocode_notify"` and `message["apns"]["payload"]["aps"]["sound"]
== "gocode_notify.caf"`, and that a `title=None, body=None` call emits NEITHER
block (no notification → no sound). Then deploy the overlay (runbook §2.5) and
fire a background push → phone plays the rising bubble.

### T-S5 — Verify the asset ships in the built artifacts
**Files:** build outputs.

1. Android: `flutter build apk --debug` then confirm the raw resource is packed:
   `unzip -l build/app/outputs/flutter-apk/app-debug.apk | grep gocode_notify`
   → expect `res/raw/gocode_notify.ogg`.
2. iOS: after a build, confirm `gocode_notify.caf` is inside `Runner.app`
   (Products → Show in Finder → Show Package Contents), or
   `find build/ios -name 'gocode_notify.caf'`.

**Verify:** Both files present in their respective built bundles.

### T-S6 — Docs: flip the Feature Catalog + cross-link
**File:** `docs/GOCODE_FEATURE_CATALOG.md`

Under §1 (Notifications), add a ✅ line:
> ✅ **Branded notification sound** — a custom "rising bubble" alert tone plays by
> default for every user (foreground banner + background OS notification), across
> Android + iOS. 100% original audio (no license risk).

Cross-link this PRD + the asset folder. Keep the catalog honest per its own
maintenance note.

**Verify:** Catalog reads true; the line is present with the ✅ badge.

---

## 5. Test / verification matrix

| State | Platform | How to trigger | Expected |
|---|---|---|---|
| Foreground | Android | App open, Settings → Send test push | Heads-up banner + rising-bubble sound |
| Foreground | iOS | App open, Settings → Send test push | Banner + rising-bubble sound |
| Background | Android | Minimise app, fire push | OS notification + rising-bubble sound |
| Background | iOS | Minimise app, fire push | OS notification + rising-bubble sound |
| Cold-start | Android | Kill app, fire push | OS notification + rising-bubble sound |
| Cold-start | iOS | Kill app, fire push | OS notification + rising-bubble sound |
| Upgrade install | Android | Install over old-channel build | New sound plays (T-S3 channel bump worked) |
| Data-only push | both | Fire push with no title/body | No sound, no empty tray entry (no regression) |

Existing push behaviour to re-confirm UNCHANGED: deep-linking on tap, emoji +
source-label title decoration, cross-source dedup, retry/backoff, per-conversation
topic fan-out.

---

## 6. Risks & gotchas

1. **Android channel-sound immutability (highest-risk).** The #1 reason "the new
   sound doesn't play" — Android ignores sound changes to an existing channel id.
   T-S3's channel-id bump is REQUIRED, not optional, for existing installs.
2. **iOS CAF must be in "Copy Bundle Resources."** Just having the file in the
   repo / folder is not enough — it must be in the build phase or the OS can't
   find `gocode_notify.caf` and silently falls back to default.
3. **Android raw resource naming.** Lowercase, digits, underscores only; NO
   extension in the Dart reference (`'gocode_notify'`, not `'gocode_notify.ogg'`).
4. **FCM `sound` field placement differs per platform.** Android: under
   `android.notification.sound` (no ext). iOS: under `apns.payload.aps.sound`
   (WITH ext). Putting it in the wrong block = silent fallback.
5. **Sound length / loudness.** ≤30s for iOS (we're at 0.52s — fine). Normalized
   to -1.5 dB so it's audible but not jarring.
6. **Do NOT put the sound in `data`.** FCM `data` is string-only and is for the
   client decoder — the OS reads `notification` + platform blocks for rendering.
7. **macOS** shares the `darwinDetails` CAF — harmless; the same bundled file
   serves both Apple targets.

---

## 7. Rollout / ordering

T-S1 + T-S2 (foreground wiring) ship first and are independently testable via the
in-app "Send test push" (foreground path). T-S3 (channel bump) ships with T-S1.
T-S4 (server payload) is the overlay edit — author on Mac, commit, deploy to WSL,
rebuild image (runbook §2.5). T-S5/T-S6 are verification + docs. Every task leaves
the app shippable; worst case (a task half-done) the app falls back to the OS
default chime — never broken.

---

## 8. Definition of done

- [ ] Rising-bubble sound plays in ALL six states (foreground/background/cold-start
      × Android/iOS) from the test matrix.
- [ ] Upgrade installs (Android) pick up the new sound (channel bumped).
- [ ] Server `build_payload` emits the `android` + `apns` sound blocks, with a
      unit test, and a data-only push emits neither.
- [ ] Bundled asset confirmed present in built APK + `.app`.
- [ ] No regression: deep-link, title decoration, dedup, retry all still pass.
- [ ] Feature Catalog updated (✅ branded sound).
- [ ] All work committed (AGENTS.md rule 5 — commit before any Ralph op).

---

## 9. Future PRD seeds (explicitly out of scope here)

- **Per-user / per-kind sound picker** in Notify settings (different sound for
  `error` vs `finished`; user-uploaded sound bundled at next build or via a
  small set of built-in choices).
- **Quiet-hours-aware silent variant** (a softer or no-sound mode).
- **Web push sound** when/if the web target gains heads-up notification support.
