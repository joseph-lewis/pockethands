// ChatRalphStatusPill — collapsible chat-page Ralph/queue status banner
// (PRD RALPH_CHAT_QUEUE_UX §3, tracker "Chat-page pill appears when
// GET /ralph/status returns a running/paused loop").
//
// What this iteration ships (the FIRST §3 tracker box — *visibility*):
//   - A small pill anchored above the composer that polls
//     `GET /ralph/status` for the conversation's project (on the
//     Pockethands side the conversation id IS the Ralph project id, so
//     it is forwarded verbatim as `projectId` — same convention as
//     `RalphComposerStatusStrip`).
//   - The pill is SHOWN only when a Ralph loop is live for this project
//     (running / paused / awaiting-you / …). When there is no active
//     loop — a 404 from `/status`, an empty loop id, or an explicit
//     idle marker (`idle` / `none` / `no_loop`) — it collapses to
//     `SizedBox.shrink()` so a quiet chat carries no banner (PRD §3.1).
//
// This iteration ALSO ships the expanded modal bottom sheet (§3.4
// Sections 1–2): tapping the pill opens a sheet with the current run's
// ETA-to-finish, total elapsed time, progress bar, and — when the queue
// has pending entries — a read-only mini queue list with per-entry
// ETA-to-start. The sheet reads the data already cached by the pill's
// poll and does NOT fire its own request (PRD §3.4 "cached; not
// re-fetched just to open the sheet").
//
// This iteration ALSO ships the expanded sheet's "Stop loop" action
// (§3.4 Section 3): a button at the bottom of the sheet that opens the
// SAME confirmation dialog as the dashboard's stop button and, on
// confirm, calls `POST /ralph/stop`. On success the sheet closes with a
// confirming snackbar; on failure it stays open with an error snackbar.
//
// This iteration ALSO ships the loading skeleton (§3.1): while the FIRST
// `/ralph/status` poll is in flight the pill renders a subtle, non-animated
// skeleton in its place rather than a blank gap, then resolves to either
// the live pill or nothing once that first poll lands.
//
// This iteration ALSO ships the auto-refresh behaviour (§3.6): the pill
// re-polls `GET /ralph/status` (+ the cached `/ralph/queue`) on a periodic
// timer — the cadence comes from [chatRalphStatusPillPollIntervalProvider]
// (2 minutes by default) — AND every time the app returns to the foreground
// (via [WidgetsBindingObserver.didChangeAppLifecycleState] on
// `AppLifecycleState.resumed`). Both paths funnel through the same `_poll`
// used on mount, so a loop that started / advanced / finished while the
// chat was idle or backgrounded is reflected without a manual reload.
//
// Deliberate scope cuts (each is its own later §3 tracker box — DO NOT
// add them here without the corresponding checkbox):
//   - The expanded sheet's "Open dashboard →" action button (§3.4
//     Section 3) — not yet a tracker box.
//   - Wiring the pill into the ChatScreen Stack (§3.2) — done once the
//     banner's behaviour is fully built, to keep each increment small
//     and regression-free.
//
// Helper functions intentionally mirror `ralph_status_tile.dart` /
// `ralph_composer_status_strip.dart` rather than extracting a shared
// file — this widget stays narrowly scoped and does not refactor its
// siblings (same rationale as the tile's header note).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/server/server_config.dart';
import '../../screens/ralph_queue_screen.dart';
import '../../services/ralph_api.dart';

/// How often [ChatRalphStatusPill] re-polls `GET /ralph/status` on its
/// periodic timer (PRD §3.6: a 2-minute cadence for the chat-page banner).
/// Provider-scoped so widget tests can either pin it to "effectively never"
/// (observe only the initial poll, no ticks racing the harness) or to a
/// short interval and advance the fake clock to assert the periodic re-poll
/// fires. One source of truth for the cadence.
final chatRalphStatusPillPollIntervalProvider =
    Provider<Duration>((_) => const Duration(minutes: 2));

