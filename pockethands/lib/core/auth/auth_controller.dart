// Reactive view of "is anyone signed in?" — used by both the router
// (to redirect between `/onboarding` and the post-onboarding home) and
// the `AuthInterceptor` (to broadcast 401-triggered sign-outs).
//
// We deliberately keep this slim: a single `AsyncValue<Account?>` of
// the currently-active account. Persistence lives in
// `account_store.dart`; this controller is the in-memory cache + change
// notifier that widgets / the router listen to.
//
// Loading semantics: at app start the controller is in
// `AsyncLoading`; it kicks off `AccountStore.snapshot()` and resolves
// to `AsyncData(account)` (or `AsyncData(null)` if no active account
// exists). The router treats `loading` as "wait" and refuses to
// redirect until we know.
//
// Bootstrap JWT validation (PRD §2 T-FR-2; AC-1, AC-5): when an active
// account row exists, `build()` asks the server "is this JWT still
// good?" via [JwtBootstrapValidator]. This is the durable fix for the
// stale-JWT silent-success bug — a secure-storage row that survives an
// emulator wipe / app update with a JWT the server has since
// expired/revoked used to land the user on a half-functional empty
// Home with no path back to onboarding.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/auth/whoami_service.dart';
import '../server/server_config.dart';
import 'account.dart';
import 'account_store.dart';
import 'jwt_bootstrap_validator.dart';

/// Feature flag gating the bootstrap-time JWT validation introduced in
/// T-FR-2. Default `true`. Flip to `false` for a trivial rollback to the
/// pre-T-FR-2 "trust the stored row blindly" behaviour (PRD §6 rollback)
/// without touching the validator service itself.
const bool kEnableBootstrapJwtValidation = true;

class AuthController extends AsyncNotifier<Account?> {
  @override
  Future<Account?> build() async {
    final store = ref.watch(accountStoreProvider);
    final account = (await store.snapshot()).activeAccount;

    // No active account → nothing to validate; original behaviour.
    if (account == null) return null;

    // Rollback escape hatch — trust the stored row blindly (pre-T-FR-2).
    if (!kEnableBootstrapJwtValidation) return account;

    // Ask the server whether the stored JWT is still good, via the
    // auth-gated identity endpoint `/api/v1/auth/whoami` (PRD "Login With
    // Either" AC-F7 / T-LE-F8). `whoami` returns 401 both when the JWT is
    // expired AND when the canonical user no longer exists on disk — the
    // two conditions that must bounce a cold boot back to onboarding. It
    // supersedes the FIRST_RUN config-endpoint probe ([validate]), which
    // could 200 even for a dead JWT because that endpoint is
    // unauthenticated-friendly. WhoamiService inspects the status itself
    // (validateStatus: (_) => true) so a 401/403 maps to a typed
    // `reasonUnauthorized` rather than throwing through the interceptor —
    // the sign-out decision stays with this controller.
    final result = await JwtBootstrapValidator.validateViaWhoami(
      service: ref.read(whoamiServiceProvider),
      baseUrl: ref.read(serverConfigProvider).baseUrl,
    );

    switch (result) {
      case JwtBootstrapResult.expired:
        // Definitive 401/403 — sign the user out durably (AC-1). Mirror
        // the AuthInterceptor's 401 path: drop the active pointer
        // (keeping the row so a re-auth reuses it without losing the
        // server-side chat history) and resolve to signed-out so the
        // router redirects to `/onboarding`. Returning null here is
        // exactly the state `markSignedOut()` produces; we cannot call
        // `markSignedOut()` from within `build()` because Riverpod would
        // overwrite that state with build()'s return value.
        await store.clearActive();
        return null;
      case JwtBootstrapResult.networkUnknown:
        // AC-5 race-safety: any non-401/403 failure (timeout, 5xx,
        // connection refused, TLS/DNS). NEVER sign out on a blip — keep
        // the row; the existing offline banner (server_status_provider)
        // covers the degraded-connectivity UX.
        return account;
      case JwtBootstrapResult.valid:
        // No-op — original behaviour.
        return account;
    }
  }

  /// Called by onboarding after a successful sign-in (the controller
  /// already persisted via `AccountStore.upsert`). Refreshing from the
  /// store here keeps a single source of truth and avoids drift.
  ///
  /// Deliberately does NOT re-run the bootstrap validator: we just
  /// minted a fresh JWT, so a redundant network round-trip would only
  /// add latency to the post-sign-in transition.
  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() async {
      final snap = await ref.read(accountStoreProvider).snapshot();
      return snap.activeAccount;
    });
  }

  /// Called by the AuthInterceptor on a 401 — the active pointer has
  /// already been cleared in the store, we just flush our cache so
  /// `redirect` listeners see the change.
  void markSignedOut() {
    state = const AsyncValue.data(null);
  }
}

final authControllerProvider =
    AsyncNotifierProvider<AuthController, Account?>(AuthController.new);
