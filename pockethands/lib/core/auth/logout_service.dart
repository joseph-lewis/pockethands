// Explicit user logout (PRD §1.3 Fix C, §3 T-OH-F3).
//
// The hardened OpenHands server exposes `POST /api/v1/auth/logout` (Bearer
// JWT) which revokes ALL of the calling user's refresh tokens server-side, so
// any other device they were signed in on must re-OAuth (defense in depth).
//
// When the user taps "log out", this service:
//   1. POSTs to `/api/v1/auth/logout` with the active account's JWT as a
//      Bearer credential — BEFORE clearing local storage, so a still-valid
//      JWT is presented to the server for the revocation.
//   2. ALWAYS clears the account's local secure-storage row afterwards,
//      regardless of whether the server call succeeded. The user asked to log
//      out; server-side revocation is a best-effort bonus, not a precondition.
//      A non-2xx status, a network error, or a timeout must NOT leave the user
//      stuck signed-in locally.
//
// Mirrors the injection shape of `RefreshService` (injected [Dio] +
// [AccountStore] + [BaseUrlGetter]) so the same stub-adapter test technique
// applies and a future Settings → "Log out" button wires in via the provider.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../server/server_config.dart';
import 'account_store.dart';

/// Supplies the current OpenHands base URL (no trailing slash) at call time,
/// so logout follows a server-URL change made after launch.
typedef BaseUrlGetter = String Function();

class LogoutService {
  LogoutService({
    required AccountStore accountStore,
    required Dio dio,
    required BaseUrlGetter baseUrl,
  })  : _accountStore = accountStore,
        _dio = dio,
        _baseUrl = baseUrl;

  final AccountStore _accountStore;
  final Dio _dio;
  final BaseUrlGetter _baseUrl;

  /// Logs the active account out. Best-effort server revocation first, then an
  /// unconditional local clear. Returns when local storage has been cleared.
  /// A no-op (no network call, nothing to clear) when nobody is signed in.
  Future<void> logout() async {
    final active = (await _accountStore.snapshot()).activeAccount;
    if (active == null) return;

    // 1. Best-effort server-side revocation BEFORE clearing local storage,
    //    so the JWT is still on hand to authenticate the request. Any failure
    //    (network error, timeout, non-2xx) is swallowed — we still log out
    //    locally below.
    try {
      await _dio.post<dynamic>(
        '${_baseUrl()}/api/v1/auth/logout',
        options: Options(
          headers: <String, String>{'Authorization': 'Bearer ${active.jwt}'},
          validateStatus: (_) => true,
        ),
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[LogoutService] /logout failed (clearing local anyway): $e');
      }
    }

    // 2. ALWAYS clear local storage — the user wanted to log out. The whole
    //    account row is removed (not just the active pointer): the server has
    //    revoked every refresh token for this user, so the locally-held tokens
    //    are dead and re-signing in must go through a full OAuth anyway.
    await _accountStore.remove(active.userId);
  }
}

/// Riverpod-injectable singleton. A Settings → "Log out" button reads this and
/// awaits [LogoutService.logout]. Tests construct [LogoutService] directly with
/// an injected [Dio] adapter + [InMemoryAccountStore] rather than going through
/// this provider.
final logoutServiceProvider = Provider<LogoutService>((ref) {
  return LogoutService(
    accountStore: ref.watch(accountStoreProvider),
    dio: Dio(),
    baseUrl: () => ref.read(serverConfigProvider).baseUrl,
  );
});