/// Whether the chat-page status pill should be shown for [s].
///
/// The pill surfaces only a LIVE loop. Per PRD §3.1 it is auto-hidden
/// when there is no active Ralph loop for the project: an absent status
/// (`null` — e.g. a 404 from `/status` or the first poll not yet back),
/// an empty loop id, or an explicit idle marker (`idle` / `none` /
/// `no_loop`). Any other status — `running`, `paused_question`,
/// `awaiting_human`, or a novel one (the vocabulary is open-ended, PRD
/// §5.4.1) — surfaces the pill.
///
/// Kept as a pure top-level function so the "appears for a running /
/// paused loop" contract is unit-testable without standing up the
/// widget.
bool chatRalphPillVisibleForStatus(RalphStatus? s) {
  if (s == null || s.loopId.isEmpty) return false;
  const idle = <String>{'', 'idle', 'none', 'no_loop'};
  return !idle.contains(s.status);
}

/// The collapsed pill's leading label (PRD §3.3): `Ralph NN%` where the
/// percent is `(trackerDone / trackerTotal * 100).round()`. When the
/// tracker total is not yet known (`trackerTotal <= 0`) the percent is
/// undefined, so the label degrades to the spec's `Ralph —%` rather than
/// dividing by zero. A negative/over-100 `trackerDone` is clamped to the
/// `[0, 100]` range so a transient out-of-bounds server payload can never
/// render a nonsensical percentage.
///
/// Pure top-level function so the label contract is unit-testable without
/// the widget.
String chatRalphPillLabel(RalphStatus s) {
  if (s.trackerTotal <= 0) return 'Autopilot —%';
  final pct = (s.trackerDone / s.trackerTotal * 100).round().clamp(0, 100);
  return 'Autopilot $pct%';
}

