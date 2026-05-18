// Tests for MessageBubble — the Markdown-rendering chat bubble
// (PRD §6.1, tracker M3 "Markdown rendering, code blocks, basic
// message UI").
//
// Strategy:
//   - Mount `MessageBubble` inside a minimal `MaterialApp` (no
//     Riverpod, no router, no Dio — it's a pure widget).
//   - Assert that:
//       (a) plain prose text renders as a `Text` descendant (the
//           Markdown body always lowers to one or more Text widgets
//           — finding the prose proves the renderer ran),
//       (b) inline `code` spans render — searching by text isn't
//           reliable (the renderer may split spans), so we instead
//           assert that the bubble contains a `RichText` whose
//           text-content includes the inline code body,
//       (c) fenced code blocks render into a separately-decorated
//           container (the `codeblockDecoration` we configured),
//           rather than just inline text — this is what makes
//           multi-line code visually distinct,
//       (d) the bubble alignment / colour still works (the bubble
//           is right-aligned for user messages, left-aligned for
//           assistant / system).
//
// We do NOT assert on exact font metrics or colour values — those
// are theme-derived and brittle. We assert on shape (was a code
// block produced? did the renderer run?) which is what the user
// actually perceives.

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/event.dart';
import 'package:pockethands/features/conversations/message_bubble.dart';

ConversationEvent _msg({
  required String id,
  required MessageRole role,
  required String text,
}) {
  return ConversationEvent(
    id: id,
    kind: ConversationEventKind.message,
    role: role,
    text: text,
  );
}

Future<void> _pumpBubble(WidgetTester tester, ConversationEvent event) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MessageBubble(event: event),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('MessageBubble — Markdown rendering', () {
    testWidgets('renders plain prose text', (tester) async {
      await _pumpBubble(
        tester,
        _msg(
          id: 'e1',
          role: MessageRole.assistant,
          text: 'Hello, world.',
        ),
      );
      // MarkdownBody is mounted.
      expect(find.byType(MarkdownBody), findsOneWidget);
      // The body renders the prose. flutter_markdown wraps paragraph
      // text in selectable RichText; we use textContaining so the
      // test doesn't care about span splitting.
      expect(
        find.textContaining('Hello, world.', findRichText: true),
        findsWidgets,
      );
    });

    testWidgets('renders bold and italic spans', (tester) async {
      await _pumpBubble(
        tester,
        _msg(
          id: 'e2',
          role: MessageRole.assistant,
          text: 'This is **bold** and *italic*.',
        ),
      );
      expect(find.byType(MarkdownBody), findsOneWidget);
      // The raw Markdown markers must NOT show through. If we see
      // literal `**bold**` text, the renderer never ran.
      expect(
        find.textContaining('**bold**', findRichText: true),
        findsNothing,
      );
      // The actual rendered words are present.
      expect(
        find.textContaining('bold', findRichText: true),
        findsWidgets,
      );
      expect(
        find.textContaining('italic', findRichText: true),
        findsWidgets,
      );
    });

    testWidgets('renders a fenced code block in its own container',
        (tester) async {
      const md = '''
Here is some code:

```
final x = 1;
print(x);
```

Done.
''';
      await _pumpBubble(
        tester,
        _msg(id: 'e3', role: MessageRole.assistant, text: md),
      );

      // Both the prose AND the code-block text must be in the tree.
      expect(
        find.textContaining('Here is some code:', findRichText: true),
        findsWidgets,
      );
      expect(
        find.textContaining('final x = 1;', findRichText: true),
        findsWidgets,
      );
      expect(
        find.textContaining('Done.', findRichText: true),
        findsWidgets,
      );

      // A fenced code block must produce at least one Container with
      // our configured `codeblockDecoration` (BoxDecoration with a
      // non-null colour and a non-zero border-radius). This is what
      // visually separates code from prose.
      final boxedContainers = tester
          .widgetList<Container>(find.byType(Container))
          .where((c) {
        final deco = c.decoration;
        if (deco is! BoxDecoration) return false;
        if (deco.color == null) return false;
        final radius = deco.borderRadius;
        if (radius is! BorderRadius) return false;
        return radius.topLeft.x > 0;
      }).toList();
      // The bubble shell itself is also a decorated Container, so
      // we expect at LEAST two such containers (bubble + code box).
      expect(
        boxedContainers.length,
        greaterThanOrEqualTo(2),
        reason: 'fenced code block should have its own decorated container',
      );
    });

    testWidgets('renders inline `code` spans without leaking backticks',
        (tester) async {
      await _pumpBubble(
        tester,
        _msg(
          id: 'e4',
          role: MessageRole.assistant,
          text: 'Run `flutter test` to verify.',
        ),
      );
      expect(find.byType(MarkdownBody), findsOneWidget);
      // The literal backticks must NOT appear in the rendered text.
      expect(
        find.textContaining('`flutter test`', findRichText: true),
        findsNothing,
      );
      // The inline code body still rendered.
      expect(
        find.textContaining('flutter test', findRichText: true),
        findsWidgets,
      );
    });

    testWidgets('renders bulleted lists', (tester) async {
      const md = '''
- one
- two
- three
''';
      await _pumpBubble(
        tester,
        _msg(id: 'e5', role: MessageRole.assistant, text: md),
      );
      // Each item appears as text.
      expect(find.textContaining('one', findRichText: true), findsWidgets);
      expect(find.textContaining('two', findRichText: true), findsWidgets);
      expect(find.textContaining('three', findRichText: true), findsWidgets);
      // And the literal `- ` bullet markers do NOT leak through.
      expect(
        find.textContaining('- one', findRichText: true),
        findsNothing,
      );
    });
  });

  group('MessageBubble — layout', () {
    testWidgets('user messages align right', (tester) async {
      await _pumpBubble(
        tester,
        _msg(id: 'u1', role: MessageRole.user, text: 'Hi'),
      );
      final align = tester.widget<Align>(find.byType(Align).first);
      expect(align.alignment, Alignment.centerRight);
    });

    testWidgets('assistant messages align left', (tester) async {
      await _pumpBubble(
        tester,
        _msg(id: 'a1', role: MessageRole.assistant, text: 'Hi back'),
      );
      final align = tester.widget<Align>(find.byType(Align).first);
      expect(align.alignment, Alignment.centerLeft);
    });

    testWidgets('empty text still renders a bubble (no crash)',
        (tester) async {
      await _pumpBubble(
        tester,
        _msg(id: 'empty', role: MessageRole.assistant, text: ''),
      );
      // Bubble shell is present even with empty content — protects
      // against malformed events crashing the chat list.
      expect(find.byType(MarkdownBody), findsOneWidget);
    });
  });
}
