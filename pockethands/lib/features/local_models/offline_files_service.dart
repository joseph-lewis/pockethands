// Offline-Ask PRD §4.6 / T-L7b — per-project offline files PERSISTENCE.
//
// T-L7a (offline_files_policy.dart) decided WHICH files are eligible and built
// the account-namespaced root path. This file is the next sub-step: it takes an
// [OfflineSelection] (the policy's verdict) plus a [OfflineFileSource] (where the
// bytes come from), MATERIALIZES the included files to disk under the namespaced
// root `…/offline/<account>/<repo>/`, and RECORDS the `offline_projects` row via
// [OfflineProjectsDao]. The read-only ASK tools (T-L3) later bind their root to
// that same path so the on-device model can grep/read the mirror.
//
// The byte source is an INTERFACE so this is unit-testable with an in-memory
// fake — no live network (PRD §8 / T-L7b "MOCKED file source"). Disk writes are
// real (a temp dir in tests); writes are defensively path-confined so a crafted
// candidate relPath can never escape the account-namespaced root. Refresh-while-
// online and the toggle UI / LRU eviction policy are the following sub-step
// (T-L7c) — this file ships materialize + a basic evict teardown only.

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;

import '../../core/cache/app_database.dart';
import 'offline_files_policy.dart';

/// Where a repo file's bytes come from. Abstracted so [OfflineFilesService] is
/// unit-testable with an in-memory source (no live network). Production backs
/// this with the server/git file API.
abstract class OfflineFileSource {
  /// Fetch the raw bytes of [relPath] (POSIX, repo-root-relative). Throwing
  /// signals an unfetchable file — the service records it as skipped, not fatal.
  Future<List<int>> readFileBytes(String relPath);
}

/// The outcome of materializing an [OfflineSelection]: the on-disk root, the
/// totals actually written (after runtime binary-sniff + fetch failures), and
/// the per-file written/skipped lists for diagnostics + tests.
class OfflineMaterializeResult {
  const OfflineMaterializeResult({
    required this.rootPath,
    required this.fileCount,
    required this.bytes,
    required this.written,
    required this.skipped,
  });

  /// Account-namespaced offline root the files were written under.
  final String rootPath;

  /// Number of files actually written to disk.
  final int fileCount;

  /// Total bytes actually written to disk.
  final int bytes;

  /// Root-relative POSIX paths that were written.
  final List<String> written;

  /// Root-relative POSIX paths that were dropped at materialize time (fetch
  /// failed, or the fetched bytes looked binary) — distinct from the policy's
  /// compile-time exclusions.
  final List<String> skipped;
}

/// Materializes an [OfflineSelection] to disk and records the `offline_projects`
/// registry row. Account-scoped: the root path and the DB row are both keyed by
/// (account, repo) so two accounts never collide (PRD §6.4).
class OfflineFilesService {
  OfflineFilesService(
    this._dao, {
    OfflineFilesPolicy policy = const OfflineFilesPolicy(),
  }) : _policy = policy;

  final OfflineProjectsDao _dao;
  // Retained for future refresh/re-selection passes (T-L7c); the caps it
  // carries already shaped the [OfflineSelection] handed in here.
  // ignore: unused_field
  final OfflineFilesPolicy _policy;

  /// Status written to `offline_projects.status` once a mirror is materialized.
  static const String statusReady = 'ready';

  /// How many leading bytes of a fetched file to NUL-sniff for binary content.
  static const int _binarySniffBytes = 8192;

  /// Write every included file in [selection] under the account-namespaced root
  /// and upsert the registry row. Files whose bytes can't be fetched or look
  /// binary at runtime are skipped (not fatal). Returns the actual totals.
  Future<OfflineMaterializeResult> materialize({
    required String appSupportPath,
    required String accountId,
    required String repoKey,
    required OfflineSelection selection,
    required OfflineFileSource source,
    DateTime? syncedAt,
  }) async {
    final root = OfflineFilesPolicy.offlineRootPath(
      appSupportPath: appSupportPath,
      accountId: accountId,
      repoKey: repoKey,
    );
    await Directory(root).create(recursive: true);

    var fileCount = 0;
    var totalBytes = 0;
    final written = <String>[];
    final skipped = <String>[];

    for (final c in selection.included) {
      List<int> bytes;
      try {
        bytes = await source.readFileBytes(c.relPath);
      } catch (_) {
        skipped.add(c.relPath);
        continue;
      }
      // Runtime NUL-sniff catches a binary blob that slipped past the policy's
      // extension list (PRD §4.6 "skip binaries").
      final prefix = bytes.length > _binarySniffBytes
          ? bytes.sublist(0, _binarySniffBytes)
          : bytes;
      if (OfflineFilesPolicy.looksBinary(prefix)) {
        skipped.add(c.relPath);
        continue;
      }
      final dest = _confinedFile(root, c.relPath);
      await dest.parent.create(recursive: true);
      await dest.writeAsBytes(bytes, flush: true);
      written.add(c.relPath);
      fileCount += 1;
      totalBytes += bytes.length;
    }

    await _dao.upsert(OfflineProjectsCompanion(
      accountId: Value(accountId),
      repoKey: Value(repoKey),
      rootPath: Value(root),
      fileCount: Value(fileCount),
      bytes: Value(totalBytes),
      syncedAt: syncedAt == null ? const Value.absent() : Value(syncedAt),
      status: const Value(statusReady),
    ));

    return OfflineMaterializeResult(
      rootPath: root,
      fileCount: fileCount,
      bytes: totalBytes,
      written: written,
      skipped: skipped,
    );
  }

  /// Tear down a project's offline mirror: delete its files from disk AND its
  /// registry row (toggle-off / eviction). Idempotent — safe if already gone.
  Future<void> evict({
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

  /// Join [relPath] under [root], rejecting any `.`/`..` segment so a crafted
  /// candidate path can never escape the account-namespaced root (defence in
  /// depth — the policy already drops `..`-bearing excluded dirs).
  File _confinedFile(String root, String relPath) {
    final segments = relPath
        .replaceAll(r'\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.isEmpty || segments.any((s) => s == '.' || s == '..')) {
      throw ArgumentError.value(relPath, 'relPath', 'path traversal rejected');
    }
    return File(p.join(root, p.joinAll(segments)));
  }
}
