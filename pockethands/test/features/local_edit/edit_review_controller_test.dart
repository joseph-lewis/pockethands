// Hybrid Local-EDIT PRD §4.4 / §G3 / T-H3 — the diff-review + undo controller:
// staged changes materialise an ACCEPTED SUBSET onto the working copy; a
// rejected hunk never lands; the pre-turn checkpoint is captured before any
// write so one-tap undo restores exactly — across create/modify/delete, and
// regardless of whether apply was partial, full, or auto.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pockethands/features/local_edit/edit_review_controller.dart';
import 'package:pockethands/features/local_edit/edit_tools.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('edit_review_fixture');
    File(p.join(root.path, 'a.txt')).writeAsStringSync('a\nb\nc\n');
  });

  tearDown(() => root.deleteSync(recursive: true));

  String read(String rel) =>
      File(p.join(root.path, p.joinAll(rel.split('/')))).readAsStringSync();
  bool exists(String rel) =>
      File(p.join(root.path, p.joinAll(rel.split('/')))).existsSync();

  // Drive the registry the way the agent does, then review its staged output.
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

  test('checkpoint is captured at construction (pre-apply disk state)', () {
    final c = controllerFor((r) => r.editFile('a.txt',
        oldString: 'b', newString: 'B'));
    expect(c.checkpoint['a.txt'], 'a\nb\nc\n');
    expect(c.applied, isFalse);
    expect(c.hasPendingReview, isTrue);
  });

  test('apply writes an accepted modify to disk', () {
    final c = controllerFor((r) => r.editFile('a.txt',
        oldString: 'b', newString: 'B'));
    final actions = c.applyAccepted();
    expect(actions['a.txt'], MaterialiseAction.wrote);
    expect(read('a.txt'), 'a\nB\nc\n');
    expect(c.applied, isTrue);
  });

  test('rejecting all hunks discards the change (disk untouched)', () {
    final c = controllerFor((r) => r.editFile('a.txt',
        oldString: 'b', newString: 'B'));
    c.rejectAll();
    final actions = c.applyAccepted();
    expect(actions['a.txt'], MaterialiseAction.skipped);
    expect(read('a.txt'), 'a\nb\nc\n'); // unchanged
  });

  test('undo restores the checkpoint after a modify apply', () {
    final c = controllerFor((r) => r.editFile('a.txt',
        oldString: 'b', newString: 'B'));
    c.applyAccepted();
    expect(read('a.txt'), 'a\nB\nc\n');
    c.undo();
    expect(read('a.txt'), 'a\nb\nc\n');
    expect(c.applied, isFalse);
  });

  test('create: apply writes the new file; undo removes it', () {
    final c = controllerFor(
        (r) => r.writeFile('lib/new.dart', 'const x = 1;\n'));
    expect(exists('lib/new.dart'), isFalse);
    c.applyAccepted();
    expect(read('lib/new.dart'), 'const x = 1;\n');
    c.undo();
    expect(exists('lib/new.dart'), isFalse); // checkpoint had no such file
  });

  test('delete: apply removes the file; undo restores its content', () {
    final c = controllerFor((r) => r.deleteFile('a.txt'));
    c.applyAccepted();
    expect(exists('a.txt'), isFalse);
    c.undo();
    expect(read('a.txt'), 'a\nb\nc\n');
  });

  test('rejected create is never written', () {
    final c = controllerFor(
        (r) => r.writeFile('lib/new.dart', 'const x = 1;\n'));
    c.rejectAll();
    c.applyAccepted();
    expect(exists('lib/new.dart'), isFalse);
  });

  test('partial per-hunk accept lands only the accepted hunk', () {
    // Two independent edits in one file → two hunks; accept only the first.
    File(p.join(root.path, 'm.txt')).writeAsStringSync('a\nb\nc\nd\ne\n');
    final c = controllerFor((r) {
      r.editFile('m.txt', oldString: 'b', newString: 'B');
      r.editFile('m.txt', oldString: 'd', newString: 'D');
    });
    final entry = c.entries.singleWhere((e) => e.path == 'm.txt');
    expect(entry.hunks.length, 2);
    // Reject the second hunk (d→D), keep the first (b→B).
    c.toggleHunk(entry, entry.hunks.last.index);
    c.applyAccepted();
    expect(read('m.txt'), 'a\nB\nc\nd\ne\n');
  });

  test('auto-apply still captures a checkpoint so undo works', () {
    final c = controllerFor(
        (r) => r.editFile('a.txt', oldString: 'b', newString: 'B'),
        autoApply: true);
    // The controller captures the checkpoint at construction regardless of mode.
    expect(c.checkpoint['a.txt'], 'a\nb\nc\n');
    // Simulate the auto-apply path (the sheet calls this on open).
    c.applyAccepted();
    expect(read('a.txt'), 'a\nB\nc\n');
    c.undo();
    expect(read('a.txt'), 'a\nb\nc\n');
  });
}
