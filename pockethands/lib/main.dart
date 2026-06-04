// GoCode — Flutter mobile client for self-hosted OpenHands.
//
// Entry point. Wraps the app in `ProviderScope` so Riverpod providers are
// available everywhere, then renders the routed app shell from `app.dart`.
//
// Firebase / FCM initialization
// =============================
//
// `Firebase.initializeApp(...)` is called BEFORE `runApp(...)` so the
// real [FirebasePushNotificationService] can be safely instantiated
// via the provider override below. If initialization fails (no
// `google-services.json` on disk, no APNs entitlement on iOS, the
// Firebase services SDK isn't bundled in this build flavour, etc.)
// we log the error and fall through with the [StubPushNotificationService]
// the provider defaults to — the app still launches, push just stops
// working. This matches PRD §7.4 "FCM push notifications are the
// real solution here — fire them from a server-side `Stop` hook":
// FCM is an enhancement, not a hard dependency.
//
// Tests do NOT call `main()` — they pump `GoCodeApp` directly
// with their own `ProviderScope` overrides, so the Firebase init
// path is never hit in widget tests. The stub remains the default
// for any code path that doesn't explicitly opt in to FCM.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
// LicenseRegistry + LicenseEntryWithLineBreaks come from flutter/foundation.dart
// (imported above). They are NOT exported by flutter/services.dart — a stray
// `show` here produced 3 standing analyzer warnings; removed in T-FINAL.
import 'package:flutter_riverpod/flutter_riverpod.dart';
// ignore: depend_on_referenced_packages
import 'package:marionette_flutter/marionette_flutter.dart';

import 'app.dart';
import 'firebase_options.dart';
import 'services/firebase_push_notification_service.dart';
import 'services/foreground_push_presenter.dart';
import 'services/push_notification_service.dart';

Future<void> main() async {
  // Required before any plugin call, including Firebase. Without
  // this, `Firebase.initializeApp` throws "binding not initialised".
  // In debug builds (outside `flutter test`), use `MarionetteBinding`
  // — a `WidgetsFlutterBinding` subclass that registers the VM-service
  // extensions Marionette MCP uses to drive the app during the E2E
  // QA sweep. The whole branch is `kDebugMode`-gated, so release
  // builds tree-shake `marionette_flutter` away.
  final bool isFlutterTest = Platform.environment.containsKey('FLUTTER_TEST');
  if (kDebugMode && !isFlutterTest) {
    MarionetteBinding.ensureInitialized();
  } else {
    WidgetsFlutterBinding.ensureInitialized();
  }

  // Register the OpenHands MIT notice so it shows in Flutter's built-in
  // LicensePage (Settings → About → Open-source Licenses). The
  // pubspec-resolved Dart packages auto-register themselves via
  // `flutter_oss_licenses`-style discovery; we only need to add manual
  // entries for software bundled OUTSIDE the pubspec graph — i.e. the
  // OpenHands server overlay shipped under .pockethands-patches/v0/.
  // See docs/THIRD_PARTY_LICENSES.md for the master attribution file.
  _registerThirdPartyLicenses();

  final List<Override> firebaseOverrides = await _initializeFirebase();

  runApp(
    ProviderScope(
      overrides: firebaseOverrides,
      child: const GoCodeApp(),
    ),
  );
}

