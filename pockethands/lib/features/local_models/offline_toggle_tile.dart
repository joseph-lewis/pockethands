// Offline-Ask PRD §4.6 / T-L7c (sub-step c1) — the per-project "Make available
// offline" toggle on the Project screen.
//
// Reads the account-scoped offline status (T-L7b registry) and drives
// evict-on-toggle-off through [OfflineProjectController]. The enable/download
// path is gated on the production repo-file source (T-L7c2): until that's
// wired the switch surfaces a "coming soon" note instead of pretending to
// download. The tile renders NOTHING when no account is active so it never
// touches the cache DB on signed-out surfaces.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';
import '../../core/cache/cache_scope.dart';
import 'offline_project_controller.dart';

/// "Make available offline" switch for a single project (`owner/repo`).
class OfflineToggleTile extends ConsumerWidget {
  const OfflineToggleTile({
    super.key,
    required this.fullName,
    this.gitProvider = 'github',
  });

  /// `owner/repo` identifier for the project this tile toggles.
  final String fullName;

  /// Git provider hosting [fullName]; part of the offline `repo_key`.
  final String gitProvider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // No active account ⇒ nothing offline-scoped to show, and we must not open
    // the per-account cache DB. Render nothing (keeps signed-out + existing
    // screen tests byte-for-byte unchanged).
    final accountId = ref.watch(activeAccountIdProvider);
    if (accountId == null) return const SizedBox.shrink();

    final repoKey =
        repoKeyForProject(gitProvider: gitProvider, fullName: fullName);
    final row = ref.watch(offlineProjectRowProvider(repoKey)).valueOrNull;
    final isAvailable = row != null;

    return SwitchListTile(
      key: const ValueKey('offline-toggle-tile'),
      secondary: const Icon(Icons.offline_bolt_outlined),
      title: const Text('Make available offline'),
      subtitle: Text(
        isAvailable
            ? 'Available offline • ${_fileSummary(row)}'
            : 'Read-only files on this device for offline ask',
      ),
      value: isAvailable,
      onChanged: (want) async {
        // Capture the messenger before any await (no context across an async
        // gap — use_build_context_synchronously).
        final messenger = ScaffoldMessenger.of(context);
        final controller = ref.read(offlineProjectControllerProvider);
        if (want) {
          if (!controller.canDownload) {
            messenger.showSnackBar(const SnackBar(
              content: Text('Offline download is coming soon.'),
            ));
            return;
          }
          // T-L7c2 wires the real repo-file download here.
          return;
        }
        await controller.disable(repoKey: repoKey);
        ref.invalidate(offlineProjectRowProvider(repoKey));
        messenger.showSnackBar(const SnackBar(
          content: Text('Removed offline files for this project.'),
        ));
      },
    );
  }

  /// "612 files • 18.4 MB" — a compact size summary for the subtitle.
  static String _fileSummary(OfflineProject row) {
    final files = row.fileCount;
    final size = row.bytes >= (1 << 20)
        ? '${(row.bytes / (1 << 20)).toStringAsFixed(1)} MB'
        : '${(row.bytes / 1024).toStringAsFixed(0)} KB';
    return '$files file${files == 1 ? '' : 's'} • $size';
  }
}
