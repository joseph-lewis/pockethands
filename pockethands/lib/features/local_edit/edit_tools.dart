// Hybrid Local-EDIT PRD §4.4/§4.5 — the WRITE-capable, path-confined tool
// registry for the local EDIT lane (the structural heart of DoD #2: "a local
// EDIT chat can read AND write within that one repo").
//
// This is the deliberate OPPOSITE of Offline Ask's read-only registry
// (read_only_tools.dart), which stays UNTOUCHED and physically write-incapable
// (its guarantee is a selling point). Edit mode is a SEPARATE registry used
// only inside an explicit Edit-mode session bound to exactly one downloaded
// repo root (T-H1's working copy).
//
// SAFETY MODEL (PRD §4.4 — "review + reversibility, not impossibility"): every
// mutating tool call (`write_file`/`edit_file`/`delete_file`/`move_file`) is
// STAGED into an in-memory overlay over the on-disk working copy. NOTHING is
// written to disk here — the model never silently rewrites files. The staged
// changes are surfaced via [stagedChanges] for the per-hunk diff-review + undo
// UI (T-H3 / DoD #3), which is the layer that actually applies accepted hunks
// to disk and commits (T-H4 / DoD #4).
//
// Because the overlay sits OVER the working copy, the read tools
// (`read_file`/`grep`/`list_dir`/`glob`) reflect the agent's own pending edits
// — it reads a consistent virtual working copy (staged content wins; staged
// deletions disappear), which is what a real coding agent needs to iterate.
//
// CONFINEMENT (PRD §4.5/§6.3, non-negotiable): every read AND write path is
// hard-confined to the one bound repo root — absolute paths, `..` traversal,
// and symlinks resolving outside the root are rejected with [PathEscape]
// (reused from the read registry; not rebuilt). Pure Dart + `dart:io`.

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../local_models/read_only_tools.dart' show PathEscape;

/// What kind of staged mutation a [StagedChange] represents.
enum StagedChangeKind {
  /// A file that does not exist on disk and is staged to be created.
  create,

  /// An existing file whose content is staged to change.
  modify,

  /// An existing file staged to be removed.
  delete,
}

/// One reviewable staged mutation against the working copy — the unit the
/// diff-review UI (T-H3) renders and accepts/rejects. [before]/[after] hold the
/// full text on each side (one is `null` for create/delete) so a per-hunk diff
/// can be computed downstream. Never applied to disk by this registry.
class StagedChange {
  const StagedChange({
    required this.kind,
    required this.path,
    this.before,
    this.after,
  });

  final StagedChangeKind kind;

  /// Root-relative POSIX path (e.g. `lib/main.dart`).
  final String path;

  /// Disk content before the change (`null` for a [StagedChangeKind.create]).
  final String? before;

  /// Staged content after the change (`null` for a [StagedChangeKind.delete]).
  final String? after;

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        'path': path,
        'before': before,
        'after': after,
      };

  @override
  String toString() => '${kind.name} $path';
}

/// A tool exposed to the local EDIT agent. Mirrors `ReadOnlyTool` so the agent
/// dispatches every tool through the SAME map — keeping "exactly these tools
/// exist" structural. [mutating] flags the write tools for transcript/UI.
class EditTool {
  const EditTool(this.name, this.description, this.invoke,
      {this.mutating = false});
  final String name;
  final String description;
  final bool mutating;

  /// Invoke with a JSON-able [args] map; returns a JSON-able result.
  final Object? Function(Map<String, dynamic> args) invoke;
}

/// The write-capable registry bound to ONE downloaded repo's working-copy
/// [rootPath] (T-H1). Construct it per Edit-mode session; the agent gets
/// [tools] and may call nothing else. Mutations stage into an in-memory overlay
/// — [stagedChanges] exposes them for review; disk is never touched here.
class EditToolRegistry {
  EditToolRegistry(this.rootPath);

  /// The downloaded-for-edit working-copy root (`offline-repos/<acct>/<repo>`).
  final String rootPath;

  /// The four READ tools (overlay-aware) plus the four WRITE tools that this
  /// registry exposes. Tests assert this set is exactly these eight and that it
  /// is a strict superset of the Ask read tools while the Ask registry itself
  /// stays write-incapable (the two registries are independent).
  static const Set<String> readToolNames = {
    'read_file',
    'grep',
    'list_dir',
    'glob',
  };

  /// The mutating tools — present ONLY in this Edit registry, never in the Ask
  /// read-only registry.
  static const Set<String> writeToolNames = {
    'write_file',
    'edit_file',
    'delete_file',
    'move_file',
  };

