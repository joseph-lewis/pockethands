import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/cache/app_database.dart';
import '../../core/cache/cache_scope.dart';

/// Reactive stream of the single installed_targets drift row for [repoFullName],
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

/// One-shot accessor — gets the first live row for [repoFullName] (tests use this).
final installedTargetsForRepoProvider =
    FutureProvider.family<InstalledTarget?, String>((ref, repoFullName) async {
  final accountId = ref.watch(cacheScopeProvider);
  if (accountId == null) return null;
  final db = ref.watch(appDatabaseProvider);
  return (await db.installedTargetsDao.getLive(accountId, repoFullName, 'web')) ??
      db.installedTargetsDao.getLive(accountId, repoFullName, 'apk');
});

/// One-shot DAO accessor — for tests and writes that don't need reactive updates.
final installedTargetsDaoProvider = Provider<InstalledTargetsDao>((ref) {
  return ref.watch(appDatabaseProvider).installedTargetsDao;
});
