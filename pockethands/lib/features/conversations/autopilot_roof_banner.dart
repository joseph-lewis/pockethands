// AutopilotRoofBanner — sticky banner pinned under the AppBar for autopilot loop chats.
//
// PRD §5.1/§5.2/§5.5 (D4.1 + D4.2): sticky roof banner in loop ChatScreen pinned
// under AppBar with two states:
// COLLAPSED (D4.1):
//   - Status label + mini LinearProgressIndicator (% tracker)
//   - "iter N" caption
//   - Chevron indicating expandable
//   - Key: `autopilot-roof-banner-collapsed` for tests
// EXPANDED (D4.2):
//   - Capped height (~55-70% of vertical), scrollable panel
//   - Progress bar + % + iter, tracker checklist
//   - Blocker reason (if present), tokens section, Stop button, "Open full report"
//   - Key: `autopilot-roof-banner-expanded` for tests
//   - Composer usable throughout (banner is a sliver, not a modal)
//   - Only shown for loop chats (non-loop → no banner)
//   - Reuses data from RalphComposerStatusStrip polling

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import '../../screens/ralph_progress_screen.dart';
import '../../services/ralph_api.dart';
import 'ralph_composer_status_strip.dart';

/// Displays a sticky roof banner showing Autopilot loop status, progress bar,
/// and iter info in collapsed state. Tapping expands to show full
/// analytics (progress, checklist, blocker reason, Stop action, "Open full report").
/// Visible only for active Autopilot loops; hidden for non-loop chats.
/// Keyboard-safe (reuses queued-banner approach).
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
  /// Tracks whether the banner is expanded or collapsed.
  bool _isExpanded = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.loopStatus;

    // Only show if a loop is live; reuse the same visibility logic as
    // RalphComposerStatusStrip so both hide/show in sync.
    if (!ralphStripVisibleForStatus(s)) {
      return const SizedBox.shrink();
    }

    // Show either collapsed or expanded panel based on state.
    if (_isExpanded) {
      return _buildExpandedPanel(context, s);
    } else {
      return _buildCollapsedBanner(context, s);
    }
  }

  /// Build the collapsed banner (D4.1) — slim indicator with chevron.
  Widget _buildCollapsedBanner(BuildContext context, RalphStatus? s) {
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

    return GestureDetector(
      onTap: () => setState(() => _isExpanded = true),
      child: Container(
        // Key for widget tests to find this banner.
        key: const ValueKey('autopilot-roof-banner-collapsed'),
        color: Theme.of(context).colorScheme.surface,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Slim banner row: status + progress bar + iter + chevron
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
                  // Chevron indicating expandable
                  Icon(
                    Icons.expand_more,
                    size: 20,
                    color: Theme.of(context)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.5),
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
      ),
    );
  }

  /// Build the expanded panel (D4.2) — analytics with progress, checklist, etc.
  /// Capped at ~55-70% of screen height, scrollable. Collapse reveals chat.
  Widget _buildExpandedPanel(BuildContext context, RalphStatus? s) {
    final screenHeight = MediaQuery.of(context).size.height;
    // Cap the expanded panel to ~60% of screen height (accounting for app bar + padding).
    final maxPanelHeight = screenHeight * 0.60;

    // Extract progress from tracker.
    final trackerInfo = _parseTrackerProgress(s?.trackerDone, s?.trackerTotal);
    final progress = trackerInfo.total > 0
        ? trackerInfo.done / trackerInfo.total
        : 0.0;
    final statusLabel = _statusLabel(s?.status ?? 'unknown');

    return Container(
      key: const ValueKey('autopilot-roof-banner-expanded'),
      color: Theme.of(context).colorScheme.surface,
      constraints: BoxConstraints(maxHeight: maxPanelHeight),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header row: collapse button + title
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    'Autopilot Analytics',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.expand_less),
                  iconSize: 20,
                  splashRadius: 16,
                  onPressed: () => setState(() => _isExpanded = false),
                  tooltip: 'Collapse',
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
          // Scrollable analytics panel
          Expanded(
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 1. Progress bar + status + %
                    _AnalyticsSection(
                      title: 'Progress',
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                '${(progress * 100).toStringAsFixed(0)}%',
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: _statusColor(context, s?.status),
                                    ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(2),
                                  child: LinearProgressIndicator(
                                    value: progress,
                                    minHeight: 6,
                                    backgroundColor: Theme.of(context)
                                        .colorScheme
                                        .onSurface
                                        .withValues(alpha: 0.12),
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                      Theme.of(context).colorScheme.primary,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '$statusLabel · iter ${s?.iterCurrent ?? 0}',
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurface
                                      .withValues(alpha: 0.7),
                                ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // 2. Tracker checklist (done/total)
                    _AnalyticsSection(
                      title: 'Tasks',
                      child: Text(
                        '${trackerInfo.done} / ${trackerInfo.total} tasks completed',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    const SizedBox(height: 12),

                    // 3. Blocker reason (if blocked)
                    if (s?.blockedReason != null &&
                        s!.blockedReason!.isNotEmpty) ...[
                      _AnalyticsSection(
                        title: 'Blocker',
                        child: Text(
                          s.blockedReason!,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: Theme.of(context).colorScheme.error,
                              ),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],

                    // 4. Tokens section placeholder (D6 integration will add real tokens)
                    _AnalyticsSection(
                      title: 'Tokens',
                      child: Text(
                        'Loading…',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
                    const SizedBox(height: 12),

                    // 5. Action buttons: Stop + Open full report
                    Row(
                      children: [
                        ElevatedButton.icon(
                          onPressed: () => _handleStop(s?.loopId),
                          icon: const Icon(Icons.stop_circle_outlined),
                          label: const Text('Stop'),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: () => _handleOpenFullReport(s?.loopId),
                          icon: const Icon(Icons.open_in_new),
                          label: const Text('Full Report'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Handle Stop action — POST /ralph/stop.
  Future<void> _handleStop(String? loopId) async {
    if (loopId == null) return;

    final api = ref.read(ralphApiProvider);
    final serverConfig = ref.read(serverConfigProvider);

    try {
      await api.stop(baseUrl: serverConfig.baseUrl, projectId: loopId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Autopilot stopped')),
        );
        // Optionally collapse the banner after stop.
        setState(() => _isExpanded = false);
      }
    } on RalphApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to stop: ${e.message}')),
        );
      }
    }
  }

  /// Handle "Open full report" — navigate to RalphProgressScreen.
  void _handleOpenFullReport(String? loopId) {
    if (loopId == null) return;
    // Navigate to RalphProgressScreen with the loop id.
    Navigator.of(context).pushNamed(
      RalphProgressScreen.routeName,
      arguments: {'projectId': loopId},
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
  /// NOTE: Branch information is not currently available in RalphStatus.
  /// If added to the status model in a future update, it could be shown here.
  static String _formatIterInfo(RalphStatus? s) {
    final iter = s?.iterCurrent ?? 0;
    return 'iter $iter';
  }
}

/// A labeled section in the expanded analytics panel.
class _AnalyticsSection extends StatelessWidget {
  const _AnalyticsSection({
    required this.title,
    required this.child,
  });

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Theme.of(context)
                    .colorScheme
                    .onSurface
                    .withValues(alpha: 0.6),
                fontWeight: FontWeight.w600,
              ),
        ),
        const SizedBox(height: 4),
        child,
      ],
    );
  }
}
