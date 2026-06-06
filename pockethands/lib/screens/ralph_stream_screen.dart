// RalphStreamScreen — the live SSE pane viewer (PRD §6.1, tracker
// T-RP-K3.2).
//
// What this screen ships:
//   - Opens a Server-Sent-Events connection to
//     `GET /ralph/stream?duration_sec=1800&interval_sec=3&lines=120`
//     when the screen enters the foreground (PRD §6.1).
//   - An append-only, monospaced log view that auto-scrolls to the
//     bottom as new content arrives, and pauses auto-scroll the moment
//     the user drags the list (a "Jump to latest" button resumes it).
//   - Renders every `RalphStreamEvent` variant:
//       header    → a rich card with iter #, `M/N tasks complete`, and
//                   the first-unchecked task.
//       lines     → appended as a monospace block (already server-diffed
//                   — the client concatenates naively, never dedupes).
//       footer    → an iter-divider carrying the exit marker.
//       rollover  → CLEARS the log; a queue-advance rollover also shows a
//                   "✅ previous PRD done → starting <slug> 📋" banner.
//       heartbeat → updates the "live" indicator in the status strip.
//       extension → a green "📈 productive — extension granted" banner,
//                   or a red "💀 productivity check failed" banner.
//       end       → an end-of-stream banner.
//   - Closes the SSE connection cleanly on screen pop, app background,
//     and an explicit Stop tap (the server SIGTERMs `ralph_stream.sh`).
//
// CRITICAL UX rule (PRD §7.5): this screen NEVER shows "stuck" UI just
// because an iter has been running > 30 min — iters can legitimately run
// up to 90 min under the smart-extension watchdog. Hang-like (red) UI is
// shown ONLY for a genuine hang signal: an `extension` event with
// `decision == "denied"`, or a `footer` whose `exit_marker` is
// `RALPH_HANG`. Time-based "stuck" rendering is deliberately absent.
// (The `/status`-derived signals — `paused_thrash` / `blocked` /
// `awaiting_human` — are surfaced by the dashboard, T-RP-K3/K4.)

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/server/server_config.dart';
import '../services/ralph_api.dart';
import '../widgets/origin_badge.dart';

/// Opens an SSE stream and resolves once the connection is established
/// (a 404/429 surfaces as a thrown [RalphApiException] before any event).
/// Injected by tests; production uses [RalphApi.stream].
typedef RalphStreamOpener = Future<Stream<RalphStreamEvent>> Function();

/// Full-screen live viewer of one project's currently-running Ralph iter.
class RalphStreamScreen extends ConsumerStatefulWidget {
  const RalphStreamScreen({
    super.key,
    required this.projectId,
    this.title,
    this.ideLabel,
    this.streamOpener,
  });

  /// Route path / name — registered in `app.dart` (PRD §6 Phase 1 / T04).
  /// `projectId` (= conversation id) rides as a path segment (same
  /// convention as `ChatScreen.routePath`).
  static const String routePath = '/ralph/stream/:projectId';
  static const String routeName = 'ralph-stream';

  /// The project whose live loop this screen streams.
  final String projectId;

  /// Shown after "Ralph live: " in the app bar (typically the branch
  /// suffix). Falls back to [projectId].
  final String? title;

  /// IDE label when this loop was launched from a desktop IDE (Remote
  /// Autopilot Launch §5 #2). When set, the header badges "Launched from
  /// `<IDE>`".
  final String? ideLabel;

  /// Test seam — when supplied, the screen consumes this stream instead
  /// of opening one via [RalphApi.stream]. Production leaves it null.
  final RalphStreamOpener? streamOpener;

  @override
  ConsumerState<RalphStreamScreen> createState() => _RalphStreamScreenState();
}

