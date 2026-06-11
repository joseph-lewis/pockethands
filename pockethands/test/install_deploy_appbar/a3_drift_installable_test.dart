// Tests for A3: drift row => repo treated as installable immediately.
// Verify: known repo short-circuits detect; unknown repo falls through to network.
// Widget test: seeded drift row shows 'Open' button immediately.

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/install_deploy/install_deploy_widget.dart';
import 'package:pockethands/services/detect_deploy_target_service.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  // -------------------------------------------------------------------------
  // Unit tests: DetectDeployTargetService
  // -------------------------------------------------------------------------

  group('DetectDeployTargetService', () {
    test('known repo: returns installable without calling networkDetect', () async {
      // Seed a non-expired row.
      await db.installedTargetsDao.upsert(InstalledTargetsCompanion(
        repoId: const Value('test-repo'),
        accountId: const Value('acct-1'),
        installedUrl: const Value('https://test-repo.example.com'),
        expiresAt: Value(DateTime.now().add(const Duration(hours: 24))),
      ));

      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      final service = container.read(detectDeployTargetServiceProvider);
      bool networkCalled = false;

      final result = await service.detect(
        repoId: 'test-repo',
        accountId: 'acct-1',
        networkDetect: () async {
          networkCalled = true;
          return DetectResult.notInstallable(error: 'should not reach');
        },
      );

      expect(result.installable, isTrue);
      expect(result.url, 'https://test-repo.example.com');
      expect(networkCalled, isFalse,
          reason: 'networkDetect must NOT be called when drift has a valid row');
    });

    test('unknown repo: falls through to networkDetect', () async {
      // No row seeded for 'unknown-repo'.
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      final service = container.read(detectDeployTargetServiceProvider);
      bool networkCalled = false;

      final result = await service.detect(
        repoId: 'unknown-repo',
        accountId: 'acct-1',
        networkDetect: () async {
          networkCalled = true;
          return DetectResult.installable(url: 'https://network.example.com');
        },
      );

      expect(networkCalled, isTrue,
          reason: 'networkDetect must be called when no drift row exists');
      expect(result.installable, isTrue);
      expect(result.url, 'https://network.example.com');
    });

    test('expired row is ignored and falls through to networkDetect', () async {
      // Seed an EXPIRED row.
      await db.installedTargetsDao.upsert(InstalledTargetsCompanion(
        repoId: const Value('expired-repo'),
        accountId: const Value('acct-1'),
        installedUrl: const Value('https://expired.example.com'),
        expiresAt: Value(DateTime.now().subtract(const Duration(hours: 1))),
      ));

      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      final service = container.read(detectDeployTargetServiceProvider);
      bool networkCalled = false;

      final result = await service.detect(
        repoId: 'expired-repo',
        accountId: 'acct-1',
        networkDetect: () async {
          networkCalled = true;
          return DetectResult.notInstallable();
        },
      );

      expect(networkCalled, isTrue,
          reason: 'expired drift rows must not short-circuit detect');
      expect(result.installable, isFalse);
    });
  });

  // -------------------------------------------------------------------------
  // Widget test: InstallDeployWidget
  // -------------------------------------------------------------------------

  group('InstallDeployWidget', () {
    testWidgets('shows Open button when drift has a non-expired row',
        (tester) async {
      // Seed a valid row before pumping the widget.
      await db.installedTargetsDao.upsert(InstalledTargetsCompanion(
        repoId: const Value('test-repo'),
        accountId: const Value('acct-1'),
        installedUrl: const Value('https://test-repo.example.com'),
        expiresAt: Value(DateTime.now().add(const Duration(hours: 24))),
      ));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const MaterialApp(
            home: Scaffold(
              body: InstallDeployWidget(
                repoId: 'test-repo',
                accountId: 'acct-1',
              ),
            ),
          ),
        ),
      );

      // Let the StreamProvider emit its first value.
      await tester.pumpAndSettle();

      expect(find.text('Open'), findsOneWidget,
          reason: 'known repo must show Open button immediately');
      expect(find.text('Install'), findsNothing);
    });

    testWidgets('shows Install button when no drift row exists', (tester) async {
      // No row seeded.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const MaterialApp(
            home: Scaffold(
              body: InstallDeployWidget(
                repoId: 'unknown-repo',
                accountId: 'acct-1',
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      expect(find.text('Install'), findsOneWidget);
      expect(find.text('Open'), findsNothing);
    });
  });
}
