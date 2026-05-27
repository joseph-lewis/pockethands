// "My Submissions" tab — lists the signed-in user's community MCP
// submissions newest-first, with status badges. Skeleton wired to
// the Riverpod controller; the rich list/empty/error states get
// filled in by subsequent iters per PRD §3.2.
//
// Navigation (POCKETHANDS_NAV_OVERHAUL T-NV-S1): this is a tab BODY hosted
// inside `McpCommunityScreen`, which owns the `Scaffold` + `AppBar` and the
// platform back arrow. The shell is reached via `pushNamed` (from the MCP
// Catalog screen), so its AppBar renders the back button automatically via
// the default `automaticallyImplyLeading`. Do NOT add an `AppBar` here — a
// nested AppBar inside the shell's `TabBarView` would double-stack and break
// the layout. Back navigation for this surface is locked in by
// `test/.../mcp_community/screens/my_submissions_screen_test.dart`.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../mcp_community_state.dart';
import '../models/community_submission.dart';
import '../widgets/submission_card.dart';
import 'submission_detail_screen.dart';

class MySubmissionsScreen extends ConsumerWidget {
  const MySubmissionsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(mySubmissionsControllerProvider);
    final ctrl = ref.read(mySubmissionsControllerProvider.notifier);

    if (state.isLoading && state.submissions.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.unauthorized) {
      return const _CenteredMessage(
        icon: Icons.lock_person_outlined,
        title: 'Sign-in required',
        body: 'Your session expired. Please sign in again.',
      );
    }
    if (state.forbidden) {
      return const _CenteredMessage(
        icon: Icons.lock_outline,
        title: 'Closed beta',
        body: "Community submissions aren't enabled for your account "
            'yet. Contact support to request access.',
      );
    }
    if (state.submissions.isEmpty) {
      return _EmptyState(onRefresh: ctrl.refresh);
    }

    return RefreshIndicator(
      onRefresh: ctrl.refresh,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: state.submissions.length,
        itemBuilder: (context, i) {
          final s = state.submissions[i];
          return SubmissionCard(
            submission: s,
            onTap: () => _openDetail(context, s),
          );
        },
      ),
    );
  }

  void _openDetail(BuildContext context, CommunitySubmission s) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SubmissionDetailScreen(submissionId: s.id),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onRefresh});

  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 80),
          Icon(
            Icons.inbox_outlined,
            size: 64,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Center(
            child: Text(
              "You haven't submitted any MCPs yet",
              style: text.titleMedium,
            ),
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              "Tap 'Submit New' to share your first MCP with the community.",
              textAlign: TextAlign.center,
              style: text.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CenteredMessage extends StatelessWidget {
  const _CenteredMessage({
    required this.icon,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 64, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(title, style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              body,
              textAlign: TextAlign.center,
              style: text.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
