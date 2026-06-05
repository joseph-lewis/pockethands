// Hybrid Local-EDIT T-H1 — "Download for offline EDIT" service tests.
//
// Covers the T-H1 verify criteria: (1) checkout materializes a real working copy
// (files + `.git`) under the account+project-namespaced `offline-repos/` root and
// records the registry row with branch + size; (2) size accounting walks the real
// tree (including `.git`); (3) a re-download REPLACES the prior copy (exact size);
// (4) a failing checkout leaves no row and no leftover dir, and rethrows;
// (5) remove tears down disk + row, idempotently; (6) per-account + per-project
// isolation (distinct roots, account-fenced reads, RED-on-leak); (7) the root path
// is namespaced so `..`/`:`-bearing ids cannot escape `offline-repos/`.
//
// The git backend is FAKED (an [EditRepoCheckout] that writes plain files) — no
// live network, no git toolchain. Disk writes are real (a temp dir).

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/local_edit/edit_repo_service.dart';
import 'package:path/path.dart' as p;

const accountA = 'github:111';
const accountB = 'github:222';
const repoKey = 'github:owner/repo';

/// A fake [EditRepoCheckout] that writes a deterministic working copy (files +
/// a `.git/HEAD`) into [destPath], standing in for the real clone backend (T-H4).
class _FakeCheckout implements EditRepoCheckout {
  _FakeCheckout({
    this.files = const {
      'README.md': 'hello',
      'lib/main.dart': 'void main() {}',
      '.git/HEAD': 'ref: refs/heads/main\n',
    },
  });

  final Map<String, String> files;

  /// Default branch reported when the caller doesn't request a specific one.
  static const String defaultBranch = 'main';
  int calls = 0;

  @override
  Future<String> checkout({
    required String destPath,
    required String repoKey,
    String? branch,
  }) async {
    calls += 1;
    for (final entry in files.entries) {
      final f = File(p.join(destPath, p.joinAll(entry.key.split('/'))));
      await f.parent.create(recursive: true);
      await f.writeAsString(entry.value, flush: true);
    }
    return branch ?? defaultBranch;
  }
}

/// An [EditRepoCheckout] that always fails — to assert no row / no leftover dir.
class _FailingCheckout implements EditRepoCheckout {
  @override
  Future<String> checkout({
    required String destPath,
    required String repoKey,
    String? branch,
  }) async {
    // Write something first, so we also prove the partial dir is cleaned up.
    await File(p.join(destPath, 'partial.txt')).writeAsString('half');
    throw StateError('clone failed');
  }
}

