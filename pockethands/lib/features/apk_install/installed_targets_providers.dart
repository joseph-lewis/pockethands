// Drift-backed install/deploy state seam (Install/Deploy Overhaul PRD §2.A2).
//
// A2 requires the Install/Open app-bar button to hydrate from the on-device
// `installed_targets` drift table FIRST — so a known-live deploy/install shows
// the Open button on the VERY FIRST FRAME, before `/web/sites` and `/web/detect`
// resolve over the network — and only THEN revalidate in the background.
//
// These providers are that seam:
//   - [installedTargetsDaoProvider] exposes the account-scoped DAO.
//   - [installedTargetsForRepoProvider] is a reactive (Stream) family that
//     yields the active account's rows for one repo, so the button rebuilds when
//     a deploy completes / a row expires WITHOUT a manual refresh.
//   - [liveInstalledTargetProvider] is the synchronous-on-first-frame read the
//     button uses: given a seeded drift `live` row it returns that row from the
//     stream's current value, so `pump()` (no settle, no network) already shows
//     Open. An expired/torn-down row returns `null` ⇒ the button stays Install.
//
// PER-USER ISOLATION (AGENTS.md rule 3): every query is fenced by
// [activeAccountIdProvider]; a `null` scope (nobody signed in) yields no rows so
// the cache is effectively disabled rather than leaking across accounts.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/cache/app_database.dart';
import '../../core/cache/cache_scope.dart';

/// The account-scoped DAO for the `installed_targets` table.
final installedTargetsDaoProvider =
    Provider<InstalledTargetsDao>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return InstalledTargetsDao(db);
});

/// Reactive Stream of all install/deploy rows for one repo, account-fenced.
/// This is what powers the "button flips to Open when deploy completes" behavior.
final installedTargetsForRepoProvider =
    StreamProvider.family<List<InstalledTarget>, String>((ref, repo) {
  final accountId = ref.watch(cacheScopeProvider);
  if (accountId == null) {
    // Not signed in → no cache, return empty stream.
    return Stream.value([]);
  }
  final dao = ref.watch(installedTargetsDaoProvider);
  return dao.watchForRepo(accountId, repo);
});

/// Synchronous read of a LIVE (status='live' AND not expired) drift row for
/// a (repo, target) pair.
///
/// This is the "hydrate from drift FIRST" provider: it reads the stream's
/// *current value* synchronously, so `pump()` (no settle, no network) already
/// shows the Open button when a drift row exists. A `null` result means either:
///   - No row exists (never deployed).
///   - Row exists but is expired/torn-down (must revalidate → Install).
///   - Not signed in (cache disabled).
///
/// This is a [Provider], not a [StreamProvider], because we need a single
/// synchronous value for the button's `build()` method. The reactive behavior
/// comes from watching [installedTargetsForRepoProvider] above — when that
/// stream emits, this provider re-computes and the button rebuilds.
final liveInstalledTargetProvider =
    Provider.family<InstalledTarget?, String>((ref, repo) {
  final accountId = ref.watch(cacheScopeProvider);
  if (accountId == null) {
    // Not signed in → no cache.
    return null;
  }
  // Read the *current value* of the stream synchronously.
  // This is the critical "first frame" optimization: no async await.
  final targetsAsync = ref.watch(installedTargetsForRepoProvider(repo));
  final targets = targetsAsync.valueOrNull ?? [];
  final now = DateTime.now();
  for (final target in targets) {
    if (target.status == 'live' &&
        target.accountId == accountId &&
        target.repoFullName == repo) {
      // Also check expiresAt: a live row that's past expiry is NOT live.
      if (target.expiresAt == null || target.expiresAt!.isAfter(now)) {
        return target;
      }
    }
  }
  return null;
});