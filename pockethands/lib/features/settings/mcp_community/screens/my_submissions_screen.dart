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
import 'package:go_router/go_router.dart';

import '../mcp_community_state.dart';
import '../models/community_submission.dart';
import '../widgets/submission_card.dart';
import 'submission_detail_screen.dart';
import 'submit_new_screen.dart';

class MySubmissionsScreen extends ConsumerWidget {
  const MySubmissionsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(mySubmissionsControllerProvider);
    final ctrl = ref.read(mySubmissionsControllerProvider.notifier);

    // The body varies with the controller state; the FAB is hosted by a
    // transparent nested Scaffold so it overlays every state. (Nested
    // *Scaffolds* are fine; only nested AppBars break the shell — see the
    // file header.) The "+ Request a new MCP" FAB de-orphans the standalone
    // `SubmitNewScreen` route (T-MP-16 / AC-SUB-4): it's the one in-app
    // surface that `pushNamed`s the form's deep-link route.
    final Widget body;
    if (state.isLoading && state.submissions.isEmpty) {
      body = const Center(child: CircularProgressIndicator());
    } else if (state.unauthorized) {
      body = const _CenteredMessage(
        icon: Icons.lock_person_outlined,
        title: 'Sign-in required',
        body: 'Your session expired. Please sign in again.',
      );
    } else if (state.forbidden) {
      body = const _CenteredMessage(
        icon: Icons.lock_outline,
        title: 'Closed beta',
        body: "Community submissions aren't enabled for your account "
            'yet. Contact support to request access.',
      );
    } else if (state.submissions.isEmpty) {
      body = _EmptyState(onRefresh: ctrl.refresh);
    } else {
      body = RefreshIndicator(
        onRefresh: ctrl.refresh,
        child: ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          // Bottom padding clears the "Request a new MCP" extended FAB
          // (~56dp tall + 16dp margin) so the last card isn't obscured when
          // the list is scrolled to its end (§3.UX polish, T-MP-18).
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 88),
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

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: body,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => context.pushNamed(SubmitNewScreen.routeName),
        icon: const Icon(Icons.add),
        label: const Text('Request a new MCP'),
        tooltip: 'Request a new MCP',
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
              "Tap 'Request a new MCP' below to share your first MCP "
              'with the community.',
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
