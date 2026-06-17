// Offline-Ask reopen-fix (D2.2): a reopened on-device chat must re-select its
// model so the NEXT send still routes to the local lane.
//
// BUG THIS LOCKS IN: when a local chat is reopened from the recents list, the
// chat screen hydrates the transcript but the in-session
// `selectedModelProfileProvider` starts null. Without restoring the model
// choice from the persisted `local_conversations.modelId`, `resolveChatLane`
// sees a null profile → ChatLane.server → the user's next message in an
// EXISTING local chat would silently try to hit the server instead of running
// on-device. The fix lifts the persisted modelId back into an
// `LlmProfile(kind: local)` via [localProfileFromPersistedModelId].
//
// These tests cover the pure helper AND a drift round-trip (persist a modelId
// with the real repository, read it back, restore the profile, assert the lane
// resolves local) — host-safe, no native engine, no screen boot.
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/local_models/chat_routing.dart';
import 'package:pockethands/features/local_models/local_chat_providers.dart';
import 'package:pockethands/features/local_models/local_chat_repository.dart';

const _account = 'github:777';

void main() {
  group('localProfileFromPersistedModelId (pure)', () {
    test('builds a local profile from a real model id', () {
      final p = localProfileFromPersistedModelId('gemma-3-4b-it');
      expect(p, isNotNull);
      expect(p!.kind, ProfileKind.local);
      expect(p.localModelId, 'gemma-3-4b-it');
      expect(p.model, 'gemma-3-4b-it');
      expect(p.name, 'gemma-3-4b-it');
    });

    test('null / blank / whitespace id → null (chat stays on server lane)', () {
      expect(localProfileFromPersistedModelId(null), isNull);
      expect(localProfileFromPersistedModelId(''), isNull);
      expect(localProfileFromPersistedModelId('   '), isNull);
    });

    test('a restored profile resolves to the LOCAL lane when enabled', () {
      final p = localProfileFromPersistedModelId('qwen3-0.6b');
      expect(
        resolveChatLane(p, localModelEnabled: true),
        ChatLane.local,
        reason: 'a reopened local chat must keep routing on-device',
      );
      // And still server when the global capability gate is off.
      expect(resolveChatLane(p, localModelEnabled: false), ChatLane.server);
    });

    test('null restored profile resolves to the SERVER lane', () {
      final p = localProfileFromPersistedModelId(null);
      expect(resolveChatLane(p, localModelEnabled: true), ChatLane.server);
    });
  });

  group('drift round-trip — reopen restores the model from persistence', () {
    late AppDatabase db;
    late LocalChatRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LocalChatRepository(
        db.localConversationsDao,
        db.localEventsDao,
      );
    });

    tearDown(() async {
      await db.close();
    });

    test(
        'a persisted modelId reopens into a local-lane profile (the existing-chat '
        'fix)', () async {
      // 1. A local chat is created with a chosen model (what _sendLocalTurn /
      //    persistLocalModelId do on first send).
      final id = await repo.startConversation(
        accountId: _account,
        id: 'c1',
        repoKey: 'acme/app',
        modelId: 'gemma-3-4b-it',
      );

      // 2. Simulate "reopen": read the row back the way _hydrateLocal does.
      final row = await db.localConversationsDao.getById(_account, id);
      expect(row, isNotNull);
      final restored = localProfileFromPersistedModelId(row!.modelId);

      // 3. The restored selection routes the NEXT send to the local lane.
      expect(restored, isNotNull);
      expect(restored!.localModelId, 'gemma-3-4b-it');
      expect(resolveChatLane(restored, localModelEnabled: true), ChatLane.local);
    });

    test('a local chat with no model persisted reopens on the server lane',
        () async {
      final id = await repo.startConversation(
        accountId: _account,
        id: 'c2',
        repoKey: 'acme/app',
        // modelId intentionally omitted.
      );
      final row = await db.localConversationsDao.getById(_account, id);
      final restored = localProfileFromPersistedModelId(row?.modelId);
      expect(restored, isNull);
      expect(resolveChatLane(restored, localModelEnabled: true),
          ChatLane.server);
    });
  });
}
