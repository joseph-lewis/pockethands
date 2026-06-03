// RalphStatusTile — compact project-home tile for a Ralph loop
// (PRD §6.4 / §6.5 inventory row "lib/widgets/ralph_status_tile.dart",
// tracker T-RP-K4).
//
// What this widget ships:
//   - A small Card the project's home screen drops in. It polls
//     `GET /ralph/status` on a ≥10s cadence and updates live.
//   - When a loop exists it renders the §6.4 mock's compact tile:
//     a status icon + "Ralph <verb> <suffix>", a one-line summary
//     ("M/N tasks ✓ — iter K — 4h 23m"), the last commit message,
//     and a thin tracker progress bar.
//   - A subtle "+N queued" badge when the queue has pending entries
//     (PRD §6.4: "If queue has pending entries, shows a subtle
//     '+3 queued' badge"). The badge is its own tap-target when an
//     `onOpenQueue` callback is supplied.
//   - When there is NO loop (server 404 → RalphApiException) or the
//     loop is in an explicit idle state, the tile collapses to
//     `SizedBox.shrink()` so the home screen stays clean.
//
// Navigation is callback-driven (`onTap` opens the dashboard,
// `onOpenQueue` opens the queue screen) rather than hard-wired to
// go_router: this widget is the thing that *wires* the K3.x screens
// into the home screen, and the host owns those route choices.
//
// Helper functions (`_statusChrome`, `_fmtDuration`) intentionally
// mirror `ralph_dashboard_screen.dart` rather than being extracted to
// a shared file — T-RP-K4 stays narrowly scoped and does not refactor
// the sibling screen.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/server/server_config.dart';
import '../services/ralph_api.dart';

/// How often [RalphStatusTile] re-polls `GET /ralph/status`.
/// Provider-scoped so widget tests can pin it to "effectively never"
/// and observe only the initial poll. PRD §6.4 / T-RP-K4 specify a
/// ≥10s cadence for the status tile.
final ralphStatusTilePollIntervalProvider =
    Provider<Duration>((_) => const Duration(seconds: 10));

/// Compact home-screen tile for one project's Ralph loop.
class RalphStatusTile extends ConsumerStatefulWidget {
  const RalphStatusTile({
    super.key,
    required this.projectId,
    this.title,
    this.onTap,
    this.onOpenQueue,
  });

  /// Stable key for the rendered tile Card — used by host layouts and
  /// widget tests to assert presence / absence.
  static const Key tileKey = Key('ralph-status-tile');

  /// The project whose loop this tile tracks. Forwarded verbatim to
  /// every `/ralph/status` call.
  final String projectId;

  /// Shown after the status verb in the title (typically the branch
  /// suffix). Falls back to the loop id, then [projectId].
  final String? title;

  /// Opens the full Ralph dashboard (T-RP-K3). When null the tile is
  /// non-interactive (no ripple, no chevron).
  final VoidCallback? onTap;

  /// Opens the queue management screen (T-RP-K3.3). When supplied the
  /// "+N queued" badge becomes its own tap-target.
  final VoidCallback? onOpenQueue;

  @override
  ConsumerState<RalphStatusTile> createState() => _RalphStatusTileState();
}

class _RalphStatusTileState extends ConsumerState<RalphStatusTile> {
  Timer? _timer;
  RalphStatus? _status;

