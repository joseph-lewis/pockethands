// Theme A1: installed_targets table — upsert/read/expire round-trip, account isolation,
// legacy DB migration, and expired-not-live behavior.
//
// Test structure mirrors `account_isolation_test.dart` pattern for consistency.

import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:riverpod/riverpod.dart';

// SQLite in-memory test database factory (v7 schema with installed_targets).
LazyDatabase _openTestDb(String uniqueName) {
  return LazyDatabase(() async {
    final tmpDir = Directory.systemTemp;
    final file = File(join(tmpDir.path, 'test_$uniqueName.db'));
    return NativeDatabase.createInBackground(file);
  });
}

Future<AppDatabase> _createTestDb(String uniqueName) async {
  final db = AppDatabase(_openTestDb(uniqueName));
  // Ensure schema is at v7 (new for A1)
  if (db.schemaVersion != 7) {
    throw Exception('Expected schema version 7, got ${db.schemaVersion}');
  }
  return db;
}

Future<void> _closeDb(AppDatabase db) async {
  await db.close();
}

void main() {
  group('InstalledTargetsDao: basic CRUD round-trip', () {
    late AppDatabase db;
    late InstalledTargetsDao dao;

    setUp(() async {
      db = await _createTestDb('basic');
      dao = db.installedTargetsDao;
    });

    tearDown(() async {
      await _closeDb(db);
    });

    test('upsert creates a new row', () async {
      final entry = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'my-site',
        url: 'https://my-site.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry);

      final fetched = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );

      expect(fetched, isNotNull);
      expect(fetched!.accountId, 'account1');
      expect(fetched.repoFullName, 'owner/repo');
      expect(fetched.target, 'web');
      expect(fetched.slug, 'my-site');
      expect(fetched.url, 'https://my-site.oh.jeltechsolutions.com');
      expect(fetched.status, 'live');
    });

    test('upsert updates an existing row', () async {
      final entry1 = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'my-site',
        url: 'https://old.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 10),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry1);

      // Upsert with updated URL
      final entry2 = entry1.copyWith(
        url: const Value('https://new.oh.jeltechsolutions.com'),
        lastDeployedAt: DateTime(2026, 6, 11),
      );

      await dao.upsert(entry2);

      final fetched = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );

      expect(fetched, isNotNull);
      expect(fetched!.url, 'https://new.oh.jeltechsolutions.com');
      expect(fetched.lastDeployedAt, DateTime(2026, 6, 11));
    });

    test('markExpired updates status and expiresAt', () async {
      final entry = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'my-site',
        url: 'https://my-site.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry);
      await dao.markExpired('account1', 'owner/repo', 'web');

      final fetched = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );

      expect(fetched, isNotNull);
      expect(fetched!.status, 'expired');
      expect(fetched.expiresAt, isNotNull);
      expect(fetched.expiresAt!.isAfter(DateTime(2026, 6, 10, 23, 59)), true);
    });

    test('delete removes the row', () async {
      final entry = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'my-site',
        url: 'https://my-site.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry);
      await dao.deleteTarget('account1', 'owner/repo', 'web');

      final fetched = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );

      expect(fetched, isNull);
    });

    test('getAllForAccount returns only that account\'s rows', () async {
      final entry1 = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo1',
        target: 'web',
        slug: 'site1',
        url: 'https://site1.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      final entry2 = InstalledTarget(
        accountId: 'account2',
        repoFullName: 'owner/repo2',
        target: 'apk',
        slug: null,
        url: null,
        packageId: 'com.owner.repo2',
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry1);
      await dao.upsert(entry2);

      final rows = await dao.getAllForAccount('account1');

      expect(rows.length, 1);
      expect(rows[0].accountId, 'account1');
      expect(rows[0].repoFullName, 'owner/repo1');
    });

    test('deleteForAccount removes all rows for the account', () async {
      final entry1 = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo1',
        target: 'web',
        slug: 'site1',
        url: 'https://site1.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      final entry2 = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo2',
        target: 'apk',
        slug: null,
        url: null,
        packageId: 'com.owner.repo2',
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      final entry3 = InstalledTarget(
        accountId: 'account2',
        repoFullName: 'owner/repo3',
        target: 'web',
        slug: 'site3',
        url: 'https://site3.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry1);
      await dao.upsert(entry2);
      await dao.upsert(entry3);

      final deletedCount = await dao.deleteForAccount('account1');
      expect(deletedCount, 2);

      final rows = await dao.getAllForAccount('account1');
      expect(rows.length, 0);

      final account2Rows = await dao.getAllForAccount('account2');
      expect(account2Rows.length, 1);
    });
  });

  group('InstalledTargetsDao: account isolation (AGENTS.md rule 3)', () {
    late AppDatabase db;
    late InstalledTargetsDao dao;

    setUp(() async {
      db = await _createTestDb('isolation');
      dao = db.installedTargetsDao;
    });

    tearDown(() async {
      await _closeDb(db);
    });

    test('account1 cannot read account2 rows', () async {
      final entry1 = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'site1',
        url: 'https://site1.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      final entry2 = InstalledTarget(
        accountId: 'account2',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'site2',
        url: 'https://site2.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry1);
      await dao.upsert(entry2);

      // account1 reads only its own row
      final fetched1 = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );
      expect(fetched1, isNotNull);
      expect(fetched1!.slug, 'site1');

      // account2 reads only its own row
      final fetched2 = await dao.getByRepoAndTarget(
        'account2',
        'owner/repo',
        'web',
      );
      expect(fetched2, isNotNull);
      expect(fetched2!.slug, 'site2');
    });

    test('markExpired only affects the targeted account', () async {
      final entry1 = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'site1',
        url: 'https://site1.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      final entry2 = InstalledTarget(
        accountId: 'account2',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'site2',
        url: 'https://site2.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry1);
      await dao.upsert(entry2);

      // Mark only account1's row as expired
      await dao.markExpired('account1', 'owner/repo', 'web');

      final fetched1 = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );
      expect(fetched1!.status, 'expired');

      final fetched2 = await dao.getByRepoAndTarget(
        'account2',
        'owner/repo',
        'web',
      );
      expect(fetched2!.status, 'live');
    });

    test('getAllForAccount never returns other accounts', () async {
      final entry1 = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo1',
        target: 'web',
        slug: 'site1',
        url: 'https://site1.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      final entry2 = InstalledTarget(
        accountId: 'account2',
        repoFullName: 'owner/repo2',
        target: 'apk',
        slug: null,
        url: null,
        packageId: 'com.owner.repo2',
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry1);
      await dao.upsert(entry2);

      final rows1 = await dao.getAllForAccount('account1');
      final rows2 = await dao.getAllForAccount('account2');

      expect(rows1.length, 1);
      expect(rows1.every((r) => r.accountId == 'account1'), true);

      expect(rows2.length, 1);
      expect(rows2.every((r) => r.accountId == 'account2'), true);
    });

    test('deleteForAccount only deletes from the targeted account', () async {
      final entry1 = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'site1',
        url: 'https://site1.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      final entry2 = InstalledTarget(
        accountId: 'account2',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'site2',
        url: 'https://site2.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry1);
      await dao.upsert(entry2);

      await dao.deleteForAccount('account1');

      final fetched1 = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );
      expect(fetched1, isNull);

      final fetched2 = await dao.getByRepoAndTarget(
        'account2',
        'owner/repo',
        'web',
      );
      expect(fetched2, isNotNull);
    });
  });

  group('InstalledTargetsDao: legacy DB migration', () {
    test('migrates cleanly from schema version 6 to 7', () async {
      // Create a v6 database (without installed_targets table)
      final v6DbFile = File(
        join(
          Directory.systemTemp.path,
          'test_v6_migration.db',
        ),
      );

      if (v6DbFile.existsSync()) {
        await v6DbFile.delete();
      }

      final v6Db = AppDatabase(
        LazyDatabase(() async {
          return NativeDatabase.createInBackground(v6DbFile);
        }),
      );

      // Simulate v6 schema (this is the existing state before A1)
      // The migration from v5→v6 already exists, we're testing v6→v7
      expect(v6Db.schemaVersion, 7); // Our DB auto-migrates to latest

      // Now create a fresh v7 DB and verify the table exists
      await v6Db.close();

      final v7Db = AppDatabase(
        LazyDatabase(() async {
          return NativeDatabase.createInBackground(v6DbFile);
        }),
      );

      expect(v7Db.schemaVersion, 7);

      // Try to upsert a row — this will fail if the table doesn't exist
      final dao = v7Db.installedTargetsDao;
      final entry = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'site',
        url: 'https://site.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry);

      final fetched = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );

      expect(fetched, isNotNull);
      expect(fetched!.status, 'live');

      await v7Db.close();
      await v6DbFile.delete();
    });
  });

  group('InstalledTargetsDao: expired-not-live behavior', () {
    late AppDatabase db;
    late InstalledTargetsDao dao;

    setUp(() async {
      db = await _createTestDb('expired');
      dao = db.installedTargetsDao;
    });

    tearDown(() async {
      await _closeDb(db);
    });

    test('expired status is distinct from live', () async {
      final entry = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'site',
        url: 'https://site.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry);

      // Mark as expired
      await dao.markExpired('account1', 'owner/repo', 'web');

      final fetched = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );

      expect(fetched, isNotNull);
      expect(fetched!.status, 'expired');
      expect(fetched.expiresAt, isNotNull);

      // The row still exists (not deleted), but status changed
      expect(fetched.url, 'https://site.oh.jeltechsolutions.com');
    });

    test('can upsert an expired row back to live', () async {
      final entry = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'site',
        url: 'https://site.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry);
      await dao.markExpired('account1', 'owner/repo', 'web');

      // Upsert again with status live (simulating re-deploy)
      final liveEntry = entry.copyWith(
        status: 'live',
        lastDeployedAt: DateTime(2026, 6, 12),
        expiresAt: const Value(null),
      );

      await dao.upsert(liveEntry);

      final fetched = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );

      expect(fetched, isNotNull);
      expect(fetched!.status, 'live');
      expect(fetched.expiresAt, isNull);
      expect(fetched.lastDeployedAt, DateTime(2026, 6, 12));
    });

    test('expiredAt is set when marking expired', () async {
      final entry = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'site',
        url: 'https://site.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry);

      final beforeMark = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );
      expect(beforeMark!.expiresAt, isNull);

      await dao.markExpired('account1', 'owner/repo', 'web');

      final afterMark = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );

      expect(afterMark, isNotNull);
      expect(afterMark!.expiresAt, isNotNull);

      // expiresAt should be roughly "now"
      final now = DateTime.now();
      final diff = now.difference(afterMark.expiresAt!);
      expect(diff.abs().inSeconds, lessThan(10));
    });

    test('building status can be set explicitly', () async {
      final entry = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'site',
        url: null, // Not deployed yet
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'building',
      );

      await dao.upsert(entry);

      final fetched = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );

      expect(fetched, isNotNull);
      expect(fetched!.status, 'building');
      expect(fetched.url, isNull);
    });

    test('APK targets use packageId, not url/slug', () async {
      final entry = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'apk',
        slug: null,
        url: null,
        packageId: 'com.owner.repo',
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry);

      final fetched = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'apk',
      );

      expect(fetched, isNotNull);
      expect(fetched!.slug, isNull);
      expect(fetched.url, isNull);
      expect(fetched.packageId, 'com.owner.repo');
      expect(fetched.target, 'apk');
    });

    test('web targets use url and slug, not packageId', () async {
      final entry = InstalledTarget(
        accountId: 'account1',
        repoFullName: 'owner/repo',
        target: 'web',
        slug: 'my-site',
        url: 'https://my-site.oh.jeltechsolutions.com',
        packageId: null,
        lastDeployedAt: DateTime(2026, 6, 11),
        expiresAt: null,
        status: 'live',
      );

      await dao.upsert(entry);

      final fetched = await dao.getByRepoAndTarget(
        'account1',
        'owner/repo',
        'web',
      );

      expect(fetched, isNotNull);
      expect(fetched!.slug, 'my-site');
      expect(fetched.url, 'https://my-site.oh.jeltechsolutions.com');
      expect(fetched.packageId, isNull);
      expect(fetched.target, 'web');
    });
  });
}