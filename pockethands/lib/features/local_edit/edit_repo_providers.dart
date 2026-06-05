// Hybrid Local-EDIT PRD §4.1 / T-H1 — Riverpod seam for the offline-EDIT
// working-copy registry (DAO + service providers), the account-scoped per-repo
// row read, and the SHIM for the not-yet-wired git checkout backend.
//
// Mirrors offline_project_controller.dart (the Offline-Ask T-L7c seam): the
// "download" path needs a PRODUCTION git checkout backend (libgit2-FFI / pure-Dart
// git / bundled binary, §4.3) which is DECIDED + wired in T-H4. Until then
// [editRepoCheckoutProvider] is an explicit `null` SHIM so a UI can surface a
// "coming soon" state instead of pretending to clone; tests override it with a
// fake [EditRepoCheckout].

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';
import '../../core/cache/cache_scope.dart';
import 'edit_repo_service.dart';

/// `account_id`-scoped DAO over the `offline_edit_repos` registry (T-H1).
final offlineEditReposDaoProvider = Provider<OfflineEditReposDao>((ref) {
  return OfflineEditReposDao(ref.watch(appDatabaseProvider));
});

/// Download / size / remove service over [offlineEditReposDaoProvider] (T-H1).
final editRepoServiceProvider = Provider<EditRepoService>((ref) {
  return EditRepoService(ref.watch(offlineEditReposDaoProvider));
});

/// SHIM (T-H4): the production [EditRepoCheckout] git backend does not exist yet,
/// so the download path has nowhere to clone from. Until T-H4 wires the real
/// backend this stays `null` (unavailable) and a surface shows a "coming soon"
/// note instead of pretending to download. Tests override it with a fake.
final editRepoCheckoutProvider = Provider<EditRepoCheckout?>((ref) => null);

/// The persisted offline-EDIT row for (active account, [repoKey]), or `null` when
/// the project isn't downloaded for edit — or when no account is active.
///
/// Defensive: any DB-open failure degrades to `null` (the registry is simply
/// treated as unavailable) rather than throwing, mirroring
/// `offlineProjectRowProvider`.
final offlineEditRepoRowProvider =
    FutureProvider.family<OfflineEditRepo?, String>((ref, repoKey) async {
  final accountId = ref.watch(activeAccountIdProvider);
  if (accountId == null) return null;
  final dao = ref.watch(offlineEditReposDaoProvider);
  try {
    return await dao.getByKey(accountId, repoKey);
  } catch (_) {
    return null;
  }
});

/// Drives the per-project "Download for offline EDIT" / "Remove offline copy"
/// actions. The remove path is fully functional now; the download path is gated
/// on the T-H4 production checkout backend via [canDownload].
class EditRepoController {
  EditRepoController(this._ref);
  final Ref _ref;

  /// Whether the download path can run — i.e. a real [EditRepoCheckout] backend
  /// is wired. `false` under the T-H4 SHIM.
  bool get canDownload => _ref.read(editRepoCheckoutProvider) != null;

  /// Download [repoKey] for offline edit using the wired checkout backend.
  /// No-ops to `null` when no account is active or the backend is the SHIM
  /// (callers should gate on [canDownload] and show the "coming soon" state).
  Future<EditRepoDownloadResult?> download({
    required String appSupportPath,
    required String repoKey,
    String? branch,
  }) async {
    final accountId = _ref.read(activeAccountIdProvider);
    if (accountId == null) return null;
    final checkout = _ref.read(editRepoCheckoutProvider);
    if (checkout == null) return null;
    return _ref.read(editRepoServiceProvider).downloadForEdit(
          appSupportPath: appSupportPath,
          accountId: accountId,
          repoKey: repoKey,
          checkout: checkout,
          branch: branch,
        );
  }

  /// "Remove offline copy": delete the on-disk working copy + registry row
  /// (idempotent). No-op when no account is active.
  Future<void> remove({required String repoKey}) async {
    final accountId = _ref.read(activeAccountIdProvider);
    if (accountId == null) return;
    await _ref.read(editRepoServiceProvider).remove(
          accountId: accountId,
          repoKey: repoKey,
        );
  }
}

/// Process-wide controller for the offline-EDIT download/remove actions.
final editRepoControllerProvider = Provider<EditRepoController>(
  (ref) => EditRepoController(ref),
);
