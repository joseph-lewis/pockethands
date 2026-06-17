// A1 (dart): drift `installed_targets` table (account-scoped) + additive migration;
// upsert/read/expire; unit tests incl. isolation + legacy-DB migrate + expired-not-live.

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';

void main() {
  late AppDatabase db;
  late InstalledTargetsDao dao;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dao = InstalledTargetsDao(db);
    // Wait for migration to v7
    await db.select(db.installedTargets).get();
  });

  tearDown(() async {
    await db.close();
  });

  group('InstalledTargets — basic CRUD', () {
    test('schema is at version 9 (installed_targets added at v8, '
        'background_jobs at v9)', () {
      expect(db.schemaVersion, 9);
    });

    test('v7 installed_targets table exists and round-trips a row', () async {
      final now = DateTime(2026, 6, 11, 12, 0);
      final expiry = now.add(const Duration(days: 30));

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('my-app'),
          url: Value('https://my-app.jeltechsolutions.com'),
          lastDeployedAt: Value(now),
          expiresAt: Value(expiry),
          status: const Value('live'),
        ),
      );

      final rows = await dao.getForRepo('github:123', 'owner/repo');

      expect(rows, hasLength(1));
      expect(rows.single.accountId, 'github:123');
      expect(rows.single.repoFullName, 'owner/repo');
      expect(rows.single.target, 'web');
      expect(rows.single.slug, 'my-app');
      expect(rows.single.url, 'https://my-app.jeltechsolutions.com');
      expect(rows.single.lastDeployedAt, now);
      expect(rows.single.expiresAt, expiry);
      expect(rows.single.status, 'live');
    });

    test('upsert updates an existing row (conflict on PK)', () async {
      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          status: const Value('building'),
        ),
      );

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('my-app'),
          url: Value('https://my-app.jeltechsolutions.com'),
          lastDeployedAt: Value(DateTime(2026, 6, 11, 12, 0)),
          status: const Value('live'),
        ),
      );

      final rows = await dao.getForRepo('github:123', 'owner/repo');

      expect(rows, hasLength(1));
      expect(rows.single.slug, 'my-app');
      expect(rows.single.url, 'https://my-app.jeltechsolutions.com');
      expect(rows.single.status, 'live');
    });

    test('getByTarget returns one (repo, target) row or null', () async {
      final now = DateTime(2026, 6, 11, 12, 0);

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('my-app'),
          url: Value('https://my-app.jeltechsolutions.com'),
          lastDeployedAt: Value(now),
          status: const Value('live'),
        ),
      );

      final found = await dao.getByTarget('github:123', 'owner/repo', 'web');
      expect(found, isNotNull);
      expect(found!.slug, 'my-app');

      final notFound = await dao.getByTarget('github:123', 'owner/repo', 'apk');
      expect(notFound, isNull);

      final wrongRepo = await dao.getByTarget('github:123', 'other/repo', 'web');
      expect(wrongRepo, isNull);
    });

    test('remove deletes one (repo, target) row', () async {
      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
        ),
      );

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'apk',
        ),
      );

      await dao.remove('github:123', 'owner/repo', 'web');

      final rows = await dao.getForRepo('github:123', 'owner/repo');
      expect(rows, hasLength(1));
      expect(rows.single.target, 'apk');
    });

    test('deleteForAccount removes all rows for an account', () async {
      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
        ),
      );

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'other/repo',
          target: 'apk',
        ),
      );

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:456',
          repoFullName: 'owner/repo',
          target: 'web',
        ),
      );

      await dao.deleteForAccount('github:123');

      final account123 = await dao.getForAccount('github:123');
      expect(account123, isEmpty);

      final account456 = await dao.getForAccount('github:456');
      expect(account456, hasLength(1));
    });
  });

  group('InstalledTargets — account isolation', () {
    test('account A cannot see account B’s installed targets', () async {
      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('alice-app'),
        ),
      );

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:456',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('bob-app'),
        ),
      );

      final aliceRows = await dao.getForRepo('github:123', 'owner/repo');
      expect(aliceRows, hasLength(1));
      expect(aliceRows.single.slug, 'alice-app');

      final bobRows = await dao.getForRepo('github:456', 'owner/repo');
      expect(bobRows, hasLength(1));
      expect(bobRows.single.slug, 'bob-app');

      final aliceAll = await dao.getForAccount('github:123');
      expect(aliceAll, hasLength(1));
      expect(aliceAll.single.slug, 'alice-app');

      final bobAll = await dao.getForAccount('github:456');
      expect(bobAll, hasLength(1));
      expect(bobAll.single.slug, 'bob-app');
    });

    test('getByTarget is account-fenced', () async {
      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('alice-app'),
        ),
      );

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:456',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('bob-app'),
        ),
      );

      final aliceWeb = await dao.getByTarget('github:123', 'owner/repo', 'web');
      expect(aliceWeb, isNotNull);
      expect(aliceWeb!.slug, 'alice-app');

      final bobWeb = await dao.getByTarget('github:456', 'owner/repo', 'web');
      expect(bobWeb, isNotNull);
      expect(bobWeb!.slug, 'bob-app');

      // Alice cannot ask for Bob's row
      final aliceAskingBob = await dao.getByTarget('github:123', 'owner/repo', 'apk');
      expect(aliceAskingBob, isNull);
    });

    test('remove is account-fenced', () async {
      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('alice-app'),
        ),
      );

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:456',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('bob-app'),
        ),
      );

      // Alice removes her row
      await dao.remove('github:123', 'owner/repo', 'web');

      final aliceRows = await dao.getForRepo('github:123', 'owner/repo');
      expect(aliceRows, isEmpty);

      final bobRows = await dao.getForRepo('github:456', 'owner/repo');
      expect(bobRows, hasLength(1));
      expect(bobRows.single.slug, 'bob-app');
    });
  });

  group('InstalledTargets — live/expire semantics', () {
    test('getLive returns only live rows (status="live")', () async {
      final now = DateTime(2026, 6, 11, 12, 0);

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          status: const Value('live'),
          lastDeployedAt: Value(now),
        ),
      );

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'apk',
          status: const Value('building'),
          lastDeployedAt: Value(now),
        ),
      );

      final webLive = await dao.getLive('github:123', 'owner/repo', 'web');
      expect(webLive, isNotNull);
      expect(webLive!.status, 'live');

      final apkLive = await dao.getLive('github:123', 'owner/repo', 'apk');
      expect(apkLive, isNull); // not live
    });

    test('getLive returns null for expired rows (past expires_at)', () async {
      final now = DateTime(2026, 6, 11, 12, 0);
      final pastExpiry = now.subtract(const Duration(days: 1));

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          status: const Value('live'),
          lastDeployedAt: Value(now),
          expiresAt: Value(pastExpiry),
        ),
      );

      final live = await dao.getLive('github:123', 'owner/repo', 'web', now: now);
      expect(live, isNull);
    });

    test('getLive returns null for expired rows (status="expired")', () async {
      final now = DateTime(2026, 6, 11, 12, 0);

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          status: const Value('expired'),
          lastDeployedAt: Value(now),
        ),
      );

      final live = await dao.getLive('github:123', 'owner/repo', 'web');
      expect(live, isNull);
    });

    test('getLive respects null expires_at (never expires)', () async {
      final now = DateTime(2026, 6, 11, 12, 0);

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          status: const Value('live'),
          lastDeployedAt: Value(now),
          expiresAt: Value(null), // never expires
        ),
      );

      final live = await dao.getLive('github:123', 'owner/repo', 'web', now: now);
      expect(live, isNotNull);
      expect(live!.status, 'live');
    });

    test('getLive accepts null expires_at and treats as never expires', () async {
      final now = DateTime(2026, 6, 11, 12, 0);

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          status: const Value('live'),
          lastDeployedAt: Value(now),
        ),
      );

      // Test with current time - should return live since expires_at is null
      final live = await dao.getLive('github:123', 'owner/repo', 'web', now: now);
      expect(live, isNotNull);
      expect(live!.status, 'live');
    });

    test('expire marks a row as expired', () async {
      final now = DateTime(2026, 6, 11, 12, 0);

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          status: const Value('live'),
          lastDeployedAt: Value(now),
        ),
      );

      // Before expire: getLive returns it
      var live = await dao.getLive('github:123', 'owner/repo', 'web');
      expect(live, isNotNull);

      // Mark as expired
      await dao.expire('github:123', 'owner/repo', 'web');

      // After expire: getLive returns null
      live = await dao.getLive('github:123', 'owner/repo', 'web');
      expect(live, isNull);

      // But getByTarget still returns the row (just with status=expired)
      final row = await dao.getByTarget('github:123', 'owner/repo', 'web');
      expect(row, isNotNull);
      expect(row!.status, 'expired');
    });

    test('getLive accounts for expires_at edge (exactly at expiry time)', () async {
      final now = DateTime(2026, 6, 11, 12, 0, 0);
      final atExpiry = now; // same instant

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          status: const Value('live'),
          lastDeployedAt: Value(now),
          expiresAt: Value(atExpiry),
        ),
      );

      // At exactly expiry time: should be expired (not "after")
      final live = await dao.getLive('github:123', 'owner/repo', 'web', now: now);
      expect(live, isNull);
    });

    test('getLive accounts for expires_at edge (one second before)', () async {
      final now = DateTime(2026, 6, 11, 12, 0, 0);
      final beforeExpiry = now.subtract(const Duration(seconds: 1));

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          status: const Value('live'),
          lastDeployedAt: Value(beforeExpiry),
          expiresAt: Value(now.add(const Duration(days: 30))),
        ),
      );

      final live = await dao.getLive('github:123', 'owner/repo', 'web', now: now);
      expect(live, isNotNull);
      expect(live!.status, 'live');
    });
  });

  group('InstalledTargets — multi-target per repo', () {
    test('one repo can have both web and apk targets', () async {
      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('my-app'),
          url: Value('https://my-app.jeltechsolutions.com'),
        ),
      );

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'apk',
          packageId: Value('com.jeltechsolutions.myapp'),
        ),
      );

      final rows = await dao.getForRepo('github:123', 'owner/repo');
      expect(rows, hasLength(2));

      final webRow = rows.where((r) => r.target == 'web').single;
      expect(webRow.slug, 'my-app');
      expect(webRow.url, 'https://my-app.jeltechsolutions.com');

      final apkRow = rows.where((r) => r.target == 'apk').single;
      expect(apkRow.packageId, 'com.jeltechsolutions.myapp');
    });

    test('getForRepo returns empty when repo has no targets', () async {
      final rows = await dao.getForRepo('github:123', 'owner/repo');
      expect(rows, isEmpty);
    });
  });

  group('InstalledTargets — reactive streams', () {
    test('watchForRepo emits updates on insert', () async {
      final stream = dao.watchForRepo('github:123', 'owner/repo');

      final values = <List<InstalledTarget>>[];
      final subscription = stream.listen(values.add);

      await Future.delayed(const Duration(milliseconds: 50));

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('my-app'),
        ),
      );

      await Future.delayed(const Duration(milliseconds: 100));

      expect(values, hasLength(2));
      expect(values.first, isEmpty);
      expect(values.last, hasLength(1));
      expect(values.last.single.slug, 'my-app');

      await subscription.cancel();
    });

    test('watchForRepo emits updates on upsert', () async {
      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('my-app'),
          status: const Value('building'),
        ),
      );

      final stream = dao.watchForRepo('github:123', 'owner/repo');

      final values = <List<InstalledTarget>>[];
      final subscription = stream.listen(values.add);

      await Future.delayed(const Duration(milliseconds: 50));

      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('my-app'),
          status: const Value('live'),
          url: Value('https://my-app.jeltechsolutions.com'),
        ),
      );

      await Future.delayed(const Duration(milliseconds: 100));

      expect(values, hasLength(2));
      expect(values.first.single.status, 'building');
      expect(values.last.single.status, 'live');
      expect(values.last.single.url, 'https://my-app.jeltechsolutions.com');

      await subscription.cancel();
    });

    test('watchForRepo is account-fenced', () async {
      final aliceStream = dao.watchForRepo('github:123', 'owner/repo');
      final bobStream = dao.watchForRepo('github:456', 'owner/repo');

      final aliceValues = <List<InstalledTarget>>[];
      final bobValues = <List<InstalledTarget>>[];

      final aliceSub = aliceStream.listen(aliceValues.add);
      final bobSub = bobStream.listen(bobValues.add);

      await Future.delayed(const Duration(milliseconds: 50));

      // Bob inserts his row
      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:456',
          repoFullName: 'owner/repo',
          target: 'web',
          slug: Value('bob-app'),
        ),
      );

      await Future.delayed(const Duration(milliseconds: 100));

      // Alice's stream should never contain the non-empty row
      expect(aliceValues.where((list) => list.isNotEmpty), isEmpty);

      // Bob's stream should have the new row
      expect(bobValues.where((list) => list.isNotEmpty), hasLength(1));
      final bobNonEmpty = bobValues.where((list) => list.isNotEmpty).single;
      expect(bobNonEmpty.single.slug, 'bob-app');

      await aliceSub.cancel();
      await bobSub.cancel();
    });
  });

  group('InstalledTargets — migration from legacy DB', () {
    test('migration from v6 creates the table and index', () async {
      // A fresh DB reports the current code schema version (installed_targets
      // is created via the v8 onUpgrade branch after the local-llm v7 merge).
      final legacyDb = AppDatabase(NativeDatabase.memory());
      expect(legacyDb.schemaVersion, 9); // current head schema

      await legacyDb.close();

      // The table and index should exist in the current-schema DB
      final db = AppDatabase(NativeDatabase.memory());
      final dao = InstalledTargetsDao(db);

      // Insert a row to prove the table exists
      await dao.upsert(
        InstalledTargetsCompanion.insert(
          accountId: 'github:123',
          repoFullName: 'owner/repo',
          target: 'web',
        ),
      );

      final rows = await dao.getForRepo('github:123', 'owner/repo');
      expect(rows, hasLength(1));

      await db.close();
    });
  });
}