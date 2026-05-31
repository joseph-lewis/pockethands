// RalphComposerStatusStrip — compact inline Ralph loop status strip mounted
// in the chat composer (PRD §3.1, Phase 1 tracker line "Mount a compact
// inline Ralph status strip (reuse RalphStatusTile) in the composer area").
//
// What this widget ships:
//   - It REUSES [RalphStatusTile] for the live status display (status verb,
//     "M/N tasks ✓ — iter K — runtime", last-commit line, tracker bar). The
//     tile self-polls `GET /ralph/status`; this strip polls the same endpoint
//     only to gate its own visibility + action row.
//   - Below the tile it adds the three composer affordances the PRD §3.1
//     mock calls for: **Stream** (opens the live SSE viewer), **View PRD**,
//     and **Stop** (stops the loop via `RalphApi.stop`).
//   - The whole strip is shown ONLY when a loop is live for this
//     conversation; terminal / idle states collapse it to
//     `SizedBox.shrink()` so the composer stays clean.
//
// "View PRD" note: the dedicated PRD markdown sheet is built in Phase 3
// (tracker T20 persists the synthesized PRD + T21 wires the sheet). Until the
// PRD is persisted + fetchable, this affordance routes to the loop's progress
// detail screen — the closest existing "what is this loop building" surface.
// Phase 3 swaps in the markdown sheet without changing this strip's contract.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/server/server_config.dart';
import '../../screens/ralph_dashboard_screen.dart';
import '../../screens/ralph_progress_screen.dart';
import '../../screens/ralph_stream_screen.dart';
import '../../services/ralph_api.dart';
import '../../widgets/ralph_status_tile.dart';

/// Whether the composer strip (status tile + Stream / View-PRD / Stop) should
/// be shown for [s]. The strip surfaces only a LIVE loop: an absent status, an
/// empty loop id, or a terminal / idle status all collapse it. Kept as a pure
/// top-level function so the "shown only when a loop is running" contract is
/// unit-testable without standing up the widget. The status vocabulary is
/// open-ended (PRD §5.4.1), so we hide on a known-terminal denylist rather than
/// allowlisting "running" — a novel active status still surfaces the strip.
bool ralphStripVisibleForStatus(RalphStatus? s) {
  if (s == null || s.loopId.isEmpty) return false;
  const hidden = <String>{'', 'idle', 'none', 'no_loop', 'completed', 'stopped'};
  return !hidden.contains(s.status);
}

/// Compact inline Ralph status strip for the composer of one conversation.
class RalphComposerStatusStrip extends ConsumerStatefulWidget {
  const RalphComposerStatusStrip({super.key, required this.conversationId});

  /// Stable key for the rendered strip — used by host layouts and widget
  /// tests to assert presence / absence.
  static const Key stripKey = ValueKey('ralph-composer-status-strip');

  /// The conversation whose Ralph loop this strip tracks. On the Pockethands
  /// side the conversation id IS the Ralph project id, so it is forwarded
  /// verbatim as `projectId` to every Ralph API call.
  final String conversationId;

  @override
  ConsumerState<RalphComposerStatusStrip> createState() =>
      _RalphComposerStatusStripState();
}

class _RalphComposerStatusStripState
    extends ConsumerState<RalphComposerStatusStrip> {
  Timer? _timer;
  RalphStatus? _status;
  bool _stopping = false;

  @override
  void initState() {
    super.initState();
    // Reuse the status-tile cadence provider so a single test override pins
    // both this strip and the embedded tile to "effectively never".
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
        projectId: widget.conversationId,
      );
      if (!mounted) return;
      setState(() => _status = s);
    } on RalphApiException catch (e) {
      if (!mounted) return;
      // A 404 is authoritative: the server has no loop for this conversation
      // (it stopped, completed, or never started), so collapse the strip — the
      // task requires it to show ONLY while a loop is live. Any other failure
      // (network blip, 5xx, statusCode 0) is transient: keep the last known
      // status so the strip doesn't flicker. If we never saw a loop, `_status`
      // is already null → the strip stays collapsed.
      if (e.statusCode == 404) {
        setState(() => _status = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    if (!ralphStripVisibleForStatus(s)) return const SizedBox.shrink();

    return Padding(
      key: RalphComposerStatusStrip.stripKey,
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // Reuse the home-screen tile for the live status display. Tapping it
          // opens the full Ralph dashboard.
          RalphStatusTile(
            projectId: widget.conversationId,
            onTap: () => _openDashboard(context),
          ),
          const SizedBox(height: 2),
          _ActionRow(
            stopping: _stopping,
            onStream: () => _openStream(context),
            onViewPrd: () => _openPrd(context),
            onStop: () => _stop(context),
          ),
        ],
      ),
    );
  }

  void _openDashboard(BuildContext context) {
    GoRouter.of(context).pushNamed(
      RalphDashboardScreen.routeName,
      pathParameters: <String, String>{'projectId': widget.conversationId},
    );
  }

  void _openStream(BuildContext context) {
    GoRouter.of(context).pushNamed(
      RalphStreamScreen.routeName,
      pathParameters: <String, String>{'projectId': widget.conversationId},
    );
  }

  void _openPrd(BuildContext context) {
    // Phase 1 interim: the dedicated PRD markdown sheet lands in Phase 3
    // (T20 persists the PRD, T21 wires the sheet). Route to the loop's
    // progress detail until then (see file-header note).
    GoRouter.of(context).pushNamed(
      RalphProgressScreen.routeName,
      pathParameters: <String, String>{'projectId': widget.conversationId},
    );
  }

  Future<void> _stop(BuildContext context) async {
    if (_stopping) return;
    setState(() => _stopping = true);
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await api.stop(baseUrl: baseUrl, projectId: widget.conversationId);
      if (!mounted) return;
      messenger?.showSnackBar(
        const SnackBar(content: Text('Stopping Ralph loop…')),
      );
      // Refresh so the strip reflects the new (stopping/stopped) status.
      await _poll();
    } on RalphApiException catch (e) {
      if (!mounted) return;
      messenger?.showSnackBar(
        SnackBar(content: Text('Could not stop the loop: ${e.message}')),
      );
    } finally {
      if (mounted) setState(() => _stopping = false);
    }
  }
}

/// The Stream / View-PRD / Stop action row beneath the status tile.
class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.stopping,
    required this.onStream,
    required this.onViewPrd,
    required this.onStop,
  });

  final bool stopping;
  final VoidCallback onStream;
  final VoidCallback onViewPrd;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: <Widget>[
        Expanded(
          child: TextButton.icon(
            key: const ValueKey('ralph-strip-stream'),
            onPressed: onStream,
            icon: const Icon(Icons.stream, size: 18),
            label: const Text('Stream'),
          ),
        ),
        Expanded(
          child: TextButton.icon(
            key: const ValueKey('ralph-strip-view-prd'),
            onPressed: onViewPrd,
            icon: const Icon(Icons.description_outlined, size: 18),
            label: const Text('View PRD'),
          ),
        ),
        Expanded(
          child: TextButton.icon(
            key: const ValueKey('ralph-strip-stop'),
            onPressed: stopping ? null : onStop,
            icon: stopping
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(Icons.stop_circle_outlined, size: 18, color: scheme.error),
            label: Text(
              'Stop',
              style: TextStyle(color: stopping ? null : scheme.error),
            ),
          ),
        ),
      ],
    );
  }
}
