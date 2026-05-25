// Admin "Pending Submissions" screen — lists submissions from all
// users with filter chips for status (PRD §3.6). Skeleton wires
// the Riverpod controller; tapping a card pushes the admin detail
// screen. Subsequent iters polish the filter UX.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../mcp_community_state.dart';
import '../models/community_submission.dart';
import '../widgets/submission_card.dart';
import 'admin_submission_detail_screen.dart';

class AdminReviewScreen extends ConsumerStatefulWidget {
  const AdminReviewScreen({super.key});

  static const String routePath = '/settings/mcp-community/admin';
  static const String routeName = 'mcp-community-admin';

  @override
  ConsumerState<AdminReviewScreen> createState() => _AdminReviewScreenState();
}

class _AdminReviewScreenState extends ConsumerState<AdminReviewScreen> {
  @override
  void initState() {
    super.initState();
    // Kick off the initial fetch once the providers are scoped.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // ignore: discarded_futures
      ref.read(adminSubmissionsControllerProvider.notifier).refresh();
    });
  }

  static const _filters = <String>[
    'pending',
    'all',
    'approved',
    'rejected',
    'withdrawn',
  ];

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(adminSubmissionsControllerProvider);
    final ctrl = ref.read(adminSubmissionsControllerProvider.notifier);

    return Scaffold(
      appBar: AppBar(title: const Text('Pending Submissions')),
      body: Column(
        children: [
          _FilterChips(
            current: state.statusFilter,
            options: _filters,
            onSelected: ctrl.setFilter,
          ),
          const Divider(height: 1),
          Expanded(child: _list(state, ctrl)),
        ],
      ),
    );
  }

  Widget _list(AdminSubmissionsState state, AdminSubmissionsController ctrl) {
    if (state.isLoading && state.submissions.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.forbidden) {
      return const Center(child: Text('Admin access required.'));
    }
    if (state.unauthorized) {
      return const Center(child: Text('Sign-in required.'));
    }
    if (state.lastError != null && state.submissions.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(state.lastError!),
        ),
      );
    }
    if (state.submissions.isEmpty) {
      return Center(
        child: Text('No submissions with status: ${state.statusFilter}.'),
      );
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
            showSubmitter: true,
            onTap: () => _openDetail(context, s),
          );
        },
      ),
    );
  }

  void _openDetail(BuildContext context, CommunitySubmission s) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => AdminSubmissionDetailScreen(submissionId: s.id),
      ),
    );
  }
}

class _FilterChips extends StatelessWidget {
  const _FilterChips({
    required this.current,
    required this.options,
    required this.onSelected,
  });

  final String current;
  final List<String> options;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          for (final filter in options) ...[
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(filter),
                selected: current == filter,
                onSelected: (sel) {
                  if (sel) onSelected(filter);
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}
