// Hybrid Local-EDIT PRD §4.4 / T-H3 verify — the diff-review + undo SURFACE:
//   - stage → review → accept applies the change to disk;
//   - reject discards (disk untouched);
//   - undo restores the pre-turn checkpoint;
//   - the auto-apply path applies on open AND still checkpoints (undo works).
// Reuses the server review/merge sheet widget-test pattern (pump the widget
// directly, drive by stable keys, assert callbacks/disk effects).

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pockethands/features/local_edit/edit_review_controller.dart';
import 'package:pockethands/features/local_edit/edit_review_sheet.dart';
import 'package:pockethands/features/local_edit/edit_tools.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('edit_review_sheet_fixture');
    File(p.join(root.path, 'a.txt')).writeAsStringSync('a\nb\nc\n');
  });

  tearDown(() => root.deleteSync(recursive: true));

  String read(String rel) =>
      File(p.join(root.path, p.joinAll(rel.split('/')))).readAsStringSync();

  EditReviewController controllerFor(void Function(EditToolRegistry) stage,
      {bool autoApply = false}) {
    final reg = EditToolRegistry(root.path);
    stage(reg);
    return EditReviewController(
      rootPath: root.path,
      changes: reg.stagedChanges,
      autoApply: autoApply,
    );
  }

  Widget host(EditReviewController controller,
          {ValueChanged<bool>? onAutoApplyChanged}) =>
      MaterialApp(
        home: Scaffold(
          body: EditReviewSheet(
            controller: controller,
            onAutoApplyChanged: onAutoApplyChanged,
          ),
        ),
      );

  testWidgets('renders the sheet container and the apply/undo actions',
      (tester) async {
    final c = controllerFor(
        (r) => r.editFile('a.txt', oldString: 'b', newString: 'B'));
    await tester.pumpWidget(host(c));

    expect(find.byKey(kEditReviewSheetKey), findsOneWidget);
    expect(find.byKey(kEditReviewApplyKey), findsOneWidget);
    expect(find.byKey(kEditReviewUndoKey), findsOneWidget);
    expect(find.byKey(kEditReviewAutoApplyKey), findsOneWidget);
    // Auto-apply defaults OFF.
    final toggle = tester.widget<SwitchListTile>(
        find.byKey(kEditReviewAutoApplyKey));
    expect(toggle.value, isFalse);
  });

  testWidgets('stage → review → accept applies to disk', (tester) async {
    final c = controllerFor(
        (r) => r.editFile('a.txt', oldString: 'b', newString: 'B'));
    await tester.pumpWidget(host(c));

    await tester.tap(find.byKey(kEditReviewApplyKey));
    await tester.pump();

    expect(read('a.txt'), 'a\nB\nc\n');
    expect(c.applied, isTrue);
    // After apply, Undo is enabled.
    final undo = tester.widget<OutlinedButton>(
        find.byKey(kEditReviewUndoKey));
    expect(undo.onPressed, isNotNull);
  });

  testWidgets('reject (uncheck the hunk) → apply discards the change',
      (tester) async {
    final c = controllerFor(
        (r) => r.editFile('a.txt', oldString: 'b', newString: 'B'));
    await tester.pumpWidget(host(c));

    // Uncheck the single hunk, then apply.
    await tester.tap(find.byKey(editReviewHunkKey(0, 0)));
    await tester.pump();
    await tester.tap(find.byKey(kEditReviewApplyKey));
    await tester.pump();

    expect(read('a.txt'), 'a\nb\nc\n'); // unchanged
  });

  testWidgets('undo restores the pre-turn checkpoint', (tester) async {
    final c = controllerFor(
        (r) => r.editFile('a.txt', oldString: 'b', newString: 'B'));
    await tester.pumpWidget(host(c));

    await tester.tap(find.byKey(kEditReviewApplyKey));
    await tester.pump();
    expect(read('a.txt'), 'a\nB\nc\n');

    await tester.tap(find.byKey(kEditReviewUndoKey));
    await tester.pump();
    expect(read('a.txt'), 'a\nb\nc\n');
    expect(c.applied, isFalse);
  });

  testWidgets('auto-apply path applies on open AND still checkpoints',
      (tester) async {
    final c = controllerFor(
        (r) => r.editFile('a.txt', oldString: 'b', newString: 'B'),
        autoApply: true);
    await tester.pumpWidget(host(c));
    await tester.pump(); // let the post-frame auto-apply run

    // Applied without a manual tap…
    expect(read('a.txt'), 'a\nB\nc\n');
    expect(c.applied, isTrue);
    // …and the checkpoint was still captured, so undo restores.
    await tester.tap(find.byKey(kEditReviewUndoKey));
    await tester.pump();
    expect(read('a.txt'), 'a\nb\nc\n');
  });

  testWidgets('auto-apply toggle fires the callback', (tester) async {
    bool? latest;
    final c = controllerFor(
        (r) => r.editFile('a.txt', oldString: 'b', newString: 'B'));
    await tester.pumpWidget(host(c, onAutoApplyChanged: (v) => latest = v));

    await tester.tap(find.byKey(kEditReviewAutoApplyKey));
    await tester.pump();
    expect(latest, isTrue);
  });
}
