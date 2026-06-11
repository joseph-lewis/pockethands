import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/installed_targets_provider.dart';

/// Shows an Open button when drift has a non-expired row for [repoId]+[accountId],
/// or an Install button otherwise. Updates reactively as the drift row changes.
class InstallDeployWidget extends ConsumerWidget {
  final String repoId;
  final String accountId;

  const InstallDeployWidget({
    super.key,
    required this.repoId,
    required this.accountId,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liveTarget = ref.watch(
      liveInstalledTargetProvider((repoId: repoId, accountId: accountId)),
    );

    return liveTarget.when(
      data: (target) {
        if (target != null) {
          return ElevatedButton(
            onPressed: () {},
            child: const Text('Open'),
          );
        }
        return ElevatedButton(
          onPressed: () {},
          child: const Text('Install'),
        );
      },
      loading: () => const CircularProgressIndicator(),
      error: (e, _) => Text('Error: $e'),
    );
  }
}