/// "4h 23m" / "23m 10s" / "10s" — compact, never shows seconds once the
/// duration crosses an hour. Mirrors `_fmtDuration` in
/// `ralph_status_tile.dart` (PRD §3.4 "Total elapsed: `_fmtDuration(...)`")
/// rather than importing the tile's private helper. Public + top-level so
/// the format contract is unit-testable without the widget.
String chatRalphFmtDuration(int seconds) {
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

/// Estimated seconds remaining for the CURRENT run, from the observed
/// per-task rate (PRD §3.5). Returns 0 when there is not enough history
/// to extrapolate (no runtime yet, or no completed task to rate from).
double chatRalphRemainingSeconds(RalphStatus s) {
  if (s.trackerTotal <= 0 || s.runtimeSeconds <= 0 || s.trackerDone <= 0) {
    return 0;
  }
  final secPerTask = s.runtimeSeconds / s.trackerDone;
  final remaining = (s.trackerTotal - s.trackerDone) * secPerTask;
  return remaining > 0 ? remaining : 0;
}

/// ETA-to-finish label for the current run (PRD §3.5). `'—'` when there
/// is not enough history; `'almost done'` when the extrapolated remaining
/// time is non-positive but the run is still live; else `~<duration>`.
String chatRalphEtaToFinish(RalphStatus s) {
  if (s.trackerTotal <= 0 || s.runtimeSeconds <= 0 || s.trackerDone <= 0) {
    return '—';
  }
  final remaining = chatRalphRemainingSeconds(s);
  if (remaining <= 0) return 'almost done';
  return '~${chatRalphFmtDuration(remaining.round())}';
}

/// Extrapolated seconds for a full PRD from the current run's rate
/// (PRD §3.5: `runtimeSeconds / (trackerDone / trackerTotal)`). Falls back
/// to a flat one-hour-per-PRD constant when there is no usable history.
double chatRalphAvgSecondsPerPrd(RalphStatus s) {
  const fallback = 3600.0; // "~1h per PRD" when no history exists (§3.5).
  if (s.runtimeSeconds <= 0 || s.trackerDone <= 0 || s.trackerTotal <= 0) {
    return fallback;
  }
  final fraction = s.trackerDone / s.trackerTotal;
  if (fraction <= 0) return fallback;
  return s.runtimeSeconds / fraction;
}

/// ETA-until-start label for the pending queue entry at 0-based [index]
/// (PRD §3.5: `etaToFinish(current) + avgSecondsPerPrd * index`). `'—'`
/// when the current run has no history to extrapolate from.
String chatRalphEtaToStart(RalphStatus s, int index) {
  if (s.trackerTotal <= 0 || s.runtimeSeconds <= 0 || s.trackerDone <= 0) {
    return '—';
  }
  final total =
      chatRalphRemainingSeconds(s) + chatRalphAvgSecondsPerPrd(s) * index;
  if (total <= 0) return '—';
  return '~${chatRalphFmtDuration(total.round())}';
}

/// Collapsible chat-page Ralph/queue status banner for one conversation.
class ChatRalphStatusPill extends ConsumerStatefulWidget {
  const ChatRalphStatusPill({super.key, required this.conversationId});

  /// Stable key for the rendered collapsed pill — used by host layouts
  /// and widget tests to assert presence / absence.
  static const Key pillKey = ValueKey('chat-ralph-status-pill');

  /// Stable key for the loading skeleton shown while the first
  /// `GET /ralph/status` poll is in flight (PRD §3.1). Lets host layouts
  /// and widget tests assert the "subtle skeleton, never a blank gap"
  /// loading state distinctly from the live pill.
  static const Key skeletonKey = ValueKey('chat-ralph-status-pill-skeleton');

  /// The conversation whose Ralph loop this pill tracks. On the
  /// Pockethands side the conversation id IS the Ralph project id, so it
  /// is forwarded verbatim as `projectId` to every Ralph API call.
  final String conversationId;

  @override
  ConsumerState<ChatRalphStatusPill> createState() =>
      _ChatRalphStatusPillState();
}

class _ChatRalphStatusPillState extends ConsumerState<ChatRalphStatusPill>
    with WidgetsBindingObserver {
  Timer? _timer;
  RalphStatus? _status;

  /// False until the FIRST `/ralph/status` poll resolves (success, 404, or
  /// transient error). While false the pill renders a loading skeleton; once
  /// true a `null`/idle `_status` collapses the pill entirely. This is what
  /// distinguishes "first poll in flight → show skeleton" from "no loop →
  /// absent" (PRD §3.1) — both otherwise have a `null` `_status`.
  bool _firstPollComplete = false;

  /// Most recent `GET /ralph/queue` result, cached so the expanded sheet
  /// (§3.4 Section 2) can render the queue list WITHOUT firing its own
  /// request when opened (PRD §3.4 "cached; not re-fetched just to open
  /// the sheet"). Null until the first queue poll lands.
  RalphQueue? _queue;

  @override
  void initState() {
    super.initState();
    // Re-poll when the app returns to the foreground (PRD §3.6). The
    // observer is registered before the first poll so a `resumed` event
    // that lands while the initial poll is still in flight is still honoured.
    WidgetsBinding.instance.addObserver(this);
    final interval = ref.read(chatRalphStatusPillPollIntervalProvider);
    _timer = Timer.periodic(interval, (_) => unawaited(_poll()));
    unawaited(_poll());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  /// Re-poll on app-resume (PRD §3.6): when the chat screen comes back to
  /// the foreground, fetch a fresh `/ralph/status` immediately rather than
  /// waiting up to a full [chatRalphStatusPillPollIntervalProvider] interval
  /// for the next periodic tick. Only `resumed` triggers a poll — the other
  /// lifecycle phases (`inactive` / `paused` / `detached` / `hidden`) are
  /// ignored so backgrounding the app does not fire a wasted request.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_poll());
    }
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
      setState(() {
        _status = s;
        _firstPollComplete = true;
      });
    } on RalphApiException catch (e) {
      if (!mounted) return;
      // A 404 is authoritative: the server has no loop for this
      // conversation (it stopped, completed, or never started), so
      // collapse the pill — it surfaces ONLY while a loop is live. Any
      // other failure (network blip, 5xx, statusCode 0) is transient:
      // keep the last known status so the pill doesn't flicker away
      // mid-poll. If we never saw a loop, `_status` is already null →
      // the pill stays collapsed.
      //
      // Either way the first poll has now RESOLVED, so we stop showing the
      // loading skeleton (PRD §3.1: the skeleton is shown only "while the
      // first poll is in flight"). A persistently failing endpoint must not
      // shimmer forever — it collapses to nothing once the first attempt
      // returns.
      if (e.statusCode == 404) {
        setState(() {
          _status = null;
          _queue = null;
          _firstPollComplete = true;
        });
      } else {
        setState(() => _firstPollComplete = true);
      }
    }
    // Best-effort queue fetch so the expanded sheet (§3.4 Section 2) has a
    // cached list to show. Failures are swallowed: the queue list is a
    // nice-to-have inside the sheet, never a reason to hide the pill or
    // flicker the cached status. Keep the last known queue on any error.
    if (!mounted) return;
    try {
      final q = await api.queueList(
        baseUrl: baseUrl,
        projectId: widget.conversationId,
      );
      if (!mounted) return;
      setState(() => _queue = q);
    } on RalphApiException {
      // Keep the last cached queue (or null) — never disturbs the pill.
    }
  }

  /// Opens the expanded status sheet (PRD §3.4) with the data already
  /// cached by the poll. Does NOT trigger a fresh request.
  void _openExpandedSheet(BuildContext context, RalphStatus status) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      isDismissible: true,
      builder: (_) => _ExpandedSheet(
        status: status,
        queue: _queue,
        conversationId: widget.conversationId,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    if (chatRalphPillVisibleForStatus(s)) {
      return _CollapsedPill(
        status: s!,
        onTap: () => _openExpandedSheet(context, s),
      );
    }
    // First poll still in flight → a subtle skeleton in place of the pill
    // so the section is visible but clearly loading (PRD §3.1: "NEVER shows
    // a blank gap").
    if (!_firstPollComplete) return const _ShimmerPill();
    // First poll resolved with no live loop → collapse entirely.
    return const SizedBox.shrink();
  }
}

