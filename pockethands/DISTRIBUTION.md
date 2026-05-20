# PocketHands — Personal Distribution Notes

> **Scope.** This document is a human-operator runbook for getting a release
> build of PocketHands onto your own phone (and, optionally, your brother's).
> It is **out of band** for the Ralph loop — the loop's sandbox cannot sign
> iOS builds, talk to App Store Connect, or push an APK onto a physical
> device. See the guardrail `[2026-05-18 22:53] Manual on-device verifications
> are out-of-band like M1` in `.ralph/guardrails.md`. This file is the
> in-sandbox artifact that satisfies that guardrail's "WHERE FEASIBLE add a
> regression artifact" clause for the M8 `TestFlight / sideload build for
> personal install` tracker line.

PocketHands is a personal multi-user client for a self-hosted OpenHands
server. It is **not** going on the App Store / Play Store. The intended
distribution paths are:

1. **iOS — TestFlight (internal testing group)** — recommended for an
   iPhone-only household. Requires a paid Apple Developer account
   ($99/year). Up to 100 internal testers; builds auto-expire after 90 days
   so re-uploading every ~3 months is the maintenance overhead.
2. **iOS — Ad-Hoc / development install** — free path if you have a Mac and
   Xcode but not an Apple Developer membership; uses a free 7-day signing
   profile, which means you re-sideload weekly. Not ideal but works.
3. **Android — signed release APK sideload** — copy the APK to the device
   and install. No store account needed; install lifetime is "until you
   uninstall".

Pick the one that matches your hardware. If you have both an iPhone and
an Android, do the Android sideload first — it's the fastest end-to-end
sanity check.

---

## 0. Pre-flight (do once)

- Confirm `pockethands/pubspec.yaml` `version:` is what you want shipped.
  Current value: `1.0.0+1` (semver `1.0.0`, build `1`). Bump the build
  number on every fresh upload (TestFlight rejects duplicate build
  numbers; Android Play would too).
- Confirm `pockethands/android/app/build.gradle.kts` `applicationId` is
  `com.jeltechsolutions.pockethands` and the iOS bundle id in
  `ios/Runner.xcodeproj/project.pbxproj` matches. Both must match what is
  registered with the GitHub OAuth App's redirect URI (`oh://` scheme is
  the redirect; the bundle id only matters to Apple / Google).
- Confirm the OAuth flow works on debug builds first
  (`flutter run --debug` on a real device behind Tailscale, sign in, see
  your repos via `/git/repositories/search`). If the debug build can't
  sign in, the release build won't either — no point uploading.
- `flutter pub get` and `flutter analyze` from `pockethands/` must be
  clean. `flutter test` should be green. The Ralph loop enforces these
  on every iter so they should be green at HEAD.

---

## 1. Android — signed release APK sideload

### 1.1 One-time keystore setup

Generate an upload keystore (keep this file safe; if you lose it, you
cannot push updates to the *same* installed app — users have to
uninstall and reinstall the new signing identity):

```bash
keytool -genkey -v \
  -keystore ~/pockethands-upload.jks \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -alias pockethands-upload
```

