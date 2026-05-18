// Dio interceptor — attaches the active account's JWT to outgoing
// requests and reacts to 401s by signing the active account out and
// asking the router to send the user back to sign-in.
//
// Wiring (PRD §6.2, §7.8 server tab, §9 "JWT expires after 30 days"):
//   - On every request: read the active account from `AccountStore` and
//     set `Authorization: Bearer <jwt>` if one isn't already present.
//     If there is no active account, we let the request continue
//     unauthenticated — most OpenHands endpoints will reject it with
//     401 and the same 401 handler fires, but unauthenticated probes
//     (e.g. `/api/v1/web-client/config`) keep working.
//   - On 401 response: clear the active-account pointer (keeping the
//     stored row so the user can re-auth without losing chat history —
//     the server-side data is keyed by `user_id` and untouched) and
//     fire `onUnauthorized()` so the router can redirect to the
//     onboarding wizard's "Sign in with GitHub" step.
//
// This file deliberately does NOT know about `go_router` or any UI
// concept — the unauthorized callback is plain `void Function()`. Keeps
// the interceptor unit-testable with a fake Dio + `InMemoryAccountStore`.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../auth/auth_controller.dart';

/// Header name used to carry the bearer JWT.
const String kAuthorizationHeader = 'Authorization';

/// Prefix Dio prepends to the JWT in the `Authorization` header.
const String kBearerPrefix = 'Bearer ';

/// Signature of the callback invoked by [AuthInterceptor] after it has
/// cleared the active-account pointer on a 401 response. The router
/// listens to the same auth-state stream the interceptor mutates and
/// will redirect to `/onboarding`. The callback is kept so callers
/// that need an immediate side-effect (e.g. clearing in-memory caches)
/// can hook in without polling a stream.
typedef OnUnauthorized = void Function();

class AuthInterceptor extends Interceptor {
  AuthInterceptor({
    required AccountStore accountStore,
    OnUnauthorized? onUnauthorized,
  })  : _accountStore = accountStore,
        _onUnauthorized = onUnauthorized;

  final AccountStore _accountStore;
  final OnUnauthorized? _onUnauthorized;

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    // Allow callers to override on a per-request basis — e.g. the
    // onboarding wizard's probe deliberately runs unauthenticated.
    final existing = options.headers[kAuthorizationHeader];
    if (existing is String && existing.isNotEmpty) {
      handler.next(options);
      return;
    }
    final snapshot = await _accountStore.snapshot();
    final active = snapshot.activeAccount;
    if (active != null && active.jwt.isNotEmpty) {
      options.headers[kAuthorizationHeader] = '$kBearerPrefix${active.jwt}';
    }
    handler.next(options);
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final status = err.response?.statusCode;
    if (status == 401) {
      // PRD §9: drop the stale active token but keep the account row
      // so the wizard can re-auth without losing the chat history that
      // the server still has under `users/<userId>/...`. The user
      // simply re-runs the OAuth flow and we upsert a fresh JWT for
      // the same userId.
      await _accountStore.clearActive();
      final cb = _onUnauthorized;
      if (cb != null) {
        cb();
      }
    }
    handler.next(err);
  }
}

/// Provider that produces an [AuthInterceptor] wired against the
/// app-level [accountStoreProvider]. On 401 it flips the active-account
/// pointer to "signed out" in the [authControllerProvider] cache — the
/// router watches the same provider and redirects to `/onboarding`.
final authInterceptorProvider = Provider<AuthInterceptor>((ref) {
  return AuthInterceptor(
    accountStore: ref.watch(accountStoreProvider),
    onUnauthorized: () {
      // `read` (not `watch`) — we just want to push state once.
      ref.read(authControllerProvider.notifier).markSignedOut();
    },
  );
});
