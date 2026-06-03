// Widget tests for the Review & Merge bottom sheet (PRD §11.4, §11.5, §11.8).
//
// The sheet is purely presentational, so these tests stand up a `MaterialApp`
// wrapper and pin down the four behaviours the chat-screen wiring relies on:
//   1. both actions fire with the (pre-selected) target branch.
//   2. branch retarget — picking a different branch updates the selection so
//      the actions report the new target.
//   3. remember-on-change — retargeting fires `onTargetBranchChanged`.
//   4. `mode` drives which action is the primary (filled) button.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/review_merge_sheet.dart';
import 'package:pockethands/services/git_ops_api.dart';

const _diff = GitDiffSummary(
  sourceBranch: 'ralph/20260603-112327',
  targetBranch: 'main',
  commitCount: 3,
  insertions: 42,
  deletions: 7,
  files: <GitFileDelta>[
    GitFileDelta(path: 'lib/a.dart', added: 20, deleted: 2),
    GitFileDelta(path: 'lib/b.dart', added: 22, deleted: 5),
  ],
);

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

ReviewMergeSheet _sheet({
  MergeSheetMode mode = MergeSheetMode.mergePush,
  List<String> branches = const <String>['main', 'develop'],
  String targetBranch = 'main',
  bool busy = false,
  required ValueChanged<String> onMerge,
  required ValueChanged<String> onCreatePr,
  ValueChanged<String>? onTargetBranchChanged,
}) =>
    ReviewMergeSheet(
      sourceBranch: 'ralph/20260603-112327',
      commitCount: 3,
      diff: _diff,
      branches: branches,
      targetBranch: targetBranch,
      mode: mode,
      busy: busy,
      onMerge: onMerge,
      onCreatePr: onCreatePr,
      onTargetBranchChanged: onTargetBranchChanged,
    );

void main() {
  group('ReviewMergeSheet', () {
    testWidgets('Merge & push fires onMerge with the pre-selected target',
        (tester) async {
      String? merged;
      await tester.pumpWidget(_wrap(_sheet(
        onMerge: (b) => merged = b,
        onCreatePr: (_) {},
      )));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(kReviewMergeMergePushKey));
      await tester.pump();

      expect(merged, 'main');
    });

    testWidgets('Create PR fires onCreatePr with the pre-selected target',
        (tester) async {
      String? pr;
      await tester.pumpWidget(_wrap(_sheet(
        onMerge: (_) {},
        onCreatePr: (b) => pr = b,
      )));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(kReviewMergeCreatePrKey));
      await tester.pump();

      expect(pr, 'main');
    });

    testWidgets('retargeting the branch changes what the actions report',
        (tester) async {
      String? merged;
      await tester.pumpWidget(_wrap(_sheet(
        branches: const <String>['main', 'develop'],
        onMerge: (b) => merged = b,
        onCreatePr: (_) {},
      )));
      await tester.pumpAndSettle();

      // Open the dropdown and pick a different branch.
      await tester.tap(find.byKey(kReviewMergeTargetPickerKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('develop').last);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(kReviewMergeMergePushKey));
      await tester.pump();

      expect(merged, 'develop');
    });

    testWidgets('remember-on-change: retargeting fires onTargetBranchChanged',
        (tester) async {
      final remembered = <String>[];
      await tester.pumpWidget(_wrap(_sheet(
        branches: const <String>['main', 'develop'],
        onMerge: (_) {},
        onCreatePr: (_) {},
        onTargetBranchChanged: remembered.add,
      )));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(kReviewMergeTargetPickerKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('develop').last);
      await tester.pumpAndSettle();

      expect(remembered, <String>['develop']);

      // Re-selecting the same branch does not re-fire.
      await tester.tap(find.byKey(kReviewMergeTargetPickerKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('develop').last);
      await tester.pumpAndSettle();
      expect(remembered, <String>['develop']);
    });

    testWidgets('mode drives which action is the primary (filled) button',
        (tester) async {
      // mergePush → Merge & push is FilledButton, Create PR is OutlinedButton.
      await tester.pumpWidget(_wrap(_sheet(
        mode: MergeSheetMode.mergePush,
        onMerge: (_) {},
        onCreatePr: (_) {},
      )));
      await tester.pumpAndSettle();
      // FilledButton.icon's root IS a FilledButton; OutlinedButton.icon's is an
      // OutlinedButton. Assert the widget type at each key.
      expect(tester.widget(find.byKey(kReviewMergeMergePushKey)),
          isA<FilledButton>());
      expect(tester.widget(find.byKey(kReviewMergeCreatePrKey)),
          isA<OutlinedButton>());

      // createPr → roles swap.
      await tester.pumpWidget(_wrap(_sheet(
        mode: MergeSheetMode.createPr,
        onMerge: (_) {},
        onCreatePr: (_) {},
      )));
      await tester.pumpAndSettle();
      expect(tester.widget(find.byKey(kReviewMergeCreatePrKey)),
          isA<FilledButton>());
      expect(tester.widget(find.byKey(kReviewMergeMergePushKey)),
          isA<OutlinedButton>());
    });

    testWidgets('free-text fallback when the branch list is empty',
        (tester) async {
      String? merged;
      await tester.pumpWidget(_wrap(_sheet(
        branches: const <String>[],
        targetBranch: 'main',
        onMerge: (b) => merged = b,
        onCreatePr: (_) {},
      )));
      await tester.pumpAndSettle();

      // The picker is a TextField in the fallback path.
      expect(
        find.descendant(
          of: find.byKey(kReviewMergeTargetPickerKey),
          matching: find.byType(EditableText),
        ),
        findsOneWidget,
      );

      await tester.enterText(find.byKey(kReviewMergeTargetPickerKey), 'release');
      await tester.pump();
      await tester.tap(find.byKey(kReviewMergeMergePushKey));
      await tester.pump();

      expect(merged, 'release');
    });
  });
}
