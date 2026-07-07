// Tests for the Continue-in-GoCode resume CORE (resume_seed.dart): the budgeted
// hidden-context builder, the summary-needed signal, the earlier-slice split,
// and the wrap/strip sentinel round-trip that keeps the echoed first message
// showing JUST the user's text (not the giant transcript).

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/ide_chats/ide_chats_service.dart'
    show IdeChatMessage;
import 'package:pockethands/features/ide_chats/resume_seed.dart';

IdeChatMessage _m(String role, String content) =>
    IdeChatMessage(role: role, content: content);

void main() {
  group('buildResumeContext', () {
    test('inlines the full transcript verbatim when it fits the budget', () {
      final ctx = buildResumeContext(
        sourceLabel: 'Cursor',
        messages: [_m('user', 'fix the bug'), _m('assistant', 'done')],
        title: 'Bug fix',
      );
      expect(ctx, contains('Imported transcript (Cursor)'));
      expect(ctx, contains('fix the bug'));
      expect(ctx, contains('done'));
      expect(ctx, contains('Original title: Bug fix'));
      // No elision/summary markers when the whole thing fit.
      expect(ctx, isNot(contains('Earlier messages omitted')));
      expect(ctx, isNot(contains('Summary of earlier conversation')));
    });

    test('empty seed → empty context', () {
      expect(
        buildResumeContext(sourceLabel: 'Cursor', messages: const []),
        isEmpty,
      );
      expect(
        buildResumeContext(
          sourceLabel: 'Cursor',
          messages: [_m('user', '   '), _m('assistant', '')],
        ),
        isEmpty,
      );
    });

    test('over budget without a summary keeps the recent slice + elision note',
        () {
      // 30 long messages so the full transcript blows a tiny budget.
      final msgs = [
        for (var i = 0; i < 30; i++) _m('user', 'message number $i ${'x' * 50}'),
      ];
      final ctx = buildResumeContext(
        sourceLabel: 'Claude',
        messages: msgs,
        maxChars: 400,
        recentMessages: 3,
      );
      expect(ctx, contains('Earlier messages omitted'));
      expect(ctx, contains('Most recent messages (Claude)'));
      // Keeps the TAIL (the resume point) — the last message must be present.
      expect(ctx, contains('message number 29'));
      // And dropped an early one.
      expect(ctx, isNot(contains('message number 0 ')));
      expect(ctx.length, lessThanOrEqualTo(400));
    });

    test('over budget WITH a summary embeds the summary block', () {
      final msgs = [
        for (var i = 0; i < 30; i++) _m('user', 'message number $i ${'x' * 50}'),
      ];
      final ctx = buildResumeContext(
        sourceLabel: 'Cursor',
        messages: msgs,
        maxChars: 2000,
        recentMessages: 3,
        summary: 'We refactored the auth layer and fixed a null deref.',
      );
      expect(ctx, contains('Summary of earlier conversation'));
      expect(ctx, contains('refactored the auth layer'));
      expect(ctx, contains('Most recent messages'));
      expect(ctx, contains('message number 29'));
    });
  });

  group('resumeNeedsSummary', () {
    test('false for a short transcript', () {
      expect(
        resumeNeedsSummary(
          sourceLabel: 'Cursor',
          messages: [_m('user', 'hi'), _m('assistant', 'hello')],
        ),
        isFalse,
      );
    });

    test('true when the transcript overflows the budget', () {
      final msgs = [
        for (var i = 0; i < 40; i++) _m('user', 'long message $i ${'y' * 80}'),
      ];
      expect(
        resumeNeedsSummary(
          sourceLabel: 'Cursor',
          messages: msgs,
          maxChars: 500,
        ),
        isTrue,
      );
    });

    test('false when over budget but few messages (recent slice covers it)',
        () {
      // Only 2 messages, both huge — there's nothing "earlier" to summarize.
      final msgs = [
        _m('user', 'a' * 5000),
        _m('assistant', 'b' * 5000),
      ];
      expect(
        resumeNeedsSummary(
          sourceLabel: 'Cursor',
          messages: msgs,
          maxChars: 500,
        ),
        isFalse,
      );
    });
  });

  group('resumeEarlierMessages', () {
    test('returns everything before the recent N', () {
      final msgs = [for (var i = 0; i < 12; i++) _m('user', 'm$i')];
      final earlier = resumeEarlierMessages(messages: msgs, recentMessages: 4);
      expect(earlier.length, 8);
      expect(earlier.first.content, 'm0');
      expect(earlier.last.content, 'm7');
    });

    test('empty when transcript is within the recent window', () {
      final msgs = [for (var i = 0; i < 3; i++) _m('user', 'm$i')];
      expect(resumeEarlierMessages(messages: msgs, recentMessages: 10), isEmpty);
    });
  });

  group('wrap / strip resume context round-trip', () {
    test('wrap prepends sentinel-framed context to the user text', () {
      final wrapped = wrapResumeContextForSend('CONTEXT BLOCK', 'my question');
      expect(wrapped, contains(kResumeContextOpen));
      expect(wrapped, contains('CONTEXT BLOCK'));
      expect(wrapped, contains(kResumeContextClose));
      expect(wrapped, endsWith('my question'));
    });

    test('wrap is a no-op with empty context', () {
      expect(wrapResumeContextForSend('   ', 'just text'), 'just text');
    });

    test('strip recovers exactly the user text from a wrapped message', () {
      final wrapped = wrapResumeContextForSend('big transcript here', 'hi there');
      expect(stripResumeContext(wrapped), 'hi there');
    });

    test('strip is a no-op on an ordinary message', () {
      expect(stripResumeContext('plain message'), 'plain message');
    });

    test('strip tolerates a missing close sentinel (returns input)', () {
      final broken = '$kResumeContextOpen\nctx with no close\n\nuser text';
      expect(stripResumeContext(broken), broken);
    });
  });
}
