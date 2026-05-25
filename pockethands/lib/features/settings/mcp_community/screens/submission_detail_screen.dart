// Read-only detail view for a single submission — shows metadata,
// the YAML body, and a Withdraw button when the submission is still
// pending. Skeleton fetches the submission lazily; subsequent iters
// flesh out the withdraw flow per PRD §3.5.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/server/server_config.dart';
import '../mcp_community_service.dart';
import '../models/community_submission.dart';
import '../widgets/submission_status_badge.dart';
import '../widgets/yaml_preview.dart';

final _submissionByIdProvider = FutureProvider.autoDispose
    .family<CommunitySubmission?, String>((ref, id) async {
  final service = ref.watch(mcpCommunityServiceProvider);
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  final result = await service.getMine(baseUrl: baseUrl, id: id);
  return switch (result) {
    GetSubmissionOk(:final submission) => submission,
    _ => null,
  };
});

class SubmissionDetailScreen extends ConsumerWidget {
  const SubmissionDetailScreen({
    required this.submissionId,
    super.key,
  });

  static const String routePath = '/settings/mcp-community/submissions/:id';
  static const String routeName = 'mcp-community-submission-detail';

  final String submissionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(_submissionByIdProvider(submissionId));
    return Scaffold(
      appBar: AppBar(title: const Text('Submission')),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text("Couldn't load submission: $e"),
          ),
        ),
        data: (s) {
          if (s == null) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text('Submission not found.'),
              ),
            );
          }
          return _Body(submission: s);
        },
      ),
    );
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
        _MetadataRow(label: 'Submitted', value: submission.submittedAt),
        if (submission.reviewedAt != null)
          _MetadataRow(label: 'Reviewed', value: submission.reviewedAt!),
        if (submission.reviewerUserSafeId != null)
          _MetadataRow(
            label: 'Reviewer',
            value: submission.reviewerUserSafeId!,
          ),
        if (submission.reviewNotes != null)
          _MetadataRow(label: 'Notes', value: submission.reviewNotes!),
        const SizedBox(height: 16),
        Text('YAML body', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        YamlPreview(yaml: submission.yamlBody),
      ],
    );
  }
}

class _MetadataRow extends StatelessWidget {
  const _MetadataRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: text.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(child: Text(value, style: text.bodyMedium)),
        ],
      ),
    );
  }
}
