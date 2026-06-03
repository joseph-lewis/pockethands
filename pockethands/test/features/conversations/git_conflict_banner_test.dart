// Widget tests for the in-chat git-conflict banner (PRD §6).
//
// The banner is purely presentational, so these tests stand up nothing but a
// `MaterialApp` wrapper and pin down the behaviours the chat-screen wiring (and
// the PRD §6 state machine) rely on:
//   1. `open` — both Acknowledge + AI-Solve buttons present and enabled, and
//      they fire their callbacks.
//   2. `resolving` — AI-Solve is DISABLED (the AI is already running); a spinner
//      shows; Acknowledge stays available.
//   3. `resolved` / `acknowledged` — the banner clears (renders nothing).
//   4. the conflicting-files list is surfaced.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/git_conflict_banner.dart';
import 'package:pockethands/services/git_ops_api.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('GitConflictBanner', () {
    testWidgets('open: both buttons present, enabled, and fire callbacks',
        (tester) async {
      var acks = 0;
      var solves = 0;
      await tester.pumpWidget(_wrap(GitConflictBanner(
        status: GitConflictStatus.open,
        branch: 'feature/x',
        conflictingFiles: const <String>['lib/a.dart', 'lib/b.dart'],
        onAcknowledge: () => acks++,
        onAiSolve: () => solves++,
      )));
      await tester.pumpAndSettle();

      expect(find.byKey(kGitConflictBannerKey), findsOneWidget);
      expect(find.byKey(kGitConflictAcknowledgeKey), findsOneWidget);
      expect(find.byKey(kGitConflictAiSolveKey), findsOneWidget);

      // Both are enabled — non-null onPressed.
      final ack = tester
          .widget<TextButton>(find.byKey(kGitConflictAcknowledgeKey));
      expect(ack.onPressed, isNotNull);
      final solve = tester
          .widget<FilledButton>(find.byKey(kGitConflictAiSolveKey));
      expect(solve.onPressed, isNotNull);

      await tester.tap(find.byKey(kGitConflictAcknowledgeKey));
      await tester.tap(find.byKey(kGitConflictAiSolveKey));
      await tester.pump();
      expect(acks, 1);
      expect(solves, 1);
    });

    testWidgets('open: surfaces the conflicting files', (tester) async {
      await tester.pumpWidget(_wrap(GitConflictBanner(
        status: GitConflictStatus.open,
        branch: 'main',
        conflictingFiles: const <String>['lib/a.dart', 'lib/b.dart'],
        onAcknowledge: () {},
        onAiSolve: () {},
      )));
      await tester.pumpAndSettle();

      // Header reports the count; expand the tile to reveal the file paths.
      expect(find.text('2 conflicting files'), findsOneWidget);
      await tester.tap(find.byKey(kGitConflictFilesKey));
      await tester.pumpAndSettle();
      expect(find.text('lib/a.dart'), findsOneWidget);
      expect(find.text('lib/b.dart'), findsOneWidget);
    });

    testWidgets('resolving: AI-Solve is disabled and a spinner shows',
        (tester) async {
      var solves = 0;
      await tester.pumpWidget(_wrap(GitConflictBanner(
        status: GitConflictStatus.resolving,
        branch: 'feature/x',
        conflictingFiles: const <String>['lib/a.dart'],
        onAcknowledge: () {},
        onAiSolve: () => solves++,
      )));
      // NB: pump() not pumpAndSettle() — the resolving spinner animates forever.
      await tester.pump();

      // Banner still visible (the conflict is actionable while resolving) ...
      expect(find.byKey(kGitConflictBannerKey), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      // ... but AI-Solve is disabled: null onPressed and a tap does nothing.
      final solve = tester
          .widget<FilledButton>(find.byKey(kGitConflictAiSolveKey));
      expect(solve.onPressed, isNull);
      await tester.tap(find.byKey(kGitConflictAiSolveKey),
          warnIfMissed: false);
      await tester.pump();
      expect(solves, 0);
    });

    testWidgets('busy disables both actions in the open state', (tester) async {
      var acks = 0;
      var solves = 0;
      await tester.pumpWidget(_wrap(GitConflictBanner(
        status: GitConflictStatus.open,
        branch: 'feature/x',
        busy: true,
        onAcknowledge: () => acks++,
        onAiSolve: () => solves++,
      )));
      await tester.pumpAndSettle();

      final ack = tester
          .widget<TextButton>(find.byKey(kGitConflictAcknowledgeKey));
      final solve = tester
          .widget<FilledButton>(find.byKey(kGitConflictAiSolveKey));
      expect(ack.onPressed, isNull);
      expect(solve.onPressed, isNull);
      await tester.tap(find.byKey(kGitConflictAcknowledgeKey),
          warnIfMissed: false);
      await tester.tap(find.byKey(kGitConflictAiSolveKey),
          warnIfMissed: false);
      await tester.pump();
      expect(acks, 0);
      expect(solves, 0);
    });

    testWidgets('resolved: the banner clears (renders nothing)',
        (tester) async {
      await tester.pumpWidget(_wrap(GitConflictBanner(
        status: GitConflictStatus.resolved,
        branch: 'feature/x',
        conflictingFiles: const <String>['lib/a.dart'],
        onAcknowledge: () {},
        onAiSolve: () {},
      )));
      await tester.pumpAndSettle();

      // No actions, no headline — the card has collapsed to an empty box.
      expect(find.byKey(kGitConflictAcknowledgeKey), findsNothing);
      expect(find.byKey(kGitConflictAiSolveKey), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      // The keyed container resolves to a zero-size SizedBox, not the card.
      expect(
        find.descendant(
          of: find.byKey(kGitConflictBannerKey),
          matching: find.byType(Row),
        ),
        findsNothing,
      );
    });

    testWidgets('acknowledged: the banner clears (renders nothing)',
        (tester) async {
      await tester.pumpWidget(_wrap(GitConflictBanner(
        status: GitConflictStatus.acknowledged,
        branch: 'feature/x',
        onAcknowledge: () {},
        onAiSolve: () {},
      )));
      await tester.pumpAndSettle();

      expect(find.byKey(kGitConflictAcknowledgeKey), findsNothing);
      expect(find.byKey(kGitConflictAiSolveKey), findsNothing);
    });
  });

  group('GitConflictStatus.parse', () {
    test('maps the server tokens; unknown → unknown', () {
      expect(GitConflictStatus.parse('open'), GitConflictStatus.open);
      expect(GitConflictStatus.parse('resolving'), GitConflictStatus.resolving);
      expect(GitConflictStatus.parse('resolved'), GitConflictStatus.resolved);
      expect(GitConflictStatus.parse('acknowledged'),
          GitConflictStatus.acknowledged);
      expect(GitConflictStatus.parse('something_new'),
          GitConflictStatus.unknown);
      expect(GitConflictStatus.parse(null), GitConflictStatus.unknown);
    });
  });
}