/// A non-animated loading skeleton rendered in place of the collapsed pill
/// while the FIRST `GET /ralph/status` poll is still in flight (PRD §3.1
/// "while the first poll is in flight, shows a subtle shimmer/skeleton
/// version of the pill … NEVER shows a blank gap"). It mirrors the
/// collapsed pill's shape (32dp tall, radius-16, same surface tint) with
/// muted placeholder bars where the status dot and label go.
///
/// Deliberately STATIC — no infinitely-repeating animation — so widget
/// tests that `pumpAndSettle` after a poll resolves never hang waiting for
/// an animation that never settles (a documented Ralph hang hazard). The
/// skeleton's presence is asserted via [ChatRalphStatusPill.skeletonKey]
/// while the poll future is still pending.
class _ShimmerPill extends StatelessWidget {
  const _ShimmerPill();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = scheme.onSurfaceVariant.withValues(alpha: 0.18);
    return Container(
      key: ChatRalphStatusPill.skeletonKey,
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.95),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: placeholder,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            width: 56,
            height: 10,
            decoration: BoxDecoration(
              color: placeholder,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ],
      ),
    );
  }
}

/// The unobtrusive collapsed pill anchored above the composer (PRD §3.3).
/// Renders the status dot + a "Ralph NN%" label + (when the queue has
/// pending entries) a "+N queued" badge + a tappable chevron. The percent
/// label degrades to "Ralph —%" when the tracker total is unknown
/// (see [chatRalphPillLabel]). Tapping anywhere on the pill opens the
/// expanded status sheet ([_ExpandedSheet], §3.4) via [onTap].
class _CollapsedPill extends StatelessWidget {
  const _CollapsedPill({required this.status, this.onTap});

