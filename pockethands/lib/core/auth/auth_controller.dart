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

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'account.dart';
import 'account_store.dart';

class AuthController extends AsyncNotifier<Account?> {
  @override
  Future<Account?> build() async {
    final snap = await ref.watch(accountStoreProvider).snapshot();
    return snap.activeAccount;
  }

  /// Called by onboarding after a successful sign-in (the controller
  /// already persisted via `AccountStore.upsert`). Refreshing from the
  /// store here keeps a single source of truth and avoids drift.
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
