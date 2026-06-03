// RalphQueueAttachWidget — the reusable PRD attachment widget shared
// between `/ralph` (start a loop) and `/ralph-queue-add` (queue the
// next PRD).  Tracker T-RP-K3.5 / PRD §9.2:
//
//   | lib/widgets/ralph_queue_attach_widget.dart | NEW | Reusable PRD
//   | attachment widget shared between `/ralph` (start) and
//   | `/ralph-queue-add`.  Same file picker + markdown preview +
//   | tracker-count validation.  Extracts the first H1 as a preview
//   | title. |
//
// What this widget ships:
//   - A "Choose PRD file" button that opens the system file picker
//     through the shared [fileAttachmentServiceProvider] (so widget
//     tests inject a deterministic fake and never touch the
//     `file_picker` plugin — same seam `ralph_queue_screen.dart` uses).
//   - A rendered markdown preview of the picked file (via the same
//     `flutter_markdown` `MarkdownBody` the chat bubbles + rules
//     editors use).
//   - Client-side validation that mirrors the server's queue-add
//     gate: the PRD must have a first-H1 title (Ralph names the loop
//     and its branch from it — PRD §9 slug logic) and at least one
//     `- [ ]` task checkbox (else the server replies 422
//     `no_tracker_checkboxes`).  Catching it here gives the user an
//     instant, actionable error instead of a round-trip.
//   - On a valid pick + confirm, hands the caller a
//     [SlashCommandAttachment] — the exact value `/ralph` and
//     `/ralph-queue-add` already consume (see `slash_command_handler.
//     dart`), so the composer can re-dispatch the slash command.
//
// What it deliberately does NOT do (scope cuts):
//   - The HTTP call.  This widget only produces the attachment value;
//     `ralph_queue_screen.dart` (`/queue/add`) and the composer
//     (`/ralph` start) own the actual `RalphApi` call.  Keeping the
//     widget API-free means it has zero network surface to test.
//   - Reordering / multi-file pick.  One PRD at a time.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/file_attachment_service.dart';
import '../services/slash_command_handler.dart' show SlashCommandAttachment;

/// The parsed result of treating a picked file as a Ralph PRD.
///
/// Pure value type with a [parse] / [fromMarkdown] factory so the
/// extraction + validation logic is unit-testable without a widget.
@immutable
class RalphPrdPreview {
  const RalphPrdPreview._({
    required this.filename,
    required this.markdown,
    required this.title,
    required this.checkedCount,
    required this.uncheckedCount,
    required this.error,
  });

  /// Original filename of the picked file (e.g. `auth-refactor-prd.md`).
  final String filename;

  /// The decoded PRD text. Empty string when the bytes were not UTF-8.
  final String markdown;

  /// The first level-1 heading (`# Title`) found, or `null` if none.
  /// Ralph derives the loop name + branch slug from this.
  final String? title;

  /// Count of completed task checkboxes (`- [x]`).
  final int checkedCount;

  /// Count of pending task checkboxes (`- [ ]`).
  final int uncheckedCount;

  /// Non-null when the file cannot be used as a PRD — the message is
  /// ready to show to the user. `null` ⇒ the PRD is valid.
  final String? error;

  /// Total task checkboxes in the tracker (`- [ ]` + `- [x]`).
  int get checkboxCount => checkedCount + uncheckedCount;

  /// True when the file is a usable PRD (has a title + ≥1 checkbox).
  bool get isValid => error == null;

  /// Decode raw picked bytes and parse. A non-UTF-8 file yields an
  /// invalid preview rather than throwing.
  factory RalphPrdPreview.parse(String filename, Uint8List bytes) {
    String markdown;
    try {
      markdown = utf8.decode(bytes);
    } on FormatException {
      return RalphPrdPreview._(
        filename: filename,
        markdown: '',
        title: null,
        checkedCount: 0,
        uncheckedCount: 0,
        error: 'That file is not UTF-8 text — pick a markdown (.md) PRD.',
      );
    }
    return RalphPrdPreview.fromMarkdown(filename, markdown);
  }