Create `pockethands/android/key.properties` (NOT committed — already
covered by Flutter's default `.gitignore`):

```properties
storePassword=<password you just chose>
keyPassword=<password you just chose>
keyAlias=pockethands-upload
storeFile=/Users/<you>/pockethands-upload.jks
```

Wire it into `pockethands/android/app/build.gradle.kts`. The default
Flutter scaffold ships the release `buildType` signed with the **debug**
key — fine for `flutter run --release` against your own device, NOT
fine for handing the APK to anyone else. Replace the `buildTypes` block
with:

```kotlin
import java.util.Properties
import java.io.FileInputStream

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    // ...existing config...

    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties["keyAlias"] as String?
            keyPassword = keystoreProperties["keyPassword"] as String?
            storeFile = keystoreProperties["storeFile"]?.let { file(it) }
            storePassword = keystoreProperties["storePassword"] as String?
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}
```

The `if (keystorePropertiesFile.exists())` guard keeps `flutter build`
working on the Ralph sandbox (where the keystore doesn't exist) — it
falls back to debug signing, which is fine for non-distribution
compiles.

### 1.2 Build the APK

From `pockethands/`:

```bash
flutter clean
flutter pub get
flutter build apk --release
```

Output: `pockethands/build/app/outputs/flutter-apk/app-release.apk`
(usually 35–60 MB).

For Play Store you'd want an AAB (`flutter build appbundle --release`),
but for sideload an APK is what you want.

### 1.3 Install on the device

Easiest path is `adb`:

```bash
adb install -r pockethands/build/app/outputs/flutter-apk/app-release.apk
```

Or copy the APK to the phone over Tailscale / AirDrop / a USB cable and
tap it in the file browser. Android will warn about "install from
unknown sources" the first time — accept once.

### 1.4 First-run flow on the device

1. Open PocketHands. The 4-step onboarding wizard runs (PRD §7.8 + iter-029).
2. Enter your server base URL — `https://oh.jeltechsolutions.com`. Tap
   "Test connection". You should see a green check.
3. Tap "Sign in with GitHub". The OAuth flow opens an in-app browser,
   you authorize, GitHub bounces back to `oh://...` which the app's deep
   link handler picks up (registered in `AndroidManifest.xml`'s
   intent-filter). The app receives the JWT, stores it in
   `flutter_secure_storage` keyed by `account.<github_user_id>`.
4. Step 4 confirms you're set; tap "Finish setup". You land on
   HomeScreen with your GitHub avatar in the app bar and a green server
   pill.

Sanity-check the manual phone-verify items that iter-008 punted on
(see oracle Q-20260518T125213Z):

- HomeScreen → Projects → you see only YOUR repos.
- Sign out, sign in as second account, you see only THAT account's
  repos.
- Switch back: original account's chat list is intact.

---

## 2. iOS — TestFlight (paid Apple Developer account)

### 2.1 One-time setup

1. Pay $99 USD/year for an Apple Developer membership.
2. In App Store Connect, create a new app: name "PocketHands", bundle id
   `com.jeltechsolutions.pockethands` (or whatever
   `ios/Runner.xcodeproj/project.pbxproj` declares — keep them in sync).
3. In Apple Developer → Certificates, Identifiers & Profiles, register
   the bundle id and create a **Distribution** certificate and an
   **App Store** provisioning profile that matches. Xcode → Settings →
   Accounts → Download Manual Profiles after creating them.
4. In Xcode, open `pockethands/ios/Runner.xcworkspace`, select the
   Runner target → Signing & Capabilities → set Team to your developer
   team and check "Automatically manage signing" (easier) or wire the
   manual profile (more control). Confirm the bundle id displayed
   matches step 2.

### 2.2 Build the archive

From `pockethands/`:

```bash
flutter clean
flutter pub get
flutter build ipa --release
```

Output: `pockethands/build/ios/ipa/pockethands.ipa`.

If `flutter build ipa` complains about missing signing identity, open
Xcode and let it auto-fix (Product → Archive from the Xcode UI, then
"Distribute App" → "App Store Connect"). Xcode's UI gives much better
error messages than the CLI for signing problems.

### 2.3 Upload to TestFlight

```bash
xcrun altool --upload-app -f pockethands/build/ios/ipa/pockethands.ipa \
  -t ios -u <your-apple-id> -p <app-specific-password>
```

Or use Xcode's Organizer → "Distribute App" → "App Store Connect" →
"Upload". Wait 10–30 minutes for Apple's processing. Then in App Store
Connect → TestFlight, the build will appear. Add yourself and your
brother's Apple IDs to the **Internal Testing** group (no review
required for internal testers; up to 100 of them; builds expire after
90 days).

### 2.4 Install on the phone

1. On the iPhone, install **TestFlight** from the App Store.
2. Sign in with the Apple ID you added to the Internal Testing group.
3. The PocketHands build appears; tap Install.
4. Run the same first-run sanity check from §1.4.

### 2.5 Re-uploading

Bump `pubspec.yaml` `version:` build number (`1.0.0+1` → `1.0.0+2`) on
every fresh upload. Apple rejects duplicate build numbers within the
same `CFBundleShortVersionString`.

---

## 3. iOS — free Ad-Hoc install (no paid membership)

If you don't want to pay Apple, you can still install on your own
iPhone using Xcode's free signing path. The catch: the install
**expires after 7 days** and you have to re-sideload weekly. Pragmatic
for "I'm just trying it" but not for "this is my daily driver".

```bash
flutter build ios --release --no-codesign
# Then open ios/Runner.xcworkspace in Xcode,
# select your phone as the device,
# Signing & Capabilities → check "Automatically manage signing",
# pick your personal Apple ID team (free tier),
# Product → Run.
```

The IPA is sideloaded to the connected device. On the iPhone, go to
Settings → General → VPN & Device Management → trust your developer
profile. The app icon then opens normally.

---

## 4. Things that can break, and where to look

| Symptom | Likely cause |
|---|---|
| `oh://` redirect lands on a "page not found" in the in-app browser instead of returning to the app | Deep link scheme not registered. iOS: check `CFBundleURLTypes` in `ios/Runner/Info.plist`. Android: check `intent-filter` with `android:scheme="oh"` in `android/app/src/main/AndroidManifest.xml`. Both should already be wired (iter-003). |
| `403` from `/auth/github/callback` even though OAuth completed | Your GitHub login isn't in `OPENHANDS_ALLOWED_GITHUB_LOGINS` on the server. Edit the systemd unit env and `systemctl --user restart openhands-app`. |
| App opens to a blank server-config screen instead of the onboarding wizard | `OnboardingCompletionStore` flag got persisted as `true` from a previous install. Uninstall + reinstall, or clear app data. |
| iOS build fails with `No Provisioning Profile` | Bundle id in `project.pbxproj` doesn't match the profile registered with Apple. Or Xcode hasn't downloaded the profile — Settings → Accounts → Download Manual Profiles. |
| Android install fails with `INSTALL_FAILED_UPDATE_INCOMPATIBLE` | The previously installed APK was signed with a different key. Uninstall it first: `adb uninstall com.jeltechsolutions.pockethands`. |
| TestFlight build appears but says "Missing Compliance" | App Store Connect → TestFlight → tap the build → answer the export-compliance questionnaire (we don't ship custom crypto; the answer is "uses standard exemption"). |

---

## 5. What this file does NOT cover

- App Store / Play Store **public release**. Out of scope per PRD §11
  ("personal multi-user client").
- CI/CD for distribution (no GitHub Actions wiring for `flutter build
  ipa` on Mac runners). If you want this later, set up a separate
  `release.yml` workflow that runs only on tags.
- Code signing for any platform other than the operator's own machine.
- Rolling back a bad TestFlight build. (Quick answer: upload a new build
  with a higher build number and "Expire" the old one in App Store
  Connect.)

---

**Ralph-loop verification.** The loop cannot itself execute any of the
steps above — it has no Apple ID, no keystore, no connected device, no
Mac with Xcode, and the test command `flutter test` does not exercise
the release build pipeline. The artifact this file represents is the
in-sandbox part: documenting the human operator's runbook so the
TestFlight / sideload work is reproducible and traceable. The actual
build + install is performed by the human operator and is logged in
`.ralph/journal.md` as part of the iter that flipped the M8 checkbox.
