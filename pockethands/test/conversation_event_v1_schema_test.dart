// Regression tests for the OpenHands **v1 agent-SDK** event schema.
//
// Why this exists: the real server emits events as PascalCase class names
// (`MessageEvent`, `ActionEvent`, `ObservationEvent`, `SystemPromptEvent`) and
// nests the chat text under `llm_message.content[]`, with the author in the
// top-level `source` field. The original parser only understood the older
// short wire shape (`kind: "message"`, flat `content`), so EVERY real event
// fell through to `unknown` and the chat screen rendered "No messages yet"
// even for conversations that clearly had a full user→agent exchange
// server-side. These fixtures are lifted verbatim from a live
// `/conversation/{id}/events/search` response so the parser can never silently
// regress against the schema the server actually speaks.

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/event.dart';

void main() {
  group('ConversationEvent — v1 SDK (MessageEvent + llm_message)', () {
    test('parses a user MessageEvent into a renderable user bubble', () {
      final raw = {
        'id': '79a0831c-cb8f-4be6-a735-a2c9ff7ddacd',
        'timestamp': '2026-06-04T12:06:19.948214',
        'source': 'user',
        'kind': 'MessageEvent',
        'llm_message': {
          'role': 'user',
          'content': [
            {
              'cache_prompt': false,
              'type': 'text',
              'text': 'Create a new file named GOCODE_E2E_TEST.md',
            }
          ],
        },
      };

      final e = ConversationEvent.fromJson(raw);
      expect(e, isNotNull);
      expect(e!.kind, ConversationEventKind.message);
      expect(e.role, MessageRole.user);
      expect(e.text, 'Create a new file named GOCODE_E2E_TEST.md');
      expect(e.isRenderableMessage, isTrue);
    });

    test('parses an agent MessageEvent (source=agent) as an assistant bubble',
        () {
      final raw = {
        'id': 'c2b9d411-5fc6-40fc-81bc-6d92635e1392',
        'timestamp': '2026-06-04T12:07:06.298493',
        'source': 'agent',
        'kind': 'MessageEvent',
        'llm_message': {
          'role': 'assistant',
          'content': [
            {
              'type': 'text',
              'text': 'Done. The push succeeded.',
            }
          ],
        },
      };

      final e = ConversationEvent.fromJson(raw)!;
      expect(e.kind, ConversationEventKind.message);
      expect(e.role, MessageRole.assistant);
      expect(e.text, 'Done. The push succeeded.');
      expect(e.isRenderableMessage, isTrue);
    });

    test('classifies ActionEvent / ObservationEvent as non-message kinds', () {
      final action = ConversationEvent.fromJson({
        'id': '78bcf685-f2e0-49f0-b832-8462a64049a0',
        'kind': 'ActionEvent',
        'source': 'agent',
        'action': {'command': 'create', 'path': '/workspace/x.md'},
      })!;
      expect(action.kind, ConversationEventKind.action);
      expect(action.isRenderableMessage, isFalse);

      final obs = ConversationEvent.fromJson({
        'id': 'obs-1',
        'kind': 'ObservationEvent',
        'source': 'environment',
      })!;
      expect(obs.kind, ConversationEventKind.observation);
    });

    test('a full v1 batch yields exactly the two chat bubbles', () {
      final batch = {
        'items': [
          {
            'id': 'sys-1',
            'kind': 'SystemPromptEvent',
            'source': 'agent',
          },
          {
            'id': 'u-1',
            'kind': 'MessageEvent',
            'source': 'user',
            'llm_message': {
              'role': 'user',
              'content': [
                {'type': 'text', 'text': 'hello agent'}
              ],
            },
          },
          {
            'id': 'a-1',
            'kind': 'ActionEvent',
            'source': 'agent',
            'action': {'command': 'ls'},
          },
          {
            'id': 'o-1',
            'kind': 'ObservationEvent',
            'source': 'environment',
          },
          {
            'id': 'm-1',
            'kind': 'MessageEvent',
            'source': 'agent',
            'llm_message': {
              'role': 'assistant',
              'content': [
                {'type': 'text', 'text': 'hi there!'}
              ],
            },
          },
          {
            'id': 'stats-1',
            'source': 'environment',
            'key': 'stats',
          },
        ],
      };

      final events = ConversationEvent.listFromJson(batch);
      final bubbles = events.where((e) => e.isRenderableMessage).toList();
      expect(bubbles.length, 2);
      expect(bubbles[0].role, MessageRole.user);
      expect(bubbles[0].text, 'hello agent');
      expect(bubbles[1].role, MessageRole.assistant);
      expect(bubbles[1].text, 'hi there!');
    });

    test('still parses the LEGACY flat shape (kind=message, flat content)', () {
      // Backwards-compat: don't regress servers that speak the old wire shape.
      final e = ConversationEvent.fromJson({
        'id': 'legacy-1',
        'kind': 'message',
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': 'legacy reply'}
        ],
      })!;
      expect(e.kind, ConversationEventKind.message);
      expect(e.role, MessageRole.assistant);
      expect(e.text, 'legacy reply');
      expect(e.isRenderableMessage, isTrue);
    });
  });
}