  /// Every tool name this registry exposes (read + write).
  static const Set<String> toolNames = {
    'read_file',
    'grep',
    'list_dir',
    'glob',
    'write_file',
    'edit_file',
    'delete_file',
    'move_file',
  };

  /// Staged content overlay over the working copy, keyed by root-relative POSIX
  /// path. A value of `null` marks a staged DELETION; a non-null value is the
  /// staged file content (create or modify). Absent keys read from disk.
  final Map<String, String?> _overlay = {};

  /// The canonical (symlink-resolved, normalized) absolute root — computed once
  /// so confinement is cheap and a symlinked temp root doesn't false-trip.
  late final String _canonicalRoot =
      p.normalize(Directory(rootPath).resolveSymbolicLinksSync());

  /// The agent-facing tool map. Keys are EXACTLY [toolNames]. Read tools are
  /// overlay-aware (they see staged edits); write tools STAGE into the overlay
  /// and never touch disk.
  late final Map<String, EditTool> tools = {
    'read_file': EditTool(
      'read_file',
      'Read a UTF-8 text file under the repo root (reflects your staged '
          'edits). Optional 1-based startLine/endLine to read a range.',
      (args) => readFile(
        args['path'] as String,
        startLine: args['startLine'] as int?,
        endLine: args['endLine'] as int?,
      ),
    ),
    'grep': EditTool(
      'grep',
      'Search file contents under the repo root for a regular expression; '
          'optional glob to restrict which files are searched.',
      (args) => grep(
        args['pattern'] as String,
        glob: args['glob'] as String?,
      ).map((m) => m.toJson()).toList(),
    ),
    'list_dir': EditTool(
      'list_dir',
      'List the entry names directly under a directory (relative to root).',
      (args) => listDir((args['path'] as String?) ?? '.'),
    ),
    'glob': EditTool(
      'glob',
      'Find files under the repo root whose relative path matches a glob '
          '(* within a segment, ** across segments, ? one char).',
      (args) => glob(args['pattern'] as String),
    ),
    'write_file': EditTool(
      'write_file',
      'Stage a create-or-overwrite of a file under the repo root with the '
          'given full content. Staged for review — not written to disk yet.',
      (args) {
        writeFile(args['path'] as String, args['content'] as String? ?? '');
        return _ack(args['path'] as String);
      },
      mutating: true,
    ),
    'edit_file': EditTool(
      'edit_file',
      'Stage a replacement of oldString with newString in an existing file. '
          'Set replaceAll=true to replace every occurrence (default: the '
          'single unique occurrence). Staged for review — not applied yet.',
      (args) {
        editFile(
          args['path'] as String,
          oldString: args['oldString'] as String? ?? '',
          newString: args['newString'] as String? ?? '',
          replaceAll: args['replaceAll'] as bool? ?? false,
        );
        return _ack(args['path'] as String);
      },
      mutating: true,
    ),
    'delete_file': EditTool(
      'delete_file',
      'Stage the deletion of an existing file under the repo root. Staged for '
          'review — not removed from disk yet.',
      (args) {
        deleteFile(args['path'] as String);
        return _ack(args['path'] as String);
      },
      mutating: true,
    ),
    'move_file': EditTool(
      'move_file',
      'Stage a move/rename of an existing file from one path to another under '
          'the repo root. Staged for review — not applied yet.',
      (args) {
        moveFile(args['from'] as String, args['to'] as String);
        return _ack('${args['from']} -> ${args['to']}');
      },
      mutating: true,
    ),
  };

  Map<String, Object?> _ack(String path) =>
      {'staged': true, 'path': path, 'pendingChanges': stagedChanges.length};

  // ---- path confinement (mirrors read_only_tools, extended to writes) ----

