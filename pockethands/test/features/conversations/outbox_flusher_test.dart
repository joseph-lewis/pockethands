// T-C9 unit tests for [OutboxFlusher] — the drain side of the offline outbox
// (PRD §4.6). Drives an in-memory [OutboxRepository] with a programmable fake
// send seam to prove: oldest-first drain, delete-on-success (no double-send),
// backoff-on-failure with attempts++ and no duplicate on the next drain, the
// re-entrancy guard, the 10/conv cap, the auth-stop, poison-row skipping, and
// the null-scope no-op.
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/conversations/outbox_flusher.dart';
import 'package:pockethands/features/conversations/outbox_repository.dart';
import 'package:pockethands/features/conversations/send_message_service.dart';

const accountA = 'github:111';
const conv1 = 'conv-1';
const conv2 = 'conv-2';

/// A fake send seam: records every (conversationId, text) it's asked to POST and
/// returns a caller-supplied result. Optionally delays so re-entrancy can race.
class _FakeSend {
  _FakeSend(this._reply);

  final SendMessageResult Function(String conversationId, String text) _reply;
  final List<({String conv, String text})> calls = [];
  Duration delay = Duration.zero;

  OutboxSend get fn => ({required conversationId, required text}) async {
        calls.add((conv: conversationId, text: text));
        if (delay > Duration.zero) {
          await Future<void>.delayed(delay);
        }
        return _reply(conversationId, text);
      };
}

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

  test('drains oldest-first and deletes each delivered row', () async {
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'first');
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'second');
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'third');

    final send = _FakeSend((_, _) => const SendMessageOk());
    final flusher = OutboxFlusher(repo: repo, send: send.fn);

    final report = await flusher.flush(scope: accountA);

    expect(send.calls.map((c) => c.text), ['first', 'second', 'third']);
    expect(report.sent, 3);
    expect(report.failed, 0);
    // Delete-on-success → queue fully drained.
    expect(await repo.pending(accountA), isEmpty);
  });

  test('null scope is a no-op (no sends, no throw)', () async {
    final send = _FakeSend((_, _) => const SendMessageOk());
    final flusher = OutboxFlusher(repo: repo, send: send.fn);

    final report = await flusher.flush(scope: null);
    expect(send.calls, isEmpty);
    expect(report.sent, 0);
  });

  test('failure bumps attempts, keeps the row, stops the drain, and the next '
      'drain retries WITHOUT duplicating', () async {
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'a');
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'b');

    // First drain: the link is down → every send errors.
    final failing =
        _FakeSend((_, _) => const SendMessageError('connection refused'));
    final flusher1 = OutboxFlusher(repo: repo, send: failing.fn);
    final r1 = await flusher1.flush(scope: accountA);

    // Backoff: stop after the first failure (only one attempt this drain).
    expect(failing.calls.map((c) => c.text), ['a']);
    expect(r1.sent, 0);
    expect(r1.failed, 1);

    final afterFail = await repo.pending(accountA);
    expect(afterFail.map((r) => r.body), ['a', 'b']); // both still queued
    expect(afterFail.first.attempts, 1); // attempts++
    expect(afterFail.first.lastError, 'connection refused');

    // Second drain: link restored → both deliver, in order, exactly once each.
    final ok = _FakeSend((_, _) => const SendMessageOk());
    final flusher2 = OutboxFlusher(repo: repo, send: ok.fn);
    final r2 = await flusher2.flush(scope: accountA);

    expect(ok.calls.map((c) => c.text), ['a', 'b']); // no duplicate of 'a'
    expect(r2.sent, 2);
    expect(await repo.pending(accountA), isEmpty);
  });

  test('re-entrancy guard: two concurrent flushes send each row once', () async {
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'a');
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'b');

    final send = _FakeSend((_, _) => const SendMessageOk())
      ..delay = const Duration(milliseconds: 20);
    final flusher = OutboxFlusher(repo: repo, send: send.fn);

    // Fire two drains at once — the latch must collapse them to one.
    final f1 = flusher.flush(scope: accountA);
    final f2 = flusher.flush(scope: accountA);
    await Future.wait([f1, f2]);

    expect(send.calls.length, 2); // each row exactly once, not four sends
    expect(send.calls.map((c) => c.text).toSet(), {'a', 'b'});
    expect(await repo.pending(accountA), isEmpty);
  });

  test('respects the 10/conv cap: only 10 flush for one conversation per drain',
      () async {
    for (var i = 0; i < 12; i++) {
      await repo.enqueue(scope: accountA, conversationId: conv1, body: 'm$i');
    }
    final send = _FakeSend((_, _) => const SendMessageOk());
    final flusher = OutboxFlusher(repo: repo, send: send.fn);

    final report = await flusher.flush(scope: accountA);

    expect(send.calls.length, kOutboxPerConversationCap); // 10
    expect(report.sent, kOutboxPerConversationCap);
    // The 2 over-cap rows are skipped, still queued for a later drain.
    expect((await repo.pending(accountA)).length, 2);
  });

  test('the 10/conv cap is per-conversation, not global', () async {
    for (var i = 0; i < 12; i++) {
      await repo.enqueue(scope: accountA, conversationId: conv1, body: 'a$i');
    }
    await repo.enqueue(scope: accountA, conversationId: conv2, body: 'other');

    final send = _FakeSend((_, _) => const SendMessageOk());
    final flusher = OutboxFlusher(repo: repo, send: send.fn);
    await flusher.flush(scope: accountA);

    // conv2's single message is interleaved oldest-first and delivered even
    // though conv1 is at its cap.
    expect(send.calls.any((c) => c.conv == conv2 && c.text == 'other'), isTrue);
    final remaining = await repo.pending(accountA);
    expect(remaining.every((r) => r.conversationId == conv1), isTrue);
    expect(remaining.length, 2);
  });

  test('401/403 stops the drain and keeps everything buffered for re-auth',
      () async {
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'a');
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'b');

    final send = _FakeSend((_, _) => const SendMessageUnauthorized());
    final flusher = OutboxFlusher(repo: repo, send: send.fn);
    final report = await flusher.flush(scope: accountA);

    expect(send.calls.length, 1); // stopped after the first 401
    expect(report.sent, 0);
    // Nothing deleted, nothing marked failed — just left for after sign-in.
    final rows = await repo.pending(accountA);
    expect(rows.map((r) => r.body), ['a', 'b']);
    expect(rows.first.attempts, 0);
  });

  test('a poison row past max attempts is skipped, not retried', () async {
    final id =
        await repo.enqueue(scope: accountA, conversationId: conv1, body: 'poison');
    await repo.enqueue(scope: accountA, conversationId: conv1, body: 'fresh');
    // Drive the poison row to the attempt ceiling.
    await repo.markFailure(id!, kOutboxMaxAttempts, 'always fails');

    final send = _FakeSend((_, _) => const SendMessageOk());
    final flusher = OutboxFlusher(repo: repo, send: send.fn);
    final report = await flusher.flush(scope: accountA);

    // Poison row skipped (never sent); the younger 'fresh' row still delivers.
    expect(send.calls.map((c) => c.text), ['fresh']);
    expect(report.sent, 1);
    expect(report.skipped, 1);
    // The poison row remains queued (manual resend territory).
    expect((await repo.pending(accountA)).map((r) => r.body), ['poison']);
  });
}