class _RalphStreamScreenState extends ConsumerState<RalphStreamScreen>
    with WidgetsBindingObserver {
  final ScrollController _scrollController = ScrollController();
  final List<_StreamItem> _items = <_StreamItem>[];

  StreamSubscription<RalphStreamEvent>? _subscription;
  RalphApiException? _error;
  RalphStreamHeartbeat? _lastHeartbeat;
  bool _connecting = true;
  bool _ended = false;
  String? _endReason;

  /// True once a genuine hang signal arrived (denied extension or a
  /// `RALPH_HANG` footer) — see the §7.5 note in the file header. NEVER
  /// set from elapsed time.
  bool _hangLike = false;

  /// Auto-scroll is paused while the user is reading earlier output.
  bool _paused = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_connect());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_subscription?.cancel());
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Close the SSE connection when the app is backgrounded (the server
    // reaps the `ralph_stream.sh` subprocess on disconnect); reconnect
    // when it returns to the foreground.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _disconnect();
    } else if (state == AppLifecycleState.resumed) {
      if (_subscription == null && !_ended && _error == null) {
        unawaited(_connect());
      }
    }
  }

  // ── Connection lifecycle ──────────────────────────────────────────

  Future<Stream<RalphStreamEvent>> _defaultOpener() {
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    // duration / interval / lines per the T-RP-K3.2 task spec.
    return api.stream(
      baseUrl: baseUrl,
      projectId: widget.projectId,
      durationSec: 1800,
      intervalSec: 3,
      lines: 120,
    );
  }

  Future<void> _connect() async {
    if (!mounted) return;
    setState(() {
      _connecting = true;
      _error = null;
    });
    final Stream<RalphStreamEvent> stream;
    try {
      stream = await (widget.streamOpener ?? _defaultOpener)();
    } on RalphApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _connecting = false;
        _error = e;
      });
      return;
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _connecting = false;
        _error = RalphApiException(0, 'Could not open the stream: $e');
      });
      return;
    }
    if (!mounted) {
      // The screen was disposed while the connection was opening.
      unawaited(stream.listen(null).cancel());
      return;
    }
    setState(() => _connecting = false);
    _subscription = stream.listen(
      _onEvent,
      onError: (Object e) {
        if (!mounted) return;
        setState(() {
          _error = e is RalphApiException ? e : RalphApiException(0, '$e');
        });
      },
      onDone: () {
        if (!mounted) return;
        _subscription = null;
        if (!_ended) {
          setState(() {
            _ended = true;
            _endReason ??= 'disconnected';
          });
        }
      },
      cancelOnError: false,
    );
  }

  void _disconnect() {
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  // ── Event handling ────────────────────────────────────────────────

  void _onEvent(RalphStreamEvent event) {
    if (!mounted) return;
    setState(() {
      switch (event) {
        case RalphStreamHeader():
          _items.add(_HeaderItem(event));
        case RalphStreamLines():
          _items.add(_LinesItem(event.text));
        case RalphStreamFooter():
          if (event.exitMarker == 'RALPH_HANG') _hangLike = true;
          _items.add(_FooterItem(event));
        case RalphStreamRollover():
          // A rollover starts a fresh iter — clear the log so the new
          // iter's output isn't visually glued onto the old one.
          _items.clear();
          if (event.reason == 'queue_advance') {
            _items.add(_RolloverItem(event));
          }
        case RalphStreamHeartbeat():
          _lastHeartbeat = event;
        case RalphStreamExtension():
          if (!event.granted) _hangLike = true;
          _items.add(_ExtensionItem(event));
        case RalphStreamEnd():
          _ended = true;
          _endReason = event.reason;
          _items.add(_EndItem(event.reason));
        case RalphStreamUnknown():
          // A server-side event the client doesn't model yet — ignore.
          break;
      }
    });
    _scheduleAutoScroll();
  }

  void _scheduleAutoScroll() {
    if (_paused) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _paused || !_scrollController.hasClients) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    });
  }

  // ── Actions ───────────────────────────────────────────────────────

  Future<void> _stop() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stop the Autopilot loop?'),
        content: const Text(
          'The current iter finishes, then the loop exits. The live '
          'stream will close.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Stop'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      await api.stop(
        baseUrl: baseUrl,
        projectId: widget.projectId,
        graceful: true,
      );
      if (!mounted) return;
      _disconnect();
      setState(() {
        _ended = true;
        _endReason = 'loop_stopped';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Stop requested — loop will exit.')),
      );
    } on RalphApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not stop the loop: ${e.message}')),
      );
    }
  }

  void _resumeAutoScroll() {
    setState(() => _paused = false);
    _scheduleAutoScroll();
  }

  // ── Build ─────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final titleSuffix = widget.title ?? widget.projectId;
    final ideLabel = widget.ideLabel;
    final showStop = !_ended && _error == null;
    return Scaffold(
      appBar: AppBar(
        title: (ideLabel != null && ideLabel.isNotEmpty)
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Autopilot live: $titleSuffix',
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  OriginBadge(ide: ideLabel, compact: true),
                ],
              )
            : Text(
                'Autopilot live: $titleSuffix',
                overflow: TextOverflow.ellipsis,
              ),
        actions: <Widget>[
          if (showStop)
            IconButton(
              key: const Key('ralph-stream-stop'),
              icon: const Icon(Icons.stop_circle),
              tooltip: 'Stop the loop',
              onPressed: () => unawaited(_stop()),
            ),
        ],
      ),
      floatingActionButton: _paused
          ? FloatingActionButton.extended(
              key: const Key('ralph-stream-jump'),
              onPressed: _resumeAutoScroll,
              icon: const Icon(Icons.arrow_downward),
              label: const Text('Jump to latest'),
            )
          : null,
      body: Column(
        children: <Widget>[
          _StatusStrip(
            connecting: _connecting,
            ended: _ended,
            endReason: _endReason,
            error: _error,
            hangLike: _hangLike,
            heartbeat: _lastHeartbeat,
          ),
          Expanded(child: _buildBody(context)),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_error != null && _items.isEmpty) {
      return _ErrorState(
        key: const Key('ralph-stream-error'),
        message: _error!.message,
        onRetry: () => unawaited(_connect()),
      );
    }
    if (_items.isEmpty) {
      return Center(
        key: const Key('ralph-stream-waiting'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (!_ended) const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              _ended
                  ? 'Stream ended before any output arrived.'
                  : 'Waiting for the first pane capture…',
            ),
          ],
        ),
      );
    }
    return NotificationListener<ScrollStartNotification>(
      onNotification: (notification) {
        // A drag (not a programmatic jump) means the user is reading
        // earlier output — pause auto-scroll until they tap "Jump".
        if (notification.dragDetails != null && !_paused) {
          setState(() => _paused = true);
        }
        return false;
      },
      child: ListView.builder(
        key: const Key('ralph-stream-log'),
        controller: _scrollController,
        padding: const EdgeInsets.all(12),
        itemCount: _items.length,
        itemBuilder: (context, index) => _items[index].build(context, index),
      ),
    );
  }
}

