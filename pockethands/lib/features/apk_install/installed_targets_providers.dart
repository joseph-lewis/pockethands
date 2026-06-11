// Drift-backed install/deploy state seam (Install/Deploy Overhaul PRD §2.A2/A3).
//
// `liveInstalledTargetProvider` is the canonical hydration seam: it watches
// the drift `installed_targets` row for one repo (account-scoped, expiry
// filtered by DAO) and emits:
//   - AsyncLoading on first frame
//   - AsyncData(null) when no non-expired row exists or nobody is signed in
//   - AsyncData(InstalledTarget) when a valid row exists
//
// A3 contract: a non-null data value means the Install/Open button must be
// visible immediately — detect results only ADD info, never HIDE the button.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';
import '../../core/cache/cache_scope.dart';

/// Reactive stream of the single `installed_targets` drift row for [repoFullName],
/// scoped to the active account and filtered for non-expired rows by the DAO.
final liveInstalledTargetProvider =
    StreamProvider.family<InstalledTarget?, String>((ref, repoFullName) {
  final accountId = ref.watch(cacheScopeProvider);
  if (accountId == null) {
    return Stream.value(null);
  }
  final db = ref.watch(appDatabaseProvider);
  return db.installedTargetsDao.watchInstalledTarget(accountId, repoFullName);
});

/// One-shot DAO accessor — for tests and writes that don't need reactive updates.
final installedTargetsDaoProvider = Provider<InstalledTargetsDao>((ref) {
  return ref.watch(appDatabaseProvider).installedTargetsDao;
});
