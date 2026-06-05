// Hybrid Local-EDIT PRD §4.4 / §G3 / T-H3 — the diff-review + undo surface.
//
// This is the user-facing half of DoD #3: every mutating action the local EDIT
// agent staged (edit_tools.dart) is shown here as a reviewable diff with
// per-hunk accept/reject, a one-tap Undo (restore the pre-turn checkpoint), and
// an auto-apply toggle that is OFF by default. It reuses the server
// review/merge sheet pattern (review_merge_sheet.dart): a presentational
// bottom-sheet bound to stable keys, driving all state through a controller
// ([EditReviewController]) — no IO of its own beyond what the controller does.
//
// Safety posture mirrors the controller's contract: nothing lands on disk until
// the user taps "Apply accepted" (or, for a power user who flipped it ON,
// auto-apply applies on open — but the checkpoint is captured first so Undo
// still works). The model never silently rewrites files at this surface.
//
// The container key and per-control keys are part of the widget contract — the
// chat-screen wiring (T-H5) and the widget tests both depend on them.

import 'package:flutter/material.dart';

import 'diff_hunks.dart';
import 'edit_review_controller.dart';
import 'edit_tools.dart';

/// Stable key for the sheet container. Asserted by widget tests / used by the
/// chat screen when mounting the sheet.
const Key kEditReviewSheetKey = ValueKey('edit-review-sheet');

/// Stable key for the auto-apply toggle (default OFF).
const Key kEditReviewAutoApplyKey = ValueKey('edit-review-auto-apply');

/// Stable key for the "Apply accepted" action.
const Key kEditReviewApplyKey = ValueKey('edit-review-apply');

/// Stable key for the one-tap "Undo" action (restore checkpoint).
const Key kEditReviewUndoKey = ValueKey('edit-review-undo');

/// Per-hunk accept/reject control key: `edit-review-hunk-<entry>-<hunk>`.
Key editReviewHunkKey(int entryIndex, int hunkIndex) =>
    ValueKey('edit-review-hunk-$entryIndex-$hunkIndex');

/// Present [EditReviewSheet] as a modal bottom sheet (the chat screen uses this;
/// widget tests pump [EditReviewSheet] directly).
Future<void> showEditReviewSheet(
  BuildContext context, {
  required EditReviewController controller,
  ValueChanged<bool>? onAutoApplyChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => EditReviewSheet(
      controller: controller,
      onAutoApplyChanged: onAutoApplyChanged,
    ),
  );
}

/// The diff-review + undo bottom-sheet content. Purely presentational — all
/// state and IO live in [EditReviewController].
class EditReviewSheet extends StatefulWidget {
  const EditReviewSheet({
    super.key = kEditReviewSheetKey,
    required this.controller,
    this.onAutoApplyChanged,
  });

  /// Owns per-hunk review state, the checkpoint, apply and undo.
  final EditReviewController controller;

  /// Fired when the user flips the auto-apply toggle — the caller persists it as
  /// the per-session/power-user default for future turns.
  final ValueChanged<bool>? onAutoApplyChanged;

  @override
  State<EditReviewSheet> createState() => _EditReviewSheetState();
}

