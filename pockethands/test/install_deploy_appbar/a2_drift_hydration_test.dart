// A2 — button hydrates from drift FIRST then revalidates (PRD §2.A2).
//
// Provider-level tests (NO pumpWidget — prior iters deadlocked in widget
// pumps). They assert the real drift-backed seam:
//   a) A seeded `live` web row ⇒ liveInstalledTargetProvider returns it
//      synchronously (button shows Open on first frame), and
//      webInstalledUrlProvider surfaces its URL.
//   b) An expired row ⇒ null (revalidate flips the button back to Install).
//   c) APK row mirrors the web path (target='apk').
//   d) Per-account isolation: account B never sees account A's row.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/apk_install/installed_targets_providers.dart';
import 'package:pockethands/features/web_install/web_build_service.dart';

AppDatabase _mkDb() => AppDatabase(NativeDatabase.memory());

ProviderContainer _mkContainer(AppDatabase db, {String accountId = 'acct-A'}) {
  return ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      cacheScopeProvider.overrideWithValue(accountId),
    ],
  );
}

Future<void> _seed(
  AppDatabase db, {
  required String accountId,
  required String repo,
  required String target,
  String? url,
  String status = 'live',
  DateTime? expiresAt,
}) {
  return db.installedTargetsDao.upsert(
    InstalledTargetsCompanion.insert(
      accountId: accountId,
      repoFullName: repo,
      target: target,
      url: Value(url),
      status: Value(status),
      expiresAt: Value(expiresAt),
    ),
  );
}

void main() {
  group('A2 drift-first hydration (liveInstalledTargetProvider)', () {
    late AppDatabase db;

    setUp(() => db = _mkDb());
    tearDown(() async => db.close());

    test('seeded live web row ⇒ returned synchronously after stream emits',
        () async {
      await _seed(db,
          accountId: 'acct-A',
          repo: 'o/r',
          target: 'web',
          url: 'https://o-r.example.com',
          expiresAt: DateTime.now().add(const Duration(hours: 1)));
      final c = _mkContainer(db);
      addTearDown(c.dispose);

      // Ensure the reactive stream has emitted the seeded row.
      await c.read(installedTargetsForRepoProvider('o/r').future);
      final row = c.read(liveInstalledTargetProvider('o/r'));
      expect(row, isNotNull);
      expect(row!.target, 'web');
      expect(row.url, 'https://o-r.example.com');
    });

    test('webInstalledUrlProvider surfaces the drift URL (first-frame Open)',
        () async {
      await _seed(db,
          accountId: 'acct-A',
          repo: 'o/r',
          target: 'web',
          url: 'https://o-r.example.com',
          expiresAt: DateTime.now().add(const Duration(hours: 1)));
      final c = _mkContainer(db);
      addTearDown(c.dispose);

      await c.read(installedTargetsForRepoProvider('o/r').future);
      expect(c.read(webInstalledUrlProvider('o/r')), 'https://o-r.example.com');
    });

    test('apk row mirrors the web path', () async {
      await _seed(db,
          accountId: 'acct-A', repo: 'o/r', target: 'apk');
      final c = _mkContainer(db);
      addTearDown(c.dispose);

      await c.read(installedTargetsForRepoProvider('o/r').future);
      final row = c.read(liveInstalledTargetProvider('o/r'));
      expect(row, isNotNull);
      expect(row!.target, 'apk');
    });

    test('no row ⇒ null (button stays Install)', () async {
      final c = _mkContainer(db);
      addTearDown(c.dispose);
      await c.read(installedTargetsForRepoProvider('o/r').future);
      expect(c.read(liveInstalledTargetProvider('o/r')), isNull);
    });

    test('expired row ⇒ null (revalidate flips back to Install)', () async {
      await _seed(db,
          accountId: 'acct-A',
          repo: 'o/r',
          target: 'web',
          url: 'https://stale.example.com',
          expiresAt: DateTime.now().subtract(const Duration(minutes: 1)));
      final c = _mkContainer(db);
      addTearDown(c.dispose);

      await c.read(installedTargetsForRepoProvider('o/r').future);
      expect(c.read(liveInstalledTargetProvider('o/r')), isNull);
    });

    test('isolation: account B does not see account A row', () async {
      await _seed(db,
          accountId: 'acct-A',
          repo: 'o/r',
          target: 'web',
          url: 'https://o-r.example.com',
          expiresAt: DateTime.now().add(const Duration(hours: 1)));
      final cB = _mkContainer(db, accountId: 'acct-B');
      addTearDown(cB.dispose);

      await cB.read(installedTargetsForRepoProvider('o/r').future);
      expect(cB.read(liveInstalledTargetProvider('o/r')), isNull);
    });
  });
}
