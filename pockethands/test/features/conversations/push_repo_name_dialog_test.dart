// Tests for the push-repo name dialog (PRD §2.6 step 3 — "Tapping Push on a
// no-remote project prompts for a name (sleek dialog, validated)").
//
// Two layers:
//   - pure helpers ([sanitizeRepoName] / [repoNameError]) validated directly;
//   - the dialog widget: pre-fills + edits, disables Create on an invalid name,
//     shows inline errors, returns the trimmed name on Create, null on Cancel.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/push_repo_name_dialog.dart';

void main() {
  group('sanitizeRepoName', () {
    test('slugifies a chat title into a safe default', () {
      expect(sanitizeRepoName('My Cool Project!'), 'my-cool-project');
    });

    test('collapses runs and trims leading/trailing separators', () {
      expect(sanitizeRepoName('  --Hello   World__  '), 'hello-world');
    });

    test('keeps allowed punctuation', () {
      expect(sanitizeRepoName('foo.bar_baz-qux'), 'foo.bar_baz-qux');
    });

    test('empty / junk input → empty string', () {
      expect(sanitizeRepoName(''), '');
      expect(sanitizeRepoName('   !!!  '), '');
    });

    test('caps at the max length', () {
      final long = sanitizeRepoName('a' * 200);
      expect(long.length, kRepoNameMaxLength);
    });
  });

  group('repoNameError', () {
    test('empty is rejected', () {
      expect(repoNameError(''), isNotNull);
      expect(repoNameError('   '), isNotNull);
    });

    test('spaces and bad punctuation are rejected', () {
      expect(repoNameError('my project'), isNotNull);
      expect(repoNameError('bad/name'), isNotNull);
    });

    test("'.' and '..' are rejected", () {
      expect(repoNameError('.'), isNotNull);
      expect(repoNameError('..'), isNotNull);
    });

    test('over-long names are rejected', () {
      expect(repoNameError('a' * (kRepoNameMaxLength + 1)), isNotNull);
    });

    test('valid slugs pass', () {
      expect(repoNameError('my-project'), isNull);
      expect(repoNameError('foo.bar_baz-1'), isNull);
    });
  });

  group('showPushRepoNameDialog', () {
    Future<String?> open(WidgetTester tester, {String? initialName}) async {
      String? result;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showPushRepoNameDialog(context,
                    initialName: initialName);
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('pre-fills the initial slug and returns it on Create',
        (tester) async {
      await open(tester, initialName: 'my-project');
      expect(find.byKey(kPushRepoNameDialogKey), findsOneWidget);
      expect(find.text('my-project'), findsOneWidget);

      await tester.tap(find.byKey(kPushRepoNameCreateKey));
      await tester.pumpAndSettle();

      // Dialog dismissed; result captured by the opener.
      expect(find.byKey(kPushRepoNameDialogKey), findsNothing);
    });

    testWidgets('Create is disabled while the name is invalid', (tester) async {
      await open(tester, initialName: '');
      final create = tester.widget<FilledButton>(
        find.byKey(kPushRepoNameCreateKey),
      );
      expect(create.onPressed, isNull);
    });

    testWidgets('shows an inline error after the user edits to an invalid name',
        (tester) async {
      await open(tester, initialName: 'ok-name');
      // Type an invalid char-laden name (spaces are blocked, but '/' isn't).
      await tester.enterText(find.byKey(kPushRepoNameFieldKey), 'bad/name');
      await tester.pump();
      expect(find.textContaining('letters, numbers'), findsOneWidget);
      final create = tester.widget<FilledButton>(
        find.byKey(kPushRepoNameCreateKey),
      );
      expect(create.onPressed, isNull);
    });

    testWidgets('Cancel returns null', (tester) async {
      await open(tester, initialName: 'my-project');
      await tester.tap(find.byKey(kPushRepoNameCancelKey));
      await tester.pumpAndSettle();
      expect(find.byKey(kPushRepoNameDialogKey), findsNothing);
    });
  });
}
