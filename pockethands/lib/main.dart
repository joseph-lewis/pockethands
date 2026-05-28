// PocketHands — Flutter mobile client for self-hosted OpenHands.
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
// Tests do NOT call `main()` — they pump `PocketHandsApp` directly
// with their own `ProviderScope` overrides, so the Firebase init
// path is never hit in widget tests. The stub remains the default
// for any code path that doesn't explicitly opt in to FCM.

import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter_riverpod/flutter_riverpod.dart';
// ignore: depend_on_referenced_packages
import 'package:marionette_flutter/marionette_flutter.dart';

import 'app.dart';
import 'firebase_options.dart';
import 'services/firebase_push_notification_service.dart';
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
      child: const PocketHandsApp(),
    ),
  );
}

/// Try to initialize Firebase + return the provider override that
/// swaps the stub for the real [FirebasePushNotificationService].
/// Returns an empty list on failure so the app still launches with
/// the stub.
Future<List<Override>> _initializeFirebase() async {
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    final service = FirebasePushNotificationService();
    return [
      pushNotificationServiceProvider.overrideWith((ref) {
        ref.onDispose(service.dispose);
        return service;
      }),
    ];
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