  final RalphStatus status;

  /// Opens the expanded status sheet (§3.4). The whole pill is the tap
  /// target (PRD §3.3 "Tap target: Entire pill").
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final queued = status.queuePendingCount;
    final pill = Container(
      key: ChatRalphStatusPill.pillKey,
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.95),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            key: const Key('chat-ralph-status-pill-dot'),
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: _statusDotColor(status.status),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            chatRalphPillLabel(status),
            key: const Key('chat-ralph-status-pill-label'),
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          // "+N queued" badge — only when there are pending entries
          // (PRD §3.3: "Only shown when queuePendingCount > 0").
          if (queued > 0) ...<Widget>[
            const SizedBox(width: 8),
            _QueuedBadge(count: queued),
          ],
          const SizedBox(width: 6),
          Icon(
            Icons.chevron_right,
            size: 18,
            color: scheme.outline,
          ),
        ],
      ),
    );
    // The whole pill is the tap target (PRD §3.3); InkWell gives the
    // standard Material ripple while keeping the pill's rounded shape.
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: pill,
      ),
    );
  }
}

/// A subtle "+N queued" chip. Mirrors `_QueuedBadge` in
/// `ralph_status_tile.dart` (PRD §3.3: "Same style as `_QueuedBadge`")
/// rather than importing it — that widget is private to the tile, and
/// this pill stays narrowly scoped without refactoring its siblings.
class _QueuedBadge extends StatelessWidget {
  const _QueuedBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const Key('chat-ralph-status-pill-queued-badge'),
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
  }
}

/// Status → dot colour, mirroring `_statusChrome` in
/// `ralph_status_tile.dart` (PRD §3.3 "Same `_statusChrome` color").
/// Duplicated rather than imported because that helper is private to the
/// tile; an unknown status falls through to a neutral grey so a novel
/// server status never crashes the pill (PRD §5.4.1).
Color _statusDotColor(String status) {
  switch (status) {
    case 'running':
      return Colors.green;
    case 'waiting_for_network':
      return Colors.blue;
    case 'paused_question':
    case 'awaiting_human':
      return Colors.amber.shade800;
    case 'paused_thrash':
    case 'blocked':
      return Colors.red;
    case 'completed':
      return Colors.green;
    case 'stopped':
      return Colors.grey;
    default:
      return Colors.grey;
  }
}

/// The expanded status sheet shown when the pill is tapped (PRD §3.4).
///
/// This iteration ships Section 1 (Current run — progress, % complete,
/// ETA-to-finish, total elapsed, last commit), Section 2 (Queue — a
/// read-only list of pending entries with per-entry ETA-until-start, plus
/// the "Manage queue →" button that opens the full [RalphQueueScreen]),
/// and Section 3's "Stop loop" action (a confirm dialog → `POST
/// /ralph/stop`). It renders ONLY the data already cached by the pill's
/// poll — opening the sheet never fires a request (PRD §3.4 "cached; not
/// re-fetched just to open the sheet").
///
/// Section 3's remaining "Open dashboard →" action button is deliberately
/// NOT here — it is not yet a tracker box (see this file's header).
///
/// A [ConsumerStatefulWidget] (not stateless) because the "Stop loop"
/// action needs a [WidgetRef] to call [RalphApi.stop] and local state to
/// disable the button while the request is in flight.
class _ExpandedSheet extends ConsumerStatefulWidget {
  const _ExpandedSheet({
    required this.status,
    required this.conversationId,
    this.queue,
  });

  final RalphStatus status;
  final RalphQueue? queue;

