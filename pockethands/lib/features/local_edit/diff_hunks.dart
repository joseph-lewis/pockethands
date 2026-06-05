// Hybrid Local-EDIT PRD §4.4 — the line-level hunk diff engine behind the
// per-hunk accept/reject review surface (T-H3 / DoD #3).
//
// A [StagedChange] (edit_tools.dart) carries the full before/after text of one
// staged mutation. The review UI must let the user accept or reject INDIVIDUAL
// hunks of a modify — not just the whole file — and then materialise exactly the
// accepted subset back to disk. This file is the pure-Dart core that:
//
//   1. splits a (before, after) text pair into ordered [DiffHunk]s grouped from
//      a line-level LCS diff (equal runs are context; changed runs are hunks);
//   2. reconstructs the resulting file text when an arbitrary SUBSET of those
//      hunks is accepted ([FileDiff.applyAccepted]) — accepted hunks contribute
//      their `added` lines, rejected hunks keep their original `removed` lines.
//
// It is deliberately dependency-free (no Flutter, no dart:io) so the diff/merge
// math is exhaustively unit-testable in isolation from the controller (which
// owns checkpoint/undo + disk IO) and the widget (which owns presentation).
//
// Round-trip guarantee: `applyAccepted({all hunks})` == `after`, and
// `applyAccepted({})` == `before`, exactly (including trailing-newline state),
// because text is split on '\n' and re-joined on '\n' with no normalisation.

import 'dart:math' as math;

/// One contiguous changed run between the before and after text — the unit the
/// review UI renders with an accept/reject control. [removed] are the original
/// lines (present in `before`), [added] are the replacement lines (present in
/// `after`); a pure insertion has empty [removed], a pure deletion empty
/// [added]. [index] is the hunk's position among a file's hunks (0-based, stable
/// for the life of a [FileDiff]) — the key the controller/UI use to track which
/// hunks are accepted.
class DiffHunk {
  const DiffHunk({
    required this.index,
    required this.removed,
    required this.added,
    required this.beforeStart,
  });

  /// 0-based position among the file's hunks.
  final int index;

  /// Original lines this hunk would remove (empty for a pure insertion).
  final List<String> removed;

  /// Replacement lines this hunk would add (empty for a pure deletion).
  final List<String> added;

  /// 0-based line offset in the `before` text where this hunk begins (for a
  /// stable display ordering / line-number hint in the UI).
  final int beforeStart;

  /// A pure insertion (nothing removed).
  bool get isInsertion => removed.isEmpty;

  /// A pure deletion (nothing added).
  bool get isDeletion => added.isEmpty;
}

/// A line-level diff of one file's before→after text, exposing the [hunks] for
/// review and [applyAccepted] to materialise an accepted subset.
class FileDiff {
  FileDiff(this.before, this.after);

  /// Original file text (may be empty; never `null` here — create/delete are
  /// handled one level up as whole-file changes).
  final String before;

  /// Proposed file text.
  final String after;

  late final List<_Segment> _segments = _diff(_lines(before), _lines(after));

  /// The changed runs, in file order, each carrying its [DiffHunk.index].
  late final List<DiffHunk> hunks = _segments
      .where((s) => s.kind == _SegKind.change)
      .toList(growable: false)
      .asMap()
      .entries
      .map((e) => DiffHunk(
            index: e.key,
            removed: e.value.removed,
            added: e.value.added,
            beforeStart: e.value.beforeStart,
          ))
      .toList(growable: false);

  /// Reconstruct the file text when exactly [acceptedHunks] (by [DiffHunk.index])
  /// are accepted. Equal segments are always emitted; a change segment emits its
  /// `added` lines when accepted, otherwise its `removed` (original) lines.
  String applyAccepted(Set<int> acceptedHunks) {
    final out = <String>[];
    var changeIndex = 0;
    for (final seg in _segments) {
      if (seg.kind == _SegKind.equal) {
        out.addAll(seg.equal);
      } else {
        final accepted = acceptedHunks.contains(changeIndex);
        out.addAll(accepted ? seg.added : seg.removed);
        changeIndex++;
      }
    }
    return out.join('\n');
  }

  // Split preserving exact round-trip: a trailing '\n' yields a final empty
  // element, which re-join restores. An empty string is a single empty line.
  static List<String> _lines(String text) => text.split('\n');

  /// Coalesced LCS diff: a list of equal runs and change runs in file order.
  static List<_Segment> _diff(List<String> a, List<String> b) {
    final ops = _lcsOps(a, b);
    final segs = <_Segment>[];
    var i = 0;
    var beforeLine = 0;
    while (i < ops.length) {
      final op = ops[i];
      if (op.kind == _OpKind.equal) {
        final run = <String>[];
        while (i < ops.length && ops[i].kind == _OpKind.equal) {
          run.add(ops[i].text);
          i++;
          beforeLine++;
        }
        segs.add(_Segment.equal(run));
      } else {
        final removed = <String>[];
        final added = <String>[];
        final start = beforeLine;
        while (i < ops.length && ops[i].kind != _OpKind.equal) {
          if (ops[i].kind == _OpKind.delete) {
            removed.add(ops[i].text);
            beforeLine++;
          } else {
            added.add(ops[i].text);
          }
          i++;
        }
        segs.add(_Segment.change(removed, added, start));
      }
    }
    return segs;
  }

  /// Classic O(n·m) LCS backtrack producing an ordered delete/insert/equal op
  /// list. Bounded inputs (a single file on a mobile device); fine for v1.
  static List<_Op> _lcsOps(List<String> a, List<String> b) {
    final n = a.length;
    final m = b.length;
    // dp[i][j] = LCS length of a[i..], b[j..].
    final dp = List<List<int>>.generate(
        n + 1, (_) => List<int>.filled(m + 1, 0),
        growable: false);
    for (var i = n - 1; i >= 0; i--) {
      for (var j = m - 1; j >= 0; j--) {
        dp[i][j] = a[i] == b[j]
            ? dp[i + 1][j + 1] + 1
            : math.max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
    final ops = <_Op>[];
    var i = 0;
    var j = 0;
    while (i < n && j < m) {
      if (a[i] == b[j]) {
        ops.add(_Op(_OpKind.equal, a[i]));
        i++;
        j++;
      } else if (dp[i + 1][j] >= dp[i][j + 1]) {
        ops.add(_Op(_OpKind.delete, a[i]));
        i++;
      } else {
        ops.add(_Op(_OpKind.insert, b[j]));
        j++;
      }
    }
    while (i < n) {
      ops.add(_Op(_OpKind.delete, a[i]));
      i++;
    }
    while (j < m) {
      ops.add(_Op(_OpKind.insert, b[j]));
      j++;
    }
    return ops;
  }
}

enum _OpKind { equal, delete, insert }

class _Op {
  const _Op(this.kind, this.text);
  final _OpKind kind;
  final String text;
}

enum _SegKind { equal, change }

class _Segment {
  _Segment.equal(this.equal)
      : kind = _SegKind.equal,
        removed = const [],
        added = const [],
        beforeStart = 0;
  _Segment.change(this.removed, this.added, this.beforeStart)
      : kind = _SegKind.change,
        equal = const [];

  final _SegKind kind;
  final List<String> equal;
  final List<String> removed;
  final List<String> added;
  final int beforeStart;
}