  @override
  void initState() {
    super.initState();
    final interval = ref.read(ralphStatusTilePollIntervalProvider);
    _timer = Timer.periodic(interval, (_) => unawaited(_poll()));
    unawaited(_poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  Future<void> _poll() async {
    if (!mounted) return;
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      final s = await api.status(
        baseUrl: baseUrl,
        projectId: widget.projectId,
      );
      if (!mounted) return;
      setState(() => _status = s);
    } on RalphApiException {
      // No loop (404) or a transient blip: keep the last known status
      // so the tile never flickers away mid-poll. A genuine "no loop"
      // just means `_status` was never populated → the tile stays
      // collapsed (see [build]).
    }
  }

  /// Whether [s] represents a real loop worth surfacing. An empty loop
  /// id or an explicit idle marker collapses the tile; any other status
  /// (including a novel one — PRD §5.4.1 says the vocabulary is
  /// open-ended) renders.
  bool _shouldShow(RalphStatus s) {
    if (s.loopId.isEmpty) return false;
    const idle = <String>{'', 'idle', 'none', 'no_loop'};
    return !idle.contains(s.status);
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    if (s == null || !_shouldShow(s)) return const SizedBox.shrink();

    final chrome = _statusChrome(s.status);
    final suffix = widget.title ??
        (s.loopId.isNotEmpty ? s.loopId : widget.projectId);
    final lastCommit = s.lastCommitMsg;
    final progress =
        s.trackerTotal > 0 ? s.trackerDone / s.trackerTotal : 0.0;

    return Card(
      key: RalphStatusTile.tileKey,
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(chrome.icon, color: chrome.color, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Autopilot ${chrome.verb} $suffix',
                      key: const Key('ralph-status-tile-title'),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (s.queuePendingCount > 0) ...<Widget>[
                    const SizedBox(width: 8),
                    _QueuedBadge(
                      count: s.queuePendingCount,
                      onTap: widget.onOpenQueue,
                    ),
                  ],
                  if (widget.onTap != null) ...<Widget>[
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right,
                      size: 20,
                      color: Theme.of(context).colorScheme.outline,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Text(
                _summaryLine(s),
                key: const Key('ralph-status-tile-summary'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (lastCommit != null && lastCommit.isNotEmpty) ...<Widget>[
                const SizedBox(height: 2),
                Text(
                  'Last: "$lastCommit"',
                  key: const Key('ralph-status-tile-last'),
                  style: Theme.of(context).textTheme.bodySmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  key: const Key('ralph-status-tile-bar'),
                  value: progress,
                  minHeight: 4,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _summaryLine(RalphStatus s) {
    final tasks = '${s.trackerDone}/${s.trackerTotal} tasks ✓';
    final iter = 'iter ${s.iterCurrent}';
    final runtime = _fmtDuration(s.runtimeSeconds);
    return '$tasks — $iter — $runtime';
  }
}

// ─── Queued badge ───────────────────────────────────────────────────

/// A subtle "+N queued" chip. Becomes a tap-target when [onTap] is set.
class _QueuedBadge extends StatelessWidget {
  const _QueuedBadge({required this.count, this.onTap});

  final int count;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chip = Container(
      key: const Key('ralph-status-tile-queued-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        '+$count queued',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: scheme.onSecondaryContainer,
        ),
      ),
    );
    if (onTap == null) return chip;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: chip,
    );
  }
}

// ─── Shared helpers ─────────────────────────────────────────────────

/// Colour / icon / verb for a `/status` status string. Unknown values
/// fall through to a neutral robot chip so a new server status never
/// crashes the tile (PRD §5.4.1 — the status vocabulary is open-ended).
({Color color, IconData icon, String verb}) _statusChrome(String status) {
  switch (status) {
    case 'running':
      return (
        color: Colors.green,
        icon: Icons.play_circle_fill,
        verb: 'running on',
      );
    case 'waiting_for_network':
      return (
        color: Colors.blue,
        icon: Icons.wifi_off,
        verb: 'waiting (offline) on',
      );
    case 'paused_question':
      return (
        color: Colors.amber.shade800,
        icon: Icons.help,
        verb: 'paused on',
      );
    case 'awaiting_human':
      // Phase 5 async escalation: the loop has halted on a below-threshold
      // in-loop question and is waiting for the human to answer (in chat or
      // on the dashboard). Surface it distinctly from a generic pause so the
      // composer status strip reflects `awaiting_human` while paused.
      return (
        color: Colors.amber.shade800,
        icon: Icons.front_hand,
        verb: 'awaiting you on',
      );
    case 'paused_thrash':
      return (color: Colors.red, icon: Icons.error, verb: 'stalled on');
    case 'completed':
      return (
        color: Colors.green,
        icon: Icons.check_circle,
        verb: 'finished',
      );
    case 'blocked':
      return (color: Colors.red, icon: Icons.block, verb: 'blocked on');
    case 'stopped':
      return (color: Colors.grey, icon: Icons.stop_circle, verb: 'stopped on');
    default:
      return (color: Colors.grey, icon: Icons.smart_toy, verb: 'on');
  }
}

/// "4h 23m" / "23m 10s" / "10s" — compact, never shows seconds once the
/// duration crosses an hour.
String _fmtDuration(int seconds) {
  if (seconds <= 0) return '0s';
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  final parts = <String>[];
  if (h > 0) parts.add('${h}h');
  if (m > 0) parts.add('${m}m');
  if (h == 0 && (s > 0 || parts.isEmpty)) parts.add('${s}s');
  return parts.join(' ');
}