  /// Parse already-decoded markdown. Extracts the first H1, counts the
  /// task checkboxes, and computes the validation [error].
  factory RalphPrdPreview.fromMarkdown(String filename, String markdown) {
    String? title;
    var checked = 0;
    var unchecked = 0;
    var inFence = false;

    for (final raw in const LineSplitter().convert(markdown)) {
      final line = raw.trimLeft();
      // Track fenced code blocks so a `# comment` or a `- [ ]` example
      // inside ``` ... ``` is never mistaken for a heading / task.
      if (line.startsWith('```') || line.startsWith('~~~')) {
        inFence = !inFence;
        continue;
      }
      if (inFence) continue;

      // First H1 only. `# ` excludes `## ` (H2+) automatically.
      if (title == null && line.startsWith('# ')) {
        final stripped = line
            .substring(2)
            .replaceFirst(RegExp(r'\s*#+\s*$'), '') // closed-ATX `# x #`
            .trim();
        if (stripped.isNotEmpty) title = stripped;
      }

      final m = _checkboxRe.firstMatch(line);
      if (m != null) {
        if (m.group(1) == ' ') {
          unchecked++;
        } else {
          checked++;
        }
      }
    }

    final total = checked + unchecked;
    String? error;
    if (markdown.trim().isEmpty) {
      error = 'That file is empty — pick a PRD with a title and a task list.';
    } else if (title == null) {
      error = 'This PRD has no "# Title" heading. Autopilot names the loop and '
          'its branch from the first level-1 heading — add one to the top.';
    } else if (total == 0) {
      error = 'This PRD has no "- [ ]" task checkboxes. Autopilot needs at least '
          'one unchecked task to build.';
    }

    return RalphPrdPreview._(
      filename: filename,
      markdown: markdown,
      title: title,
      checkedCount: checked,
      uncheckedCount: unchecked,
      error: error,
    );
  }

  /// A GitHub-style task list item: `- [ ] …` / `* [x] …` / `+ [X] …`.
  /// Applied to the left-trimmed line so nested (indented) tasks count.
  static final RegExp _checkboxRe = RegExp(r'^[-*+]\s+\[([ xX])\](?:\s|$)');
}

/// Reusable "attach a PRD" widget. Embed it in a bottom sheet / dialog
/// from the composer (`/ralph` start) or from the queue screen
/// (`/ralph-queue-add`).
///
/// It is intentionally NOT a `Scaffold` — it sizes to its content
/// (`MainAxisSize.min`) so the host decides the surface.
class RalphQueueAttachWidget extends ConsumerStatefulWidget {
  const RalphQueueAttachWidget({
    super.key,
    required this.onAttach,
    this.confirmLabel = 'Attach PRD',
    this.intro,
    this.onCancel,
  });

  /// Called with the validated PRD when the user confirms. The host
  /// turns it into a `/ralph` or `/ralph-queue-add` API call.
  final ValueChanged<SlashCommandAttachment> onAttach;

  /// Label of the confirm button — e.g. "Start loop" for `/ralph`,
  /// "Add to queue" for `/ralph-queue-add`.
  final String confirmLabel;

  /// Optional one-line instruction shown above the picker.
  final String? intro;

  /// Optional cancel handler — renders a "Cancel" button when set.
  final VoidCallback? onCancel;

  @override
  ConsumerState<RalphQueueAttachWidget> createState() =>
      _RalphQueueAttachWidgetState();
}

