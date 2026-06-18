// Offline-Ask T-L6 / PRD §4.7 — local-chat persistence FOUNDATION tests.
//
// Covers the three guarantees the DoD line ("Local chats persist on-device,
// hydrate on reopen, and NEVER sync to the server") rests on:
//   1. PERSIST + HYDRATE: a local chat's turns round-trip through drift, ordered.
//   2. ACCOUNT ISOLATION (red-on-leak): account A's local chats/events are
//      invisible to account B (AGENTS.md rule 3 / G8).
//   3. NEVER SYNC (structural): a local conversation lives ONLY in the local
//      tables — it never appears in the server-cache `ConversationsDao`, so it
//      can never be POSTed/flushed to the server (PRD §3 N3).
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/local_models/local_chat_repository.dart';

const accountA = 'github:111';
const accountB = 'github:222';

void main() {
  late AppDatabase db;
  late LocalChatRepository repo;
  // A fixed clock so updatedAt ordering is deterministic.
  var tick = DateTime.utc(2026, 1, 1);
  DateTime clock() => tick = tick.add(const Duration(seconds: 1));

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    tick = DateTime.utc(2026, 1, 1);
    repo = LocalChatRepository(
      db.localConversationsDao,
      db.localEventsDao,
      clock: clock,
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('local id normalization', () {
    test('ensureLocalId prefixes a bare id and is idempotent', () {
      expect(LocalChatRepository.ensureLocalId('abc'), 'local:abc');
      expect(LocalChatRepository.ensureLocalId('local:abc'), 'local:abc');
      expect(LocalChatRepository.isLocalId('local:abc'), isTrue);
      expect(LocalChatRepository.isLocalId('server-id'), isFalse);
    });

    test('ensureLocalId rejects empty/whitespace ids', () {
      expect(() => LocalChatRepository.ensureLocalId('  '),
          throwsA(isA<ArgumentError>()));
    });

    test('startConversation returns the normalized local: id', () async {
      final id = await repo.startConversation(
        accountId: accountA,
        id: 'c1',
        repoKey: 'owner/repo',
        title: 'My chat',
        modelId: 'gemma-4-e2b',
      );
      expect(id, 'local:c1');
    });
  });

  group('persist + hydrate', () {
    test('a local chat round-trips and hydrates in seq order', () async {
      final id = await repo.startConversation(
        accountId: accountA,
        id: 'c1',
        title: 'Grounded ask',
        modelId: 'gemma-4-e2b',
      );
      // Append turns out of order to prove hydrate sorts by seq, not insert order.
      await repo.appendTurn(
        accountId: accountA,
        conversationId: id,
        eventId: 'e2',
        seq: 2,
        role: 'assistant',
        content: 'The answer is 42.',
      );
      await repo.appendTurn(
        accountId: accountA,
        conversationId: id,
        eventId: 'e1',
        seq: 1,
        role: 'user',
        content: 'What is the meaning of life?',
      );

      final transcript = await repo.hydrate(accountA, id);
      expect(transcript.map((e) => e.eventId), ['e1', 'e2']);
      expect(transcript.first.role, 'user');
      expect(transcript.last.content, 'The answer is 42.');

      final conv = await db.localConversationsDao.getById(accountA, id);
      expect(conv, isNotNull);
      expect(conv!.title, 'Grounded ask');
      expect(conv.modelId, 'gemma-4-e2b');
      // appendTurn bumps updatedAt past createdAt.
      expect(conv.updatedAt.isAfter(conv.createdAt), isTrue);
    });

    test('appendUserAndAssistantTurn persists BOTH turns atomically + distinct',
        () async {
      // 2026-06-18 local-lane fix: the chat screen persists a user ask + model
      // answer via one atomic call. Prove both land with DISTINCT event ids (so
      // the assistant turn can't overwrite the user turn via the shared PK) and
      // hydrate in seq order.
      final id = await repo.startConversation(
        accountId: accountA,
        id: 'pair',
        title: 'Pair',
        modelId: 'gemma-3-4b-it',
      );
      final seq = DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
      await repo.appendUserAndAssistantTurn(
        accountId: accountA,
        conversationId: id,
        userSeq: seq,
        userContent: 'this is a test',
        assistantContent: 'on-device reply',
      );

      final transcript = await repo.hydrate(accountA, id);
      expect(transcript.length, 2);
      expect(transcript.map((e) => e.eventId).toSet().length, 2,
          reason: 'user + assistant must have distinct event ids');
      expect(transcript.first.role, 'user');
      expect(transcript.first.content, 'this is a test');
      expect(transcript.last.role, 'assistant');
      expect(transcript.last.content, 'on-device reply');
    });

    test('appendUserAndAssistantTurn retry of same turn is idempotent', () async {
      // Re-running the SAME logical turn (same userSeq) must NOT duplicate rows —
      // the derived event ids collide on the PK so the second call upserts in
      // place rather than appending a third/fourth row (Sentinel locm1412).
      final id = await repo.startConversation(accountId: accountA, id: 'retry');
      final seq = 1700000000000;
      for (var i = 0; i < 2; i++) {
        await repo.appendUserAndAssistantTurn(
          accountId: accountA,
          conversationId: id,
          userSeq: seq,
          userContent: 'q',
          assistantContent: 'a',
        );
      }
      final transcript = await repo.hydrate(accountA, id);
      expect(transcript.length, 2, reason: 'no duplicate turns after retry');
    });

    test('listConversations is most-recently-updated first', () async {
      await repo.startConversation(accountId: accountA, id: 'old');
      await repo.startConversation(accountId: accountA, id: 'new');
      // Touch 'old' so it sorts to the top.
      await repo.appendTurn(
        accountId: accountA,
        conversationId: 'old',
        eventId: 'e1',
        seq: 1,
        role: 'user',
        content: 'ping',
      );
      final list = await repo.listConversations(accountA);
      expect(list.map((c) => c.id), ['local:old', 'local:new']);
    });

    test('deleteConversation removes the conversation AND its transcript',
        () async {
      final id = await repo.startConversation(accountId: accountA, id: 'c1');
      await repo.appendTurn(
        accountId: accountA,
        conversationId: id,
        eventId: 'e1',
        seq: 1,
        role: 'user',
        content: 'hi',
      );
      await repo.deleteConversation(accountA, id);
      expect(await repo.listConversations(accountA), isEmpty);
      expect(await repo.hydrate(accountA, id), isEmpty);
    });
  });

  group('account isolation (red-on-leak)', () {
    test("account A's local chats are invisible to account B", () async {
      await repo.startConversation(
          accountId: accountA, id: 'a1', title: 'A secret');
      await repo.appendTurn(
        accountId: accountA,
        conversationId: 'a1',
        eventId: 'e1',
        seq: 1,
        role: 'user',
        content: 'A-only content',
      );
      await repo.startConversation(
          accountId: accountB, id: 'b1', title: 'B secret');

      final aList = await repo.listConversations(accountA);
      final bList = await repo.listConversations(accountB);
      expect(aList.map((c) => c.id), ['local:a1']);
      expect(bList.map((c) => c.id), ['local:b1']);

      // B can never read A's transcript even with A's conversation id.
      expect(await repo.hydrate(accountB, 'a1'), isEmpty);
      expect(await repo.hydrate(accountA, 'a1'), hasLength(1));
    });

    test('deleteAllForAccount wipes only that account', () async {
      await repo.startConversation(accountId: accountA, id: 'a1');
      await repo.appendTurn(
        accountId: accountA,
        conversationId: 'a1',
        eventId: 'e1',
        seq: 1,
        role: 'user',
        content: 'x',
      );
      await repo.startConversation(accountId: accountB, id: 'b1');

      await repo.deleteAllForAccount(accountA);
      expect(await repo.listConversations(accountA), isEmpty);
      expect(await repo.listConversations(accountB), hasLength(1));
    });
  });

  group('never sync (structural)', () {
    test('a local conversation never appears in the server-cache DAO', () async {
      await repo.startConversation(
          accountId: accountA, id: 'c1', title: 'local only');
      // The server-cache conversations table is the ONLY thing the server-sync /
      // list-flush path reads. A local chat must never land there.
      final serverCached =
          await db.conversationsDao.getForAccount(accountA);
      expect(serverCached, isEmpty);
      // And it IS present in the local table.
      expect(await repo.listConversations(accountA), hasLength(1));
    });
  });
}
