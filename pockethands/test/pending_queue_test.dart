// T13c — unit tests for the pending-queue model (reorder + edit +
// real delete) and the server-side `clearAll` half of the
// clear+re-add re-sync strategy.
//
// What's covered:
//   - PendingQueueOps.move: reorder preserves every item (just
//     reorders), handles the down-shift and edge indices, no-ops on
//     out-of-range.
//   - PendingQueueOps.editText: mutates the matched row's text in
//     place, trims, no-ops on blank / missing id / unchanged.
//   - PendingQueueOps.removeById: removes from the to-send set,
//     no-ops on a miss.
//   - PendingQueueOps.sendTexts: ordered, trimmed, non-empty.
//   - PendingMessagesService.clearAll: DELETEs the collection route,
//     maps 200→Ok, 404/405→Unsupported, 401/403→Unauthorized,
//     5xx→Error.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/event.dart';
import 'package:pockethands/features/conversations/pending_messages_service.dart';
import 'package:pockethands/features/conversations/pending_queue_ops.dart';

ConversationEvent _row(String id, String text) =>
    ConversationEvent.optimisticUserMessage(id: id, text: text);

List<String> _ids(List<ConversationEvent> rows) =>
    rows.map((e) => e.id).toList();

class _DeleteAdapter implements HttpClientAdapter {
  _DeleteAdapter(this.statusCode, [this.body = const <String, Object?>{}]);
  final int statusCode;
  final Object body;
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final bytes = utf8.encode(jsonEncode(body));
    return ResponseBody.fromBytes(
      bytes,
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _dioWith(_DeleteAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

void main() {
  group('PendingQueueOps.move (reorder preserves items)', () {
    test('moves an item down and keeps every item', () {
      final items = [_row('a', 'A'), _row('b', 'B'), _row('c', 'C')];
      final out = PendingQueueOps.move(items, 0, 2);
      expect(_ids(out), ['b', 'c', 'a']);
      // Same multiset of items — nothing lost or duplicated.
      expect(_ids(out)..sort(), _ids(items)..sort());
    });

    test('moves an item up', () {
      final items = [_row('a', 'A'), _row('b', 'B'), _row('c', 'C')];
      final out = PendingQueueOps.move(items, 2, 0);
      expect(_ids(out), ['c', 'a', 'b']);
    });

    test('does not mutate the input list', () {
      final items = [_row('a', 'A'), _row('b', 'B')];
      final before = _ids(items);
      PendingQueueOps.move(items, 0, 1);
      expect(_ids(items), before);
    });

    test('out-of-range from is a no-op', () {
      final items = [_row('a', 'A'), _row('b', 'B')];
      expect(identical(PendingQueueOps.move(items, 5, 0), items), isTrue);
    });

    test('clamps an over-large to index', () {
      final items = [_row('a', 'A'), _row('b', 'B'), _row('c', 'C')];
      final out = PendingQueueOps.move(items, 0, 99);
      expect(_ids(out), ['b', 'c', 'a']);
    });
  });

  group('PendingQueueOps.editText (edit in place)', () {
    test('replaces the matched row text, leaves others untouched', () {
      final items = [_row('a', 'A'), _row('b', 'B'), _row('c', 'C')];
      final out = PendingQueueOps.editText(items, 'b', 'B-edited');
      expect(out.map((e) => e.text).toList(), ['A', 'B-edited', 'C']);
      // Order + ids unchanged.
      expect(_ids(out), ['a', 'b', 'c']);
    });

    test('trims the new text', () {
      final items = [_row('a', 'A')];
      final out = PendingQueueOps.editText(items, 'a', '   padded  ');
      expect(out.single.text, 'padded');
    });

    test('blank text is a no-op (never wipes a queued prompt)', () {
      final items = [_row('a', 'A')];
      expect(identical(PendingQueueOps.editText(items, 'a', '   '), items),
          isTrue);
    });

    test('missing id is a no-op', () {
      final items = [_row('a', 'A')];
      expect(identical(PendingQueueOps.editText(items, 'zzz', 'x'), items),
          isTrue);
    });

    test('unchanged text is a no-op', () {
      final items = [_row('a', 'A')];
      expect(identical(PendingQueueOps.editText(items, 'a', 'A'), items),
          isTrue);
    });
  });

  group('PendingQueueOps.removeById (real delete from to-send set)', () {
    test('removes the matched row', () {
      final items = [_row('a', 'A'), _row('b', 'B'), _row('c', 'C')];
      final out = PendingQueueOps.removeById(items, 'b');
      expect(_ids(out), ['a', 'c']);
    });

    test('a miss is a no-op', () {
      final items = [_row('a', 'A')];
      expect(identical(PendingQueueOps.removeById(items, 'zzz'), items),
          isTrue);
    });

    test('removed text no longer appears in the send set', () {
      final items = [_row('a', 'keep'), _row('b', 'drop')];
      final out = PendingQueueOps.removeById(items, 'b');
      expect(PendingQueueOps.sendTexts(out), ['keep']);
    });
  });

  group('PendingQueueOps.sendTexts', () {
    test('ordered, trimmed, drops blanks', () {
      final items = [
        _row('a', '  one '),
        _row('b', '   '),
        _row('c', 'two'),
      ];
      expect(PendingQueueOps.sendTexts(items), ['one', 'two']);
    });
  });

  group('PendingMessagesService.clearAll', () {
    test('DELETEs the pending-messages collection route on 200 → Ok',
        () async {
      final adapter = _DeleteAdapter(200, {'deleted': 3});
      final service = PendingMessagesService(dio: _dioWith(adapter));
      final r = await service.clearAll(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
      );
      expect(r, isA<ClearPendingMessagesOk>());
      expect(adapter.requests, hasLength(1));
      final req = adapter.requests.single;
      expect(req.method, 'DELETE');
      expect(req.uri.path, '/api/v1/conversations/conv-1/pending-messages');
    });

    test('404 → Unsupported (server has no DELETE route)', () async {
      final adapter = _DeleteAdapter(404);
      final service = PendingMessagesService(dio: _dioWith(adapter));
      final r = await service.clearAll(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
      );
      expect(r, isA<ClearPendingMessagesUnsupported>());
    });

    test('405 → Unsupported', () async {
      final adapter = _DeleteAdapter(405);
      final service = PendingMessagesService(dio: _dioWith(adapter));
      final r = await service.clearAll(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
      );
      expect(r, isA<ClearPendingMessagesUnsupported>());
    });

    test('401/403 → Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _DeleteAdapter(code);
        final service = PendingMessagesService(dio: _dioWith(adapter));
        final r = await service.clearAll(
          baseUrl: 'https://example.com',
          conversationId: 'conv-1',
        );
        expect(r, isA<ClearPendingMessagesUnauthorized>(), reason: 'code $code');
      }
    });

    test('5xx → Error', () async {
      final adapter = _DeleteAdapter(500);
      final service = PendingMessagesService(dio: _dioWith(adapter));
      final r = await service.clearAll(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
      );
      expect(r, isA<ClearPendingMessagesError>());
    });

    test('rejects empty conversation id without an HTTP call', () async {
      final adapter = _DeleteAdapter(200);
      final service = PendingMessagesService(dio: _dioWith(adapter));
      final r = await service.clearAll(
        baseUrl: 'https://example.com',
        conversationId: '',
      );
      expect(r, isA<ClearPendingMessagesError>());
      expect(adapter.requests, isEmpty);
    });
  });
}
