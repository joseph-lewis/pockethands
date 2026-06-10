// Unit tests for the IDE-chats service decode logic + the push deep-link field.
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/ide_chats/ide_chats_service.dart';

void main() {
  group('IdeChatSummary.fromJson', () {
    test('parses a full row', () {
      final s = IdeChatSummary.fromJson({
        'external_chat_id': 'abc123',
        'source': 'cursor',
        'status': 'finished',
        'message_count': 4,
        'project': 'owner/repo',
        'title': 'My chat',
        'updated_at': '2026-06-04T10:00:00Z',
      });
      expect(s.externalChatId, 'abc123');
      expect(s.source, 'cursor');
      expect(s.messageCount, 4);
      expect(s.project, 'owner/repo');
      expect(s.title, 'My chat');
      expect(s.updatedAt, isNotNull);
    });

    test('tolerates missing optional fields', () {
      final s = IdeChatSummary.fromJson({
        'external_chat_id': 'x',
        'source': 'claude_code',
      });
      expect(s.messageCount, 0);
      expect(s.project, isNull);
      expect(s.title, isNull);
      expect(s.status, 'finished');
    });

    test('autopilot defaults to false when absent', () {
      final s = IdeChatSummary.fromJson({
        'external_chat_id': 'x',
        'source': 'cursor',
      });
      expect(s.autopilot, isFalse);
    });

    test('autopilot round-trips through IdeChatSummary when true', () {
      final s = IdeChatSummary.fromJson({
        'external_chat_id': 'x',
        'source': 'cursor',
        'autopilot': true,
      });
      expect(s.autopilot, isTrue);
    });
  });

  group('IdeChatDetail.fromJson', () {
    test('parses messages verbatim', () {
      final d = IdeChatDetail.fromJson({
        'external_chat_id': 'id1',
        'source': 'cursor',
        'status': 'finished',
        'messages': [
          {'role': 'user', 'content': '# heading\nbody'},
          {'role': 'assistant', 'content': 'reply', 'ts': '2026-06-04T10:00:00Z'},
        ],
      });
      expect(d.messages.length, 2);
      expect(d.messages[0].role, 'user');
      expect(d.messages[0].content, '# heading\nbody'); // markdown preserved
      expect(d.messages[1].ts, '2026-06-04T10:00:00Z');
    });

    test('handles non-list messages defensively', () {
      final d = IdeChatDetail.fromJson({
        'external_chat_id': 'id1',
        'source': 'cursor',
        'messages': 'not a list',
      });
      expect(d.messages, isEmpty);
    });

    test('autopilot round-trips through IdeChatDetail', () {
      final d = IdeChatDetail.fromJson({
        'external_chat_id': 'id1',
        'source': 'cursor',
        'autopilot': true,
        'messages': const [],
      });
      expect(d.autopilot, isTrue);

      final dFalse = IdeChatDetail.fromJson({
        'external_chat_id': 'id1',
        'source': 'cursor',
        'messages': const [],
      });
      expect(dFalse.autopilot, isFalse);
    });
  });
}
