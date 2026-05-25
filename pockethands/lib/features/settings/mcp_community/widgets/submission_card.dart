// Card row for a community MCP submission in the list views.
// Designed for a 360px-wide phone viewport (§8.1 of the PRD) —
// long names ellipsise, content wraps gracefully, no horizontal
// overflow.

import 'package:flutter/material.dart';

import '../models/community_submission.dart';
import 'submission_status_badge.dart';

class SubmissionCard extends StatelessWidget {
  const SubmissionCard({
    required this.submission,
    required this.onTap,
    this.showSubmitter = false,
    super.key,
  });

  final CommunitySubmission submission;
  final VoidCallback onTap;

  /// Show the submitter's `user_safe_id` as an extra subtitle line.
  /// Admin views only.
  final bool showSubmitter;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final subtitle = (submission.reviewNotes?.isNotEmpty ?? false)
        ? submission.reviewNotes!
        : (submission.description ?? '');
    return Card(
      key: ValueKey('mcp-community-card-${submission.id}'),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SubmissionStatusBadge(
                          status: submission.status,
                          dense: true,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            submission.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontFamily: 'monospace',
                              fontFamilyFallback: const [
                                'Menlo',
                                'Consolas',
                                'Courier',
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'submitted ${submission.submittedAt}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    if (subtitle.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    if (showSubmitter &&
                        (submission.submitterUserSafeId?.isNotEmpty ?? false))
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'by ${submission.submitterUserSafeId}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }
}
