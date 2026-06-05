// T-C9 unit tests for [OutboxRepository] — the durable offline prompt buffer
// (PRD §4.6). Proves the FIFO/oldest-first contract, per-account isolation,
// null-scope no-op, the 50/account storage cap, per-conversation counting,
// failure bookkeeping, and — with a real on-disk drift file — that a queued
// prompt SURVIVES an app restart (close + reopen the DB).
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/conversations/outbox_repository.dart';

const accountA = 'github:111';
const accountB = 'github:222';
const conv1 = 'conv-1';
const conv2 = 'conv-2';

void main() {
  late AppDatabase db;
  late OutboxRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = OutboxRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('cold outbox: pending is empty', () async {
    expect(await repo.pending(accountA), isEmpty);
  });

  test('enqueue then pending: oldest-first (FIFO) order', () async {
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'first');
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'second');
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'third');

    final rows = await repo.pending(accountA);
    expect(rows.map((r) => r.body), ['first', 'second', 'third']);
    // Surrogate ids are strictly increasing → stable FIFO independent of clock.
    expect(rows.map((r) => r.id), [rows[0].id, rows[1].id, rows[2].id]);
    expect(rows[0].id < rows[1].id, isTrue);
    expect(rows[1].id < rows[2].id, isTrue);
  });

  test('enqueue trims and rejects an empty/whitespace body', () async {
    expect(
      await repo.enqueue(scope: accountA, conversationId: conv1, body: '   '),
      isNull,
    );
    final id =
        await repo.enqueue(scope: accountA, conversationId: conv1, body: '  hi ');
    expect(id, isNotNull);
    expect((await repo.pending(accountA)).single.body, 'hi');
  });

  test('null scope is a pure no-op — nothing buffered or read', () async {
    expect(
      await repo.enqueue(scope: null, conversationId: conv1, body: 'x'),
      isNull,
    );
    expect(await repo.pending(null), isEmpty);
    expect(await repo.pending(accountA), isEmpty);
  });

  test('per-account isolation: account B never sees account A prompts',
      () async {
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'a');
    await repo.enqueue(scope: accountB, conversationId: conv1, body: 'b');

    expect((await repo.pending(accountA)).map((r) => r.body), ['a']);
    expect((await repo.pending(accountB)).map((r) => r.body), ['b']);
  });

  test('countForConversation counts only that conversation under the scope',
      () async {
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'a');
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'b');
    await repo.enqueue(scope: accountA, conversationId: conv2, body: 'c');
    await repo.enqueue(scope: accountB, conversationId: conv1, body: 'd');

    expect(await repo.countForConversation(accountA, conv1), 2);
    expect(await repo.countForConversation(accountA, conv2), 1);
    expect(await repo.countForConversation(accountB, conv1), 1);
    expect(await repo.countForConversation(null, conv1), 0);
  });

  test('per-account storage cap refuses the 51st prompt (PRD §4.6)', () async {
    for (var i = 0; i < kOutboxAccountCap; i++) {
      final id = await repo.enqueue(
        scope: accountA,
        conversationId: conv1,
        body: 'm$i',
      );
      expect(id, isNotNull);
    }
    // At the cap → refused.
    expect(
      await repo.enqueue(scope: accountA, conversationId: conv1, body: 'overflow'),
      isNull,
    );
    expect((await repo.pending(accountA)).length, kOutboxAccountCap);
    // A DIFFERENT account is unaffected by account A's cap.
    expect(
      await repo.enqueue(scope: accountB, conversationId: conv1, body: 'ok'),
      isNotNull,
    );
  });

  test('delete removes exactly one row (delete-on-success)', () async {
    final id1 =
        await repo.enqueue(scope: accountA, conversationId: conv1, body: 'a');
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'b');

    await repo.delete(id1!);
    expect((await repo.pending(accountA)).map((r) => r.body), ['b']);
  });

  test('markFailure bumps attempts and stores the error; row stays queued',
      () async {
    final id =
        await repo.enqueue(scope: accountA, conversationId: conv1, body: 'a');
    await repo.markFailure(id!, 1, 'connection refused');

    final row = (await repo.pending(accountA)).single;
    expect(row.attempts, 1);
    expect(row.lastError, 'connection refused');
    // Still queued for retry.
    expect(row.body, 'a');
  });

  test('a queued prompt SURVIVES an app restart (drift file persistence)',
      () async {
    final dir = Directory.systemTemp.createTempSync('outbox_durability_test');
    final file = File('${dir.path}/outbox.sqlite');
    try {
      // First "launch": enqueue offline, then the app is killed (DB closed).
      final db1 = AppDatabase(NativeDatabase(file));
      final repo1 = OutboxRepository(db1);
      await repo1.enqueue(
        scope: accountA,
        conversationId: conv1,
        body: 'survives restart',
      );
      await db1.close();

      // Second "launch": fresh DB on the same file → the row is still there.
      final db2 = AppDatabase(NativeDatabase(file));
      final repo2 = OutboxRepository(db2);
      final rows = await repo2.pending(accountA);
      expect(rows.map((r) => r.body), ['survives restart']);
      await db2.close();
    } finally {
      dir.deleteSync(recursive: true);
    }
  });
}
