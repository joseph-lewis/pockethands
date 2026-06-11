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

    test('parses repo fields when present', () {
      final s = IdeChatSummary.fromJson({
        'external_chat_id': 'abc123',
        'source': 'cursor',
        'status': 'finished',
        'message_count': 2,
        'repo_key': 'a1b2c3d4e5f6g7h8',
        'repo_label': 'owner/repo-name',
        'branch': 'feature/branch-123',
      });
      expect(s.repoKey, 'a1b2c3d4e5f6g7h8');
      expect(s.repoLabel, 'owner/repo-name');
      expect(s.branch, 'feature/branch-123');
    });

    test('tolerates missing repo fields (legacy payload)', () {
      final s = IdeChatSummary.fromJson({
        'external_chat_id': 'x',
        'source': 'claude_code',
        'status': 'finished',
        'message_count': 0,
      });
      expect(s.repoKey, isNull);
      expect(s.repoLabel, isNull);
      expect(s.branch, isNull);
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

    test('parses all repo/git fields when present', () {
      final d = IdeChatDetail.fromJson({
        'external_chat_id': 'id1',
        'source': 'cursor',
        'status': 'finished',
        'repo_key': 'deadbeefdeadbeef',
        'repo_label': 'owner/myrepo',
        'git_provider': 'github',
        'branch': 'main',
        'synced': true,
        'messages': const [],
      });
      expect(d.repoKey, 'deadbeefdeadbeef');
      expect(d.repoLabel, 'owner/myrepo');
      expect(d.gitProvider, 'github');
      expect(d.branch, 'main');
      expect(d.synced, isTrue);
    });

    test('tolerates missing repo/git fields (legacy payload)', () {
      final d = IdeChatDetail.fromJson({
        'external_chat_id': 'id1',
        'source': 'cursor',
        'status': 'finished',
        'messages': const [],
      });
      expect(d.repoKey, isNull);
      expect(d.repoLabel, isNull);
      expect(d.gitProvider, isNull);
      expect(d.branch, isNull);
      expect(d.synced, isNull);
    });

    test('canAutoResolveRepo returns true when synced and repoLabel present', () {
      final d = IdeChatDetail.fromJson({
        'external_chat_id': 'id1',
        'source': 'cursor',
        'repo_label': 'owner/repo',
        'synced': true,
        'messages': const [],
      });
      expect(d.canAutoResolveRepo, isTrue);
    });

    test('canAutoResolveRepo returns false when synced is false', () {
      final d = IdeChatDetail.fromJson({
        'external_chat_id': 'id1',
        'source': 'cursor',
        'repo_label': 'owner/repo',
        'synced': false,
        'messages': const [],
      });
      expect(d.canAutoResolveRepo, isFalse);
    });

    test('canAutoResolveRepo returns false when repoLabel is null', () {
      final d = IdeChatDetail.fromJson({
        'external_chat_id': 'id1',
        'source': 'cursor',
        'synced': true,
        'messages': const [],
      });
      expect(d.canAutoResolveRepo, isFalse);
    });

    test('canAutoResolveRepo returns false when repoLabel is empty', () {
      final d = IdeChatDetail.fromJson({
        'external_chat_id': 'id1',
        'source': 'cursor',
        'repo_label': '',
        'synced': true,
        'messages': const [],
      });
      expect(d.canAutoResolveRepo, isFalse);
    });

    test('canAutoResolveRepo returns false when synced is null', () {
      final d = IdeChatDetail.fromJson({
        'external_chat_id': 'id1',
        'source': 'cursor',
        'repo_label': 'owner/repo',
        'messages': const [],
      });
      expect(d.canAutoResolveRepo, isFalse);
    });
  });
}
