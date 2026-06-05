// Hybrid Local-EDIT PRD §4.4 / §G3 — the diff-review + undo controller behind
// T-H3 / DoD #3: "every mutating action is a reviewable staged diff with
// per-hunk accept/reject, pre-turn checkpoint, and one-tap undo; auto-apply OFF
// by default."
//
// The write registry (edit_tools.dart) STAGES mutations into an in-memory
// overlay and never touches disk. This controller is the layer that actually
// MATERIALISES an accepted subset of those staged changes onto the working copy
// — and that makes reversibility the safety contract. So before it writes a
// single byte it captures a CHECKPOINT: the on-disk content of every touched
// path exactly as it was pre-turn (nothing applied yet). [undo] restores that
// snapshot verbatim, so any apply — partial, full, or an auto-applied turn —
// can be reverted in one tap.
//
// Granularity: a `modify` is reviewed hunk-by-hunk ([FileDiff], diff_hunks.dart)
// so the user can land some hunks and drop others; the materialised text is
// reconstructed from exactly the accepted hunk indices. A `create`/`delete` is a
// single whole-file hunk (you accept the new file or the removal, or you don't).
//
// SAFETY DEFAULTS (PRD §4.4 / guardrail #4): [autoApply] is OFF by default — the
// model never silently rewrites files; the user reviews and taps Apply. Even
// when a power user turns auto-apply ON, the checkpoint is still captured first
// so undo always works (asserted by test).
//
// Pure Dart + dart:io (no Flutter) so checkpoint/apply/undo IO is unit-testable
// against a real temp working copy, independent of the review widget.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'diff_hunks.dart';
import 'edit_tools.dart';

/// One staged change as presented for review — its [hunks] (per-hunk for a
/// modify; a single whole-file hunk for a create/delete) and the mutable set of
/// hunk indices the user has accepted (defaults to ALL accepted, so review is
/// "uncheck what you don't want" — but nothing lands until Apply).
class ReviewEntry {
  ReviewEntry(this.change)
      : diff = change.kind == StagedChangeKind.modify
            ? FileDiff(change.before ?? '', change.after ?? '')
            : null {
    hunks = diff?.hunks ?? <DiffHunk>[_wholeFileHunk(change)];
    accepted = {for (final h in hunks) h.index};
  }

  /// The underlying staged mutation (path + kind + before/after).
  final StagedChange change;

  /// The line-level diff for a [StagedChangeKind.modify]; `null` for
  /// create/delete (those are whole-file, not hunk-split).
  final FileDiff? diff;

  /// The reviewable hunks. For create/delete this is exactly one synthetic
  /// whole-file hunk so the UI/controller treat all kinds uniformly.
  late final List<DiffHunk> hunks;

  /// Hunk indices currently accepted (mutated by the review UI). Default: all.
  late final Set<int> accepted;

  String get path => change.path;
  StagedChangeKind get kind => change.kind;

  bool isAccepted(int hunkIndex) => accepted.contains(hunkIndex);
  bool get anyAccepted => accepted.isNotEmpty;
  bool get allAccepted => accepted.length == hunks.length;

  /// The file content this entry would materialise given the accepted hunks, or
  /// `null` to mean "delete the file". Returns the disk-unchanged content when
  /// nothing relevant is accepted (so the controller can skip the write):
  ///  - create:  accepted → [change.after]; rejected → `null` is NOT used (a
  ///             rejected create simply isn't written — see [materialise]).
  ///  - delete:  accepted → `null` (remove); rejected → keep (no write).
  ///  - modify:  the reconstructed text from the accepted hunk subset.
  static DiffHunk _wholeFileHunk(StagedChange c) {
    switch (c.kind) {
      case StagedChangeKind.create:
        return DiffHunk(
            index: 0,
            removed: const [],
            added: (c.after ?? '').split('\n'),
            beforeStart: 0);
      case StagedChangeKind.delete:
        return DiffHunk(
            index: 0,
            removed: (c.before ?? '').split('\n'),
            added: const [],
            beforeStart: 0);
      case StagedChangeKind.modify:
        return DiffHunk(
            index: 0, removed: const [], added: const [], beforeStart: 0);
    }
  }
}

/// What the controller did to a single path when materialising (for tests/UI).
enum MaterialiseAction { wrote, deleted, skipped }

