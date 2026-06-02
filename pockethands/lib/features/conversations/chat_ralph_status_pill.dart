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
// Deliberate scope cuts (each is its own later §3 tracker box — DO NOT
// add them here without the corresponding checkbox):
//   - The collapsed `%` + "+N queued" badge content (§3.3).
//   - The expanded modal bottom sheet with ETA / elapsed / queue (§3.4).
//   - The loading shimmer for the first in-flight poll (§3.1).
//   - The 2-minute periodic refresh + app-resume re-poll (§3.6).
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

import '../../core/server/server_config.dart';
import '../../services/ralph_api.dart';

/// How often [ChatRalphStatusPill] re-polls `GET /ralph/status`.
/// Provider-scoped so widget tests can pin it to "effectively never"
/// and observe only the initial poll. PRD §3.6 specifies a 2-minute
/// cadence for the chat-page banner (the periodic timer itself is a
/// later §3 tracker box; this provider just fixes the default now so
/// the cadence has one source of truth).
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

/// Collapsible chat-page Ralph/queue status banner for one conversation.
class ChatRalphStatusPill extends ConsumerStatefulWidget {
  const ChatRalphStatusPill({super.key, required this.conversationId});

  /// Stable key for the rendered collapsed pill — used by host layouts
  /// and widget tests to assert presence / absence.
  static const Key pillKey = ValueKey('chat-ralph-status-pill');

  /// The conversation whose Ralph loop this pill tracks. On the
  /// Pockethands side the conversation id IS the Ralph project id, so it
  /// is forwarded verbatim as `projectId` to every Ralph API call.
  final String conversationId;

  @override
  ConsumerState<ChatRalphStatusPill> createState() =>
      _ChatRalphStatusPillState();
}

class _ChatRalphStatusPillState extends ConsumerState<ChatRalphStatusPill> {
  Timer? _timer;
  RalphStatus? _status;

  @override
  void initState() {
    super.initState();
    final interval = ref.read(chatRalphStatusPillPollIntervalProvider);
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
      // A 404 is authoritative: the server has no loop for this
      // conversation (it stopped, completed, or never started), so
      // collapse the pill — it surfaces ONLY while a loop is live. Any
      // other failure (network blip, 5xx, statusCode 0) is transient:
      // keep the last known status so the pill doesn't flicker away
      // mid-poll. If we never saw a loop, `_status` is already null →
      // the pill stays collapsed.
      if (e.statusCode == 404) {
        setState(() => _status = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    if (!chatRalphPillVisibleForStatus(s)) return const SizedBox.shrink();
    return _CollapsedPill(status: s!);
  }
}

/// The unobtrusive collapsed pill anchored above the composer (PRD §3.3).
/// This iteration renders the status dot + a "Ralph" label + a tappable
/// chevron — enough to satisfy the "pill appears" contract. The `%`
/// completion text and "+N queued" badge are a later §3 box.
class _CollapsedPill extends StatelessWidget {
  const _CollapsedPill({required this.status});

  final RalphStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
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
          const Text(
            'Ralph',
            key: Key('chat-ralph-status-pill-label'),
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          const SizedBox(width: 6),
          Icon(
            Icons.chevron_right,
            size: 18,
            color: scheme.outline,
          ),
        ],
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
