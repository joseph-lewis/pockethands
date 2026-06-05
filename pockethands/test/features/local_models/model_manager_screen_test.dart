// Offline-Ask T-L2 — Model Manager screen widget tests.
//
// Verifies the screen states (available / incompatible / downloaded) render and
// that the device-capability check disables incompatible models.
//
// Drift strategy (re-enabled per the FOLLOW-UP line; see guardrail
// 2026-06-05 22:30 "Widget tests over drift: keep DB writes OUT of the pump
// loop"): these WIDGET tests must run NO drift `watch()` during pump. The
// screen's `_DiskUsage` subscribes to `service.watchDownloadedCount()`, which in
// the REAL service is a drift `watchAll()` stream — drift's stream-query
// keep-alive timer is DB-owned, survives tree disposal, and trips the
// end-of-test `!timersPending` invariant ⇒ the test hung (and was skipped). So
// we drive the screen with a SYNCHRONOUS [_FakeModelManagerService] whose
// `watch*` / `stateOf` / `hydrate` / `totalBytesOnDisk` are in-memory (no
// drift). The REAL drift download/persist/count pipeline is covered separately
// by model_manager_service_test.dart (pure `test()`s).
//
// Pump strategy: BOUNDED `pump()`s, never `pumpAndSettle()`.
import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/local_models/device_capability.dart';
import 'package:pockethands/features/local_models/model_catalog.dart';
import 'package:pockethands/features/local_models/model_download.dart';
import 'package:pockethands/features/local_models/model_manager_screen.dart';
import 'package:pockethands/features/local_models/model_manager_service.dart';

/// A drift-free stand-in for [ModelManagerService] so the WIDGET tests never
/// subscribe to a drift `watch()` stream (whose DB-owned keep-alive timer would
/// hang the test against the end-of-test `!timersPending` invariant). Every data
/// method is synchronous / in-memory; the real drift pipeline is exercised by
/// model_manager_service_test.dart instead.
class _FakeModelManagerService extends ModelManagerService {
  _FakeModelManagerService({
    required super.dao,
    required super.modelsDir,
    this.downloadedCount = 0,
    this.bytesOnDisk = 0,
    Map<String, ModelDownloadState>? states,
  }) : _fakeStates = states ?? const {};

  final int downloadedCount;
  final int bytesOnDisk;
  final Map<String, ModelDownloadState> _fakeStates;

  @override
  ModelDownloadState stateOf(String id) =>
      _fakeStates[id] ??
      ModelDownloadState(modelId: id, status: ModelDownloadStatus.available);

  // Synchronous single-event streams — no drift, no broadcast controller, no
  // keep-alive timer. The screen's StreamBuilders also seed from `stateOf`
  // (initialData), so the first frame already renders the right state.
  @override
  Stream<ModelDownloadState> watch(String id) => Stream.value(stateOf(id));

  @override
  Stream<int> watchDownloadedCount() => Stream.value(downloadedCount);

  @override
  Future<int> totalBytesOnDisk() async => bytesOnDisk;

  @override
  Future<void> hydrate(Iterable<LocalModelInfo> catalog) async {}

  @override
  void dispose() {
    // No controllers were opened — nothing to dispose.
  }
}

void main() {
  late AppDatabase db;
  late Directory dir;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dir = await Directory.systemTemp.createTemp('mm_screen_test');
  });

  tearDown(() async {
    // The fake never touched drift, so the db is inert — close it for hygiene.
    try {
      await db.close();
    } catch (_) {
      // already closed elsewhere — fine.
    }
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  LocalModelInfo model(String id, {required int minRamMb, String sha256 = ''}) =>
      LocalModelInfo(
        id: id,
        displayName: 'Model $id',
        company: 'C',
        url: 'http://example/$id.gguf',
        sizeBytes: 3,
        minRamMb: minRamMb,
        tools: ModelToolSupport.full,
        tier: 't',
        sha256: sha256,
        recommended: false,
      );

  Future<void> pumpScreen(
    WidgetTester tester, {
    required ModelCatalog catalog,
    required DeviceCapability capability,
    required ModelManagerService service,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          modelCatalogProvider.overrideWith((ref) async => catalog),
          deviceCapabilityProvider.overrideWith((ref) async => capability),
          modelManagerServiceProvider.overrideWith((ref) async => service),
        ],
        child: const MaterialApp(home: ModelManagerScreen()),
      ),
    );
    // Resolve the overridden leaf FutureProviders + the synchronous stream seeds.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  // Unmount the tree so the StreamBuilders cancel their (synchronous) streams.
  // No drift `watch()` ran, so there is no DB-owned keep-alive timer to drain.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  testWidgets('renders the disclaimer and a Download button for a compatible '
      'model; disables an incompatible one', (tester) async {
    final catalog = ModelCatalog([
      model('ok', minRamMb: 4096),
      model('big', minRamMb: 8192),
    ]);
    final service = _FakeModelManagerService(
      dao: db.localModelsDao,
      modelsDir: dir,
    );
    await pumpScreen(
      tester,
      catalog: catalog,
      capability: const DeviceCapability(totalRamMb: 6144, isArm64: true),
      service: service,
    );

    expect(find.textContaining('read-only'), findsOneWidget); // disclaimer
    expect(find.text('Model ok'), findsOneWidget);
    expect(find.byKey(const ValueKey('incompatible-big')), findsOneWidget);

    final okBtn = tester.widget<FilledButton>(
      find.byKey(const ValueKey('download-ok')),
    );
    expect(okBtn.onPressed, isNotNull, reason: 'compatible ⇒ enabled');

    final bigBtn = tester.widget<FilledButton>(
      find.byKey(const ValueKey('download-big')),
    );
    expect(bigBtn.onPressed, isNull, reason: 'incompatible ⇒ disabled');

    await unmount(tester);
  });

  testWidgets('a downloaded model shows Downloaded + Delete', (tester) async {
    final info = model('ok', minRamMb: 4096);
    // Seed the screen's render state to `downloaded` synchronously — the REAL
    // download→drift-row→count pipeline is covered by model_manager_service_test.
    final service = _FakeModelManagerService(
      dao: db.localModelsDao,
      modelsDir: dir,
      downloadedCount: 1,
      bytesOnDisk: 3,
      states: {
        'ok': ModelDownloadState(
          modelId: 'ok',
          status: ModelDownloadStatus.downloaded,
          received: 3,
          total: 3,
        ),
      },
    );

    await pumpScreen(
      tester,
      catalog: ModelCatalog([info]),
      capability: const DeviceCapability(totalRamMb: 6144, isArm64: true),
      service: service,
    );

    expect(find.text('Downloaded'), findsOneWidget);
    expect(find.byKey(const ValueKey('delete-ok')), findsOneWidget);
    expect(find.byKey(const ValueKey('download-ok')), findsNothing);

    await unmount(tester);
  });
}