  /// Confine [relPath] to an absolute path under the root, or throw
  /// [PathEscape]. Rejects absolute paths, `..` traversal, and (for existing
  /// targets) symlinks resolving outside the root. A not-yet-existing target
  /// (a staged create) passes the lexical check — there is no symlink to chase.
  String _confineAbs(String relPath) {
    if (p.isAbsolute(relPath)) {
      throw PathEscape('absolute paths are not allowed: $relPath');
    }
    final candidate = p.normalize(p.join(_canonicalRoot, relPath));
    if (candidate != _canonicalRoot && !p.isWithin(_canonicalRoot, candidate)) {
      throw PathEscape('path escapes the repo root: $relPath');
    }
    // Resolve the deepest EXISTING ancestor of the candidate through symlinks
    // and require it to stay within the root. Checking only the leaf is NOT
    // enough: a not-yet-existing target (a staged create) sitting under an
    // in-root directory SYMLINK that points outside (e.g. `outlink/new.dart`)
    // would otherwise pass the lexical check and escape when the staged change
    // is later written to disk. The canonical root is always an existing
    // ancestor of any lexically-confined candidate, so this loop terminates.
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
      resolved = p.normalize(File(probe).resolveSymbolicLinksSync());
    } on FileSystemException {
      throw PathEscape('path cannot be safely resolved: $relPath');
    }
    if (resolved != _canonicalRoot && !p.isWithin(_canonicalRoot, resolved)) {
      throw PathEscape(
          'path resolves through a symlink outside the repo root: $relPath');
    }
    return candidate;
  }

  /// Confine [relPath] and return it as a normalized root-relative POSIX key
  /// (the overlay/diff key). Throws [PathEscape] on any escape.
  String _confineKey(String relPath) {
    final abs = _confineAbs(relPath);
    if (abs == _canonicalRoot) {
      throw PathEscape('the repo root itself is not a file: $relPath');
    }
    return p.relative(abs, from: _canonicalRoot).replaceAll(r'\', '/');
  }

  // ---- the virtual working copy (overlay over disk) --------------------

  /// Effective content of [key] (overlay wins), or `null` if it neither exists
  /// on disk nor is staged (or is staged-deleted).
  String? _effectiveContent(String key) {
    if (_overlay.containsKey(key)) return _overlay[key];
    final file = File(p.join(_canonicalRoot, p.joinAll(key.split('/'))));
    if (!file.existsSync()) return null;
    try {
      return file.readAsStringSync();
    } on FileSystemException {
      return null; // unreadable/binary — treated as absent for text tools
    }
  }

  /// The set of effective file keys = (disk files − staged deletions) ∪ staged
  /// creates/modifications, as sorted root-relative POSIX paths.
  List<String> _effectiveFiles() {
    final set = <String>{};
    final root = Directory(_canonicalRoot);
    if (root.existsSync()) {
      for (final e in root.listSync(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        set.add(p.relative(e.path, from: _canonicalRoot).replaceAll(r'\', '/'));
      }
    }
    _overlay.forEach((key, value) {
      if (value == null) {
        set.remove(key);
      } else {
        set.add(key);
      }
    });
    final list = set.toList()..sort();
    return list;
  }

  // ---- read tools (overlay-aware) --------------------------------------

  /// Read a UTF-8 text file (reflecting staged edits). Optional 1-based
  /// inclusive [startLine]/[endLine] select a line range.
  String readFile(String relPath, {int? startLine, int? endLine}) {
    final key = _confineKey(relPath);
    final content = _effectiveContent(key);
    if (content == null) {
      throw PathEscape('not a file under the repo root: $relPath');
    }
    if (startLine == null && endLine == null) return content;
    final lines = const LineSplitter().convert(content);
    if (lines.isEmpty) return '';
    final from = (startLine ?? 1).clamp(1, lines.length);
    final to = (endLine ?? lines.length).clamp(from, lines.length);
    return lines.sublist(from - 1, to).join('\n');
  }

  /// List the entry names directly under [relPath] (default: the root), derived
  /// from the effective (staged) file set. Sorted, de-duplicated.
  List<String> listDir([String relPath = '.']) {
    final prefix = (relPath == '.' || relPath.isEmpty)
        ? ''
        : '${_confineKey(relPath)}/';
    final names = <String>{};
    for (final key in _effectiveFiles()) {
      if (!key.startsWith(prefix)) continue;
      final rest = key.substring(prefix.length);
      if (rest.isEmpty) continue;
      final slash = rest.indexOf('/');
      names.add(slash == -1 ? rest : rest.substring(0, slash));
    }
    final list = names.toList()..sort();
    return list;
  }

  /// Search effective file contents for [pattern] (a regular expression);
  /// optional [glob] restricts which files are searched.
  List<GrepMatch> grep(String pattern, {String? glob}) {
    final re = RegExp(pattern);
    final globRe = glob == null ? null : _globToRegExp(glob);
    final matches = <GrepMatch>[];
    for (final key in _effectiveFiles()) {
      if (globRe != null && !globRe.hasMatch(key)) continue;
      final content = _effectiveContent(key);
      if (content == null) continue;
      final lines = const LineSplitter().convert(content);
      for (var i = 0; i < lines.length; i++) {
        if (re.hasMatch(lines[i])) matches.add(GrepMatch(key, i + 1, lines[i]));
      }
    }
    return matches;
  }

  /// Find effective files whose root-relative path matches [pattern].
  List<String> glob(String pattern) {
    final re = _globToRegExp(pattern);
    return _effectiveFiles().where(re.hasMatch).toList();
  }

  // ---- write tools (stage into overlay; never touch disk) --------------

  /// Stage a create-or-overwrite of [relPath] with [content].
  void writeFile(String relPath, String content) {
    _overlay[_confineKey(relPath)] = content;
  }

  /// Stage a string replacement in an existing file. Throws if the file is
  /// absent, if [oldString] is empty, if it is not found, or (when
  /// [replaceAll] is false) if it occurs more than once (ambiguous edit).
  void editFile(
    String relPath, {
    required String oldString,
    required String newString,
    bool replaceAll = false,
  }) {
    final key = _confineKey(relPath);
    final current = _effectiveContent(key);
    if (current == null) {
      throw PathEscape('not a file under the repo root: $relPath');
    }
    if (oldString.isEmpty) {
      throw ArgumentError('edit_file requires a non-empty oldString');
    }
    if (!current.contains(oldString)) {
      throw ArgumentError('oldString not found in $relPath');
    }
    final String updated;
    if (replaceAll) {
      updated = current.replaceAll(oldString, newString);
    } else {
      final first = current.indexOf(oldString);
      final second = current.indexOf(oldString, first + oldString.length);
      if (second != -1) {
        throw ArgumentError(
            'oldString is not unique in $relPath (use replaceAll)');
      }
      updated = current.replaceFirst(oldString, newString);
    }
    _overlay[key] = updated;
  }

  /// Stage the deletion of an existing file. Throws if it doesn't exist.
  void deleteFile(String relPath) {
    final key = _confineKey(relPath);
    if (_effectiveContent(key) == null) {
      throw PathEscape('not a file under the repo root: $relPath');
    }
    _overlay[key] = null;
  }

  /// Stage a move/rename. Throws if [from] doesn't exist or [to] already does.
  void moveFile(String fromPath, String toPath) {
    final fromKey = _confineKey(fromPath);
    final toKey = _confineKey(toPath);
    final content = _effectiveContent(fromKey);
    if (content == null) {
      throw PathEscape('not a file under the repo root: $fromPath');
    }
    if (_effectiveContent(toKey) != null) {
      throw ArgumentError('move destination already exists: $toPath');
    }
    _overlay[fromKey] = null;
    _overlay[toKey] = content;
  }

  // ---- review surface ---------------------------------------------------

  /// The current set of staged mutations vs. the on-disk working copy, in
  /// stable path order. A staged write equal to the disk content (a no-op) is
  /// omitted. This is the input to the per-hunk review/undo UI (T-H3); applying
  /// it to disk + committing is T-H4 — NOT this registry's job.
  List<StagedChange> get stagedChanges {
    final changes = <StagedChange>[];
    final keys = _overlay.keys.toList()..sort();
    for (final key in keys) {
      final staged = _overlay[key];
      final disk = _diskContent(key);
      if (staged == null) {
        // Staged deletion — only a change if something is on disk to remove.
        if (disk != null) {
          changes.add(StagedChange(
              kind: StagedChangeKind.delete, path: key, before: disk));
        }
      } else if (disk == null) {
        changes.add(StagedChange(
            kind: StagedChangeKind.create, path: key, after: staged));
      } else if (disk != staged) {
        changes.add(StagedChange(
            kind: StagedChangeKind.modify,
            path: key,
            before: disk,
            after: staged));
      }
    }
    return changes;
  }

  /// True when at least one staged change is pending review.
  bool get hasStagedChanges => stagedChanges.isNotEmpty;

  /// Discard all staged changes (e.g. a one-tap undo before any apply).
  void clearStaged() => _overlay.clear();

  /// On-disk content of [key] (ignores the overlay), or `null` if absent.
  String? _diskContent(String key) {
    final file = File(p.join(_canonicalRoot, p.joinAll(key.split('/'))));
    if (!file.existsSync()) return null;
    try {
      return file.readAsStringSync();
    } on FileSystemException {
      return null;
    }
  }

  // ---- helpers ---------------------------------------------------------

  /// Convert a simple glob to an anchored [RegExp] over POSIX relative paths.
  /// `**` any (incl. `/`), `*` any except `/`, `?` one char except `/`.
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

/// A single grep hit (root-relative POSIX [file], 1-based [line], [text]).
/// Local to the edit registry so it stays independent of the Ask registry.
class GrepMatch {
  const GrepMatch(this.file, this.line, this.text);
  final String file;
  final int line;
  final String text;

  Map<String, Object> toJson() => {'file': file, 'line': line, 'text': text};

  @override
  String toString() => '$file:$line: $text';
}