class _RalphQueueAttachWidgetState
    extends ConsumerState<RalphQueueAttachWidget> {
  RalphPrdPreview? _preview;
  bool _picking = false;

  /// Open the system picker, decode + parse the picked file. A
  /// cancelled pick leaves the current state untouched.
  Future<void> _pick() async {
    if (_picking) return;
    setState(() => _picking = true);
    final picker = ref.read(fileAttachmentServiceProvider);
    PickedFile? picked;
    try {
      picked = await picker.pickFile();
    } on FileAttachmentException catch (e) {
      if (!mounted) return;
      setState(() {
        _picking = false;
        _preview = RalphPrdPreview._(
          filename: '',
          markdown: '',
          title: null,
          checkedCount: 0,
          uncheckedCount: 0,
          error: "Couldn't open that file: ${e.message}",
        );
      });
      return;
    }
    if (!mounted) return;
    if (picked == null) {
      // User cancelled the picker — keep whatever was already there.
      setState(() => _picking = false);
      return;
    }
    final preview = RalphPrdPreview.parse(picked.name, picked.bytes);
    setState(() {
      _picking = false;
      _preview = preview;
    });
  }

  void _confirm() {
    final preview = _preview;
    if (preview == null || !preview.isValid) return;
    widget.onAttach(SlashCommandAttachment(
      prdMarkdown: preview.markdown,
      filename: preview.filename,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preview = _preview;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (widget.intro != null) ...<Widget>[
          Text(widget.intro!, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 12),
        ],
        if (preview == null)
          _buildPickPrompt(context)
        else if (!preview.isValid)
          _buildError(context, preview)
        else
          _buildValidPreview(context, preview),
        if (_picking) ...<Widget>[
          const SizedBox(height: 12),
          const LinearProgressIndicator(
            key: Key('ralph-attach-progress'),
            minHeight: 2,
          ),
        ],
        if (widget.onCancel != null) ...<Widget>[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('ralph-attach-cancel-btn'),
              onPressed: widget.onCancel,
              child: const Text('Cancel'),
            ),
          ),
        ],
      ],
    );
  }

  // ── Initial state — nothing picked yet ──────────────────────────

  Widget _buildPickPrompt(BuildContext context) {
    return FilledButton.icon(
      key: const Key('ralph-attach-pick-btn'),
      onPressed: _picking ? null : () => _pick(),
      icon: const Icon(Icons.upload_file),
      label: const Text('Choose PRD file'),
    );
  }

  // ── Invalid pick — show why, offer a re-pick ────────────────────

  Widget _buildError(BuildContext context, RalphPrdPreview preview) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Card(
          key: const Key('ralph-attach-error'),
          color: scheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(Icons.error_outline, color: scheme.onErrorContainer),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      if (preview.filename.isNotEmpty)
                        Text(
                          preview.filename,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: scheme.onErrorContainer,
                          ),
                        ),
                      Text(
                        preview.error!,
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('ralph-attach-repick-btn'),
          onPressed: _picking ? null : () => _pick(),
          icon: const Icon(Icons.upload_file),
          label: const Text('Choose a different file'),
        ),
      ],
    );
  }

  // ── Valid pick — markdown preview + confirm ─────────────────────

  Widget _buildValidPreview(BuildContext context, RalphPrdPreview preview) {
    final theme = Theme.of(context);
    final tasks = '${preview.checkboxCount} '
        'task${preview.checkboxCount == 1 ? '' : 's'}'
        '${preview.checkedCount > 0 ? ' (${preview.checkedCount} done)' : ''}';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Card(
          key: const Key('ralph-attach-preview'),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Icon(Icons.description_outlined, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        preview.title!,
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${preview.filename} • $tasks',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  children: <Widget>[
                    Chip(
                      key: const Key('ralph-attach-task-chip'),
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.checklist, size: 16),
                      label: Text(tasks),
                    ),
                  ],
                ),
                const Divider(height: 20),
                // Rendered markdown preview, height-bounded + scrollable
                // so a long PRD doesn't blow out the host sheet.
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: SingleChildScrollView(
                    key: const Key('ralph-attach-markdown-scroll'),
                    child: MarkdownBody(
                      key: const Key('ralph-attach-markdown'),
                      data: _excerpt(preview.markdown),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: <Widget>[
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('ralph-attach-repick-btn'),
                onPressed: _picking ? null : () => _pick(),
                icon: const Icon(Icons.upload_file),
                label: const Text('Different file'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                key: const Key('ralph-attach-confirm-btn'),
                onPressed: _picking ? null : _confirm,
                icon: const Icon(Icons.check),
                label: Text(widget.confirmLabel),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Cap the markdown handed to [MarkdownBody] so previewing a very
  /// large PRD stays cheap. The full text still rides along in the
  /// [SlashCommandAttachment] — only the on-screen preview is trimmed.
  static String _excerpt(String markdown) {
    const limit = 6000;
    if (markdown.length <= limit) return markdown;
    return '${markdown.substring(0, limit)}\n\n_…preview truncated…_';
  }
}
