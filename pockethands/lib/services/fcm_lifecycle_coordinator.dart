// FcmLifecycleCoordinator — binds the FCM device-token lifecycle to
// the auth lifecycle (PRD §6.1 / §7.4 "fire push from a server-side
// Stop hook"; Phase 7 tracker line "after sign-in call
// requestPermission() → registerDeviceTokenWithServer() →
// wireTokenRefresh(); on sign-out call unregister").
//
// Why a dedicated coordinator (not inline in `main.dart` / the auth
// controller):
//   - The token lifecycle has to react to BOTH a cold-start that lands
//     already-signed-in AND live sign-in / sign-out transitions. A
//     small object with `onSignedIn()` / `onSignedOut()` keeps that
//     logic in one unit-testable place, away from `main()`'s Firebase
//     bootstrap and away from the `AuthController` (which must stay a
//     dumb `AsyncValue<Account?>` per its own header).
//   - The host (`GoCodeApp`) only has to translate an auth-state
//     transition into one of the two calls; this class owns the
//     ordering (permission → register → wire-refresh) and the
//     token-refresh subscription's lifetime.
//
// Gating behind the real-FCM impl (per the tracker line "stub no-ops
// on iOS/web"):
//   - `requestPermission` / `registerDeviceTokenWithServer` /
//     `unregisterDeviceTokenFromServer` are abstract-interface methods,
//     so calling them on the [StubPushNotificationService] (the default
//     on iOS / web / any platform without a configured Firebase
//     project) is a harmless no-op.
//   - `wireTokenRefresh` is Firebase-only (it listens on
//     `FirebaseMessaging.onTokenRefresh`), so it is invoked ONLY when
//     the injected service is a [FirebasePushNotificationService]. On
//     the stub the token never rotates, so there's nothing to wire.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api/api_client.dart';
import '../core/auth/auth_controller.dart';
import '../core/server/server_config.dart';
import 'push_notification_service.dart';

/// Owns the FCM token <-> auth lifecycle binding. One instance per app
/// session, created via [fcmLifecycleCoordinatorProvider] and driven by
/// [GoCodeApp]'s auth listener.
class FcmLifecycleCoordinator {
  FcmLifecycleCoordinator({
    required PushNotificationService service,
    required Dio Function() dioBuilder,
    required String? Function() jwtBuilder,
    void Function(PushPermissionStatus status)? onPermissionResult,
  })  : _service = service,
        _dioBuilder = dioBuilder,
        _jwtBuilder = jwtBuilder,
        _onPermissionResult = onPermissionResult;

  final PushNotificationService _service;
  final Dio Function() _dioBuilder;
  final String? Function() _jwtBuilder;

  /// Optional sink for the permission outcome of [onSignedIn]'s
  /// `requestPermission()` call. The provider below routes it into
  /// [pushPermissionStatusProvider] so the `PushPermissionBanner` can
  /// surface a "notifications are off" nudge on denial (Phase 7
  /// tracker line: "handle denial gracefully"). Null in unit tests
  /// that don't care about the banner.
  final void Function(PushPermissionStatus status)? _onPermissionResult;

  StreamSubscription<String>? _tokenRefreshSub;
  bool _registered = false;

  /// Called when an account becomes active (live sign-in OR a
  /// cold-start that resolved to an already-signed-in account). Asks for
  /// OS push permission, registers the device token with the server,
  /// then — on the real Firebase impl only — keeps the registration
  /// fresh across FCM token rotations.
  Future<void> onSignedIn() async {
    // Ask for OS push permission HERE — at the first sign-in
    // transition — rather than in `main()`, so the Android 13+
    // POST_NOTIFICATIONS prompt never interrupts a cold launch
    // (Phase 7 tracker line). Surface the outcome so a denial can be
    // handled gracefully by the in-app banner.
    final status = await _service.requestPermission();
    _onPermissionResult?.call(status);
    await _service.registerDeviceTokenWithServer(
      dio: _dioBuilder(),
      jwt: _jwtBuilder(),
    );
    // Idempotent: only wire the refresh listener once per session. On the
    // real Firebase impl this re-registers the token on every FCM
    // rotation; on the stub (iOS / web / no Firebase project) it is a
    // no-op subscription — either way the coordinator owns its lifetime
    // without a Firebase-vs-stub branch.
    _tokenRefreshSub ??= _service.wireTokenRefresh(
      dioBuilder: _dioBuilder,
      jwtBuilder: _jwtBuilder,
    );
    _registered = true;
  }

  /// Called when the active account is cleared (sign-out / 401 / bootstrap
  /// rejection). Stops listening for token rotations and tells the server
  /// to forget this device's token so the logged-out device stops getting
  /// the previous account's pushes.
  ///
  /// [jwt] is the OUTGOING account's JWT — at sign-out the active-account
  /// pointer is already gone, so the caller passes it explicitly (read
  /// from the `previous` value of the auth-state transition).
  Future<void> onSignedOut({required String? jwt}) async {
    await _tokenRefreshSub?.cancel();
    _tokenRefreshSub = null;
    if (_registered) {
      await _service.unregisterDeviceTokenFromServer(
        dio: _dioBuilder(),
        jwt: jwt,
      );
    }
    _registered = false;
  }

  /// Cancel the token-refresh subscription when the app tears down.
  void dispose() {
    unawaited(_tokenRefreshSub?.cancel());
    _tokenRefreshSub = null;
  }
}

/// App-scoped [FcmLifecycleCoordinator]. The `dioBuilder` produces a
/// fresh [Dio] pointed at the configured server base URL each call so a
/// server-address change between sign-ins is picked up; the
/// `jwtBuilder` reads the live active-account JWT. In production the
/// [pushNotificationServiceProvider] is overridden in `main.dart` to the
/// real [FirebasePushNotificationService] after `Firebase.initializeApp`;
/// on every other platform it stays the no-op stub.
final fcmLifecycleCoordinatorProvider =
    Provider<FcmLifecycleCoordinator>((ref) {
  final coordinator = FcmLifecycleCoordinator(
    service: ref.read(pushNotificationServiceProvider),
    dioBuilder: () {
      final baseUrl = ref.read(serverConfigProvider).baseUrl;
      return Dio(
        BaseOptions(
          baseUrl: ApiClient.normalizeBaseUrl(baseUrl) ?? baseUrl,
        ),
      );
    },
    jwtBuilder: () => ref.read(authControllerProvider).value?.jwt,
    // Route the sign-in permission outcome into the shared status
    // provider the `PushPermissionBanner` watches. Fires after build
    // (async, on the sign-in transition), so writing another
    // provider's state here is safe.
    onPermissionResult: (status) =>
        ref.read(pushPermissionStatusProvider.notifier).state = status,
  );
  ref.onDispose(coordinator.dispose);
  return coordinator;
});