class _EditReviewSheetState extends State<EditReviewSheet> {
  @override
  void initState() {
    super.initState();
    // Power-user auto-apply: apply on open. The checkpoint was already captured
    // in the controller's constructor, so Undo still works after this.
    if (widget.controller.autoApply && !widget.controller.applied) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.controller.applyAccepted();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // ── Header ────────────────────────────────────────────
                Row(
                  children: <Widget>[
                    Icon(Icons.rate_review, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        controller.applied
                            ? 'Changes applied'
                            : 'Review staged changes',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  _summaryLine(controller),
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 8),

                // ── Per-file, per-hunk review ─────────────────────────
                Flexible(
                  child: controller.entries.isEmpty
                      ? Text(
                          'No staged changes to review.',
                          style: theme.textTheme.bodyMedium
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        )
                      : ListView(
                          shrinkWrap: true,
                          children: <Widget>[
                            for (var i = 0;
                                i < controller.entries.length;
                                i++)
                              _entryCard(
                                  theme, scheme, controller, i),
                          ],
                        ),
                ),
                const SizedBox(height: 12),

                // ── Auto-apply toggle (default OFF) ───────────────────
                SwitchListTile(
                  key: kEditReviewAutoApplyKey,
                  contentPadding: EdgeInsets.zero,
                  value: controller.autoApply,
                  title: const Text('Auto-apply changes'),
                  subtitle: const Text(
                      'Power users only — every turn is still checkpointed.'),
                  onChanged: widget.onAutoApplyChanged == null
                      ? null
                      : (v) => widget.onAutoApplyChanged!(v),
                ),
                const SizedBox(height: 8),

                // ── Actions ───────────────────────────────────────────
                Row(
                  children: <Widget>[
                    Expanded(
                      child: OutlinedButton.icon(
                        key: kEditReviewUndoKey,
                        onPressed:
                            controller.applied ? controller.undo : null,
                        icon: const Icon(Icons.undo, size: 18),
                        label: const Text('Undo'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        key: kEditReviewApplyKey,
                        onPressed: controller.entries.isEmpty
                            ? null
                            : () => controller.applyAccepted(),
                        icon: const Icon(Icons.check, size: 18),
                        label: const Text('Apply accepted'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _summaryLine(EditReviewController controller) {
    final n = controller.entries.length;
    if (n == 0) return 'Nothing staged.';
    final hunks =
        controller.entries.fold<int>(0, (sum, e) => sum + e.hunks.length);
    final accepted = controller.entries
        .fold<int>(0, (sum, e) => sum + e.accepted.length);
    return '$n file${n == 1 ? '' : 's'} · '
        '$accepted/$hunks hunk${hunks == 1 ? '' : 's'} accepted';
  }

  Widget _entryCard(ThemeData theme, ColorScheme scheme,
      EditReviewController controller, int entryIndex) {
    final entry = controller.entries[entryIndex];
    // A Material (not a bare DecoratedBox) so the CheckboxListTiles below have a
    // Material ancestor to paint their background/ink on.
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: Row(
                children: <Widget>[
                  _kindBadge(theme, scheme, entry.kind),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      entry.path,
                      style: theme.textTheme.bodyMedium,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            for (var h = 0; h < entry.hunks.length; h++)
              _hunkTile(theme, scheme, controller, entryIndex, entry, h),
          ],
        ),
      ),
    );
  }

  Widget _hunkTile(ThemeData theme, ColorScheme scheme,
      EditReviewController controller, int entryIndex, ReviewEntry entry,
      int hunkIndex) {
    final hunk = entry.hunks[hunkIndex];
    return CheckboxListTile(
      key: editReviewHunkKey(entryIndex, hunkIndex),
      dense: true,
      controlAffinity: ListTileControlAffinity.leading,
      value: entry.isAccepted(hunk.index),
      onChanged: (_) => controller.toggleHunk(entry, hunk.index),
      title: _hunkPreview(theme, scheme, hunk),
    );
  }

  Widget _hunkPreview(ThemeData theme, ColorScheme scheme, DiffHunk hunk) {
    final removedStyle = theme.textTheme.bodySmall?.copyWith(
        color: scheme.error, fontFeatures: const [], height: 1.2);
    final addedStyle = theme.textTheme.bodySmall
        ?.copyWith(color: scheme.primary, height: 1.2);
    const maxLines = 6;
    final removed = hunk.removed.take(maxLines).toList();
    final added = hunk.added.take(maxLines).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final l in removed)
          Text('- $l', style: removedStyle, maxLines: 1,
              overflow: TextOverflow.ellipsis),
        for (final l in added)
          Text('+ $l', style: addedStyle, maxLines: 1,
              overflow: TextOverflow.ellipsis),
        if (hunk.removed.length + hunk.added.length > maxLines * 2)
          Text('…',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant)),
      ],
    );
  }

  Widget _kindBadge(
      ThemeData theme, ColorScheme scheme, StagedChangeKind kind) {
    final (label, color) = switch (kind) {
      StagedChangeKind.create => ('NEW', scheme.primary),
      StagedChangeKind.modify => ('EDIT', scheme.tertiary),
      StagedChangeKind.delete => ('DEL', scheme.error),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
            color: color, fontWeight: FontWeight.w600, letterSpacing: 0.5),
      ),
    );
  }
}