void main() {
  late AppDatabase db;
  late EditRepoService service;
  late Directory tmp;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    service = EditRepoService(db.offlineEditReposDao);
    tmp = Directory.systemTemp.createTempSync('edit_repo_test_');
  });

  tearDown(() async {
    await db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('editRepoRootPath is namespaced under offline-repos and escape-proof', () {
    final root = EditRepoService.editRepoRootPath(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: repoKey,
    );
    expect(root, contains('${p.separator}offline-repos${p.separator}'));
    // `:` and `/` collapse to a single safe segment ⇒ no traversal, no nesting.
    expect(root, contains('github_111'));
    expect(root, contains('github_owner_repo'));
    expect(root, isNot(contains('..')));

    // A `..`-only id cannot produce an escaping segment.
    expect(
      () => EditRepoService.editRepoRootPath(
        appSupportPath: tmp.path,
        accountId: '..',
        repoKey: repoKey,
      ),
      throwsArgumentError,
    );
  });

  test('downloadForEdit checks out a working copy, sizes it, records the row',
      () async {
    final checkout = _FakeCheckout();
    final result = await service.downloadForEdit(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: repoKey,
      checkout: checkout,
      checkedOutAt: DateTime.utc(2026, 6, 6, 9),
    );

    expect(checkout.calls, 1);
    expect(result.branch, 'main');
    // A real `.git` was written ⇒ it is counted in the on-disk footprint.
    expect(result.fileCount, 3);
    final expectedBytes = checkout.files.values
        .fold<int>(0, (s, v) => s + v.codeUnits.length);
    expect(result.bytes, expectedBytes);

    // Files (incl. .git/HEAD) exist on disk under the namespaced root.
    expect(File(p.join(result.rootPath, 'README.md')).existsSync(), isTrue);
    expect(File(p.join(result.rootPath, 'lib', 'main.dart')).existsSync(), isTrue);
    expect(File(p.join(result.rootPath, '.git', 'HEAD')).existsSync(), isTrue);

    // The registry row matches the result.
    final row = await db.offlineEditReposDao.getByKey(accountA, repoKey);
    expect(row, isNotNull);
    expect(row!.rootPath, result.rootPath);
    expect(row.branch, 'main');
    expect(row.fileCount, 3);
    expect(row.bytes, expectedBytes);
    expect(row.status, EditRepoService.statusReady);
    expect(row.checkedOutAt.isAtSameMomentAs(DateTime.utc(2026, 6, 6, 9)), isTrue);
  });

  test('an explicit branch is honored and recorded', () async {
    final result = await service.downloadForEdit(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: repoKey,
      checkout: _FakeCheckout(),
      branch: 'feature/x',
    );
    expect(result.branch, 'feature/x');
    final row = await db.offlineEditReposDao.getByKey(accountA, repoKey);
    expect(row!.branch, 'feature/x');
  });

  test('re-download replaces the prior copy with exact size accounting',
      () async {
    await service.downloadForEdit(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: repoKey,
      checkout: _FakeCheckout(files: const {
        'a.txt': 'aaaa',
        'b.txt': 'bb',
        '.git/HEAD': 'ref: refs/heads/main\n',
      }),
    );

    // Second checkout has a DIFFERENT (smaller) file set — the stale file must go.
    final result = await service.downloadForEdit(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: repoKey,
      checkout: _FakeCheckout(files: const {
        'a.txt': 'a',
        '.git/HEAD': 'ref: refs/heads/main\n',
      }),
    );

    expect(File(p.join(result.rootPath, 'b.txt')).existsSync(), isFalse,
        reason: 're-download must not leave the prior copy behind');
    expect(result.fileCount, 2);
    expect(result.bytes, 'a'.length + 'ref: refs/heads/main\n'.length);

    final rows = await db.offlineEditReposDao.getForAccount(accountA);
    expect(rows, hasLength(1), reason: 'same PK ⇒ replace, not duplicate');
  });

  test('a failing checkout records no row and leaves no directory, and rethrows',
      () async {
    await expectLater(
      service.downloadForEdit(
        appSupportPath: tmp.path,
        accountId: accountA,
        repoKey: repoKey,
        checkout: _FailingCheckout(),
      ),
      throwsStateError,
    );

    final root = EditRepoService.editRepoRootPath(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: repoKey,
    );
    expect(Directory(root).existsSync(), isFalse,
        reason: 'partial checkout must be cleaned up');
    expect(await db.offlineEditReposDao.getByKey(accountA, repoKey), isNull);
  });

  test('remove deletes the working copy AND the registry row, idempotently',
      () async {
    final result = await service.downloadForEdit(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: repoKey,
      checkout: _FakeCheckout(),
    );
    expect(Directory(result.rootPath).existsSync(), isTrue);

    await service.remove(accountId: accountA, repoKey: repoKey);

    expect(Directory(result.rootPath).existsSync(), isFalse);
    expect(await db.offlineEditReposDao.getByKey(accountA, repoKey), isNull);

    // Idempotent: removing an already-gone repo is a no-op (no throw).
    await service.remove(accountId: accountA, repoKey: repoKey);
    expect(await db.offlineEditReposDao.getByKey(accountA, repoKey), isNull);
  });

  test('offline-edit repos are isolated per account (distinct roots, red-on-leak)',
      () async {
    await service.downloadForEdit(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: repoKey, // SAME repo key…
      checkout: _FakeCheckout(),
    );
    await service.downloadForEdit(
      appSupportPath: tmp.path,
      accountId: accountB,
      repoKey: repoKey, // …different account
      checkout: _FakeCheckout(),
    );

    final aRow = await db.offlineEditReposDao.getByKey(accountA, repoKey);
    final bRow = await db.offlineEditReposDao.getByKey(accountB, repoKey);
    expect(aRow, isNotNull);
    expect(bRow, isNotNull);

    // Distinct on-disk roots (different account segment) — per-user isolation.
    expect(aRow!.rootPath, isNot(bRow!.rootPath));
    expect(aRow.rootPath, contains('github_111'));
    expect(bRow.rootPath, contains('github_222'));

    // Account A sees only its own row.
    final aRows = await db.offlineEditReposDao.getForAccount(accountA);
    expect(aRows, hasLength(1));
    expect(aRows.single.accountId, accountA);

    // Removing A's copy leaves B's intact (and B's files still on disk).
    await service.remove(accountId: accountA, repoKey: repoKey);
    expect(await db.offlineEditReposDao.getByKey(accountA, repoKey), isNull);
    expect(await db.offlineEditReposDao.getByKey(accountB, repoKey), isNotNull);
    expect(Directory(bRow.rootPath).existsSync(), isTrue);
  });

  test('deleteForAccount removes only that account\'s rows', () async {
    await service.downloadForEdit(
      appSupportPath: tmp.path,
      accountId: accountA,
      repoKey: repoKey,
      checkout: _FakeCheckout(),
    );
    await service.downloadForEdit(
      appSupportPath: tmp.path,
      accountId: accountB,
      repoKey: repoKey,
      checkout: _FakeCheckout(),
    );

    await db.offlineEditReposDao.deleteForAccount(accountA);

    expect(await db.offlineEditReposDao.getForAccount(accountA), isEmpty);
    expect(await db.offlineEditReposDao.getForAccount(accountB), hasLength(1));
  });
}
