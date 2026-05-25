// Admin detail view for a single submission — shows the YAML body
// and (when pending) Approve / Reject action buttons. Skeleton
// fetches the row from the admin list; subsequent iters wire the
// confirm dialogs and action POSTs per PRD §3.8.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../mcp_community_state.dart';
import '../models/community_submission.dart';
import '../widgets/submission_status_badge.dart';
import '../widgets/yaml_preview.dart';

class AdminSubmissionDetailScreen extends ConsumerWidget {
  const AdminSubmissionDetailScreen({
    required this.submissionId,
    super.key,
  });

  static const String routePath = '/settings/mcp-community/admin/:id';
  static const String routeName = 'mcp-community-admin-detail';

  final String submissionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(adminSubmissionsControllerProvider);
    final CommunitySubmission? submission = _find(state.submissions);

    return Scaffold(
      appBar: AppBar(title: const Text('Review submission')),
      body: submission == null
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Submission not found in the current admin list — '
                  'pull-to-refresh on the previous screen and reopen.',
                ),
              ),
            )
          : _Body(submission: submission),
    );
  }

  CommunitySubmission? _find(List<CommunitySubmission> list) {
    for (final s in list) {
      if (s.id == submissionId) return s;
    }
    return null;
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.submission});

  final CommunitySubmission submission;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            SubmissionStatusBadge(status: submission.status),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                submission.name,
                style: theme.textTheme.titleLarge?.copyWith(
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
        const SizedBox(height: 16),
        if (submission.submitterUserSafeId != null)
          Text(
            'Submitted by: ${submission.submitterUserSafeId}',
            style: theme.textTheme.bodyMedium,
          ),
        Text(
          'Submitted: ${submission.submittedAt}',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 16),
        Text('YAML body', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        YamlPreview(yaml: submission.yamlBody),
      ],
    );
  }
}
