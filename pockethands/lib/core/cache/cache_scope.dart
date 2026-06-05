// Account-namespaced cache scope (PRD §4.4 / T-C3).
//
// The offline cache is per-user (AGENTS.md rule 3): every cache row carries an
// `account_id` (= `github:<id>`, the canonical [Account.userId]) and every DAO
// query is `WHERE account_id = ?`. These providers are the single seam that
// derives the active scope so repositories (T-C4+) never re-derive it.
//
//   - [activeAccountIdProvider] — the raw `github:<id>` of the signed-in account,
//     or `null` when nobody is signed in (cache disabled).
//   - [cacheScopeProvider] — the value repositories pass as the `account_id`
//     column. Currently identical to [activeAccountIdProvider]; kept distinct so
//     that if the scoping key ever gains another dimension (e.g. a device id),
//     only this provider changes and every repository inherits it.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth_controller.dart';

/// The active account's canonical id (`github:<numeric_user_id>`), or `null`
/// when no account is active or auth is still resolving.
///
/// `Account.userId` already equals the JWT `sub` claim `github:<id>` (see
/// `account.dart`), so this is a direct read — no string surgery needed. We use
/// `valueOrNull` so a still-loading or errored [authControllerProvider] yields
/// `null` (treated as "no scope / cache disabled") rather than throwing.
final activeAccountIdProvider = Provider<String?>((ref) {
  final account = ref.watch(authControllerProvider).valueOrNull;
  return account?.userId;
});

/// The `account_id` cache scope every repository writes/queries under. `null`
/// ⇒ no signed-in account, so callers MUST skip cache reads/writes entirely
/// (never fall back to an unscoped query — that would leak across accounts).
final cacheScopeProvider = Provider<String?>((ref) {
  return ref.watch(activeAccountIdProvider);
});
