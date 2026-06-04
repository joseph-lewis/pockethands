// Tests for buildIdeSeedMessage — the seed first-message that "Continue in
// GoCode" stages when promoting a read-only IDE transcript into a live chat.

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/ide_chats/continue_in_gocode.dart';
import 'package:pockethands/features/ide_chats/ide_chats_service.dart';

void main() {
  group('buildIdeSeedMessage', () {
    test('frames it as imported context, never a literal "resume"', () {
      final seed = buildIdeSeedMessage(
        sourceLabel: 'Cursor',
        messages: const [
          IdeChatMessage(role: 'user', content: 'add a button'),
          IdeChatMessage(role: 'assistant', content: 'done, here is the diff'),
        ],
        title: 'Button work',
      );
      expect(seed, contains('Cursor'));
      expect(seed, contains('Imported transcript'));
      expect(seed, contains('continue'));
      expect(seed, contains('add a button'));
      expect(seed, contains('done, here is the diff'));
      // The original title is surfaced.
      expect(seed, contains('Button work'));
    });

    test('role-tags each message and skips empty ones', () {
      final seed = buildIdeSeedMessage(
        sourceLabel: 'Claude',
        messages: const [
          IdeChatMessage(role: 'user', content: 'hello'),
          IdeChatMessage(role: 'assistant', content: '   '), // blank → skipped
          IdeChatMessage(role: 'assistant', content: 'hi there'),
        ],
      );
      expect(seed, contains('**Me:**'));
      expect(seed, contains('**Assistant:**'));
      expect(seed, contains('hello'));
      expect(seed, contains('hi there'));
    });

    test('truncates from the FRONT keeping the latest exchange', () {
      final long = 'x' * (kIdeSeedMaxChars + 5000);
      final seed = buildIdeSeedMessage(
        sourceLabel: 'OpenCode',
        messages: [
          const IdeChatMessage(role: 'user', content: 'OLD_FIRST_MESSAGE'),
          IdeChatMessage(role: 'assistant', content: long),
          const IdeChatMessage(
              role: 'user', content: 'LATEST_MESSAGE_AT_THE_TAIL'),
        ],
      );
      // The tail (resume point) is preserved...
      expect(seed, contains('LATEST_MESSAGE_AT_THE_TAIL'));
      // ...and the elision note appears.
      expect(seed, contains('earlier messages omitted'));
    });

    test('handles an empty transcript without crashing', () {
      final seed = buildIdeSeedMessage(
        sourceLabel: 'Cursor',
        messages: const [],
      );
      expect(seed, contains('Imported transcript'));
      expect(seed, contains('End of imported transcript'));
    });
  });
}
