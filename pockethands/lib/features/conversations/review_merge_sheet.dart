// The Review & Merge bottom sheet — the Autopilot headline (PRD §11.4, §11.5).
//
// Opened from the git bar's "Review & Merge" action (`git_bar.dart`) once a
// conversation has a mergeable Autopilot loop branch (`ralph/<timestamp>`). It
// is the one place the user lands their autonomous work on the remote:
//
//   - **Header** — "Merge Autopilot work" + the source branch + commit count.
//   - **Changed-files summary** — a compact list from `GET /api/v1/git/diff`
//     (files + insertions/deletions). Full per-file diff is a v1 nice-to-have,
//     so this stays summarised (§11.4).
//   - **Target branch picker (§11.5)** — pre-filled with the project default
//     (PRD C) / repo default, always overridable in one tap. When the user
//     picks a different branch the sheet fires [onTargetBranchChanged] so the
//     caller can write it back as the new project default ("remembers on
//     change"). A free-text field is the fallback when the branch list is empty
//     (the `/git/branches/search` 404 path).
//   - **Two side-by-side actions** — **Merge & push** → `POST /api/v1/git/merge`
//     and **Create PR** → `POST /api/v1/git/pull-request`. Which one is the
//     primary/highlighted button is driven by [mode] (`git_publish.mode` from
//     PRD C; fallback `mergePush`); the other is always present as the secondary
//     action so a solo-repo user self-merges and a team user opens a PR — either
//     way one extra tap, no forced typing.
//
// Like the sibling composer widgets (`git_bar.dart`,
// `autopilot_suggestion_chip.dart`) this is purely presentational: it tracks
// only the picker's selection, makes no network calls, and routes every action
// through a callback the chat screen wires to [GitOpsApi]. That keeps the sheet
// trivially testable — the widget tests pump it directly, drive the picker, and
// assert the callbacks fire with the (possibly retargeted) branch.
//
// The container key `review-merge-sheet` and the per-control keys are part of
// the widget contract: the chat-screen wiring (the Phase-9 task) and the widget
// tests both depend on them.

import 'package:flutter/material.dart';

import '../../services/git_ops_api.dart' show GitDiffSummary, GitFileDelta;

/// Which action is the primary/highlighted button in the sheet (PRD §11.4).
/// Mirrors `git_publish.mode` from PRD C (`merge_push` | `create_pr`); the
/// fallback when C is absent is [mergePush].
enum MergeSheetMode {
  /// "Merge & push" is primary (solo-repo default).
  mergePush,

  /// "Create PR" is primary (team-repo option).
  createPr,
}

/// Stable key for the sheet container (PRD §11.8). Asserted by widget tests and
/// used by the chat screen when mounting the sheet.
const Key kReviewMergeSheetKey = ValueKey('review-merge-sheet');

/// Stable key for the target-branch picker (dropdown, or free-text fallback).
const Key kReviewMergeTargetPickerKey = ValueKey('review-merge-target-picker');

/// Stable key for the primary/secondary **Merge & push** action.
const Key kReviewMergeMergePushKey = ValueKey('review-merge-merge-push');

/// Stable key for the primary/secondary **Create PR** action.
const Key kReviewMergeCreatePrKey = ValueKey('review-merge-create-pr');

/// Convenience: present [ReviewMergeSheet] as a modal bottom sheet. The chat
/// screen uses this; the widget tests pump [ReviewMergeSheet] directly.
Future<void> showReviewMergeSheet(
  BuildContext context, {
  required String sourceBranch,
  required int commitCount,
  required GitDiffSummary diff,
  required List<String> branches,
  required String targetBranch,
  MergeSheetMode mode = MergeSheetMode.mergePush,
  bool busy = false,
  required ValueChanged<String> onMerge,
  required ValueChanged<String> onCreatePr,
  ValueChanged<String>? onTargetBranchChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: ReviewMergeSheet(
        sourceBranch: sourceBranch,
        commitCount: commitCount,
        diff: diff,
        branches: branches,
        targetBranch: targetBranch,
        mode: mode,
        busy: busy,
        onMerge: onMerge,
        onCreatePr: onCreatePr,
        onTargetBranchChanged: onTargetBranchChanged,
      ),
    ),
  );
}

/// The Review & Merge bottom-sheet content (PRD §11.4). Purely presentational —
/// the chat screen supplies the diff/branch data and the action callbacks.
class ReviewMergeSheet extends StatefulWidget {
  const ReviewMergeSheet({
    super.key = kReviewMergeSheetKey,
    required this.sourceBranch,
    required this.commitCount,
    required this.diff,
    required this.branches,
    required this.targetBranch,
    this.mode = MergeSheetMode.mergePush,
    this.busy = false,
    required this.onMerge,
    required this.onCreatePr,
    this.onTargetBranchChanged,
  });

  /// The Autopilot loop branch being merged (`ralph/<timestamp>`).
  final String sourceBranch;

  /// Number of commits on [sourceBranch] ahead of the target (header copy).
  final int commitCount;

  /// Changed-files summary from `GET /api/v1/git/diff` (§11.4).
  final GitDiffSummary diff;

  /// Candidate target branches for the picker (`/git/branches/search`). Empty →
  /// the picker falls back to a free-text field (the 404 path, §11.5).
  final List<String> branches;

  /// The pre-selected target branch — the project default (PRD C) / repo
  /// default (§11.5). Always overridable.
  final String targetBranch;

  /// Which action is primary/highlighted (`git_publish.mode`, §11.4).
  final MergeSheetMode mode;

  /// Whether a git op is already in flight — disables both actions.
  final bool busy;

  /// Tapped **Merge & push** → `POST /api/v1/git/merge`. Receives the currently
  /// selected target branch.
  final ValueChanged<String> onMerge;