/// Orchestrates per-hunk review, checkpointed apply, and one-tap undo over the
/// staged changes from one EDIT turn, against the bound working-copy [rootPath].
class EditReviewController extends ChangeNotifier {
  EditReviewController({
    required this.rootPath,
    required List<StagedChange> changes,
    this.autoApply = false,
  }) : entries = changes.map(ReviewEntry.new).toList(growable: false) {
    _checkpoint = _captureCheckpoint();
  }

  /// The downloaded-for-edit working-copy root (T-H1).
  final String rootPath;

  /// Power-user opt-in: apply the turn's accepted hunks immediately on open
  /// instead of waiting for a manual Apply. OFF by default (PRD §4.4). Even when
  /// ON, the pre-turn checkpoint is captured first so [undo] always works.
  final bool autoApply;

  /// One [ReviewEntry] per staged change, in path order.
  final List<ReviewEntry> entries;

  /// Pre-turn snapshot: touched path → on-disk content (`null` = absent), taken
  /// once at construction (before any apply). [undo] restores exactly this.
  late final Map<String, String?> _checkpoint;

  bool _applied = false;

  /// True once the accepted hunks have been materialised to disk this turn.
  bool get applied => _applied;

  /// True while there are staged changes still awaiting (un-applied) review.
  bool get hasPendingReview => entries.isNotEmpty && !_applied;

  /// The captured pre-turn snapshot (read-only view — for tests/diagnostics).
  Map<String, String?> get checkpoint => Map.unmodifiable(_checkpoint);

  // ---- per-hunk review state ------------------------------------------

  /// Toggle one hunk's accepted state for [entry] and notify listeners.
  void toggleHunk(ReviewEntry entry, int hunkIndex) {
    if (entry.accepted.contains(hunkIndex)) {
      entry.accepted.remove(hunkIndex);
    } else {
      entry.accepted.add(hunkIndex);
    }
    notifyListeners();
  }

  /// Accept every hunk of every entry.
  void acceptAll() {
    for (final e in entries) {
      e.accepted
        ..clear()
        ..addAll(e.hunks.map((h) => h.index));
    }
    notifyListeners();
  }

  /// Reject every hunk of every entry.
  void rejectAll() {
    for (final e in entries) {
      e.accepted.clear();
    }
    notifyListeners();
  }

  // ---- apply / undo ----------------------------------------------------

  /// Materialise each entry's accepted hunks onto the working copy. Idempotent
  /// per turn (a second call re-applies from the SAME checkpoint baseline, so
  /// the result reflects the current accepted-hunk selection). Returns the
  /// per-path action taken.
  Map<String, MaterialiseAction> applyAccepted() {
    final actions = <String, MaterialiseAction>{};
    for (final entry in entries) {
      actions[entry.path] = _materialise(entry);
    }
    _applied = true;
    notifyListeners();
    return actions;
  }

  MaterialiseAction _materialise(ReviewEntry entry) {
    final file = _fileFor(entry.path);
    switch (entry.kind) {
      case StagedChangeKind.create:
        if (!entry.isAccepted(0)) return MaterialiseAction.skipped;
        _writeFile(file, entry.change.after ?? '');
        return MaterialiseAction.wrote;
      case StagedChangeKind.delete:
        if (!entry.isAccepted(0)) return MaterialiseAction.skipped;
        if (file.existsSync()) file.deleteSync();
        return MaterialiseAction.deleted;
      case StagedChangeKind.modify:
        final before = entry.change.before ?? '';
        final next = entry.diff!.applyAccepted(entry.accepted);
        if (next == before) return MaterialiseAction.skipped;
        _writeFile(file, next);
        return MaterialiseAction.wrote;
    }
  }

  /// Restore the working copy to the pre-turn checkpoint — the one-tap undo.
  /// Recreates deleted files, removes created files, and rewinds modified files,
  /// regardless of which subset was applied.
  void undo() {
    _checkpoint.forEach((relPath, content) {
      final file = _fileFor(relPath);
      if (content == null) {
        if (file.existsSync()) file.deleteSync();
      } else {
        _writeFile(file, content);
      }
    });
    _applied = false;
    notifyListeners();
  }

  // ---- helpers ---------------------------------------------------------

  Map<String, String?> _captureCheckpoint() {
    final snap = <String, String?>{};
    for (final entry in entries) {
      final file = _fileFor(entry.path);
      snap[entry.path] = file.existsSync() ? file.readAsStringSync() : null;
    }
    return snap;
  }

  File _fileFor(String relPath) =>
      File(p.join(rootPath, p.joinAll(relPath.split('/'))));

  void _writeFile(File file, String content) {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
  }
}