  /// The conversation whose Ralph loop this sheet describes. On the
  /// Pockethands side the conversation id IS the Ralph project id, so it
  /// is forwarded verbatim as `projectId` when navigating to the queue
  /// screen (PRD §5 / Task D — "passing the conversation's projectId") and
  /// when calling `POST /ralph/stop` (PRD §3.4 Section 3).
  final String conversationId;

  /// Stable key for the rendered sheet — used by widget tests to assert
  /// the sheet opened on tap.
  static const Key sheetKey = ValueKey('chat-ralph-status-sheet');

  /// Stable key for the "Manage queue →" button (PRD §3.4 Section 2) so
  /// widget tests can find + tap it.
  static const Key manageQueueButtonKey =
      ValueKey('chat-ralph-sheet-manage-queue');

  /// Stable key for the "Stop loop" button (PRD §3.4 Section 3) so widget
  /// tests can find + tap it without colliding with the "Stop loop" text
  /// on the confirmation dialog's confirm action.
  static const Key stopLoopButtonKey = ValueKey('chat-ralph-sheet-stop-loop');

  /// Stable key for the confirmation dialog's confirm ("Stop loop") action
  /// so tests can tap *through* the confirm without ambiguity.
  static const Key stopLoopConfirmKey =
      ValueKey('chat-ralph-sheet-stop-loop-confirm');

  @override
  ConsumerState<_ExpandedSheet> createState() => _ExpandedSheetState();
}

class _ExpandedSheetState extends ConsumerState<_ExpandedSheet> {
  /// True while a `POST /ralph/stop` request is in flight — disables the
  /// "Stop loop" button so a double-tap can't fire two stop requests.
  bool _stopping = false;

  /// Opens the full [RalphQueueScreen] for this conversation's project
  /// (PRD §3.4 Section 2 / Task D §5). The sheet is closed first so the
  /// queue screen pushes onto the chat route (not on top of the modal),
  /// and `back` from the queue returns to the chat. `projectId` is the
  /// conversation id verbatim — the same convention as
  /// [RalphComposerStatusStrip]'s dashboard/stream navigation.
  void _openQueue(BuildContext context) {
    final router = GoRouter.of(context);
    Navigator.of(context).pop();
    router.pushNamed(
      RalphQueueScreen.routeName,
      pathParameters: <String, String>{'projectId': widget.conversationId},
    );
  }

