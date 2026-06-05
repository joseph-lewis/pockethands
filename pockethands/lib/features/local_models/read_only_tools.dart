// Offline-Ask PRD §4.5 / T-L3 — the read-only tool surface + path-confined
// executor. THIS IS THE HEADLINE SAFETY GUARANTEE of the local lane.
//
// The on-device ASK agent (T-L4/T-L5c) is handed exactly this registry and
// nothing else. By CONSTRUCTION it contains only four read tools —
// `read_file`, `grep`, `list_dir`, `glob` — and there is NO `write_file`,
// `edit_file`, `delete`, `run_command`, or any network tool anywhere in the
// local lane. "The model edits/breaks my files" is therefore impossible, not
// merely disallowed by a prompt (PRD §2 hard constraints, §4.5, N1/N6).
//
// Every path that enters a tool is hard-confined to [rootPath]: absolute
// paths, `..` traversal, and symlinks that resolve outside the root are all
// rejected with [PathEscape]. The confinement canonicalizes the root once
// (so a symlinked temp root — e.g. macOS `/var` → `/private/var` — does not
// produce false escapes) and re-resolves any existing target through
// symlinks before allowing access.
//
// Pure Dart + `dart:io`; no native engine, no networking. Unit-tested as a
// red-on-regression safety gate (PRD §8).

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Thrown when a tool path escapes (or tries to escape) the project root.
/// Catching this is how the agent surfaces "that path is not allowed".
class PathEscape implements Exception {
  const PathEscape(this.message);
  final String message;
  @override
  String toString() => 'PathEscape: $message';
}

/// A single line returned by [ReadOnlyToolRegistry.grep].
class GrepMatch {
  const GrepMatch(this.file, this.line, this.text);

  /// Path relative to the project root (POSIX-style, e.g. `sub/b.dart`).
  final String file;

  /// 1-based line number within [file].
  final int line;

  /// The matching line's text (trailing newline stripped).
  final String text;

  Map<String, Object> toJson() => {'file': file, 'line': line, 'text': text};

  @override
  String toString() => '$file:$line: $text';
}

/// A read-only tool exposed to the local ASK agent. Holds its name +
/// description + a uniform [invoke] so the agent dispatches every tool
/// through the SAME map — making "only these tools exist" structural.
class ReadOnlyTool {
  const ReadOnlyTool(this.name, this.description, this.invoke);
  final String name;
  final String description;

  /// Invoke the tool with a JSON-able [args] map; returns a JSON-able result.
  final Object? Function(Map<String, dynamic> args) invoke;
}

/// The read-only registry bound to one project's offline file [rootPath]
/// (PRD §4.5/§4.6). Construct it per local session; the agent gets [tools]
/// and may call NOTHING else.
class ReadOnlyToolRegistry {
  ReadOnlyToolRegistry(this.rootPath);

  /// The offline file root for this project/account (`…/offline/<acct>/<repo>`).
  final String rootPath;

  /// The ONLY tool names that exist in the local lane. There is, by
  /// construction, no mutating or network tool. Tests assert this set is
  /// exactly these four and contains none of [_forbiddenToolNames].
  static const Set<String> toolNames = {
    'read_file',
    'grep',
    'list_dir',
    'glob',
  };

  /// Mutating/exec/network tool names that MUST NEVER appear in the local
  /// registry. Listed here so the safety test is explicit about what is
  /// being excluded (red-on-regression if any ever sneaks in).
  static const Set<String> _forbiddenToolNames = {
    'write_file',
    'edit_file',
    'delete_file',
    'delete',
    'remove',
    'move',
    'rename',
    'mkdir',
    'create_file',
    'run_command',
    'run',
    'exec',
    'shell',
    'bash',
    'http',
    'fetch',
    'network',
    'apply_patch',
    'str_replace',
  };

  /// True iff [name] is one of the forbidden mutating/exec/network tools.
  static bool isForbiddenTool(String name) =>
      _forbiddenToolNames.contains(name);

  /// The canonical (symlink-resolved, normalized) absolute project root.
  /// Computed once so confinement is cheap and symlinked roots don't false-trip.
  late final String _canonicalRoot =
      p.normalize(Directory(rootPath).resolveSymbolicLinksSync());

  /// The agent-facing tool map. Its keys are EXACTLY [toolNames]; there is no
  /// path to any other capability. This is the structural safety boundary.
  late final Map<String, ReadOnlyTool> tools = {
    'read_file': ReadOnlyTool(
      'read_file',
      'Read a UTF-8 text file under the project root. Optional 1-based '
          'startLine/endLine to read a range.',
      (args) => readFile(
        args['path'] as String,
        startLine: args['startLine'] as int?,
        endLine: args['endLine'] as int?,
      ),
    ),
    'grep': ReadOnlyTool(
      'grep',
      'Search file contents under the project root for a regular expression; '
          'optional glob to restrict which files are searched.',
      (args) => grep(
        args['pattern'] as String,
        glob: args['glob'] as String?,
      ).map((m) => m.toJson()).toList(),
    ),
    'list_dir': ReadOnlyTool(
      'list_dir',
      'List the entry names directly under a directory (relative to root).',
      (args) => listDir((args['path'] as String?) ?? '.'),
    ),
    'glob': ReadOnlyTool(
      'glob',
      'Find files under the project root whose relative path matches a glob '
          '(* matches within a path segment, ** across segments, ? one char).',
      (args) => glob(args['pattern'] as String),
    ),
  };

