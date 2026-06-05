// Hybrid Local-EDIT PRD §4.1 / T-H1 — "Download for offline EDIT": the per-project
// WORKING-COPY checkout service.
//
// Offline Ask (T-L7) mirrors a repo's *text files* into a flat read cache the
// model greps. Edit mode needs MORE: a real checkout WITH a `.git` so the edit
// lane can later diff/commit/push (T-H4+). This service owns that lifecycle —
// build the account+project-namespaced root under `offline-repos/<account>/<project>/`,
// materialize the working copy, record the `offline_edit_repos` registry row with
// branch + size, and tear it all down on "Remove offline copy".
//
// Following the Offline-Ask pattern (offline_files_service.dart), the bytes/`.git`
// come from an INJECTABLE [EditRepoCheckout] interface so this is unit-testable with
// an in-memory fake — no live network and no git toolchain in tests. The REAL git
// backend (libgit2-FFI / pure-Dart git / bundled binary, §4.3) is decided + wired in
// T-H4; until then [editRepoCheckoutProvider] is a null SHIM (see edit_repo_providers).
// Disk writes/teardown are real; the root path is account+project-namespaced so a
// crafted id can never escape it and two users/projects never collide (PRD §6.5).

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;

import '../../core/cache/app_database.dart';

/// Where a downloaded-for-edit repo's working copy (files + `.git`) comes from.
/// Abstracted (mirrors Offline Ask's `OfflineFileSource`) so [EditRepoService] is
/// unit-testable with a fake; the REAL clone backend lands in T-H4 (§4.3).
abstract class EditRepoCheckout {
  /// Populate [destPath] (already created + empty) with a real working copy of
  /// [repoKey] at [branch] (or the repo's default branch when null), including a
  /// `.git` so the edit lane can diff/commit/push later. Returns the branch
  /// actually checked out. Throwing aborts the download — [EditRepoService]
  /// cleans up the partial directory and records nothing.
  Future<String> checkout({
    required String destPath,
    required String repoKey,
    String? branch,
  });
}

/// The outcome of a successful [EditRepoService.downloadForEdit]: the on-disk
/// checkout root, the checked-out branch, and the measured size (for the
/// "branch + size" UI and the registry row).
class EditRepoDownloadResult {
  const EditRepoDownloadResult({
    required this.rootPath,
    required this.branch,
    required this.fileCount,
    required this.bytes,
  });

  /// Account+project-namespaced working-copy root the repo was checked out into.
  final String rootPath;

  /// The branch actually checked out (as reported by the [EditRepoCheckout]).
  final String branch;

  /// Number of regular files on disk under the root (includes `.git` contents —
  /// this is the real on-disk footprint the user is shown).
  final int fileCount;

  /// Total bytes on disk under the root.
  final int bytes;
}

/// Downloads, registers, sizes, and removes per-project offline-EDIT working
/// copies. Account-scoped + per-project: both the on-disk root and the DB row are
/// keyed by (account, repo) so two accounts/projects never collide (PRD §6.5).
class EditRepoService {
  EditRepoService(this._dao);

  final OfflineEditReposDao _dao;

  /// Status written to `offline_edit_repos.status` once a working copy is ready.
  static const String statusReady = 'ready';

  /// Top-level dir that holds every offline-EDIT checkout, kept SEPARATE from the
  /// Offline-Ask read mirror (`offline/`) per PRD §4.1.
  static const String rootDirName = 'offline-repos';

  /// Build the account+project-namespaced working-copy ROOT for [repoKey] under
  /// [appSupportPath]: `<appSupport>/offline-repos/<account>/<project>`. Both ids
  /// are sanitized into a single safe path segment (so `github:owner/repo`
  /// collapses to one segment), which makes cross-account/cross-project collision
  /// and `..` traversal impossible by construction (PRD §4.1 / §6.5 isolation;
  /// mirrors `OfflineFilesPolicy.offlineRootPath`).
  static String editRepoRootPath({
    required String appSupportPath,
    required String accountId,
    required String repoKey,
  }) {
    final account = _sanitizeSegment(accountId);
    final project = _sanitizeSegment(repoKey);
    if (account.isEmpty) {
      throw ArgumentError.value(accountId, 'accountId', 'empty after sanitize');
    }
    if (project.isEmpty) {
      throw ArgumentError.value(repoKey, 'repoKey', 'empty after sanitize');
    }
    return p.join(appSupportPath, rootDirName, account, project);
  }

  /// Check out [repoKey] into its namespaced root via [checkout], measure the
  /// on-disk size, and upsert the registry row. A re-download REPLACES any prior
  /// copy so the recorded size is always exact. If [checkout] throws, the partial
  /// directory is removed and no row is written (returns the error).
  Future<EditRepoDownloadResult> downloadForEdit({
    required String appSupportPath,
    required String accountId,
    required String repoKey,
    required EditRepoCheckout checkout,
    String? branch,
    DateTime? checkedOutAt,
  }) async {
    final root = editRepoRootPath(
      appSupportPath: appSupportPath,
      accountId: accountId,
      repoKey: repoKey,
    );
    final dir = Directory(root);
    // Start from a clean root so size accounting reflects only this checkout.
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    await dir.create(recursive: true);

    final String checkedOutBranch;
    try {
      checkedOutBranch = await checkout.checkout(
        destPath: root,
        repoKey: repoKey,
        branch: branch,
      );
    } catch (_) {
      // Never leave a half-written checkout (or a stale row) behind on failure.
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      rethrow;
    }

    final size = await _measure(dir);

    await _dao.upsert(OfflineEditReposCompanion(
      accountId: Value(accountId),
      repoKey: Value(repoKey),
      rootPath: Value(root),
      branch: Value(checkedOutBranch),
      fileCount: Value(size.fileCount),
      bytes: Value(size.bytes),
      checkedOutAt:
          checkedOutAt == null ? const Value.absent() : Value(checkedOutAt),
      status: const Value(statusReady),
    ));

    return EditRepoDownloadResult(
      rootPath: root,
      branch: checkedOutBranch,
      fileCount: size.fileCount,
      bytes: size.bytes,
    );
  }

  /// "Remove offline copy": delete the on-disk working copy AND its registry row
  /// (idempotent — safe if already gone).
  Future<void> remove({
    required String accountId,
    required String repoKey,
  }) async {
    final row = await _dao.getByKey(accountId, repoKey);
    if (row != null) {
      final dir = Directory(row.rootPath);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    }
    await _dao.remove(accountId, repoKey);
  }

  /// Walk [dir] summing the size + count of every regular file (following the
  /// real on-disk tree, NOT symlinks). Includes `.git` — this is the true
  /// footprint the "size" UI shows.
  Future<_DirSize> _measure(Directory dir) async {
    var bytes = 0;
    var fileCount = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        bytes += await entity.length();
        fileCount += 1;
      }
    }
    return _DirSize(fileCount: fileCount, bytes: bytes);
  }

  /// Collapse [raw] to a single filesystem-safe path segment: keep
  /// `[A-Za-z0-9._-]`, replace everything else (including `/`, `\`, `:`) with
  /// `_`, and refuse the traversal segments `.`/`..` outright (mirrors
  /// `OfflineFilesPolicy._sanitizeSegment`).
  static String _sanitizeSegment(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (cleaned == '.' || cleaned == '..') {
      throw ArgumentError.value(raw, 'segment', 'traversal segment not allowed');
    }
    return cleaned;
  }
}

class _DirSize {
  const _DirSize({required this.fileCount, required this.bytes});
  final int fileCount;
  final int bytes;
}
