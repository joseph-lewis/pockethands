// Background access-token refresh (PRD §1.3 Fix C, §3 T-OH-F2).
//
// The hardened OpenHands server pairs every minted access JWT with a
// refresh token. T-OH-F1 parses that refresh token out of the deep-link
// callback and persists it in the same secure-storage row as the JWT
// (see `account_store.dart`). This service silently mints a fresh access
// JWT in the background BEFORE the current one expires, so a user holding a
// valid refresh token never sees the login screen for the lifetime of the
// refresh token.
//
// Lifecycle (wired in `app.dart`, mirroring the existing fire-and-forget
// launch hooks — backgroundLifecycle / onboarding bootstrap / share-intake):
//   - `start()` is called once at app launch, AFTER the JWT has been loaded
//     into the account store. It schedules a `Timer.periodic` (every 6h)
//     AND kicks one immediate, non-awaited check so an app launched with a
//     near-expiry JWT refreshes right away rather than waiting up to 6h.
//     `start()` returns synchronously — it MUST NOT block the first frame
//     (PRD F2 "MUST NOT block app startup").
//   - On each tick `maybeRefresh()` decodes the active account's JWT; if it
//     is within [refreshThreshold] (7 days) of `exp`, it POSTs the stored
//     refresh token to `/auth/github/refresh`:
//       * 200  → atomically replace BOTH tokens in secure storage. A single
//                `AccountStore.upsert` writes one JSON row, so there is no
//                window where the old JWT pairs with the new refresh token.
//       * 401  → the refresh token is dead. Clear the active account
//                (mirrors `AuthInterceptor`'s 401 handling — drop the active
//                pointer so neither dead token is used again, but keep the
//                row so a re-auth reuses it without losing the server-side
//                chat history keyed by user_id — PRD §9) and emit an
//                [onAuthExpired] event so the router listener sends the user
//                to sign-in. A 401 ends the attempt; it does NOT loop
//                (PRD §7 risk table).
//       * other status / network error → leave both tokens untouched and
//                retry on the next tick. Transient failures must never sign
//                the user out.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../server/server_config.dart';
import 'account.dart';
import 'account_store.dart';

/// Supplies the current OpenHands base URL (no trailing slash) at call
/// time, so the service follows a server-URL change made after launch.
typedef BaseUrlGetter = String Function();

/// Injectable clock so TTL/window math is deterministic under test.
typedef Clock = DateTime Function();

class RefreshService {
  RefreshService({
    required AccountStore accountStore,
    required Dio dio,
    required BaseUrlGetter baseUrl,
    Duration interval = const Duration(hours: 6),
    Duration refreshThreshold = const Duration(days: 7),
    Clock now = DateTime.now,
  })  : _accountStore = accountStore,
        _dio = dio,
        _baseUrl = baseUrl,
        _interval = interval,
        _refreshThreshold = refreshThreshold,
        _now = now;

  final AccountStore _accountStore;
  final Dio _dio;
  final BaseUrlGetter _baseUrl;
  final Duration _interval;
  final Duration _refreshThreshold;
  final Clock _now;

  final StreamController<void> _authExpired =
      StreamController<void>.broadcast();
  Timer? _timer;
  bool _inFlight = false;
  bool _disposed = false;

  /// Fires once each time a background refresh fails with HTTP 401 (the
  /// refresh token was revoked / expired). The app's auth-state listener
  /// (wired in `app.dart`) consumes this to push the user to sign-in.
  Stream<void> get onAuthExpired => _authExpired.stream;

  /// Schedules the periodic refresh check and kicks one immediate,
  /// non-awaited check. Returns synchronously — never blocks startup.
  void start() {
    if (_disposed) return;
    _timer ??= Timer.periodic(_interval, (_) => unawaited(maybeRefresh()));
    // Immediate, fire-and-forget check so a launch with a near-expiry JWT
    // refreshes now instead of after the first 6h tick.
    unawaited(maybeRefresh());
  }

  /// Cancels the timer and closes the event stream. Idempotent.
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    if (!_authExpired.isClosed) {
      unawaited(_authExpired.close());
    }
  }

  /// Performs a single refresh check and, if the active JWT is inside its
  /// refresh window, a refresh. Visible for tests so the loop can be driven
  /// deterministically without waiting for the timer.
  @visibleForTesting
  Future<void> maybeRefresh() async {
    if (_disposed || _inFlight) return;
    _inFlight = true;
    try {
      final active = (await _accountStore.snapshot()).activeAccount;
      if (active == null) return;
      final refreshToken = active.refreshToken;
      if (refreshToken == null || refreshToken.isEmpty) {
        // Legacy login with no refresh token — degrade to 30-day re-login.
        return;
      }
      final exp = JwtClaims.tryDecode(active.jwt)?.exp;
      if (exp == null) return; // Can't tell expiry — let a real 401 handle it.
      if (exp.difference(_now()) > _refreshThreshold) return; // Still fresh.
      await _refresh(active, refreshToken);
    } finally {
      _inFlight = false;
    }
  }

  Future<void> _refresh(Account account, String refreshToken) async {
    final Response<dynamic> resp;
    try {
      resp = await _dio.post<dynamic>(
        '${_baseUrl()}/auth/github/refresh',
        data: <String, String>{'refresh_token': refreshToken},
        options: Options(validateStatus: (_) => true),
      );
    } on DioException catch (e) {
      // Transient network failure — keep both tokens, retry next tick.
      if (kDebugMode) {
        debugPrint('[RefreshService] /refresh network error: $e');
      }
      return;
    }

    final code = resp.statusCode ?? 0;
    if (code == 200) {
      final data = resp.data;
      if (data is Map) {
        final newJwt = data['access_token'];
        final newRt = data['refresh_token'];
        if (newJwt is String &&
            newJwt.isNotEmpty &&
            newRt is String &&
            newRt.isNotEmpty) {
          // Single-row upsert ⇒ both tokens swap atomically; a reader never
          // sees the old JWT paired with the new refresh token.
          await _accountStore.upsert(
            account.copyWith(jwt: newJwt, refreshToken: newRt),
          );
          return;
        }
      }
      // Malformed 200 — treat as a soft failure; keep tokens, retry later.
      if (kDebugMode) {
        debugPrint('[RefreshService] /refresh returned 200 with a bad body');
      }
      return;
    }

    if (code == 401) {
      await _signOut();
      return;
    }

    // 5xx / other — keep tokens, retry on the next tick.
    if (kDebugMode) {
      debugPrint('[RefreshService] /refresh returned HTTP $code');
    }
  }

  Future<void> _signOut() async {
    await _accountStore.clearActive();
    if (!_authExpired.isClosed) {
      _authExpired.add(null);
    }
  }
}

/// Riverpod-injectable singleton. The provider's `onDispose` cancels the
/// timer and closes the stream when the `ProviderScope` tears down. Tests
/// construct [RefreshService] directly with an injected [Dio] adapter +
/// [InMemoryAccountStore] rather than going through this provider.
final refreshServiceProvider = Provider<RefreshService>((ref) {
  final service = RefreshService(
    accountStore: ref.watch(accountStoreProvider),
    dio: Dio(),
    baseUrl: () => ref.read(serverConfigProvider).baseUrl,
  );
  ref.onDispose(service.dispose);
  return service;
});
