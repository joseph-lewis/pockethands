// Offline-Ask PRD §4.6 / T-L7c (sub-step c1) — wiring the per-project
// "Make available offline" toggle to the persisted offline registry (T-L7b)
// and [OfflineFilesService].
//
// This is the c1 slice of T-L7c: the Riverpod seam (DAO + service providers),
// the account-scoped per-repo offline-status read, and the toggle-OFF / evict
// path. The toggle's "enable" DOWNLOAD path depends on a PRODUCTION repo-file
// source — a repo file LISTING + per-file byte fetch over the server/git API —
// which does NOT exist yet (git_ops_api.dart is git-operations only: pull/push/
// diff/merge/PR, with no file-tree/content endpoint). That real source, plus
// refresh-while-online and LRU-cap eviction, is the following sub-step
// (T-L7c2). Until it lands, [offlineFileSourceProvider] is an explicit SHIM
// that yields `null` (unavailable) so the toggle surfaces a "coming soon" note
// instead of silently no-op'ing. Tests override it with a fake source.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';
import '../../core/cache/cache_scope.dart';
import 'offline_files_service.dart';

/// `account_id`-scoped DAO over the `offline_projects` registry (T-L7b).
final offlineProjectsDaoProvider = Provider<OfflineProjectsDao>((ref) {
  return OfflineProjectsDao(ref.watch(appDatabaseProvider));
});

/// Materialize / evict service over [offlineProjectsDaoProvider] (T-L7b).
final offlineFilesServiceProvider = Provider<OfflineFilesService>((ref) {
  return OfflineFilesService(ref.watch(offlineProjectsDaoProvider));
});

/// SHIM (T-L7c2): the production [OfflineFileSource] — a repo file lister +
/// per-file byte fetch over the server/git API — does not exist yet, so the
/// enable/download path has nowhere to pull bytes from. Until T-L7c2 wires the
/// real source this stays `null` (unavailable) and the toggle shows a "coming
/// soon" message instead of pretending to download. Tests override it with a
/// fake source to exercise the materialize path.
final offlineFileSourceProvider = Provider<OfflineFileSource?>((ref) => null);

/// The canonical `offline_projects.repo_key` for a project surface: the git
/// provider + `owner/repo` full name (e.g. `github:octocat/Hello-World`). The
/// policy sanitizes this into a single safe path segment for the on-disk root,
/// so the exact punctuation here only needs to be stable + collision-free.
String repoKeyForProject({
  required String gitProvider,
  required String fullName,
}) =>
    '$gitProvider:$fullName';

/// The persisted offline row for (active account, [repoKey]), or `null` when
/// the project isn't offline-available — or when no account is active.
///
/// Defensive: any DB-open failure degrades to `null` (the offline registry is
/// simply treated as unavailable) rather than throwing. This mirrors the cache
/// layer's network-only fallback so a surface that merely *displays* offline
/// status (the toggle tile) never crashes if the SQLite file can't open.
final offlineProjectRowProvider =
    FutureProvider.family<OfflineProject?, String>((ref, repoKey) async {
  final accountId = ref.watch(activeAccountIdProvider);
  if (accountId == null) return null;
  final dao = ref.watch(offlineProjectsDaoProvider);
  try {
    return await dao.getByKey(accountId, repoKey);
  } catch (_) {
    return null;
  }
});

/// Drives the per-project offline toggle. The evict (toggle-OFF) path is fully
/// functional now; the enable (download) path is gated on the T-L7c2 production
/// source via [canDownload].
class OfflineProjectController {
  OfflineProjectController(this._ref);
  final Ref _ref;

  /// Whether the "enable" (download) path can run — i.e. a real
  /// [OfflineFileSource] is wired. `false` under the T-L7c2 SHIM.
  bool get canDownload => _ref.read(offlineFileSourceProvider) != null;

  /// Toggle OFF: delete the repo's on-disk mirror + its registry row
  /// (idempotent — safe if already gone). No-op when no account is active.
  Future<void> disable({required String repoKey}) async {
    final accountId = _ref.read(activeAccountIdProvider);
    if (accountId == null) return;
    await _ref.read(offlineFilesServiceProvider).evict(
          accountId: accountId,
          repoKey: repoKey,
        );
  }
}

/// Process-wide controller for the offline toggle.
final offlineProjectControllerProvider = Provider<OfflineProjectController>(
  (ref) => OfflineProjectController(ref),
);
