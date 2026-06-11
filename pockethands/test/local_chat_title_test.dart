// Unit tests for the instant, AI-free chat-title derivation + the in-memory
// hint store (local_chat_title.dart).

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/new_chat/local_chat_title.dart';

void main() {
  group('deriveLocalChatTitle', () {
    test('returns null for null / empty / whitespace input', () {
      expect(deriveLocalChatTitle(null), isNull);
      expect(deriveLocalChatTitle(''), isNull);
      expect(deriveLocalChatTitle('   '), isNull);
      expect(deriveLocalChatTitle('\n\n  \n'), isNull);
    });

    test('takes the first <=5 words of the first non-empty line', () {
      expect(
        deriveLocalChatTitle('Add a dark mode toggle to settings please'),
        'Add a dark mode toggle',
      );
    });

    test('keeps short messages intact', () {
      expect(deriveLocalChatTitle('Fix the login bug'), 'Fix the login bug');
    });

    test('uses the first NON-EMPTY line of a multi-line message', () {
      expect(
        deriveLocalChatTitle('\n\nRefactor the auth service\nand add tests'),
        'Refactor the auth service',
      );
    });

    test('strips leading markdown bullet / heading / quote marks', () {
      expect(deriveLocalChatTitle('- build a todo app'), 'build a todo app');
      expect(deriveLocalChatTitle('# Build a todo app'), 'Build a todo app');
      expect(deriveLocalChatTitle('> please summarise this'),
          'please summarise this');
    });

    test('strips inline markdown emphasis / code ticks', () {
      expect(
        deriveLocalChatTitle('make `foo` **bold** and _italic_ now'),
        'make foo bold and italic',
      );
    });

    test('returns null when the line is only punctuation/markdown', () {
      expect(deriveLocalChatTitle('***'), isNull);
      expect(deriveLocalChatTitle('>>>'), isNull);
    });

    test('honours a custom maxWords', () {
      expect(
        deriveLocalChatTitle('one two three four five six', maxWords: 3),
        'one two three',
      );
    });

    test('caps a very long single token so it cannot overflow', () {
      final long = 'x' * 200;
      final out = deriveLocalChatTitle(long)!;
      expect(out.length, lessThanOrEqualTo(61)); // 60 chars + ellipsis
      expect(out.endsWith('…'), isTrue);
    });

    test('collapses internal whitespace', () {
      expect(deriveLocalChatTitle('add    spaced     words here'),
          'add spaced words here');
    });
  });

  group('LocalChatTitleStore', () {
    test('set then get round-trips', () {
      final store = LocalChatTitleStore();
      store.set('abc', 'My Title');
      expect(store.get('abc'), 'My Title');
    });

    test('first hint per id wins (idempotent)', () {
      final store = LocalChatTitleStore();
      store.set('abc', 'First');
      store.set('abc', 'Second');
      expect(store.get('abc'), 'First');
    });

    test('ignores null / blank titles', () {
      final store = LocalChatTitleStore();
      store.set('abc', null);
      store.set('abc', '   ');
      expect(store.get('abc'), isNull);
    });

    test('ignores blank conversation id', () {
      final store = LocalChatTitleStore();
      store.set('   ', 'Title');
      expect(store.state.isEmpty, isTrue);
    });

    test('clear removes the hint', () {
      final store = LocalChatTitleStore();
      store.set('abc', 'Title');
      store.clear('abc');
      expect(store.get('abc'), isNull);
    });

    test('trims the id on read/write', () {
      final store = LocalChatTitleStore();
      store.set('  abc  ', 'Title');
      expect(store.get('abc'), 'Title');
    });
  });
}