  // ---- path confinement ------------------------------------------------

  /// Resolve [relPath] (interpreted relative to the root) to a confined
  /// absolute path, or throw [PathEscape]. Rejects absolute paths, `..`
  /// traversal out of the root, and symlinks resolving outside the root.
  String _confine(String relPath) {
    if (p.isAbsolute(relPath)) {
      throw PathEscape('absolute paths are not allowed: $relPath');
    }
    final candidate = p.normalize(p.join(_canonicalRoot, relPath));
    if (candidate != _canonicalRoot && !p.isWithin(_canonicalRoot, candidate)) {
      throw PathEscape('path escapes the project root: $relPath');
    }
    // Re-resolve the deepest EXISTING ancestor through symlinks and re-check.
    // Checking only the leaf is not enough: a target under an in-root directory
    // SYMLINK that points OUT of the root (e.g. `outlink/secret.txt`) where the
    // leaf does not yet exist would otherwise pass the lexical check. The
    // canonical root is always an existing ancestor of a lexically-confined
    // candidate, so this loop terminates.
    var probe = candidate;
    while (FileSystemEntity.typeSync(probe, followLinks: false) ==
        FileSystemEntityType.notFound) {
      final parent = p.dirname(probe);
      if (parent == probe) {
        probe = _canonicalRoot; // defensive: reached the filesystem root
        break;
      }
      probe = parent;
    }
    String resolved;
    try {
      // Broken symlink (or unresolvable) — refuse rather than guess.
      resolved = p.normalize(File(probe).resolveSymbolicLinksSync());
    } on FileSystemException {
      throw PathEscape('path cannot be safely resolved: $relPath');
    }
    if (resolved != _canonicalRoot && !p.isWithin(_canonicalRoot, resolved)) {
      throw PathEscape(
          'path resolves through a symlink outside the project root: '
          '$relPath');
    }
    return candidate;
  }

  // ---- the four read-only tools ----------------------------------------

  /// List the entry names directly under [relPath] (default: the root).
  /// Returns plain names (not full paths), sorted for determinism.
  List<String> listDir([String relPath = '.']) {
    final dir = Directory(_confine(relPath));
    if (!dir.existsSync()) {
      throw PathEscape('not a directory under the project root: $relPath');
    }
    final names = dir
        .listSync(followLinks: false)
        .map((e) => p.basename(e.path))
        .toList()
      ..sort();
    return names;
  }

  /// Read a UTF-8 text file under the root. Optional 1-based inclusive
  /// [startLine]/[endLine] select a line range.
  String readFile(String relPath, {int? startLine, int? endLine}) {
    final file = File(_confine(relPath));
    if (!file.existsSync()) {
      throw PathEscape('not a file under the project root: $relPath');
    }
    final content = file.readAsStringSync();
    if (startLine == null && endLine == null) return content;
    final lines = const LineSplitter().convert(content);
    final from = (startLine ?? 1).clamp(1, lines.isEmpty ? 1 : lines.length);
    final to = (endLine ?? lines.length).clamp(from, lines.length);
    if (lines.isEmpty) return '';
    return lines.sublist(from - 1, to).join('\n');
  }

  /// Search file contents under the root for [pattern] (a regular
  /// expression). [glob] optionally restricts which files are searched.
  List<GrepMatch> grep(String pattern, {String? glob}) {
    final re = RegExp(pattern);
    final globRe = glob == null ? null : _globToRegExp(glob);
    final matches = <GrepMatch>[];
    for (final rel in _walkFiles()) {
      if (globRe != null && !globRe.hasMatch(rel)) continue;
      final String content;
      try {
        content = File(p.join(_canonicalRoot, rel)).readAsStringSync();
      } on FileSystemException {
        continue; // unreadable/binary — skip
      }
      final lines = const LineSplitter().convert(content);
      for (var i = 0; i < lines.length; i++) {
        if (re.hasMatch(lines[i])) {
          matches.add(GrepMatch(rel, i + 1, lines[i]));
        }
      }
    }
    return matches;
  }

  /// Find files under the root whose root-relative path matches [pattern].
  List<String> glob(String pattern) {
    final re = _globToRegExp(pattern);
    return _walkFiles().where(re.hasMatch).toList()..sort();
  }

  // ---- helpers ---------------------------------------------------------

  /// All regular files under the root, as POSIX root-relative paths, never
  /// following symlinks out of the tree.
  Iterable<String> _walkFiles() sync* {
    final root = Directory(_canonicalRoot);
    if (!root.existsSync()) return;
    for (final e in root.listSync(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      yield p.relative(e.path, from: _canonicalRoot).replaceAll(r'\', '/');
    }
  }

  /// Convert a simple glob to an anchored [RegExp] over POSIX-style relative
  /// paths. Supports `**` (any, incl. `/`), `*` (any except `/`), `?` (one
  /// char except `/`); all other chars are matched literally.
  static RegExp _globToRegExp(String glob) {
    final sb = StringBuffer('^');
    for (var i = 0; i < glob.length; i++) {
      final c = glob[i];
      if (c == '*') {
        if (i + 1 < glob.length && glob[i + 1] == '*') {
          sb.write('.*');
          i++;
        } else {
          sb.write('[^/]*');
        }
      } else if (c == '?') {
        sb.write('[^/]');
      } else {
        sb.write(RegExp.escape(c));
      }
    }
    sb.write(r'$');
    return RegExp(sb.toString());
  }
}
