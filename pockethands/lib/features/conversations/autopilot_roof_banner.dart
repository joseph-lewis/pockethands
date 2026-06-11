// AutopilotRoofBanner — sticky banner pinned under the AppBar for autopilot loop chats.
//
// PRD §5.1/§5.5 (D4.1): sticky roof banner (collapsed) in loop ChatScreen pinned
// under AppBar:
//   - Status label + mini LinearProgressIndicator (% tracker)
//   - "iter N · branch" caption
//   - Chevron indicating expandable (D4.2 will add expand/collapse)
//   - Key: `autopilot-roof-banner-collapsed` for tests
//   - Composer usable throughout (banner is a sliver, not a modal)
//   - Only shown for loop chats (non-loop → no banner)
//   - Reuses data from RalphComposerStatusStrip (_onPush routing)

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/ralph_api.dart';
import 'ralph_composer_status_strip.dart';

/// Displays a sticky roof banner showing Autopilot loop status, progress bar,
/// and iter/branch info. Visible only for active Autopilot loops; hidden for
/// non-loop chats. The collapsed state shows a mini indicator with a chevron
/// to indicate expandability (D4.2 will add the expand/collapse logic).
class AutopilotRoofBanner extends ConsumerStatefulWidget {
  const AutopilotRoofBanner({
    super.key,
    required this.conversationId,
    required this.loopStatus,
  });

  /// The conversation id tied to this loop.
  final String conversationId;

  /// The live Ralph loop status from RalphComposerStatusStrip polling.
  /// When null or in a terminal state, the banner is not mounted.
  final RalphStatus? loopStatus;

  @override
  ConsumerState<AutopilotRoofBanner> createState() =>
      _AutopilotRoofBannerState();
}

class _AutopilotRoofBannerState extends ConsumerState<AutopilotRoofBanner> {
  @override
  Widget build(BuildContext context) {
    final s = widget.loopStatus;

    // Only show if a loop is live; reuse the same visibility logic as
    // RalphComposerStatusStrip so both hide/show in sync.
    if (!ralphStripVisibleForStatus(s)) {
      return const SizedBox.shrink();
    }

    // Extract progress from tracker — count [x] vs total tasks.
    // If the tracker is unavailable, show 0/0 (which renders as 0% progress).
    final trackerInfo = _parseTrackerProgress(s?.trackerDone, s?.trackerTotal);

    // Status label — use the status string from the loop.
    final statusLabel = _statusLabel(s?.status ?? 'unknown');

    // Iter info — "iter N"
    final iterInfo = _formatIterInfo(s);

    // Progress percentage — tasks done / total.
    final progress = trackerInfo.total > 0
        ? trackerInfo.done / trackerInfo.total
        : 0.0;

    return Container(
      // Key for widget tests to find this banner.
      key: const ValueKey('autopilot-roof-banner-collapsed'),
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Slim banner row: status + progress bar + iter/branch + chevron
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                // Status label (e.g., "Running", "Paused")
                SizedBox(
                  width: 80,
                  child: Text(
                    statusLabel,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: _statusColor(context, s?.status),
                        ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                // Mini progress bar
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Progress bar with rounded corners
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 4,
                          backgroundColor: Theme.of(context)
                              .colorScheme
                              .onSurface
                              .withValues(alpha: 0.12),
                          valueColor: AlwaysStoppedAnimation<Color>(
                            Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      // Iter caption — "iter N"
                      Text(
                        iterInfo,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurface
                                  .withValues(alpha: 0.7),
                            ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                // Chevron indicating expandable (D4.2)
                Icon(
                  Icons.expand_more,
                  size: 20,
                  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5),
                ),
              ],
            ),
          ),
          // Divider to separate from status pill / pending indicator below.
          Divider(
            height: 1,
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ],
      ),
    );
  }

  /// Parse tracker progress from the loop status. Returns done/total counts.
  /// If the loop has no tracker data, returns 0/0 (displays as 0% progress).
  static ({int done, int total}) _parseTrackerProgress(
    int? trackerDone,
    int? trackerTotal,
  ) {
    return (
      done: trackerDone ?? 0,
      total: trackerTotal ?? 0,
    );
  }

  /// Format the status verb into a user-friendly label.
  /// E.g., "running" → "Running", "paused_question" → "Paused".
  static String _statusLabel(String status) {
    switch (status.toLowerCase()) {
      case 'running':
        return 'Running';
      case 'paused_question':
      case 'paused_oracle_failures':
      case 'paused':
        return 'Paused';
      case 'blocked':
        return 'Blocked';
      case 'completed':
        return 'Completed';
      case 'failed':
        return 'Failed';
      case 'stopped':
        return 'Stopped';
      default:
        return 'Active';
    }
  }

  /// Return the color for the status label based on the status.
  static Color _statusColor(BuildContext context, String? status) {
    if (status == null) {
      return Theme.of(context).colorScheme.onSurface;
    }
    switch (status.toLowerCase()) {
      case 'blocked':
      case 'failed':
      case 'stopped':
        return Theme.of(context).colorScheme.error;
      case 'paused_question':
      case 'paused_oracle_failures':
      case 'paused':
        return Theme.of(context).colorScheme.tertiary;
      case 'running':
      case 'completed':
        return Theme.of(context).colorScheme.primary;
      default:
        return Theme.of(context).colorScheme.onSurface;
    }
  }

  /// Format "iter N" caption from loop status.
  /// E.g., "iter 5" or "iter 12".
  static String _formatIterInfo(RalphStatus? s) {
    final iter = s?.iterCurrent ?? 0;
    return 'iter $iter';
  }
}
