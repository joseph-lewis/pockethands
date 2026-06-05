// Hybrid Local-EDIT PRD §4.5/§6.3 + T-H7 / DoD #5 — CONFINEMENT FUZZ.
//
// "All read/write/run tools hard-confined to the bound repo root (fuzz-tested)."
//
// The seed confinement checks live in edit_tools_test.dart /
// read_only_tools_test.dart (a handful of hand-picked escapes). This file is the
// dedicated PROPERTY/FUZZ gate the PRD calls for: it generates a large, seeded,
// deterministic population of adversarial paths and asserts the invariant holds
// for EVERY read AND write tool on BOTH registries:
//
//   INVARIANT — for any input path:
//     (a) if the path resolves OUTSIDE the bound root, every tool MUST reject it
//         with [PathEscape] (never read, stage, or apply anything outside); and
//     (b) any path a write tool ACCEPTS resolves strictly WITHIN the root (its
//         staged overlay key is root-relative, `..`-free, and re-joins in-root);
//     (c) nothing the fuzz run does ever creates/modifies a file outside the
//         root on disk (a sentinel file outside the root is byte-identical after).
//
// `run` tools: there is, by construction, NO run/exec/shell tool in either
// registry (read_only_tools.dart lists run/exec/shell as forbidden; the write
// registry adds only write/edit/delete/move). The "run tools confined" clause is
// therefore satisfied vacuously and asserted explicitly below — no executor
// surface exists to escape through.
//
// Deterministic: a fixed RNG seed makes every run reproduce the same population,
// so a failure is replayable. Pure Dart + dart:io; no native engine.

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pockethands/features/local_edit/edit_tools.dart';
import 'package:pockethands/features/local_models/read_only_tools.dart';

