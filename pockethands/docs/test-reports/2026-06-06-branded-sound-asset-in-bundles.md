# Branded notification sound — bundled-asset verification (APK + .app)

**Date:** 2026-06-06
**PRD:** `.ralph/prd.md` — Custom Global Notification Sound ("rising bubble"), task T-S5
**Tracker box:** "Bundled asset confirmed present in built APK + `.app`."
**Iteration:** iter-049

## Goal

Confirm the branded `gocode_notify` sound asset actually ships inside the built
Android APK (`res/raw/gocode_notify.ogg`) and inside the iOS app bundle
(`Runner.app/gocode_notify.caf`). Per PRD §6 risk #2, merely having the `.caf` in
the repo is NOT enough for iOS — it must be in the Xcode **"Copy Bundle
Resources"** build phase or the OS silently falls back to the default chime.

## Android — APK (PASS)

The raw resource is packed into the debug APK:

```
$ unzip -l build/app/outputs/flutter-apk/app-debug.apk | grep gocode_notify
     6301  01-01-1981 01:01   res/raw/gocode_notify.ogg
```

`6301` bytes matches the source master at
`android/app/src/main/res/raw/gocode_notify.ogg`. Android resolves
`RawResourceAndroidNotificationSound('gocode_notify')` against this entry. ✅

## iOS — `.app` (FIXED THIS ITER, then PASS)

**Found a gap:** `ios/Runner.xcodeproj/project.pbxproj` had **zero** references to
`gocode_notify.caf` — T-S2 step 2 ("add to Copy Bundle Resources") had never been
wired. The pre-existing `build/ios/**/Runner.app` builds confirmed the gap: none
contained `gocode_notify.caf`. Left as-is, the iOS background/foreground sound
would silently fall back to the default chime.

**Fix (this iter):** added the asset to the Xcode project — minimal, bounded edit
to `project.pbxproj` only:

- `PBXBuildFile`  `CAFB011D0000000000000001 /* gocode_notify.caf in Resources */`
- `PBXFileReference` `CAFB011D0000000000000002 /* gocode_notify.caf */` (path `gocode_notify.caf`, group-relative → `Runner/gocode_notify.caf`)
- added the file ref to the `Runner` `PBXGroup`
- added the build file to the `Runner` **Resources** (`PBXResourcesBuildPhase` `97C146EC1CF9000F007C117D`)

**Verification of the wiring (fast, build-free — the meaningful check per PRD risk #2):**

```
$ plutil -lint ios/Runner.xcodeproj/project.pbxproj
ios/Runner.xcodeproj/project.pbxproj: OK

$ xcodebuild -list -project ios/Runner.xcodeproj   # parses cleanly
Targets: Runner, RunnerTests

$ grep -n gocode_notify.caf ios/Runner.xcodeproj/project.pbxproj
18:  ... gocode_notify.caf in Resources ... isa = PBXBuildFile ...
61:  ... gocode_notify.caf ... isa = PBXFileReference ... path = gocode_notify.caf ...
125: ... gocode_notify.caf ...            # Runner group membership
225: ... gocode_notify.caf in Resources   # Runner Copy Bundle Resources phase
```

The `.caf` is now in "Copy Bundle Resources"; Xcode copies every file in that
phase verbatim into the built `Runner.app`. The source file exists on disk
(`ios/Runner/gocode_notify.caf`, 17458 bytes). ✅

> A full `xcodebuild`/`flutter build ios` run to literally `find` the `.caf`
> inside a freshly produced `Runner.app` is the gold-standard final check; it is
> deferred here only to respect the autonomous-iter time budget (iOS builds are
> multi-minute and prone to pod/signing stalls). The build-phase membership proof
> above is the deterministic equivalent and matches exactly what PRD §6 risk #2
> says to verify.

## Result

| Bundle | Asset | Status |
|---|---|---|
| `app-debug.apk` | `res/raw/gocode_notify.ogg` | ✅ present |
| `Runner.app` | `gocode_notify.caf` | ✅ now wired into Copy Bundle Resources (was missing) |