  /// Tapped **Create PR** → `POST /api/v1/git/pull-request`. Receives the
  /// currently selected target branch.
  final ValueChanged<String> onCreatePr;

  /// Fired when the user changes the target branch — the caller writes it back
  /// as the new project default ("remembers on change", §11.5).
  final ValueChanged<String>? onTargetBranchChanged;

  @override
  State<ReviewMergeSheet> createState() => _ReviewMergeSheetState();
}

class _ReviewMergeSheetState extends State<ReviewMergeSheet> {
  late String _target = widget.targetBranch;
  TextEditingController? _freeText;

  @override
  void didUpdateWidget(ReviewMergeSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Adopt a new default if the caller pushes one (e.g. after remembering).
    if (widget.targetBranch != oldWidget.targetBranch &&
        widget.targetBranch != _target) {
      _target = widget.targetBranch;
      _freeText?.text = _target;
    }
  }

  @override
  void dispose() {
    _freeText?.dispose();
    super.dispose();
  }

  void _retarget(String branch) {
    final next = branch.trim();
    if (next.isEmpty || next == _target) return;
    setState(() => _target = next);
    widget.onTargetBranchChanged?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final enabled = !widget.busy;
    final prCreate = widget.mode == MergeSheetMode.createPr;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // ── Header ──────────────────────────────────────────────
            Row(
              children: <Widget>[
                Icon(Icons.merge, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Merge Autopilot work',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _sourceLine(),
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),

            // ── Changed-files summary ───────────────────────────────
            _buildDiffSummary(theme, scheme),
            const SizedBox(height: 16),

            // ── Target branch picker (§11.5) ────────────────────────
            Text(
              'Target branch',
              style: theme.textTheme.labelLarge
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 6),
            _buildTargetPicker(scheme),
            const SizedBox(height: 20),

            // ── Actions, side by side (§11.4) ───────────────────────
            Row(
              children: <Widget>[
                Expanded(
                  child: _action(
                    key: kReviewMergeMergePushKey,
                    icon: Icons.merge_type,
                    label: 'Merge & push',
                    filled: !prCreate,
                    onPressed:
                        enabled ? () => widget.onMerge(_target) : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _action(
                    key: kReviewMergeCreatePrKey,
                    icon: Icons.call_merge,
                    label: 'Create PR',
                    filled: prCreate,
                    onPressed:
                        enabled ? () => widget.onCreatePr(_target) : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _sourceLine() {
    final commits =
        '${widget.commitCount} commit${widget.commitCount == 1 ? '' : 's'}';
    return '${widget.sourceBranch} · $commits';
  }

  Widget _buildDiffSummary(ThemeData theme, ColorScheme scheme) {
    final files = widget.diff.files;
    if (files.isEmpty) {
      return Text(
        'No changed files to summarise.',
        style: theme.textTheme.bodySmall
            ?.copyWith(color: scheme.onSurfaceVariant),
      );
    }

    final fileCount = widget.diff.fileCount;
    final header =
        '$fileCount file${fileCount == 1 ? '' : 's'} changed · '
        '+${widget.diff.insertions} −${widget.diff.deletions}';

    // Cap the inline list so the sheet stays compact; the rest are summarised.
    const maxRows = 8;
    final shown = files.take(maxRows).toList(growable: false);
    final hidden = files.length - shown.length;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(header, style: theme.textTheme.labelLarge),
          const SizedBox(height: 8),
          for (final f in shown) _fileRow(theme, scheme, f),
          if (hidden > 0) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              '… and $hidden more',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }

  Widget _fileRow(ThemeData theme, ColorScheme scheme, GitFileDelta f) {
    final trailing = f.binary ? 'bin' : '+${f.added} −${f.deleted}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              f.path,
              style: theme.textTheme.bodySmall,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            trailing,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  /// The branch picker: a dropdown over [widget.branches] (with the current
  /// target always present), or a free-text field when the list is empty —
  /// the `/git/branches/search` 404 fallback (§11.5).
  Widget _buildTargetPicker(ColorScheme scheme) {
    if (widget.branches.isEmpty) {
      final controller = _freeText ??= TextEditingController(text: _target);
      return TextField(
        key: kReviewMergeTargetPickerKey,
        controller: controller,
        enabled: !widget.busy,
        decoration: const InputDecoration(
          isDense: true,
          border: OutlineInputBorder(),
          hintText: 'Target branch',
        ),
        onChanged: _retarget,
      );
    }

    // Keep the selected target in the item set even if the search list omits it
    // (e.g. the remembered default isn't in the first page of results).
    final items = <String>{_target, ...widget.branches}.toList(growable: false);
    return InputDecorator(
      decoration: const InputDecoration(
        isDense: true,
        border: OutlineInputBorder(),
        contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          key: kReviewMergeTargetPickerKey,
          value: _target,
          isExpanded: true,
          onChanged: widget.busy
              ? null
              : (v) {
                  if (v != null) _retarget(v);
                },
          items: <DropdownMenuItem<String>>[
            for (final b in items)
              DropdownMenuItem<String>(value: b, child: Text(b)),
          ],
        ),
      ),
    );
  }

  Widget _action({
    required Key key,
    required IconData icon,
    required String label,
    required bool filled,
    required VoidCallback? onPressed,
  }) {
    final iconWidget = Icon(icon, size: 18);
    final text = Text(label);
    return filled
        ? FilledButton.icon(
            key: key,
            onPressed: onPressed,
            icon: iconWidget,
            label: text,
          )
        : OutlinedButton.icon(
            key: key,
            onPressed: onPressed,
            icon: iconWidget,
            label: text,
          );
  }
}
