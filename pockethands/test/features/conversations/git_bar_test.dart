// Widget tests for the collapsible chat git bar (PRD §11.1, §11.8).
//
// The bar is purely presentational, so these tests stand up nothing but a
// `MaterialApp` wrapper and pin down the three behaviours the chat-screen wiring
// relies on:
//   1. collapse-on-typing — a `composerActive` notifier flip collapses the bar
//      to a single git glyph and back.
//   2. Review & Merge visibility gating — shown only when `canReviewMerge`.
//   3. muted state with no repo — Pull/Push render but are disabled.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/git_bar.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('GitBar', () {
    testWidgets('collapses to a glyph while typing and expands when idle',
        (tester) async {
      final active = ValueNotifier<bool>(false);
      addTearDown(active.dispose);

      await tester.pumpWidget(_wrap(GitBar(
        composerActive: active,
        hasRepo: true,
        onPull: () {},
        onPush: () {},
      )));
      await tester.pumpAndSettle();

      // Idle → expanded: Pull + Push visible, no collapsed glyph.
      expect(find.byKey(kGitBarPullKey), findsOneWidget);
      expect(find.byKey(kGitBarPushKey), findsOneWidget);
      expect(find.byKey(kGitBarCollapsedKey), findsNothing);

      // Start typing → collapse to the single glyph; actions disappear.
      active.value = true;
      await tester.pumpAndSettle();
      expect(find.byKey(kGitBarCollapsedKey), findsOneWidget);
      expect(find.byKey(kGitBarPullKey), findsNothing);
      expect(find.byKey(kGitBarPushKey), findsNothing);

      // Composer goes idle again → expand back.
      active.value = false;
      await tester.pumpAndSettle();
      expect(find.byKey(kGitBarCollapsedKey), findsNothing);
      expect(find.byKey(kGitBarPullKey), findsOneWidget);
    });

    testWidgets('Review & Merge is hidden unless canReviewMerge is true',
        (tester) async {
      final active = ValueNotifier<bool>(false);
      addTearDown(active.dispose);

      // No mergeable Autopilot branch → action absent.
      await tester.pumpWidget(_wrap(GitBar(
        composerActive: active,
        hasRepo: true,
        onPull: () {},
        onPush: () {},
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(kGitBarReviewMergeKey), findsNothing);

      // Mergeable branch present → action shown.
      await tester.pumpWidget(_wrap(GitBar(
        composerActive: active,
        hasRepo: true,
        canReviewMerge: true,
        onPull: () {},
        onPush: () {},
        onReviewMerge: () {},
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(kGitBarReviewMergeKey), findsOneWidget);
    });

    testWidgets('muted state with no repo: Pull/Push render but are disabled',
        (tester) async {
      final active = ValueNotifier<bool>(false);
      addTearDown(active.dispose);

      var pulls = 0;
      await tester.pumpWidget(_wrap(GitBar(
        composerActive: active,
        hasRepo: false,
        onPull: () => pulls++,
        onPush: () {},
      )));
      await tester.pumpAndSettle();

      // The buttons are present (discoverable) ...
      expect(find.byKey(kGitBarPullKey), findsOneWidget);
      expect(find.byKey(kGitBarPushKey), findsOneWidget);

      // ... but disabled: a tap does nothing.
      final pull = tester.widget<TextButton>(find.byKey(kGitBarPullKey));
      expect(pull.onPressed, isNull);
      await tester.tap(find.byKey(kGitBarPullKey), warnIfMissed: false);
      await tester.pump();
      expect(pulls, 0);
    });

    testWidgets('showPush=false hides Push (Pull stays); true shows it again',
        (tester) async {
      final active = ValueNotifier<bool>(false);
      addTearDown(active.dispose);

      // Local-first project with no files yet → Push hidden, Pull still shown
      // (PRD §2.6 — never push an empty project).
      await tester.pumpWidget(_wrap(GitBar(
        composerActive: active,
        hasRepo: false,
        showPush: false,
        onPull: () {},
        onPush: () {},
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(kGitBarPullKey), findsOneWidget);
      expect(find.byKey(kGitBarPushKey), findsNothing);

      // Files now exist → Push appears.
      await tester.pumpWidget(_wrap(GitBar(
        composerActive: active,
        hasRepo: false,
        showPush: true,
        onPull: () {},
        onPush: () {},
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(kGitBarPushKey), findsOneWidget);
    });

    testWidgets('showPull=false hides Pull (Push stays); true shows it again',
        (tester) async {
      final active = ValueNotifier<bool>(false);
      addTearDown(active.dispose);

      // Local-first project with no remote yet → Pull hidden, Push still shown
      // (PRD §2.6 — Pull is hidden until a real remote exists).
      await tester.pumpWidget(_wrap(GitBar(
        composerActive: active,
        hasRepo: false,
        showPull: false,
        onPull: () {},
        onPush: () {},
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(kGitBarPullKey), findsNothing);
      expect(find.byKey(kGitBarPushKey), findsOneWidget);

      // A remote now exists → Pull appears.
      await tester.pumpWidget(_wrap(GitBar(
        composerActive: active,
        hasRepo: false,
        showPull: true,
        onPull: () {},
        onPush: () {},
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(kGitBarPullKey), findsOneWidget);
    });

    testWidgets('busy disables the actions even with a repo', (tester) async {
      final active = ValueNotifier<bool>(false);
      addTearDown(active.dispose);

      var pushes = 0;
      await tester.pumpWidget(_wrap(GitBar(
        composerActive: active,
        hasRepo: true,
        busy: true,
        onPull: () {},
        onPush: () => pushes++,
      )));
      await tester.pumpAndSettle();

      final push = tester.widget<TextButton>(find.byKey(kGitBarPushKey));
      expect(push.onPressed, isNull);
      await tester.tap(find.byKey(kGitBarPushKey), warnIfMissed: false);
      await tester.pump();
      expect(pushes, 0);
    });

    testWidgets('Pull and Push fire their callbacks when enabled',
        (tester) async {
      final active = ValueNotifier<bool>(false);
      addTearDown(active.dispose);

      var pulls = 0;
      var pushes = 0;
      await tester.pumpWidget(_wrap(GitBar(
        composerActive: active,
        hasRepo: true,
        onPull: () => pulls++,
        onPush: () => pushes++,
      )));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(kGitBarPullKey));
      await tester.tap(find.byKey(kGitBarPushKey));
      await tester.pump();

      expect(pulls, 1);
      expect(pushes, 1);
    });
  });
}
