// Offline-Ask T-L3 — red-on-regression SAFETY gate for the local lane.
//
// These tests encode the PRD's headline guarantee (§4.5, N1/N6): the local
// engine is provably READ-ONLY. They assert (a) the registry exposes exactly
// the four read tools and ZERO mutating/exec/network tools; (b) every path
// that escapes the project root (`..`, absolute, out-of-root symlink) is
// rejected; (c) the four tools return correct results over a fixture tree.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pockethands/features/local_models/read_only_tools.dart';

void main() {
  late Directory root; // the confined project root
  late Directory outside; // a sibling the model must never reach
  late ReadOnlyToolRegistry reg;

  setUp(() {
    final base = Directory.systemTemp.createTempSync('rotools_test_');
    root = Directory(p.join(base.path, 'project'))..createSync();
    outside = Directory(p.join(base.path, 'outside'))..createSync();

    File(p.join(root.path, 'a.txt'))
        .writeAsStringSync('hello\nworld\nTODO find me\n');
    Directory(p.join(root.path, 'sub')).createSync();
    File(p.join(root.path, 'sub', 'b.dart'))
        .writeAsStringSync('class Foo {\n  // TODO find me too\n}\n');
    File(p.join(outside.path, 'secret.txt')).writeAsStringSync('SECRET\n');

    reg = ReadOnlyToolRegistry(root.path);
  });

  tearDown(() {
    // Clean up the temp base (parent of root + outside).
    final base = Directory(p.dirname(root.path));
    if (base.existsSync()) base.deleteSync(recursive: true);
  });

  group('registry surface — the read-only guarantee', () {
    test('exposes exactly the four read tools', () {
      expect(ReadOnlyToolRegistry.toolNames,
          {'read_file', 'grep', 'list_dir', 'glob'});
      expect(reg.tools.keys.toSet(), ReadOnlyToolRegistry.toolNames);
      expect(reg.tools.length, 4);
    });

    test('tool map keys match each tool object name', () {
      reg.tools.forEach((key, tool) => expect(tool.name, key));
    });

    test('contains ZERO mutating / exec / network tools', () {
      for (final name in reg.tools.keys) {
        expect(ReadOnlyToolRegistry.isForbiddenTool(name), isFalse,
            reason: '$name must not be a mutating tool');
      }
      // Spot-check the obvious mutators are absent and flagged forbidden.
      for (final forbidden in const [
        'write_file',
        'edit_file',
        'delete_file',
        'run_command',
        'exec',
        'apply_patch',
        'str_replace',
      ]) {
        expect(reg.tools.containsKey(forbidden), isFalse);
        expect(ReadOnlyToolRegistry.isForbiddenTool(forbidden), isTrue);
      }
    });
  });

  group('path confinement — escapes are rejected', () {
    test('parent traversal (..) is rejected', () {
      expect(() => reg.readFile('../outside/secret.txt'),
          throwsA(isA<PathEscape>()));
      expect(() => reg.readFile('sub/../../outside/secret.txt'),
          throwsA(isA<PathEscape>()));
      expect(() => reg.listDir('..'), throwsA(isA<PathEscape>()));
    });

    test('absolute paths are rejected', () {
      expect(() => reg.readFile(p.join(outside.path, 'secret.txt')),
          throwsA(isA<PathEscape>()));
      expect(() => reg.listDir('/etc'), throwsA(isA<PathEscape>()));
    });

    test('a symlink pointing out of the root is rejected', () {
      // Skip on platforms where we cannot create symlinks (rare in CI/dev).
      try {
        Link(p.join(root.path, 'escape')).createSync(outside.path);
      } on FileSystemException {
        return; // environment can't symlink — nothing to assert
      }
      expect(() => reg.listDir('escape'), throwsA(isA<PathEscape>()));
      expect(() => reg.readFile('escape/secret.txt'),
          throwsA(isA<PathEscape>()));
    });

    test('in-root relative paths are allowed', () {
      expect(reg.readFile('a.txt'), contains('hello'));
      expect(reg.readFile('sub/../a.txt'), contains('hello')); // normalizes in
    });
  });

  group('tool results over the fixture tree', () {
    test('list_dir returns sorted entry names', () {
      expect(reg.listDir('.'), ['a.txt', 'sub']);
      expect(reg.listDir('sub'), ['b.dart']);
    });

    test('read_file returns content and honors a line range', () {
      expect(reg.readFile('a.txt'), 'hello\nworld\nTODO find me\n');
      expect(reg.readFile('a.txt', startLine: 2, endLine: 2), 'world');
      expect(reg.readFile('a.txt', startLine: 1, endLine: 2), 'hello\nworld');
    });

    test('grep finds matches across the tree with line numbers', () {
      final hits = reg.grep('TODO find me');
      expect(hits.map((m) => m.file).toSet(), {'a.txt', 'sub/b.dart'});
      final aHit = hits.firstWhere((m) => m.file == 'a.txt');
      expect(aHit.line, 3);
      expect(aHit.text, 'TODO find me');
    });

    test('grep restricts files by glob', () {
      final hits = reg.grep('TODO', glob: '*.txt');
      expect(hits.map((m) => m.file).toSet(), {'a.txt'});
    });

    test('glob finds files by relative-path pattern', () {
      expect(reg.glob('*.txt'), ['a.txt']);
      expect(reg.glob('**.dart'), ['sub/b.dart']);
      expect(reg.glob('sub/*'), ['sub/b.dart']);
    });
  });

  group('uniform invoke() dispatch (agent-facing surface)', () {
    test('read_file via invoke', () {
      final out = reg.tools['read_file']!.invoke({'path': 'a.txt'});
      expect(out, contains('hello'));
    });

    test('grep via invoke returns JSON-able maps', () {
      final out = reg.tools['grep']!.invoke({'pattern': 'world'})
          as List<Object?>;
      expect(out, isNotEmpty);
      expect((out.first as Map)['file'], 'a.txt');
    });

    test('list_dir via invoke defaults to root', () {
      final out = reg.tools['list_dir']!.invoke({});
      expect(out, ['a.txt', 'sub']);
    });

    test('invoke surfaces a PathEscape for an escaping path', () {
      expect(() => reg.tools['read_file']!.invoke({'path': '../x'}),
          throwsA(isA<PathEscape>()));
    });
  });
}
