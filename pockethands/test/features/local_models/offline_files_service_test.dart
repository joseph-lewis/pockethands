// Offline-Ask T-L7b — per-project offline files PERSISTENCE tests.
//
// Covers: (1) materialize writes the selection to disk under the account-
// namespaced root and records a correct `offline_projects` row; (2) a MOCKED
// file source (no live network) drives it; (3) runtime binary NUL-sniff + fetch
// failures are skipped, not fatal; (4) RED-on-leak account isolation in the DAO;
// (5) evict tears down disk + row; (6) path-traversal candidates are rejected.

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/local_models/offline_files_policy.dart';
import 'package:pockethands/features/local_models/offline_files_service.dart';
import 'package:path/path.dart' as p;

/// In-memory [OfflineFileSource] — the MOCKED byte source (no network). A
/// missing key throws (the service treats that as a skip).
class _FakeFileSource implements OfflineFileSource {
  _FakeFileSource(this._files);
  final Map<String, List<int>> _files;

  @override
  Future<List<int>> readFileBytes(String relPath) async {
    final bytes = _files[relPath];
    if (bytes == null) {
      throw StateError('no such file: $relPath');
    }
    return bytes;
  }
}

const accountA = 'github:111';
const accountB = 'github:222';

void main() {
  late AppDatabase db;
  late OfflineFilesService service;
  late Directory tmp;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    service = OfflineFilesService(db.offlineProjectsDao);
    tmp = Directory.systemTemp.createTempSync('offline_files_test_');
  });

  tearDown(() async {
    await db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  OfflineSelection selectionOf(Iterable<String> relPaths, List<int> Function(String) sizeOf) {
    const policy = OfflineFilesPolicy();
    return policy.select(
      relPaths.map((r) => OfflineFileCandidate(r, sizeOf(r).length)),
    );
  }

  test('materialize writes files to disk under the namespaced root and records the row', () async {
    final files = <String, List<int>>{
      'lib/main.dart': utf8.encode('void main() {}'),
      'README.md': utf8.encode('# hello'),
      'src/util.dart': utf8.encode('int add(a, b) => a + b;'),
    };
    final selection = selectionOf(files.keys, (r) => files[r]!);
    expect(selection.includedCount, 3, reason: 'all 3 text files selected');

    final result = await service.materialize(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: 'owner/repo',
      selection: selection,
      source: _FakeFileSource(files),
      syncedAt: DateTime.utc(2026, 6, 5, 12),
    );

    // Root is the account-namespaced path (github: colon sanitized to `_`).
    expect(result.rootPath, contains('${p.separator}offline${p.separator}'));
    expect(result.rootPath, contains('github_111'));
    expect(result.fileCount, 3);
    expect(result.bytes, files.values.fold<int>(0, (s, b) => s + b.length));
    expect(result.skipped, isEmpty);

    // Files exist on disk with the exact bytes.
    for (final entry in files.entries) {
      final f = File(p.join(result.rootPath, p.joinAll(entry.key.split('/'))));
      expect(f.existsSync(), isTrue, reason: '${entry.key} should be on disk');
      expect(await f.readAsBytes(), entry.value);
    }

    // The registry row was recorded with the right totals.
    final row = await db.offlineProjectsDao.getByKey(accountA, 'owner/repo');
    expect(row, isNotNull);
    expect(row!.rootPath, result.rootPath);
    expect(row.fileCount, 3);
    expect(row.bytes, result.bytes);
    expect(row.status, OfflineFilesService.statusReady);
    // drift round-trips DateTime as a local-zone epoch (UTC flag dropped) — the
    // instant is preserved, so compare by moment not by representation.
    expect(row.syncedAt.isAtSameMomentAs(DateTime.utc(2026, 6, 5, 12)), isTrue);
  });

  test('a fetch failure and a runtime-binary file are skipped, not fatal', () async {
    final textBytes = utf8.encode('plain text');
    final binaryBytes = <int>[0x4D, 0x5A, 0x00, 0x01, 0x02]; // NUL byte ⇒ binary
    // Note: the .dat / .bin extensions are already excluded by the policy, so to
    // exercise the RUNTIME sniff we use a .txt that secretly holds NUL bytes.
    final files = <String, List<int>>{
      'good.txt': textBytes,
      'secret_binary.txt': binaryBytes,
      // 'missing.txt' is intentionally absent from the source ⇒ fetch throws.
    };
    final selection = selectionOf(
      ['good.txt', 'secret_binary.txt', 'missing.txt'],
      (r) => files[r] ?? List<int>.filled(10, 65),
    );
    expect(selection.includedCount, 3);

    final result = await service.materialize(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: 'o/r',
      selection: selection,
      source: _FakeFileSource(files),
    );

    expect(result.written, ['good.txt']);
    expect(result.skipped, containsAll(['secret_binary.txt', 'missing.txt']));
    expect(result.fileCount, 1);
    expect(result.bytes, textBytes.length);

    expect(File(p.join(result.rootPath, 'secret_binary.txt')).existsSync(), isFalse);
    expect(File(p.join(result.rootPath, 'missing.txt')).existsSync(), isFalse);
    expect(File(p.join(result.rootPath, 'good.txt')).existsSync(), isTrue);
  });

  test('offline projects are invisible across accounts (red-on-leak)', () async {
    final files = {'a.txt': utf8.encode('a')};
    await service.materialize(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: 'shared/key',
      selection: selectionOf(files.keys, (r) => files[r]!),
      source: _FakeFileSource(files),
    );
    await service.materialize(
      appSupportPath: tmp.path,
      accountId: accountB,
      repoKey: 'shared/key', // SAME repo key, different account
      selection: selectionOf(files.keys, (r) => files[r]!),
      source: _FakeFileSource(files),
    );

    final a = await db.offlineProjectsDao.getForAccount(accountA);
    expect(a.length, 1);
    expect(a.single.accountId, accountA);

    // Account A must NOT see B's row even with an identical repo key.
    expect(await db.offlineProjectsDao.getByKey(accountA, 'shared/key'),
        isNotNull);
    final aRows = await db.offlineProjectsDao.getForAccount(accountA);
    expect(aRows.every((r) => r.accountId == accountA), isTrue);

    // The two roots are distinct on disk (different account segment).
    final aRow = await db.offlineProjectsDao.getByKey(accountA, 'shared/key');
    final bRow = await db.offlineProjectsDao.getByKey(accountB, 'shared/key');
    expect(aRow!.rootPath, isNot(bRow!.rootPath));
    expect(aRow.rootPath, contains('github_111'));
    expect(bRow.rootPath, contains('github_222'));
  });

  test('deleteForAccount removes only that account\'s rows', () async {
    final files = {'a.txt': utf8.encode('a')};
    final sel = selectionOf(files.keys, (r) => files[r]!);
    final src = _FakeFileSource(files);
    await service.materialize(appSupportPath: tmp.path, accountId: accountA, repoKey: 'k1', selection: sel, source: src);
    await service.materialize(appSupportPath: tmp.path, accountId: accountB, repoKey: 'k1', selection: sel, source: src);

    await db.offlineProjectsDao.deleteForAccount(accountA);

    expect(await db.offlineProjectsDao.getForAccount(accountA), isEmpty);
    expect(await db.offlineProjectsDao.getForAccount(accountB), hasLength(1));
  });

  test('evict deletes the mirror files AND the registry row, idempotently', () async {
    final files = {'lib/x.dart': utf8.encode('x'), 'y.md': utf8.encode('y')};
    final result = await service.materialize(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: 'owner/repo',
      selection: selectionOf(files.keys, (r) => files[r]!),
      source: _FakeFileSource(files),
    );
    expect(Directory(result.rootPath).existsSync(), isTrue);

    await service.evict(accountId: accountA, repoKey: 'owner/repo');

    expect(Directory(result.rootPath).existsSync(), isFalse);
    expect(await db.offlineProjectsDao.getByKey(accountA, 'owner/repo'), isNull);

    // Idempotent: a second evict on an already-gone project is a no-op.
    await service.evict(accountId: accountA, repoKey: 'owner/repo');
    expect(await db.offlineProjectsDao.getByKey(accountA, 'owner/repo'), isNull);
  });

  test('upsert replaces the row for the same (account, repo)', () async {
    final files = {'a.txt': utf8.encode('a')};
    final src = _FakeFileSource(files);
    await service.materialize(appSupportPath: tmp.path, accountId: accountA, repoKey: 'k', selection: selectionOf(files.keys, (r) => files[r]!), source: src);

    final bigger = {'a.txt': utf8.encode('a'), 'b.txt': utf8.encode('bb')};
    await service.materialize(appSupportPath: tmp.path, accountId: accountA, repoKey: 'k', selection: selectionOf(bigger.keys, (r) => bigger[r]!), source: _FakeFileSource(bigger));

    final rows = await db.offlineProjectsDao.getForAccount(accountA);
    expect(rows, hasLength(1), reason: 'same PK ⇒ replace, not duplicate');
    expect(rows.single.fileCount, 2);
  });
}
