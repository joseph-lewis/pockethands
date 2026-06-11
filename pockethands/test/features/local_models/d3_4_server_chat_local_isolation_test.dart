// D3.4 isolation test: server chat continued locally is scoped per account.
// Pure Dart (no widgets, no path_provider, no engine).
//
// Verifies:
//  - Turns appended for account A under a server-conversation id are readable
//    by account A.
//  - Account B cannot read account A's turns (cross-account isolation).
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/database/app_database.dart';
import 'package:pockethands/features/local_models/local_chat_repository.dart';

void main() {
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

  test('D3.4: account A turns readable by A, invisible to account B', () async {
    const accountA = 'github:111';
    const accountB = 'github:222';
    // Use a server-style UUID as the conversation id to simulate a server chat
    // that has been switched to local model.
    const serverConvId = 'server-conv-550e8400-e29b-41d4-a716-446655440000';

    // Account A starts and appends turns on the server conversation id.
    await repo.startConversation(
      accountId: accountA,
      conversationId: serverConvId,
      repoKey: 'owner/repo',
      modelId: 'llama3-8b',
    );

    await repo.appendTurn(
      accountId: accountA,
      conversationId: serverConvId,
      eventId: 'e1',
      seq: 1,
      role: 'user',
      content: 'Question from A',
    );

    await repo.appendTurn(
      accountId: accountA,
      conversationId: serverConvId,
      eventId: 'e2',
      seq: 2,
      role: 'assistant',
      content: 'Answer to A',
    );

    // Account A can read its own turns.
    final eventsA = await repo.hydrateEvents(
      accountId: accountA,
      conversationId: serverConvId,
    );
    expect(eventsA.length, equals(2));
    expect(eventsA[0].content, equals('Question from A'));
    expect(eventsA[1].content, equals('Answer to A'));

    // Account B gets no turns for the same conversation id.
    final eventsB = await repo.hydrateEvents(
      accountId: accountB,
      conversationId: serverConvId,
    );
    expect(eventsB, isEmpty,
        reason: 'Account B must not see account A\'s local turns');
  });
}