// ─── Status strip ───────────────────────────────────────────────────

class _StatusStrip extends StatelessWidget {
  const _StatusStrip({
    required this.connecting,
    required this.ended,
    required this.endReason,
    required this.error,
    required this.hangLike,
    required this.heartbeat,
  });

  final bool connecting;
  final bool ended;
  final String? endReason;
  final RalphApiException? error;
  final bool hangLike;
  final RalphStreamHeartbeat? heartbeat;

  @override
  Widget build(BuildContext context) {
    final ({Color color, IconData icon, String label}) chrome;
    if (error != null) {
      chrome = (
        color: Colors.red.shade700,
        icon: Icons.error_outline,
        label: 'Stream error',
      );
    } else if (hangLike) {
      // §7.5 — hang-like UI ONLY from a genuine hang signal.
      chrome = (
        color: Colors.red.shade700,
        icon: Icons.warning_amber,
        label: 'Hang detected — iter is being killed',
      );
    } else if (ended) {
      chrome = (
        color: Colors.grey.shade600,
        icon: Icons.stop_circle,
        label: 'Stream ended (${endReason ?? 'unknown'})',
      );
    } else if (connecting) {
      chrome = (
        color: Colors.blue,
        icon: Icons.cloud_sync,
        label: 'Connecting…',
      );
    } else {
      final hb = heartbeat;
      chrome = (
        color: Colors.green.shade700,
        icon: Icons.fiber_manual_record,
        label: hb?.elapsedSec == null
            ? 'Live — streaming'
            : 'Live — streaming (${hb!.elapsedSec}s elapsed)',
      );
    }
    return Container(
      key: const Key('ralph-stream-status'),
      width: double.infinity,
      color: chrome.color.withValues(alpha: 0.12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: <Widget>[
          Icon(chrome.icon, size: 16, color: chrome.color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              chrome.label,
              style: TextStyle(
                color: chrome.color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Log items ──────────────────────────────────────────────────────

/// One rendered entry of the append-only log. Sealed so [_onEvent] can
/// switch exhaustively when mapping events to items.
sealed class _StreamItem {
  const _StreamItem();

  Widget build(BuildContext context, int index);
}

/// `event: header` — a rich iter header card.
class _HeaderItem extends _StreamItem {
  const _HeaderItem(this.event);

  final RalphStreamHeader event;

  @override
  Widget build(BuildContext context, int index) {
    return Card(
      key: Key('ralph-stream-header-${event.iter}'),
      color: Theme.of(context).colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Icon(Icons.play_arrow, size: 18),
                const SizedBox(width: 6),
                Text(
                  'Iteration ${event.iter}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text('${event.tasksDone}/${event.tasksTotal} tasks complete'),
            if (event.firstUnchecked != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  'Working on: ${event.firstUnchecked}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// `event: lines` — a block of newly-appeared, server-diffed pane text.
class _LinesItem extends _StreamItem {
  const _LinesItem(this.text);

  final String text;

  @override
  Widget build(BuildContext context, int index) {
    return Padding(
      key: Key('ralph-stream-lines-$index'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Text(
        text.replaceAll(RegExp(r'\n+$'), ''),
        style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
      ),
    );
  }
}

/// `event: footer` — an iter-divider carrying the exit marker.
class _FooterItem extends _StreamItem {
  const _FooterItem(this.event);

  final RalphStreamFooter event;

  @override
  Widget build(BuildContext context, int index) {
    final isHang = event.exitMarker == 'RALPH_HANG';
    final color = isHang
        ? Colors.red.shade700
        : Theme.of(context).textTheme.bodySmall?.color;
    return Padding(
      key: Key('ralph-stream-footer-${event.iter}'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: <Widget>[
          const Expanded(child: Divider()),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              'iter ${event.iter} ended · ${event.exitMarker}',
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
            ),
          ),
          const Expanded(child: Divider()),
        ],
      ),
    );
  }
}

/// `event: rollover` (queue-advance variant) — a "next PRD started"
/// banner. Plain rollovers only clear the log and need no banner.
class _RolloverItem extends _StreamItem {
  const _RolloverItem(this.event);

  final RalphStreamRollover event;

  @override
  Widget build(BuildContext context, int index) {
    return Card(
      key: Key('ralph-stream-rollover-${event.nextIter}'),
      color: Colors.green.shade50,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          '✅ Previous PRD complete → starting '
          '${event.nextSlug ?? 'the next queued PRD'} 📋',
          style: TextStyle(
            color: Colors.green.shade800,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// `event: extension` — the smart-extension watchdog granted or denied
/// an extension at a soft-ceiling boundary (§7.5).
class _ExtensionItem extends _StreamItem {
  const _ExtensionItem(this.event);

  final RalphStreamExtension event;

  @override
  Widget build(BuildContext context, int index) {
    final granted = event.granted;
    final color = granted ? Colors.green : Colors.red;
    final String text;
    if (granted) {
      final budget = event.newTotalLimitSec;
      final extLabel = event.maxExtensions == null
          ? 'extension ${event.extensionsUsed}'
          : 'ext ${event.extensionsUsed}/${event.maxExtensions}';
      text = '📈 Iter ${event.iter} is productive — $extLabel granted'
          '${budget == null ? '' : ' (budget now ${_fmtMinutes(budget)})'}';
    } else {
      final growth = event.logGrowthBytes;
      final window = event.windowSec;
      final detail = growth == null
          ? ''
          : ' ($growth bytes${window == null ? '' : '/${window}s'})';
      text = '💀 Iter ${event.iter} '
          '${event.reason ?? 'productivity check failed'}$detail — '
          'iter is being killed';
    }
    return Card(
      key: Key('ralph-stream-extension-${event.iter}-$index'),
      color: color.shade50,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          text,
          style: TextStyle(
            color: color.shade800,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// `event: end` — the last event on the stream.
class _EndItem extends _StreamItem {
  const _EndItem(this.reason);

  final String reason;

  @override
  Widget build(BuildContext context, int index) {
    return Padding(
      key: const Key('ralph-stream-ended'),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: <Widget>[
          const Expanded(child: Divider()),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              'stream ended · $reason',
              style: TextStyle(
                color: Theme.of(context).textTheme.bodySmall?.color,
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
            ),
          ),
          const Expanded(child: Divider()),
        ],
      ),
    );
  }
}

// ─── Error state ────────────────────────────────────────────────────

class _ErrorState extends StatelessWidget {
  const _ErrorState({super.key, required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.cloud_off, size: 48),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: onRetry,
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Helpers ────────────────────────────────────────────────────────

/// "70min" / "50min" — a compact minutes rendering of a second budget.
String _fmtMinutes(int seconds) => '${(seconds / 60).round()}min';
