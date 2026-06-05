// Serialization round-trip tests for the four core cache models
// (offline-cache PRD T-C2). Each of AppConversation, Repository,
// ConversationEvent and LlmProfile gained a lossless `toJson` that pairs
// with its existing `fromJson`. The invariant under test:
//
//   fromJson(toJson(x)) == x
//
// for (a) full server maps, (b) minimal maps with optional/missing
// fields, and (c) constructor-built instances (no echoed `raw`). A
// fourth check proves forward-compat: unknown server fields survive the
// round-trip verbatim (so a cache written by an older app build doesn't
// silently drop fields a newer server added).

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/repository.dart';
import 'package:pockethands/features/conversations/event.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';

void main() {
  group('AppConversation round-trip', () {
    test('full server map (incl. unknown field) round-trips', () {
      final raw = <String, dynamic>{
        'id': 'conv-1',
        'title': 'My chat',
        'status': 'running',
        'model': 'opus',
        'selected_repository': 'octocat/Hello-World',
        'sandbox_id': 'sb-9',
        'updated_at': '2026-06-04T12:06:19.948214Z',
        'pending_message_count': 3,
        'unknown_future_field': {'nested': true},
      };
      final x = AppConversation.fromJson(raw)!;
      expect(AppConversation.fromJson(x.toJson()), equals(x));
      // Forward-compat: the unmodeled field survives the round-trip.
      expect(x.toJson()['unknown_future_field'], equals({'nested': true}));
    });

    test('minimal map (only id; optional fields missing) round-trips', () {
      final x = AppConversation.fromJson(<String, dynamic>{'id': 'conv-2'})!;
      expect(x.title, 'Untitled chat');
      expect(x.status, AppConversationStatus.unknown);
      expect(AppConversation.fromJson(x.toJson()), equals(x));
    });

    test('constructor-built instance (no raw) round-trips for every status',
        () {
      for (final status in AppConversationStatus.values) {
        final x = AppConversation(
          id: 'c3',
          title: 'Hi',
          status: status,
          model: 'haiku',
          selectedRepository: 'a/b',
          sandboxId: 'sb',
          lastUpdatedAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
          pendingMessageCount: 2,
        );
        expect(AppConversation.fromJson(x.toJson()), equals(x),
            reason: 'status $status should round-trip');
      }
    });
  });

  group('Repository round-trip', () {
    test('full server map (is_private + unknown field) round-trips', () {
      final raw = <String, dynamic>{
        'full_name': 'octocat/Hello-World',
        'git_provider': 'github',
        'is_private': true,
        'description': 'Hello world repo',
        'stargazers_count': 42,
      };
      final x = Repository.fromJson(raw)!;
      expect(Repository.fromJson(x.toJson()), equals(x));
      expect(x.toJson()['stargazers_count'], 42);
    });

    test('is_public shape round-trips (private derived from !is_public)', () {
      final x = Repository.fromJson(<String, dynamic>{
        'full_name': 'a/b',
        'is_public': true,
      })!;
      expect(x.isPrivate, isFalse);
      expect(Repository.fromJson(x.toJson()), equals(x));
    });

    test('constructor-built (gitlab, no description) round-trips', () {
      const x = Repository(
        fullName: 'group/proj',
        gitProvider: 'gitlab',
        isPrivate: true,
      );
      expect(x.description, isNull);
      expect(Repository.fromJson(x.toJson()), equals(x));
    });
  });

  group('ConversationEvent round-trip', () {
    test('v1 SDK message (llm_message + unknown field) round-trips', () {
      final raw = <String, dynamic>{
        'id': 'e1',
        'timestamp': '2026-06-04T12:06:19.948214',
        'source': 'user',
        'kind': 'MessageEvent',
        'llm_message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'hello'},
          ],
        },
        'extra_unmodeled': 'keepme',
      };
      final x = ConversationEvent.fromJson(raw)!;
      expect(x.kind, ConversationEventKind.message);
      expect(x.text, 'hello');
      expect(ConversationEvent.fromJson(x.toJson()), equals(x));
      expect(x.toJson()['extra_unmodeled'], 'keepme');
    });

    test('agent_state_change event round-trips', () {
      final x = ConversationEvent.fromJson(<String, dynamic>{
        'id': 'e2',
        'kind': 'agent_state_change',
        'agent_state': 'RUNNING',
        'timestamp': '2026-06-04T12:00:00Z',
      })!;
      expect(x.kind, ConversationEventKind.agentStateChange);
      expect(x.agentState, 'running');
      expect(ConversationEvent.fromJson(x.toJson()), equals(x));
    });

    test('constructor-built message with text + image round-trips', () {
      final x = ConversationEvent(
        id: 'e4',
        kind: ConversationEventKind.message,
        role: MessageRole.user,
        text: 'a picture',
        imageUrls: const ['https://example.com/y.png'],
        timestamp: DateTime.utc(2026, 1, 1),
      );
      final back = ConversationEvent.fromJson(x.toJson())!;
      expect(back.text, 'a picture');
      expect(back.imageUrls, ['https://example.com/y.png']);
      expect(back, equals(x));
    });

    test('constructor-built non-message (action) round-trips', () {
      final x = ConversationEvent(
        id: 'e5',
        kind: ConversationEventKind.action,
        timestamp: DateTime.utc(2026, 2, 2),
      );
      expect(ConversationEvent.fromJson(x.toJson()), equals(x));
    });

    test('every role survives a constructor-built message round-trip', () {
      for (final role in MessageRole.values) {
        final x = ConversationEvent(
          id: 'r-$role',
          kind: ConversationEventKind.message,
          role: role,
          text: 'body',
        );
        expect(ConversationEvent.fromJson(x.toJson()), equals(x),
            reason: 'role $role should round-trip');
      }
    });
  });

  group('LlmProfile round-trip', () {
    test('full server map (incl. unknown field) round-trips', () {
      final raw = <String, dynamic>{
        'name': 'opus',
        'model': 'openai/cp/claude-opus-4-7',
        'base_url': 'https://example.com',
        'api_key_set': true,
        'temperature': 0.7,
      };
      final x = LlmProfile.fromJson(raw)!;
      expect(LlmProfile.fromJson(x.toJson()), equals(x));
      expect(x.toJson()['temperature'], 0.7);
    });

    test('minimal map (name only) round-trips', () {
      final x = LlmProfile.fromJson(<String, dynamic>{'name': 'haiku'})!;
      expect(x.model, isNull);
      expect(x.apiKeySet, isFalse);
      expect(LlmProfile.fromJson(x.toJson()), equals(x));
    });

    test('constructor-built profile round-trips', () {
      const x = LlmProfile(
        name: 'sonnet',
        model: 'anthropic/claude-sonnet-4-6',
        baseUrl: 'https://api.example.com',
        apiKeySet: true,
      );
      expect(LlmProfile.fromJson(x.toJson()), equals(x));
    });

    test('toJson never serializes a secret api key value', () {
      const x = LlmProfile(name: 'opus', apiKeySet: true);
      final json = x.toJson();
      expect(json.containsKey('api_key'), isFalse);
      expect(json['api_key_set'], isTrue);
    });
  });
}
