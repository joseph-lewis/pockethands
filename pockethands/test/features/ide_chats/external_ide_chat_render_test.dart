// Widget test for ExternalIdeChatScreen's message rendering.
//
// REGRESSION GUARD (2026-06-04): synced IDE chat messages MUST render as
// formatted Markdown (headings, **bold**, fenced ```code``` blocks, lists) —
// NOT as a raw `SelectableText` dump of the markdown source. The screen
// previously showed `SelectableText(message.content)`, which displayed literal
// `**bold**` / `# heading` / triple-backtick markers to the user. This test
// pins the rich-render behaviour so it can never silently regress.
//
// It overrides `ideChatsServiceProvider` with a fake that returns a known
// transcript and asserts: (a) a `MarkdownBody` widget is present (proving the
// markdown renderer is used), and (b) the raw markdown control characters are
// NOT shown verbatim anywhere on screen.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/ide_chats/external_ide_chat_screen.dart';
import 'package:pockethands/features/ide_chats/ide_chats_service.dart';

/// A fake service that returns a fixed, markdown-rich transcript regardless of
/// arguments — no Dio / network involved.
class _FakeIdeChatsService extends IdeChatsService {
  _FakeIdeChatsService(this._detail) : super(dio: Dio());

  final IdeChatDetail _detail;

  @override
  Future<IdeChatDetailResult> getChat({
    required String baseUrl,
    required String externalChatId,
    CancelToken? cancelToken,
  }) async {
    return IdeChatDetailOk(_detail);
  }
}

