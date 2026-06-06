// DynamicWorkflowTile — the in-chat live progress surface for a Dynamic
// Workflow run (Dynamic Workflows PRD §3.3, T-DW5).
//
// A `run_workflow` fan-out (50–110 cheap workers, minutes long) would feel
// hung on a phone without a live surface (§3.3). This tile reuses the
// Autopilot status-strip cadence ([RalphComposerStatusStrip] /
// [RalphStatusTile]): it self-polls `GET /api/v1/workflows/{runId}/progress`
// every 2s (the §3.3 cadence) via [DynamicWorkflowProgressApi] and renders:
//   - the current stage (Decomposing / Fanning out / Synthesizing),
//   - a worker progress bar (`workersDone / totalAgents`; indeterminate until
//     the decompose fixes the worker count),
//   - OK vs. failed worker counts,
//   - elapsed wall-clock + live token burn.
// On completion it collapses to a one-line summary ("Fanned out 100 workers ·
// 98 OK · 2 failed · 4m 12s") — the synthesized final answer lands as a normal
// assistant message in the chat (handled by the chat screen, NOT here; only the
// final answer leaves the engine — §3.3).
//
// The client supplies its own validated [runId] before the blocking POST
// returns (the bridge contract, §3.3), so the tile can poll immediately. NO
// token streaming (bridge GOLDEN RULE / §6) — poll-only, exactly like the
// bridge's own dashboard.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import '../../services/dynamic_workflow_progress.dart';

/// How often [DynamicWorkflowTile] re-polls the progress endpoint. The §3.3
/// cadence is 2s. Provider-scoped so widget tests can pin it to "effectively
/// never" and observe only the initial poll (mirrors
/// [ralphStatusTilePollIntervalProvider]).
final dynamicWorkflowTilePollIntervalProvider =
    Provider<Duration>((_) => const Duration(seconds: 2));

/// In-chat live tile tracking one Dynamic Workflow run to completion.
class DynamicWorkflowTile extends ConsumerStatefulWidget {
  const DynamicWorkflowTile({super.key, required this.runId});

  /// Stable key for the rendered tile Card — used by host layouts and widget
  /// tests to assert presence.
  static const Key tileKey = ValueKey('dynamic-workflow-tile');

  /// The validated run id captured at launch (§3.3). Forwarded verbatim to
  /// every progress poll.
  final String runId;

  @override
  ConsumerState<DynamicWorkflowTile> createState() =>
      _DynamicWorkflowTileState();
}

class _DynamicWorkflowTileState extends ConsumerState<DynamicWorkflowTile> {
  Timer? _timer;
  DynamicWorkflowProgress? _progress;

  @override
  void initState() {
    super.initState();
    final interval = ref.read(dynamicWorkflowTilePollIntervalProvider);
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
    final api = ref.read(dynamicWorkflowProgressApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      final p = await api.progress(baseUrl: baseUrl, runId: widget.runId);
      if (!mounted) return;
      setState(() => _progress = p);
      // Once the run is terminal there is nothing left to poll — stop the
      // timer so a finished tile doesn't keep hitting the server.
      if (p.finished) {
        _timer?.cancel();
        _timer = null;
      }
    } on DynamicWorkflowApiException {
      // A transient blip (network, 5xx) or a not-yet-registered run: keep the
      // last known snapshot so the tile doesn't flicker. The tile always shows
      // (the run was launched explicitly) — a null snapshot renders "Starting…".
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _progress;
    final scheme = Theme.of(context).colorScheme;

    return Card(
      key: DynamicWorkflowTile.tileKey,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: p == null
            ? _starting(context)
            : p.finished
                ? _summary(context, p, scheme)
                : _running(context, p, scheme),
      ),
    );
  }

  // ── Pre-first-poll placeholder ──────────────────────────────────────

  Widget _starting(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: <Widget>[
        Icon(Icons.hub, color: scheme.primary, size: 20),
        const SizedBox(width: 8),
        const Expanded(
          child: Text(
            'Starting Dynamic Workflow…',
            key: ValueKey('dynamic-workflow-tile-stage'),
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ],
    );
  }

  // ── Live (running) layout ───────────────────────────────────────────

  Widget _running(
    BuildContext context,
    DynamicWorkflowProgress p,
    ColorScheme scheme,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final counts = p.totalAgents > 0
        ? '${p.workersDone}/${p.totalAgents} workers'
        : 'workers pending';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.hub, color: scheme.primary, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Dynamic Workflow · ${p.stage.label}',
                key: const ValueKey('dynamic-workflow-tile-stage'),
                style: const TextStyle(fontWeight: FontWeight.w600),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Text(counts, style: textTheme.bodySmall),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            key: const ValueKey('dynamic-workflow-tile-bar'),
            value: p.progress, // null → indeterminate while decomposing.
            minHeight: 4,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '${p.workersOk} OK · ${p.workersFailed} failed',
                key: const ValueKey('dynamic-workflow-tile-counts'),
                style: textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            Text(
              '${_fmtElapsed(p.elapsedSec)} · ${_fmtTokens(p.tokensSoFar)} tok',
              key: const ValueKey('dynamic-workflow-tile-meta'),
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ── Terminal (collapsed) summary ────────────────────────────────────

  Widget _summary(
    BuildContext context,
    DynamicWorkflowProgress p,
    ColorScheme scheme,
  ) {
    final ok = !p.failed;
    return Row(
      children: <Widget>[
        Icon(
          ok ? Icons.check_circle : Icons.error,
          color: ok ? Colors.green : scheme.error,
          size: 20,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            summaryLine(p),
            key: const ValueKey('dynamic-workflow-tile-summary'),
            style: Theme.of(context).textTheme.bodyMedium,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// The collapsed one-line summary for a finished run (PRD §3.3 example
/// "Fanned out 100 workers · 98 OK · 2 retried · 4m12s"). Top-level + pure so
/// it is trivially unit-testable. A failed run leads with "Workflow failed".
String summaryLine(DynamicWorkflowProgress p) {
  final n = p.totalAgents > 0 ? p.totalAgents : p.workersDone;
  final lead = p.failed
      ? 'Workflow failed'
      : 'Fanned out $n worker${n == 1 ? '' : 's'}';
  return '$lead · ${p.workersOk} OK · ${p.workersFailed} failed · '
      '${_fmtElapsed(p.elapsedSec)}';
}

/// "4m 12s" / "23m 10s" / "10s" — compact, never shows seconds once the
/// duration crosses an hour (mirrors the Autopilot tile's formatter).
String _fmtElapsed(int seconds) {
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

/// Compact token count: "850" / "12.4k" / "1.2M" so the live burn fits the
/// one-line meta row without overflowing on a phone.
String _fmtTokens(int tokens) {
  if (tokens < 1000) return '$tokens';
  if (tokens < 1000000) {
    final k = tokens / 1000.0;
    return '${k.toStringAsFixed(k >= 100 ? 0 : 1)}k';
  }
  final mm = tokens / 1000000.0;
  return '${mm.toStringAsFixed(mm >= 100 ? 0 : 1)}M';
}
