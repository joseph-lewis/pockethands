---
tags: [project-doc, pockethands, ios, install, sideload, testflight, ad-hoc, research, gocode]
date: 2026-06-07
status: research-for-human-review
owner: human-decision-first
queue: DO-NOT-QUEUE-YET
related: docs/POCKETHANDS_APK_REAL_E2E_VERIFY_PRD_2026-06-06.md, docs/POCKETHANDS_WEB_DEPLOY_AND_INSTALL_PRD_2026-06-07.md
---

# GoCode — iOS "Install a real app from a git repo in <10 min" — RESEARCH PRD

> **READ THIS FIRST, DO NOT QUEUE.** The operator asked for research on whether a
> real (native/Flutter) iOS app can be installed on a stranger's iPhone within
> ~10 minutes from a git repo — like the Android APK flow — and how Replit does
> it. This document is the honest answer + the viable paths + a recommendation.
> Decide a path before any build PRD is written.

## 0. The blunt headline (set expectations)

**There is no way to put a *real, native* iOS app on an *arbitrary* person's
iPhone in 10 minutes with zero Apple friction. Apple does not allow it.** This is
a platform-level restriction, not a tooling gap. Every "fast iOS" story (Replit
included) is one of four things, each with a hard constraint:

1. **Expo Go preview** (what Replit calls "instant"): the user installs the
   generic **Expo Go** app from the App Store, scans a QR, and runs your JS
   bundle *inside Expo Go*. It is NOT a standalone app, NOT on the home screen as
   its own icon, and only works for **React-Native/Expo** projects (not arbitrary
   Flutter/native). It's a dev preview, not an "install."
2. **TestFlight** (Replit's "real" path): a genuine standalone app, but requires a
   **paid Apple Developer account**, an App Store Connect app record, an upload,
   and **Apple's beta review** (first build of a version: ~10 min–24h; Apple
   quotes up to 48h). Testers must install the **TestFlight app** + accept an
   invite. Not "tap a link, app appears."
3. **Ad-hoc distribution** (the closest to the APK flow): a real standalone app
   installed OTA via an `itms-services://` link — **no App Store, no review** —
   BUT every device's **UDID must be registered** in the provisioning profile
   *before* signing, capped at **100 devices/type/year**, and it needs a **paid
   Apple Developer account**. The user must first install a `.mobileconfig` to
   surrender their UDID, then you re-sign, then they install. ~2 round-trips, but
   achievable in minutes once wired.
4. **Enterprise (in-house) distribution** ($299/yr Apple Developer Enterprise):
   unlimited devices, no UDID, OTA install — BUT Apple **only permits distribution
   to your own employees**; using it to ship strangers' apps is a **terms
   violation that gets the cert revoked** (Apple actively kills abusers). **Do not
   build on this.**

So "within 10 minutes, installed and usable, the real deal" is only honestly
achievable via **ad-hoc** (path 3), and only after a one-time per-device UDID
dance + under a 100-device/year ceiling, on a paid Apple account.

## 1. How Replit actually does it (verified from Replit docs, 2026-06)

- Replit's "preview on your phone in minutes" = **Expo Go QR** (path 1). React
  Native only. Not a standalone install.
- Replit's "real app" = **Expo Launch → TestFlight → App Store** (path 2),
  explicitly: *"Replit is not an app store and does not distribute apps directly
  to mobile devices. Apps are submitted through Apple's App Review."* They walk
  you through connecting **your own** Apple Developer account; Apple reviews it.
- Replit does NOT bypass review and does NOT do ad-hoc OTA. Their "minutes" claim
  is the Expo Go preview, not a home-screen native install.

**Implication:** if GoCode wants to beat Replit on "real native install fast," the
only lever Apple leaves is **ad-hoc OTA** — which Replit deliberately avoids
because of the UDID/100-device friction. That friction is the price of "no review."

## 2. The four viable architectures for GoCode (with trade-offs)

### Option A — Ad-hoc OTA signing service (closest to the APK experience)
- **Flow:** user taps "Install (iOS)" → if their UDID isn't known, serve a
  `.mobileconfig` that POSTs their UDID back → register UDID via the App Store
  Connect API → cloud-build the Flutter/native app → **ad-hoc sign** with a
  registered device list → serve `manifest.plist` + `.ipa` over HTTPS →
  `itms-services://` link installs it. Home-screen icon, real app, no review.
- **Needs:** ONE paid Apple Developer account (the operator's, or GoCode's),
  whose 100-device/type/year ceiling is **shared across all users** (this is the
  killer constraint for a multi-user product — 100 iPhones total per year).
- **Build infra:** iOS builds require **macOS** (xcodebuild). The WSL/Linux box
  CANNOT build iOS. Need a Mac builder (the operator's Mac as a runner, a hosted
  mac-CI like Codemagic/EAS/MacStadium, or a self-hosted mac-mini).
