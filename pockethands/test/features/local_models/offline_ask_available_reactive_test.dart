// Reactivity guard for the local-model capability gate (bug fix 2026-06-18).
//
// Regression context: `localModelEnabledProvider` USED to do a one-shot
// `offlineAskAvailable()` count and cache the result forever. If it was first
// read before any model was downloaded it cached `false` — so a NEW chat with a
// freshly-picked local model still routed to the SERVER (`resolveChatLane` saw
// the gate as false), surfacing "Connection timed out / Check Tailscale".
//
// The fix composes the REACTIVE `offlineAskAvailableProvider` (a drift
// `watchAll()` stream). These tests pin that the stream-backed flag flips
// false→true when a model row is inserted, and true→false when it's removed —
// the exact behaviour the gate now relies on. (The gate itself early-returns
// `false` on host because of the iOS/Android platform check, so we verify the
// reactive primitive it now depends on, which IS host-testable.)
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/local_models/model_manager_service.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
    ]);
    addTearDown(container.dispose);
  });

  tearDown(() async {
    await db.close();
  });

  LocalModelsCompanion row(String id) => LocalModelsCompanion(
        id: Value(id),
        path: Value('/tmp/$id.gguf'),
        bytes: const Value(9),
        sha256: const Value('deadbeef'),
        status: const Value('downloaded'),
      );

  test('offlineAskAvailableProvider is false with no downloaded models',
      () async {
    final value = await container.read(offlineAskAvailableProvider.future);
    expect(value, isFalse);
  });

  test('flips false→true the moment a model row is inserted', () async {
    // Initial read: no models yet → false.
    expect(await container.read(offlineAskAvailableProvider.future), isFalse);

    // Listen so the stream stays subscribed and re-emits on the next change.
    final sub = container.listen(offlineAskAvailableProvider, (_, __) {});
    addTearDown(sub.close);

    // Download completes → a row appears.
    await db.localModelsDao.upsert(row('mdl'));

    // The provider must now resolve to true WITHOUT any invalidation — this is
    // the reactivity the local-lane gate depends on.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(container.read(offlineAskAvailableProvider).value, isTrue);
  });

  test('flips true→false when the last model is deleted', () async {
    await db.localModelsDao.upsert(row('mdl'));
    expect(await container.read(offlineAskAvailableProvider.future), isTrue);

    final sub = container.listen(offlineAskAvailableProvider, (_, __) {});
    addTearDown(sub.close);

    await db.localModelsDao.remove('mdl');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(container.read(offlineAskAvailableProvider).value, isFalse);
  });
}