/// Try to initialize Firebase + return the provider override that
/// swaps the stub for the real [FirebasePushNotificationService].
/// Returns an empty list on failure so the app still launches with
/// the stub.
Future<List<Override>> _initializeFirebase() async {
  /// Wire the REAL FCM-backed push service. Shared by the happy path and
  /// the `duplicate-app` recovery path below so both end up with the same
  /// provider override (and neither silently downgrades to the stub).
  List<Override> wireRealService() {
    // Native heads-up banner presenter for FOREGROUND pushes. Without
    // this, a remote notification (e.g. your Mac's Cursor/Claude stop
    // hook, or another device's chat finishing) that arrives while the
    // app is OPEN would draw nothing — the OS suppresses its own banner
    // when the app is foregrounded. We render it ourselves so it still
    // drops from the top of the screen. On platforms that can't show
    // local notifications, the presenter is omitted and we fall back to
    // the in-app routing only.
    final ForegroundPushPresenter? presenter =
        foregroundBannersSupported() ? ForegroundPushPresenter() : null;
    unawaited(presenter?.ensureInitialized());

    final service = FirebasePushNotificationService(
      onForegroundMessage: presenter?.present,
    );

    // Tapping a foreground banner must deep-link exactly like a real
    // system-notification tap — re-feed the decoded push into the same
    // `incomingMessages` stream the listener consumes.
    presenter?.onTap = service.injectForBannerTap;

    return [
      pushNotificationServiceProvider.overrideWith((ref) {
        ref.onDispose(service.dispose);
        return service;
      }),
    ];
  }

  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    return wireRealService();
  } on FirebaseException catch (e) {
    // On Android the native `google-services.json` auto-initializes the
    // `[DEFAULT]` Firebase app at process start, so our explicit Dart-side
    // `Firebase.initializeApp(...)` races it and throws `duplicate-app`.
    // That is NOT a failure — the default app already exists and is fully
    // usable. Previously this fell through to the stub (catch-`Exception`),
    // which meant FCM never registered a device token on Android and phone
    // notifications silently never arrived. Recover by reusing the existing
    // app and still wiring the real service.
    if (e.code == 'duplicate-app') {
      if (kDebugMode) {
        debugPrint(
          '[Firebase] default app already initialized natively '
          '(duplicate-app) — reusing it for FCM.',
        );
      }
      return wireRealService();
    }
    // Any other FirebaseException (genuinely broken config) → stub.
    if (kDebugMode) {
      debugPrint('[Firebase] init failed, falling back to stub: $e');
    }
    return const [];
  } on UnsupportedError catch (e) {
    // `DefaultFirebaseOptions.currentPlatform` throws this for
    // platforms we haven't configured (currently: web, iOS, macOS,
    // windows, linux — only Android is wired today). On those
    // platforms the stub is the right default.
    if (kDebugMode) {
      debugPrint('[Firebase] not configured for this platform: $e');
    }
    return const [];
  } on Exception catch (e) {
    // Anything else (no `google-services.json`, malformed config,
    // network error during init) — log and fall back to the stub.
    if (kDebugMode) {
      debugPrint('[Firebase] init failed, falling back to stub: $e');
    }
    return const [];
  }
}

/// Register attribution / license entries for software bundled with
/// GoCode that does NOT come from the pubspec.lock graph (which is
/// auto-discovered by Flutter's LicenseRegistry).
///
/// Today this is exactly one entry: the OpenHands MIT notice for the
/// server-side agent runtime shipped under `.pockethands-patches/v0/`.
/// The text mirrors `docs/THIRD_PARTY_LICENSES.md` §1.2 verbatim so the
/// in-app surface and the repository source stay in lockstep — see that
/// file for the wider attribution context (and especially §1.1 for why
/// none of OpenHands' `enterprise/` directory is bundled).
///
/// This is called once from `main()` before `runApp(...)`. Flutter's
/// `LicensePage` will pick the entries up the next time it is built.
void _registerThirdPartyLicenses() {
  LicenseRegistry.addLicense(() async* {
    yield const LicenseEntryWithLineBreaks(
      <String>['OpenHands (server runtime, MIT)'],
      // Keep this string EXACTLY in sync with docs/THIRD_PARTY_LICENSES.md
      // §1.2 — both are the same license text and the user-visible surface
      // depends on us not paraphrasing it.
      'GoCode embeds the OpenHands AI software-development agent\n'
      '(formerly OpenDevin) as its server-side conversation runtime. The\n'
      'OpenHands project is maintained at https://github.com/OpenHands/OpenHands\n'
      'under the MIT License. Only MIT-licensed portions of OpenHands are\n'
      'redistributed with GoCode; none of the upstream `enterprise/`\n'
      'directory (PolyForm Free Trial 1.0.0) is included. See\n'
      'docs/THIRD_PARTY_LICENSES.md in the GoCode repository for the\n'
      'full attribution and audit details.\n'
      '\n'
      'The MIT License (MIT)\n'
      '\n'
      'Copyright © 2025 OpenHands contributors (formerly All Hands AI)\n'
      '\n'
      'Permission is hereby granted, free of charge, to any person\n'
      'obtaining a copy of this software and associated documentation\n'
      'files (the "Software"), to deal in the Software without\n'
      'restriction, including without limitation the rights to use,\n'
      'copy, modify, merge, publish, distribute, sublicense, and/or sell\n'
      'copies of the Software, and to permit persons to whom the\n'
      'Software is furnished to do so, subject to the following\n'
      'conditions:\n'
      '\n'
      'The above copyright notice and this permission notice shall be\n'
      'included in all copies or substantial portions of the Software.\n'
      '\n'
      'THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,\n'
      'EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES\n'
      'OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND\n'
      'NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT\n'
      'HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,\n'
      'WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING\n'
      'FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR\n'
      'OTHER DEALINGS IN THE SOFTWARE.\n',
    );
  });
}