void main() {
  testWidgets(
    'synced IDE chat renders markdown (MarkdownBody), not raw SelectableText',
    (tester) async {
      const richMarkdown = '# Heading One\n\n'
          'Some **bold** and *italic* text with `inline code`.\n\n'
          '```dart\nvoid main() => print("hello");\n```\n\n'
          '- bullet one\n- bullet two\n\n'
          // A remote image — must NOT be auto-fetched (tracking-beacon guard).
          '![tracker](https://attacker.example/pixel.png)';

      final detail = IdeChatDetail(
        externalChatId: 'test123',
        source: 'opencode',
        status: 'finished',
        messages: const [
          IdeChatMessage(role: 'user', content: 'Make a hello world in dart'),
          IdeChatMessage(role: 'assistant', content: richMarkdown),
        ],
        title: 'Hello world chat',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ideChatsServiceProvider.overrideWithValue(
              _FakeIdeChatsService(detail),
            ),
          ],
          child: const MaterialApp(
            home: ExternalIdeChatScreen(externalChatId: 'test123'),
          ),
        ),
      );
      // Let the async _load() complete + rebuild.
      await tester.pumpAndSettle();

      // (a) The markdown renderer is actually used.
      expect(
        find.byType(MarkdownBody),
        findsWidgets,
        reason: 'assistant message must render via MarkdownBody, not raw text',
      );

      // (b) Raw markdown control sequences must NOT appear as literal on-screen
      // text. flutter_markdown strips `**`, `#`, and the code fence markers.
      expect(find.textContaining('**bold**'), findsNothing,
          reason: 'bold markers should be rendered, not shown literally');
      expect(find.textContaining('# Heading One'), findsNothing,
          reason: 'heading markers should be rendered, not shown literally');
      expect(find.textContaining('```dart'), findsNothing,
          reason: 'code-fence markers should be rendered, not shown literally');

      // (c) SECURITY: a remote markdown image must NOT be auto-loaded (no
      // tracking-beacon network fetch). We render a neutral placeholder instead:
      // assert there is NO Image widget in the tree, and the placeholder icon
      // (image_not_supported_outlined) IS present.
      expect(find.byType(Image), findsNothing,
          reason: 'untrusted synced images must not be network-loaded on view');
      expect(find.byIcon(Icons.image_not_supported_outlined), findsOneWidget,
          reason: 'image should render as a safe inline placeholder');
    },
  );

  // T2.2 REGRESSION GUARD: tool-call sentinels must render as chips, not raw text.
  testWidgets(
    'T2.2: tool-call sentinels render as chips (ide-chat-tool-chip), not raw text',
    (tester) async {
      // A message with a mix of text, tool calls, and tool results.
      const messageWithTools =
          'Here is what I did:\n'
          '\u200b[tool: Edit]\n'
          '\u200b[tool result]\n'
          '\u200b[tool: Bash]\n'
          '\u200b[tool result]\n'
          'Done.';

      final detail = IdeChatDetail(
        externalChatId: 'test-chips',
        source: 'cursor',
        status: 'finished',
        messages: const [
          IdeChatMessage(role: 'assistant', content: messageWithTools),
        ],
        title: 'Tool chip test',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ideChatsServiceProvider.overrideWithValue(
              _FakeIdeChatsService(detail),
            ),
          ],
          child: const MaterialApp(
            home: ExternalIdeChatScreen(externalChatId: 'test-chips'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tool-chip widgets must be present (Key('ide-chat-tool-chip')).
      expect(
        find.byKey(const ValueKey('ide-chat-tool-chip')),
        findsWidgets,
        reason:
            'tool-call sentinels must render as _IdeToolChip widgets '
            '(ide-chat-tool-chip key), not as raw text',
      );

      // Raw sentinel text must NOT appear as literal on-screen text.
      expect(
        find.textContaining('[tool: Edit]'),
        findsNothing,
        reason: 'raw [tool: Edit] text must be replaced by a chip',
      );
      expect(
        find.textContaining('[tool result]'),
        findsNothing,
        reason: 'raw [tool result] text must be replaced by a chip',
      );

      // Plain text around tool lines should still appear.
      expect(
        find.textContaining('Done.'),
        findsWidgets,
        reason: 'plain text around tool lines must still render',
      );
    },
  );

  // 2026-06-10: consecutive same-role records must MERGE into one bubble so a
  // single agent turn reads as one continuous response (not many tiny bubbles).
  testWidgets(
    'consecutive same-role messages merge into a single bubble',
    (tester) async {
      final detail = IdeChatDetail(
        externalChatId: 'merge-test',
        source: 'cursor',
        status: 'finished',
        messages: const [
          IdeChatMessage(role: 'user', content: 'Do the thing'),
          // One assistant turn the IDE stored as 3 separate records:
          IdeChatMessage(role: 'assistant', content: 'First I will look.'),
          IdeChatMessage(role: 'tool', content: '\u200b[tool: Grep]'),
          IdeChatMessage(role: 'assistant', content: 'Then I finish.'),
        ],
        title: 'Merge test',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ideChatsServiceProvider.overrideWithValue(
              _FakeIdeChatsService(detail),
            ),
          ],
          child: const MaterialApp(
            home: ExternalIdeChatScreen(externalChatId: 'merge-test'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The 3 assistant/tool records collapse to ONE "Assistant" bubble label;
      // with the single user bubble that's exactly two role labels total.
      expect(find.text('Assistant'), findsOneWidget,
          reason: 'the merged agent turn shows a single "Assistant" label');
      expect(find.text('You'), findsOneWidget);
      expect(find.text('Tool'), findsNothing,
          reason: 'tool records merge into the assistant bubble, no Tool label');

      // Both assistant text fragments render within the same merged bubble.
      expect(find.textContaining('First I will look.'), findsWidgets);
      expect(find.textContaining('Then I finish.'), findsWidgets);
    },
  );

  // PRD §2.1 (deliverable 1, T3): opening a synced-from-IDE transcript that is
  // longer than one screen anchors to the NEWEST message at the bottom, not the
  // oldest at the top. ListView builds lazily, so opening at the bottom means
  // the OLDEST rows are NOT in the tree while the NEWEST are; opening at the top
  // would invert both expectations.
  testWidgets(
    'a long synced IDE transcript opens scrolled to the newest message (bottom)',
    (tester) async {
      final backlog = <IdeChatMessage>[
        for (var i = 0; i < 40; i++)
          IdeChatMessage(
            // Alternate roles so consecutive-merge does not collapse the list.
            role: i.isEven ? 'user' : 'assistant',
            content: 'synced line $i',
          ),
      ];
      final detail = IdeChatDetail(
        externalChatId: 'scroll-test',
        source: 'cursor',
        status: 'finished',
        messages: backlog,
        title: 'Long transcript',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ideChatsServiceProvider.overrideWithValue(
              _FakeIdeChatsService(detail),
            ),
          ],
          child: const MaterialApp(
            home: ExternalIdeChatScreen(externalChatId: 'scroll-test'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Newest message visible at the bottom; oldest scrolled off-screen above
      // (and thus not built by the lazy ListView).
      expect(find.textContaining('synced line 39'), findsOneWidget);
      expect(find.textContaining('synced line 0'), findsNothing);
    },
  );
}