  /// "Stop loop" (PRD §3.4 Section 3). Shows the SAME confirmation dialog
  /// as the dashboard's stop button ([RalphDashboardScreen._confirmStop]),
  /// then — only if confirmed — calls `POST /ralph/stop`. On success the
  /// sheet closes and a snackbar confirms; on failure the sheet stays open
  /// with an error snackbar so the user can retry. The button is disabled
  /// while the request is in flight.
  Future<void> _confirmStop(BuildContext context) async {
    // Capture the Navigator + app-level messenger up front so neither
    // BuildContext is touched after an await (the sheet's context is torn
    // down when we pop it on success).
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Stop this Autopilot loop?'),
        content: const Text(
          'The loop finishes the current iteration, then exits. '
          'Queued PRDs will not auto-advance.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: _ExpandedSheet.stopLoopConfirmKey,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Stop loop'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _stopping = true);
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      await api.stop(baseUrl: baseUrl, projectId: widget.conversationId);
      if (!mounted) return;
      navigator.pop();
      messenger.showSnackBar(
        const SnackBar(content: Text('Stop requested — loop will exit soon.')),
      );
    } on RalphApiException catch (e) {
      if (!mounted) return;
      setState(() => _stopping = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not stop the loop: ${e.message}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = widget.status;
    final queue = widget.queue;
    final pending = (queue?.entries ?? const <RalphQueueEntry>[])
        .where((e) => e.status == 'pending')
        .toList(growable: false);
    final hasTracker = s.trackerTotal > 0;
    final pct = hasTracker
        ? (s.trackerDone / s.trackerTotal * 100).round().clamp(0, 100)
        : null;

    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            key: _ExpandedSheet.sheetKey,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              // ── Section 1 — Current run ──────────────────────────────
              Row(
                children: <Widget>[
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: _statusDotColor(s.status),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      chatRalphPillLabel(s),
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (pct != null)
                    Text(
                      '$pct%',
                      key: const Key('chat-ralph-sheet-percent'),
                      style: theme.textTheme.headlineSmall,
                    ),
                ],
              ),
              if (hasTracker) ...<Widget>[
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: (s.trackerDone / s.trackerTotal).clamp(0.0, 1.0),
                ),
                const SizedBox(height: 6),
                Text(
                  '${s.trackerDone} / ${s.trackerTotal} tasks ✓',
                  style: theme.textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 16),
              _kv(
                context,
                rowKey: const Key('chat-ralph-sheet-eta'),
                label: 'ETA to finish',
                value: chatRalphEtaToFinish(s),
              ),
              _kv(
                context,
                rowKey: const Key('chat-ralph-sheet-elapsed'),
                label: 'Total elapsed',
                value: chatRalphFmtDuration(s.runtimeSeconds),
              ),
              if (s.lastCommitMsg != null && s.lastCommitMsg!.isNotEmpty)
                _kv(
                  context,
                  rowKey: const Key('chat-ralph-sheet-last-commit'),
                  label: 'Last commit',
                  value: s.lastCommitMsg!,
                ),
              // ── Section 2 — Queue (only when there are pending entries)
              if (pending.isNotEmpty) ...<Widget>[
                const SizedBox(height: 20),
                Text(
                  'Queue',
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Column(
                  key: const Key('chat-ralph-sheet-queue-list'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    for (var i = 0; i < pending.length; i++)
                      _QueueSheetRow(status: s, entry: pending[i], index: i),
                  ],
                ),
                // "Manage queue →" — opens the full RalphQueueScreen
                // (PRD §3.4 Section 2 / Task D §5). Only present with the
                // queue section, i.e. when there are pending entries.
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: _ExpandedSheet.manageQueueButtonKey,
                    onPressed: () => _openQueue(context),
                    icon: const Icon(Icons.arrow_forward, size: 18),
                    label: const Text('Manage queue'),
                  ),
                ),
              ],
              // ── Section 3 — Actions ──────────────────────────────────
              // "Stop loop" (PRD §3.4 Section 3): same confirm dialog as
              // the dashboard, then POST /ralph/stop. Always present (it
              // acts on the current run, not the queue). Disabled while a
              // stop request is in flight.
              const SizedBox(height: 20),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: _ExpandedSheet.stopLoopButtonKey,
                  onPressed: _stopping ? null : () => _confirmStop(context),
                  icon: Icon(
                    Icons.stop_circle_outlined,
                    size: 18,
                    color: theme.colorScheme.error,
                  ),
                  label: Text(
                    'Stop loop',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// One label/value line in Section 1.
  Widget _kv(
    BuildContext context, {
    required Key rowKey,
    required String label,
    required String value,
  }) {
    final theme = Theme.of(context);
    return Padding(
      key: rowKey,
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// One read-only row of the expanded sheet's mini queue list (PRD §3.4
/// Section 2): `[position] <PRD title>   ETA to start: ~Xh Ym`. Tapping
/// does nothing (the "Manage queue →" affordance is a later tracker box).
class _QueueSheetRow extends StatelessWidget {
  const _QueueSheetRow({
    required this.status,
    required this.entry,
    required this.index,
  });

  final RalphStatus status;
  final RalphQueueEntry entry;

  /// 0-based position among pending entries (after the running PRD).
  final int index;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = entry.prdTitle?.isNotEmpty == true
        ? entry.prdTitle!
        : (entry.prdSummaryFirstLine?.isNotEmpty == true
            ? entry.prdSummaryFirstLine!
            : entry.prdPath);
    final eta = chatRalphEtaToStart(status, index);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '${index + 1}.',
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
                Text(
                  'ETA to start: $eta',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
