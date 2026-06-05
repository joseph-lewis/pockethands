// Hybrid Local-EDIT PRD §4.4/§4.5 — EditToolRegistry: write tools STAGE diffs
// (never touch disk), read tools reflect staged edits, confinement is enforced
// on read AND write, and the Offline-Ask read registry stays write-incapable.
//
// Covers DoD #2's write-capability core + DoD #5's confinement seed:
//  - write/edit/delete/move stage a correct StagedChange and DO NOT touch disk;
//  - read tools (read_file/grep/list_dir/glob) reflect the staged overlay;
//  - `..` / absolute / symlink-out paths are rejected on both read and write;
//  - the Edit registry exposes exactly read+write tools while the SEPARATE Ask
//    registry remains physically write-incapable (the two are independent).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pockethands/features/local_edit/edit_tools.dart';
import 'package:pockethands/features/local_models/read_only_tools.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('edit_tools_fixture');
    File(p.join(root.path, 'README.md')).writeAsStringSync('hello world\n');
    Directory(p.join(root.path, 'lib')).createSync();
    File(p.join(root.path, 'lib', 'main.dart'))
        .writeAsStringSync('void main() {\n  greet();\n}\n');
  });

  tearDown(() => root.deleteSync(recursive: true));

  EditToolRegistry reg() => EditToolRegistry(root.path);

  test('exposes exactly the four read + four write tools', () {
    final r = reg();
    expect(r.tools.keys.toSet(), EditToolRegistry.toolNames);
    expect(EditToolRegistry.toolNames,
        containsAll(EditToolRegistry.readToolNames));
    expect(EditToolRegistry.toolNames,
        containsAll(EditToolRegistry.writeToolNames));
    // Write tools are flagged mutating; read tools are not.
    for (final n in EditToolRegistry.writeToolNames) {
      expect(r.tools[n]!.mutating, isTrue, reason: '$n must be mutating');
    }
    for (final n in EditToolRegistry.readToolNames) {
      expect(r.tools[n]!.mutating, isFalse, reason: '$n must not be mutating');
    }
  });

  test('write_file stages a create and does NOT touch disk', () {
    final r = reg();
    r.writeFile('lib/new.dart', 'const x = 1;\n');

    // Staged change is a create with the right content.
    expect(r.stagedChanges, hasLength(1));
    final c = r.stagedChanges.single;
    expect(c.kind, StagedChangeKind.create);
    expect(c.path, 'lib/new.dart');
    expect(c.before, isNull);
    expect(c.after, 'const x = 1;\n');

    // Disk is untouched — the file is only staged.
    expect(File(p.join(root.path, 'lib', 'new.dart')).existsSync(), isFalse);
    // …but a read reflects the staged content (virtual working copy).
    expect(r.readFile('lib/new.dart'), 'const x = 1;\n');
  });

  test('write_file over an existing file stages a modify (before=disk)', () {
    final r = reg();
    r.writeFile('README.md', 'replaced\n');
    final c = r.stagedChanges.single;
    expect(c.kind, StagedChangeKind.modify);
    expect(c.before, 'hello world\n');
    expect(c.after, 'replaced\n');
    // Disk unchanged.
    expect(File(p.join(root.path, 'README.md')).readAsStringSync(),
        'hello world\n');
  });

  test('a staged write equal to disk content is a no-op (no change)', () {
    final r = reg();
    r.writeFile('README.md', 'hello world\n');
    expect(r.stagedChanges, isEmpty);
    expect(r.hasStagedChanges, isFalse);
  });

  test('edit_file stages a unique replacement; ambiguous edits are rejected',
      () {
    final r = reg();
    r.editFile('lib/main.dart', oldString: 'greet()', newString: 'hello()');
    expect(r.readFile('lib/main.dart'), contains('hello()'));
    expect(r.stagedChanges.single.kind, StagedChangeKind.modify);

    // Missing oldString → error; disk + overlay for a fresh file untouched.
    final r2 = reg();
    expect(
      () => r2.editFile('README.md', oldString: 'nope', newString: 'x'),
      throwsArgumentError,
    );

    // Non-unique oldString without replaceAll → error.
    final r3 = reg();
    r3.writeFile('dup.txt', 'a a a');
    expect(
      () => r3.editFile('dup.txt', oldString: 'a', newString: 'b'),
      throwsArgumentError,
    );
    // replaceAll resolves it.
    r3.editFile('dup.txt', oldString: 'a', newString: 'b', replaceAll: true);
    expect(r3.readFile('dup.txt'), 'b b b');
  });

  test('delete_file stages a deletion; missing file is rejected', () {
    final r = reg();
    r.deleteFile('README.md');
    final c = r.stagedChanges.single;
    expect(c.kind, StagedChangeKind.delete);
    expect(c.before, 'hello world\n');
    expect(c.after, isNull);
    // Read now reports it absent (overlay deletion), disk still has it.
    expect(() => r.readFile('README.md'), throwsA(isA<PathEscape>()));
    expect(File(p.join(root.path, 'README.md')).existsSync(), isTrue);

    expect(() => reg().deleteFile('nope.txt'), throwsA(isA<PathEscape>()));
  });

  test('move_file stages delete(from)+create(to); dest-exists is rejected', () {
    final r = reg();
    r.moveFile('README.md', 'docs/README.md');
    final kinds = {for (final c in r.stagedChanges) c.path: c.kind};
    expect(kinds['README.md'], StagedChangeKind.delete);
    expect(kinds['docs/README.md'], StagedChangeKind.create);
    expect(r.readFile('docs/README.md'), 'hello world\n');

    // Moving onto an existing file is rejected.
    expect(() => reg().moveFile('README.md', 'lib/main.dart'),
        throwsArgumentError);
    // Moving a missing file is rejected.
    expect(() => reg().moveFile('nope.txt', 'x.txt'), throwsA(isA<PathEscape>()));
  });

  test('read tools reflect the staged overlay (list_dir/glob/grep)', () {
    final r = reg();
    r.writeFile('lib/extra.dart', 'final marker = 42;\n');
    r.deleteFile('README.md');

    expect(r.listDir('lib'), containsAll(['main.dart', 'extra.dart']));
    expect(r.listDir('.'), isNot(contains('README.md')));
    expect(r.glob('**/*.dart'), contains('lib/extra.dart'));
    final hits = r.grep('marker');
    expect(hits, hasLength(1));
    expect(hits.single.file, 'lib/extra.dart');
  });

  test('confinement rejects abs / traversal / symlink-out on read AND write',
      () {
    final r = reg();
    // Absolute + traversal, both tools.
    expect(() => r.readFile('/etc/passwd'), throwsA(isA<PathEscape>()));
    expect(() => r.readFile('../../../etc/passwd'),
        throwsA(isA<PathEscape>()));
    expect(() => r.writeFile('/tmp/evil', 'x'), throwsA(isA<PathEscape>()));
    expect(() => r.writeFile('../escape.txt', 'x'),
        throwsA(isA<PathEscape>()));

    // A symlink inside the root that points OUT of the root is refused.
    final outside = Directory.systemTemp.createTempSync('edit_tools_outside');
    addTearDown(() => outside.deleteSync(recursive: true));
    File(p.join(outside.path, 'secret.txt')).writeAsStringSync('top secret');
    try {
      Link(p.join(root.path, 'link.txt'))
          .createSync(p.join(outside.path, 'secret.txt'));
    } on FileSystemException {
      return; // platform without symlink support — skip the symlink leg
    }
    expect(() => r.readFile('link.txt'), throwsA(isA<PathEscape>()));
    expect(() => r.writeFile('link.txt', 'pwn'), throwsA(isA<PathEscape>()));
    // No staged change leaked from the rejected writes.
    expect(r.stagedChanges, isEmpty);
  });

  test('clearStaged discards all pending changes (undo-before-apply)', () {
    final r = reg();
    r.writeFile('a.txt', '1');
    r.deleteFile('README.md');
    expect(r.hasStagedChanges, isTrue);
    r.clearStaged();
    expect(r.stagedChanges, isEmpty);
    expect(r.readFile('README.md'), 'hello world\n');
  });

  test('the SEPARATE Offline-Ask read registry stays write-incapable', () {
    // The Edit registry has write tools; the Ask registry must not — they are
    // independent surfaces (PRD §2 hard rule: Ask stays read-only).
    final ask = ReadOnlyToolRegistry(root.path);
    expect(ask.tools.keys.toSet().intersection(EditToolRegistry.writeToolNames),
        isEmpty);
    expect(ask.tools.keys.toSet(), ReadOnlyToolRegistry.toolNames);
    for (final n in EditToolRegistry.writeToolNames) {
      expect(ask.tools.containsKey(n), isFalse,
          reason: 'Ask registry must never expose $n');
    }
  });
}
