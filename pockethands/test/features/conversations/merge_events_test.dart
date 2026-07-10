// J1 unit test — "Resume a server chat" (tracker line: "resumes from cache,
// history + pagination + scroll position correct, can continue the
// conversation"). The core invariant behind "no jump/duplication" is the
// dedup-by-id transcript merge in [ChatEventsController]'s private
// `_mergeEvents`, exercised here via ChatScreen.mergeEventsForTest — a
// `@visibleForTesting` seam added specifically for this. Both the
// cache-hydrate path (`_hydrateFromCache`) and the live-poll append path
// (`_pollOnce`) funnel through this same merge, so proving it here proves
// the resumed-chat pagination invariant without a live server.
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/event.dart';

ConversationEvent _msg(
  String id, {
  String text = 'hello',
  String timestamp = '2026-01-01T00:00:00Z',
}) =>
    ConversationEvent.fromJson(<String, dynamic>{
      'id': id,
      'kind': 'message',
      'role': 'assistant',
      'timestamp': timestamp,
      'content': [
        {'type': 'text', 'text': text},
      ],
    })!;

void main() {
  test('disjoint batches concatenate in order (cache seed then live append)',
      () {
    final existing = [_msg('a'), _msg('b')];
    final incoming = [_msg('c'), _msg('d')];

    final merged = ChatEventsController.mergeEventsForTest(existing, incoming);

    expect(merged.map((e) => e.id), ['a', 'b', 'c', 'd']);
  });

  test('duplicate-id incoming rows are dropped — no duplication on resume',
      () {
    final existing = [_msg('a'), _msg('b'), _msg('c')];
    // A resumed/paged poll re-sends some events the cache already seeded.
    final incoming = [_msg('b'), _msg('c'), _msg('d')];

    final merged = ChatEventsController.mergeEventsForTest(existing, incoming);

    expect(merged.map((e) => e.id), ['a', 'b', 'c', 'd']);
  });

  test('empty incoming batch returns existing unchanged (no jump)', () {
    final existing = [_msg('a'), _msg('b')];

    final merged = ChatEventsController.mergeEventsForTest(
      existing,
      const <ConversationEvent>[],
    );

    expect(identical(merged, existing), isTrue);
  });

  test('order of existing rows is preserved even when incoming overlaps', () {
    final existing = [_msg('z'), _msg('y'), _msg('x')];
    final incoming = [_msg('y'), _msg('w')];

    final merged = ChatEventsController.mergeEventsForTest(existing, incoming);

    // Existing order untouched; only genuinely new ids are appended, in the
    // order they arrived.
    expect(merged.map((e) => e.id), ['z', 'y', 'x', 'w']);
  });

  test('fully duplicate incoming batch is a no-op beyond the existing list',
      () {
    final existing = [_msg('a'), _msg('b')];
    final incoming = [_msg('a'), _msg('b')];

    final merged = ChatEventsController.mergeEventsForTest(existing, incoming);

    expect(merged.map((e) => e.id), ['a', 'b']);
  });
}
