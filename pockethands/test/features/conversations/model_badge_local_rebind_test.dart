// Regression coverage for the 2026-06-20 local-lane routing fix (Sentinel
// hhyzxc): a brand-new chat must REBIND the user's last-used on-device model
// into [selectedModelProfileProvider] so the first send routes LOCAL — instead
// of showing the model name on the badge but silently POSTing to the server
// (the "Warming up your sandbox…" pill + "Connection timed out / Check
// Tailscale" timeout the user reported).
//
// These exercise [ModelBadgeController] at the CONTAINER level (no screen boot,
// no native engine): override the persistence + capability + catalog + drift
// providers, construct the controller, let its async constructor load run, then
// assert what got bound.

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/conversations/last_used_model_store.dart';
import 'package:pockethands/features/conversations/model_badge.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/local_models/local_chat_providers.dart';
import 'package:pockethands/features/local_models/local_model_enabled_provider.dart';
import 'package:pockethands/features/local_models/model_catalog.dart';

const _account = 'github:42';

LocalModelInfo _gemma({String id = 'gemma-2b'}) => LocalModelInfo(
      id: id,
      displayName: 'Gemma 2B',
      company: 'Google',
      url: 'https://example.com/$id.gguf',
      sizeBytes: 1000000,
      minRamMb: 2048,
      tools: ModelToolSupport.basic,
      tier: 'Recommended',
      sha256: 'abc123',
      recommended: true,
    );

/// Build a container wired the way a real chat is, with the on-device model
/// [downloadedId] present in drift (or absent when null) and a remembered
/// last-used local id of [rememberedLocalId].
Future<({ProviderContainer container, AppDatabase db})> _harness({
  required bool localEnabled,
  String? rememberedLocalId,
  String? downloadedId,
  bool catalogHasModel = true,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  if (downloadedId != null) {
    await db.localModelsDao.upsert(LocalModelsCompanion.insert(
      id: downloadedId,
      path: '/tmp/$downloadedId.gguf',
      bytes: 1000000,
      sha256: 'abc123',
    ));
  }
  final container = ProviderContainer(
    overrides: [
      lastUsedModelStoreProvider.overrideWithValue(
        InMemoryLastUsedModelStore(null, rememberedLocalId),
      ),
      localModelEnabledProvider.overrideWith((_) async => localEnabled),
      appDatabaseProvider.overrideWith((_) => db),
      modelCatalogProvider.overrideWith(
        (_) async => ModelCatalog(catalogHasModel ? [_gemma()] : const []),
      ),
      cacheScopeProvider.overrideWithValue(_account),
    ],
  );
  return (container: container, db: db);
}

void main() {
  group('ModelBadgeController local-model rebind (2026-06-20 fix)', () {
    test(
        'remembered + downloaded local model → BINDS a local profile so the '
        'first send routes on-device', () async {
      final h = await _harness(
        localEnabled: true,
        rememberedLocalId: 'gemma-2b',
        downloadedId: 'gemma-2b',
      );
      addTearDown(() async {
        h.container.dispose();
        await h.db.close();
      });

      // Listening constructs the controller (kicks _loadPersistedDefault).
      h.container.listen(
        modelBadgeControllerProvider('conv-1'),
        (_, _) {},
        fireImmediately: true,
      );
      // Let the chain of awaits (readLocalModelId → localModelEnabled →
      // localModelsDao.all → catalog) settle.
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final bound = h.container.read(selectedModelProfileProvider('conv-1'));
      expect(bound, isNotNull,
          reason: 'a remembered local model must be bound, not just displayed');
      expect(bound!.kind, ProfileKind.local);
      expect(bound.localModelId, 'gemma-2b');

      final badge = h.container.read(modelBadgeControllerProvider('conv-1'));
      expect(badge.currentProfile?.kind, ProfileKind.local);
      expect(badge.currentProfileName, 'Gemma 2B');
    });

    test('remembered local model NO LONGER downloaded → does NOT bind (safe '
        'fallback to server/cloud)', () async {
      final h = await _harness(
        localEnabled: true,
        rememberedLocalId: 'gemma-2b',
        downloadedId: null, // deleted since last use
      );
      addTearDown(() async {
        h.container.dispose();
        await h.db.close();
      });

      h.container.listen(
        modelBadgeControllerProvider('conv-2'),
        (_, _) {},
        fireImmediately: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(h.container.read(selectedModelProfileProvider('conv-2')), isNull,
          reason: 'a deleted model must not bind a dead local profile');
    });

    test('local models DISABLED on platform → never binds local', () async {
      final h = await _harness(
        localEnabled: false,
        rememberedLocalId: 'gemma-2b',
        downloadedId: 'gemma-2b',
      );
      addTearDown(() async {
        h.container.dispose();
        await h.db.close();
      });

      h.container.listen(
        modelBadgeControllerProvider('conv-3'),
        (_, _) {},
        fireImmediately: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(h.container.read(selectedModelProfileProvider('conv-3')), isNull);
    });

    test('no remembered local id → no local bind (server/cloud default path)',
        () async {
      final h = await _harness(
        localEnabled: true,
        rememberedLocalId: null,
        downloadedId: 'gemma-2b',
      );
      addTearDown(() async {
        h.container.dispose();
        await h.db.close();
      });

      h.container.listen(
        modelBadgeControllerProvider('conv-4'),
        (_, _) {},
        fireImmediately: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(h.container.read(selectedModelProfileProvider('conv-4')), isNull);
    });
  });
}