- **Signing:** manage an Apple **distribution certificate** + an ad-hoc
  provisioning profile auto-refreshed per new UDID (App Store Connect API key).
- **Verdict:** technically the "real deal in minutes," but the **100-device/year
  global cap + mac-build requirement** make it a niche/small-scale feature, not a
  Vercel-scale one. Good for the operator + a handful of testers; not for "anyone."

### Option B — "Bring your own Apple account" TestFlight automation (Replit's model)
- **Flow:** user connects THEIR Apple Developer account; GoCode cloud-builds on a
  Mac, uploads to App Store Connect, kicks off TestFlight. User installs via the
  TestFlight app after beta review.
- **Needs:** each user has their OWN paid Apple account (removes the 100-cap and
  the cert-sharing risk — each user's own ceiling). Still needs a **Mac builder**.
- **Speed:** "minutes" only for subsequent builds of an approved version; the
  FIRST build of a version hits Apple beta review (commonly ~10–30 min, up to 48h).
  Not guaranteed <10 min. Requires the TestFlight app + invite acceptance.
- **Verdict:** the scalable, ToS-clean path (this is literally what Replit does),
  but NOT "no Apple account, no review, tap-and-it's-there." Honest framing
  required.

### Option C — PWA / web-app home-screen (the pragmatic "good enough" for many)
- For apps that are web-capable (or Flutter-web-buildable), the **web PRD's PWA
  A2HS** already gives an iOS home-screen icon with the site favicon, no Apple
  account, no review, instant. For a large class of "apps" this is the real
  fast path on iOS and we already get it for free from the web PRD.
- **Verdict:** ship this as the default iOS story; reserve native (A/B) for cases
  that truly need native APIs. Sets honest expectations and is genuinely instant.

### Option D — Simulator-only / device-via-Mac (dev, not distribution)
- Build a `.app` for the iOS **Simulator** (no signing) for in-browser preview,
  or install to a USB-tethered device via a Mac. Useful for the operator's own
  testing, not for end-user "install on my phone." Cheap to add as a dev aid.

## 3. Recommendation (for the operator to decide)

1. **Default iOS path = Option C (PWA A2HS)** — already delivered by the web PRD;
   instant, no Apple friction, real home-screen icon. Make this the headline iOS
   experience and be honest that it's a PWA.
2. **Native iOS = Option A (ad-hoc OTA) for a SMALL scale** (operator + invited
   testers), explicitly bounded by the 100-device/year cap, IF the operator is
   willing to (a) dedicate a paid Apple Developer account and (b) stand up a Mac
   builder. This is the only "real native, no review, minutes" path and it's the
   true analogue of the APK flow — but it does NOT scale to "anyone."
3. **Scale-out native = Option B (BYO Apple account + TestFlight)** later, if/when
   there's demand for many users shipping native iOS — accept the review latency.
4. **Do NOT pursue Enterprise distribution** (path 4) — it's a ToS violation for
   third-party apps and gets revoked.

## 4. Open questions for the operator (answer before a build PRD is written)

- [ ] Is a **Mac builder** available/acceptable (your Mac as a CI runner, a hosted
      mac-CI like Codemagic/EAS, or a dedicated mac-mini)? iOS cannot build on WSL.
- [ ] For native: dedicate ONE paid Apple Developer account with a **shared
      100-device/year** ceiling (Option A), or require each user to **BYO Apple
      account** (Option B)?
- [ ] Is the **PWA A2HS** (Option C) acceptable as the default iOS experience for
      most apps, with native reserved for native-API cases?
- [ ] Acceptable for native iOS to require the user to first install a
      `.mobileconfig` (UDID capture) before the first install (Option A's
      one-time per-device step)?
- [ ] Is sub-10-min a hard requirement (rules out TestFlight first-build review)
      or a nice-to-have?

## 5. If/when approved — sketch of the Option A build (NOT a task list yet)

- Mac builder runner with Flutter + Xcode; App Store Connect API key in secrets.
- `ios_detect` (is this a Flutter/iOS-buildable repo?), `ios_udid` (.mobileconfig
  serve + UDID callback + ASC device register), `ios_build` (xcodebuild archive +
  ad-hoc export), `ios_serve` (manifest.plist + .ipa over the existing HTTPS host,
  `itms-services://` link), with the SAME per-user isolation + Install→Open UI as
  Android/Web. 100-device ceiling enforced + surfaced in the UI.
- REAL E2E would need a physical iPhone (the simulator can't validate ad-hoc OTA).

## 6. Non-goals / hard limits (Apple-imposed, not ours)

- No "install a native iOS app on an arbitrary stranger's phone with zero Apple
  account and zero review." Apple forbids it. Anyone claiming otherwise is using
  Enterprise certs in violation (revoked) or means a PWA/Expo-Go preview.
- iOS builds cannot run on Linux/WSL — a Mac is mandatory for native.
