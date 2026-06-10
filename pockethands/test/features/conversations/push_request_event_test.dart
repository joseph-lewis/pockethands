// Tests for the `pockethands.push_request.v1` signal (PRD §2.6 — "telling the
// AI to push triggers the same name → provider → create → push path").
//
// Three layers are pinned here:
//   1. [PushRequest.fromJson] — strict schema decode, tolerant of missing keys.
//   2. [ConversationEvent] surfaces a push request from an action/observation
//      event (the row itself or a nested carrier), and ordinary events do not.
//   3. [conversationPendingPushRequest] picks the NEWEST request id from a
//      transcript and returns null when there is none.

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/event.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/services/structured_push.dart';

void main() {
  group('PushRequest.fromJson', () {
    test('decodes a well-formed push request', () {
      final req = PushRequest.fromJson({
        'schema': kPushRequestSchema,
        'request_id': 'pr_abc',
        'conversation_id': 'conv-1',
        'suggested_name': 'my-cool-app',
      });
      expect(req, isNotNull);
      expect(req!.requestId, 'pr_abc');
      expect(req.conversationId, 'conv-1');
      expect(req.suggestedName, 'my-cool-app');
      expect(req.schema, kPushRequestSchema);
    });

    test('tolerates missing optional fields', () {
      final req = PushRequest.fromJson({
        'schema': kPushRequestSchema,
        'request_id': 'pr_min',
      });
      expect(req, isNotNull);
      expect(req!.conversationId, '');
      expect(req.suggestedName, isNull);
    });

    test('returns null on a wrong schema or a missing request_id', () {
      expect(
        PushRequest.fromJson({
          'schema': 'pockethands.question.v1',
          'request_id': 'pr_abc',
        }),
        isNull,
      );
      expect(
        PushRequest.fromJson({'schema': kPushRequestSchema}),
        isNull,
      );
      expect(PushRequest.fromJson('not a map'), isNull);
    });

    test('value equality + round-trip', () {
      const a = PushRequest(requestId: 'pr_1', conversationId: 'c');
      final b = PushRequest.fromJson(a.toJson());
      expect(b, a);
    });
  });

  group('ConversationEvent.pushRequest', () {
    test('decodes a push request carried directly on the event row', () {
      final e = ConversationEvent.fromJson({
        'id': 'ev-1',
        'kind': 'ActionEvent',
        'source': 'agent',
        'schema': kPushRequestSchema,
        'request_id': 'pr_direct',
      })!;
      expect(e.isPushRequest, isTrue);
      expect(e.pushRequest!.requestId, 'pr_direct');
    });

    test('decodes a push request nested under a carrier key', () {
      final e = ConversationEvent.fromJson({
        'id': 'ev-2',
        'kind': 'ObservationEvent',
        'source': 'environment',
        'extras': {
          'schema': kPushRequestSchema,
          'request_id': 'pr_nested',
        },
      })!;
      expect(e.isPushRequest, isTrue);
      expect(e.pushRequest!.requestId, 'pr_nested');
    });

    test('an ordinary message is not a push request', () {
      final e = ConversationEvent.fromJson({
        'id': 'ev-3',
        'kind': 'MessageEvent',
        'source': 'user',
        'llm_message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'please push my changes'}
          ],
        },
      })!;
      expect(e.isPushRequest, isFalse);
      expect(e.pushRequest, isNull);
    });
  });

  group('conversationPendingPushRequest', () {
    ConversationEvent push(String id, String reqId) => ConversationEvent(
          id: id,
          kind: ConversationEventKind.action,
          pushRequest: PushRequest(requestId: reqId),
        );
    ConversationEvent msg(String id) => ConversationEvent(
          id: id,
          kind: ConversationEventKind.message,
          role: MessageRole.user,
          text: 'hi',
        );

    test('returns null when no push request is present', () {
      const s = ChatEventsState(events: <ConversationEvent>[]);
      expect(conversationPendingPushRequest(s), isNull);
      final s2 = ChatEventsState(events: <ConversationEvent>[msg('a')]);
      expect(conversationPendingPushRequest(s2), isNull);
    });

    test('returns the NEWEST push request id when several exist', () {
      final s = ChatEventsState(events: <ConversationEvent>[
        push('e1', 'pr_old'),
        msg('e2'),
        push('e3', 'pr_new'),
      ]);
      expect(conversationPendingPushRequest(s), 'pr_new');
    });
  });
}
