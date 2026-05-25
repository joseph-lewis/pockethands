// Coloured pill showing the status of a community MCP submission.
// Theme-aware so dark mode stays legible — pulls from
// `colorScheme` rather than hardcoding colours.

import 'package:flutter/material.dart';

import '../models/submission_status.dart';

class SubmissionStatusBadge extends StatelessWidget {
  const SubmissionStatusBadge({
    required this.status,
    this.dense = false,
    super.key,
  });

  final SubmissionStatus status;

  /// Smaller font/padding when used inline in a list row.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (bg, fg, label) = _stylesFor(status, scheme);
    final padding = dense
        ? const EdgeInsets.symmetric(horizontal: 8, vertical: 2)
        : const EdgeInsets.symmetric(horizontal: 10, vertical: 4);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: Theme.of(context)
            .textTheme
            .labelSmall
            ?.copyWith(color: fg, fontWeight: FontWeight.w600),
      ),
    );
  }

  static (Color bg, Color fg, String label) _stylesFor(
    SubmissionStatus status,
    ColorScheme scheme,
  ) {
    switch (status) {
      case SubmissionStatus.pending:
        return (scheme.tertiaryContainer, scheme.onTertiaryContainer, 'pending');
      case SubmissionStatus.approved:
        return (scheme.primaryContainer, scheme.onPrimaryContainer, 'approved');
      case SubmissionStatus.rejected:
        return (scheme.errorContainer, scheme.onErrorContainer, 'rejected');
      case SubmissionStatus.withdrawn:
        return (
          scheme.surfaceContainerHighest,
          scheme.onSurfaceVariant,
          'withdrawn',
        );
    }
  }
}
