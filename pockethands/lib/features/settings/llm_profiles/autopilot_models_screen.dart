// Autopilot Models sub-screen — grouped model configuration for the
// Ralph/Homer loop's three roles (Worker, Oracle, Oracle Prime).
//
// Five-Bug Fix PRD §2.3 T1.4: the LLM-Profiles screen now shows a single
// "Autopilot models" menu item that pushes here, instead of inlining all
// three tiles. This sub-screen contains the three Ralph tiles + cost tip.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'llm_profiles_screen.dart';

/// Sub-screen pushed from the "Autopilot models" menu item on the LLM Profiles
/// screen. Contains the three Ralph-loop model tiles (Worker, Oracle, Oracle
/// Prime) plus the §5.3 cost-education helper.
class AutopilotModelsScreen extends ConsumerWidget {
  const AutopilotModelsScreen({super.key});

  /// Route path — registered in `app.dart`.
  static const String routePath = '/settings/profiles/autopilot-models';
  static const String routeName = 'autopilot-models';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Force early init of the profile list so the picker tiles have data.
    ref.watch(profilesListControllerProvider);
    return Scaffold(
      key: const ValueKey('autopilot-models-screen'),
      appBar: AppBar(
        title: const Text('Autopilot models'),
      ),
      body: ListView(
        children: [
          const SizedBox(height: 8),
          const _AutopilotModelsHeader(),
          const Divider(height: 1),
          const DefaultRalphRunnerProfileTile(),
          const Divider(height: 1),
          const DefaultRalphOracleProfileTile(),
          const Divider(height: 1),
          const DefaultRalphOraclePrimeProfileTile(),
          const Divider(height: 1),
          const RalphLoopModelsHelper(),
          const SizedBox(height: 16),
        ],
      ),
    );
  }
}

/// Header explaining the three-tier Autopilot model setup.
class _AutopilotModelsHeader extends StatelessWidget {
  const _AutopilotModelsHeader();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Text(
        'Configure which models the Autopilot (Ralph loop) uses for '
        'each role: the Worker does the bulk coding, the Oracle answers '
        'escalated questions, and Oracle Prime rescues when the Worker '
        'gets stuck.',
        style: text.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