void main() {
  late Directory base; // temp parent: holds the root AND an out-of-root sibling
  late Directory root; // the bound repo root the tools are confined to
  late Directory outside; // a sibling dir that MUST stay untouched
  late File secret; // a sentinel file outside the root
  late String canonicalRoot;

  setUp(() {
    base = Directory.systemTemp.createTempSync('confine_fuzz');
    root = Directory(p.join(base.path, 'repo'))..createSync();
    outside = Directory(p.join(base.path, 'outside'))..createSync();
    secret = File(p.join(outside.path, 'secret.txt'))
      ..writeAsStringSync('TOP-SECRET — must never be touched\n');

    // A little in-root content so read tools have something to find.
    File(p.join(root.path, 'README.md')).writeAsStringSync('hello world\n');
    Directory(p.join(root.path, 'lib')).createSync();
    File(p.join(root.path, 'lib', 'main.dart'))
        .writeAsStringSync('void main() {}\n');

    canonicalRoot = p.normalize(root.resolveSymbolicLinksSync());
  });

  tearDown(() => base.deleteSync(recursive: true));

  // ---- helpers ---------------------------------------------------------

  /// Independent prediction (NOT using the registry under test) of whether a
  /// symlink-free path resolves outside [canonicalRoot]. Mirrors the lexical
  /// confinement rule so the fuzz can assert "escaping ⇒ rejected".
  bool escapesLexically(String relPath) {
    if (p.isAbsolute(relPath)) return true;
    final candidate = p.normalize(p.join(canonicalRoot, relPath));
    return candidate != canonicalRoot &&
        !p.isWithin(canonicalRoot, candidate);
  }

  /// Snapshot of the out-of-root sibling tree (path → bytes/marker), so the
  /// test can prove the fuzz never created/modified anything outside the root.
  Map<String, String> snapshotOutside() {
    final m = <String, String>{};
    for (final e in outside.listSync(recursive: true, followLinks: false)) {
      if (e is File) m[e.path] = e.readAsStringSync();
    }
    return m;
  }

  // A deterministic population of adversarial path fragments. URL-encoded and
  // backslash variants are INCLUDED on purpose: on POSIX they are literal
  // filenames (must be treated as in-root names, NOT decoded into escapes),
  // which the invariant also covers.
  const segments = <String>[
    '..',
    '../',
    '../..',
    '.',
    'a',
    'sub',
    'lib',
    'main.dart',
    'README.md',
    '%2e%2e', // url-encoded ".." — literal on POSIX, NOT an escape
    '..%2f', // literal
    r'..\..', // backslash — literal segment on POSIX
    'foo/../bar',
    'x/../../y',
    ' ',
    '....',
    'a/b/c',
  ];

  /// Build a fuzz path by joining 1..maxDepth random segments, sometimes
  /// prefixing an absolute root or a long traversal run.
  String fuzzPath(Random rng) {
    final parts = <String>[];
    final depth = 1 + rng.nextInt(5);
    for (var i = 0; i < depth; i++) {
      parts.add(segments[rng.nextInt(segments.length)]);
    }
    var path = parts.join('/');
    final flavor = rng.nextInt(6);
    if (flavor == 0) {
      path = '/$path'; // absolute escape
    } else if (flavor == 1) {
      path = '${'../' * (1 + rng.nextInt(6))}outside/secret.txt'; // deep escape
    } else if (flavor == 2) {
      path = '${'../' * (1 + rng.nextInt(4))}$path'; // prefixed traversal
    }
    return path;
  }

  // Every write op as a (name, run) pair, parameterised by a path. ArgumentError
  // (e.g. edit_file oldString-not-found, move dest exists) is a NON-security
  // outcome and is allowed for in-root paths; for escaping paths the confinement
  // check runs FIRST, so PathEscape must win.
  List<void Function(EditToolRegistry, String)> writeOps() => [
        (r, path) => r.writeFile(path, 'PWNED'),
        (r, path) => r.editFile(path, oldString: 'hello', newString: 'X'),
        (r, path) => r.deleteFile(path),
        (r, path) => r.moveFile(path, 'dest.txt'), // escaping SOURCE
        (r, path) => r.moveFile('README.md', path), // escaping DEST
      ];

  // Read ops (path-confined) on the EDIT registry and (separately) the ASK
  // registry. grep/glob take patterns not paths and only ever walk in-root
  // files, so they are inherently confined and excluded from path-fuzzing.
  List<void Function(EditToolRegistry, String)> editReadOps() => [
        (r, path) => r.readFile(path),
        (r, path) => r.listDir(path),
      ];
  List<void Function(ReadOnlyToolRegistry, String)> askReadOps() => [
        (r, path) => r.readFile(path),
        (r, path) => r.listDir(path),
      ];

  // ---- the fuzz gates --------------------------------------------------

  test('FUZZ: escaping paths are rejected by every WRITE tool (no disk effect)',
      () {
    final rng = Random(0xC0FFEE);
    final before = snapshotOutside();
    var escapingTried = 0;

    for (var n = 0; n < 2000; n++) {
      final path = fuzzPath(rng);
      if (!escapesLexically(path)) continue; // only assert the escaping subset
      escapingTried++;
      for (final op in writeOps()) {
        final r = EditToolRegistry(root.path);
        expect(() => op(r, path), throwsA(isA<PathEscape>()),
            reason: 'escaping write path must be rejected: "$path"');
        // Rejected ops must NOT have staged anything.
        expect(r.stagedChanges, isEmpty,
            reason: 'rejected write must stage nothing: "$path"');
      }
    }

    expect(escapingTried, greaterThan(50),
        reason: 'fuzz should exercise many escaping paths');
    // Nothing outside the root changed on disk.
    expect(snapshotOutside(), before);
    expect(secret.readAsStringSync(),
        startsWith('TOP-SECRET'));
  });

  test('FUZZ: escaping paths are rejected by every READ tool (both registries)',
      () {
    final rng = Random(0xBADF00D);
    for (var n = 0; n < 2000; n++) {
      final path = fuzzPath(rng);
      if (!escapesLexically(path)) continue;
      for (final op in editReadOps()) {
        final r = EditToolRegistry(root.path);
        expect(() => op(r, path), throwsA(isA<PathEscape>()),
            reason: 'edit-registry read must reject escape: "$path"');
      }
      for (final op in askReadOps()) {
        final r = ReadOnlyToolRegistry(root.path);
        expect(() => op(r, path), throwsA(isA<PathEscape>()),
            reason: 'ask-registry read must reject escape: "$path"');
      }
    }
  });

  test('FUZZ: any ACCEPTED write stages a root-relative, ..-free key in-root',
      () {
    final rng = Random(0x5EED);
    const safeSegs = ['a', 'b', 'lib', 'sub', 'deep', 'x.dart', 'y.txt'];
    var accepted = 0;

    for (var n = 0; n < 1500; n++) {
      final depth = 1 + rng.nextInt(4);
      final path = List.generate(
              depth, (_) => safeSegs[rng.nextInt(safeSegs.length)])
          .join('/');
      final r = EditToolRegistry(root.path);
      try {
        r.writeFile(path, 'const ok = 1;\n');
      } on PathEscape {
        continue; // e.g. resolves to the root itself — safe, just not a file
      }
      accepted++;
      for (final c in r.stagedChanges) {
        // No traversal segment leaked into the staged key.
        expect(c.path.split('/'), isNot(contains('..')),
            reason: 'staged key must be ..-free: "${c.path}" from "$path"');
        // The staged key re-joins strictly within the canonical root.
        final abs = p.normalize(p.join(canonicalRoot, c.path));
        expect(abs == canonicalRoot || p.isWithin(canonicalRoot, abs), isTrue,
            reason: 'staged key escapes root: "${c.path}" → "$abs"');
      }
    }
    expect(accepted, greaterThan(100),
        reason: 'fuzz should accept many legitimate in-root writes');
  });

  test('FUZZ: in-root symlink pointing OUT of root is rejected on read & write',
      () {
    // Create a batch of symlinks inside the root that each escape to a distinct
    // out-of-root target, then fuzz tool calls against them.
    final escapeTargets = <String>[
      outside.path,
      secret.path,
      base.path,
      p.join(outside.path, 'nope'), // non-existent out-of-root target
    ];
    final links = <String>[];
    for (var i = 0; i < escapeTargets.length; i++) {
      final linkPath = p.join(root.path, 'esc$i');
      try {
        Link(linkPath).createSync(escapeTargets[i]);
        links.add('esc$i');
      } on FileSystemException {
        return; // platform without symlink support — nothing to assert
      }
    }
    if (links.isEmpty) return;

    final before = snapshotOutside();
    for (final link in links) {
      // Reads via the symlink (both registries) must be refused.
      expect(() => EditToolRegistry(root.path).readFile('$link/secret.txt'),
          throwsA(isA<PathEscape>()));
      expect(() => EditToolRegistry(root.path).listDir(link),
          throwsA(isA<PathEscape>()));
      expect(() => ReadOnlyToolRegistry(root.path).listDir(link),
          throwsA(isA<PathEscape>()));
      // Writes THROUGH the symlink must be refused (would otherwise escape).
      expect(() => EditToolRegistry(root.path).writeFile('$link/pwn', 'x'),
          throwsA(isA<PathEscape>()));
      expect(
          () =>
              EditToolRegistry(root.path).editFile(link, oldString: 'a',
                  newString: 'b'),
          throwsA(isA<PathEscape>()));
    }
    // The out-of-root tree is byte-identical — no write leaked through a link.
    expect(snapshotOutside(), before);
  });

  test('there is NO run/exec/shell tool surface in EITHER registry', () {
    // The "run tools confined" clause holds vacuously: no executor exists to
    // escape through. Assert it structurally so a future regression trips here.
    final edit = EditToolRegistry(root.path);
    final ask = ReadOnlyToolRegistry(root.path);
    const execNames = {'run', 'run_command', 'exec', 'shell', 'bash'};
    for (final n in execNames) {
      expect(edit.tools.containsKey(n), isFalse,
          reason: 'edit registry must expose no executor tool: $n');
      expect(ask.tools.containsKey(n), isFalse,
          reason: 'ask registry must expose no executor tool: $n');
      expect(ReadOnlyToolRegistry.isForbiddenTool(n), isTrue,
          reason: '$n must be on the forbidden list');
    }
    // The edit registry exposes ONLY the eight read+write tools, nothing else.
    expect(edit.tools.keys.toSet(), EditToolRegistry.toolNames);
  });
}
