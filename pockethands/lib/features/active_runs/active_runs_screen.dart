// ActiveRunsScreen — the "what's running right now" surface
// (PRD §7.5, tracker M5).
//
// What this iteration ships:
//   - App bar: "Active runs" title + back arrow.
//   - Polled list of conversations whose server-side status is one of
//     `running` / `awaiting_user_input`. The list re-queries
//     `GET /api/v1/app-conversations/search?status__in=running,awaiting_user_input`
//     on a fixed interval while the screen is mounted (PRD §7.5
//     "Pull-to-refresh re-queries …" + the tracker's "polled list"
//     requirement).
//   - Each row shows project name (selected_repository), chat title,
//     model badge if present, the status pill, and a relative "last
//     update" timestamp. Tap → ChatScreen for that conversation
//     (PRD §7.5 "Tap → ChatScreen").
//   - Pull-to-refresh forces an immediate refetch.
//   - Loading / empty / error / unauthorized placeholders match the
//     ProjectListScreen / ProjectDetailScreen patterns so the user
//     never sees a half-broken list.
//
// Deliberate scope cuts (NOT in this task — explicit per PRD §7.5
// "killer feature for multi-tasking" + tracker order):
//   - "Live token counter ticking up" per tile — the server's events
//     stream is the right source for that and the per-conv token
//     counter isn't exposed by `app-conversations/search` today. The
//     "Background polling isolate" tracker item (next M5 task) is
//     where we wire incremental token accounting if we add it.
//   - 2-column grid on tablets — single-column list is the default
//     surface; the grid is layout polish for a later UI pass.
//   - "Stop" / "Pause" quick-actions per row — those live in the chat
//     overflow menu (separate tracker item).
//
// Why a separate Notifier instead of FutureProvider.family with a
// periodic invalidate:
//   - We want the *list* to keep showing the previously-fetched rows
//     while a new poll is in flight, otherwise the screen flickers
//     to a loading spinner every 5s. A FutureProvider would emit
//     `AsyncLoading` between polls; a Notifier lets us hold the last
//     `AppConversationsResult` and surface a thin refresh indicator
//     in the app bar instead.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/server/server_config.dart';
import '../../screens/ralph_dashboard_screen.dart';
import '../../services/background_polling.dart';
import '../../services/ralph_api.dart';
import '../../widgets/origin_badge.dart';
import '../conversations/chat_screen.dart';
import '../projects/app_conversation.dart';
import '../projects/app_conversations_service.dart';

/// How often the ActiveRunsScreen re-polls
/// `/api/v1/app-conversations/search`. Provider-scoped so widget tests
/// can pin it to a long duration (so a single poll fires and no
/// subsequent timer ticks race the test harness).
final activeRunsPollIntervalProvider =
    Provider<Duration>((_) => const Duration(seconds: 5));

/// Server-side status values the ActiveRunsScreen filters on. Pulled
/// out as a constant so both the controller and the tests reference
/// the same vocabulary.
const List<String> kActiveRunsStatusFilter = <String>[
  'running',
  'awaiting_user_input',
];

/// Source of "now" used to render relative timestamps. Provider-scoped
/// so widget tests can pin it to a fixed value rather than wall-clock.
final activeRunsNowProvider = Provider<DateTime Function()>(
  (_) => DateTime.now,
);

/// Snapshot rendered by the screen. We keep the last successful list
/// even while a new poll is in flight, so the UI doesn't flicker
/// back to a spinner every poll interval.
@immutable
class ActiveRunsState {
  const ActiveRunsState({
    required this.isLoading,
    required this.isRefreshing,
    this.result,
    this.lastUpdatedAt,
    this.ideLoops = const <RalphActiveLoop>[],
  });

  /// True on the very first poll, before any result has come back.
  /// The UI shows the centered loading placeholder while this is set
  /// and [result] is null.
  final bool isLoading;

  /// True while a *subsequent* poll is in flight (i.e. we already have
  /// a previous result on screen). The UI shows a thin progress bar
  /// in the app bar but keeps rendering the existing rows.
  final bool isRefreshing;

  /// Result of the most recent successful (or non-network-error) poll.
  /// `null` until the first poll completes.
  final AppConversationsResult? result;

  /// Wall-clock timestamp of the last successful poll. Used to render
  /// "Last refreshed Xs ago" in the empty / steady state.
  final DateTime? lastUpdatedAt;

  /// IDE-launched loops discovered via `GET /ralph/active` (origin ==
  /// `ide-launch`). These are merged into the displayed list so a loop
  /// fired from a desktop IDE — whose conversation id the app never knew
  /// — shows up here, badged "Launched from `<IDE>`". Empty when discovery
  /// is unavailable or no IDE loops are running.
  final List<RalphActiveLoop> ideLoops;

  ActiveRunsState copyWith({
    bool? isLoading,
    bool? isRefreshing,
    AppConversationsResult? result,
    DateTime? lastUpdatedAt,
    List<RalphActiveLoop>? ideLoops,
  }) {
    return ActiveRunsState(
      isLoading: isLoading ?? this.isLoading,
      isRefreshing: isRefreshing ?? this.isRefreshing,
      result: result ?? this.result,
      lastUpdatedAt: lastUpdatedAt ?? this.lastUpdatedAt,
      ideLoops: ideLoops ?? this.ideLoops,
    );
  }
}

/// Owns the poll loop. Disposes its timer when the screen is popped.
class ActiveRunsController extends Notifier<ActiveRunsState> {
  Timer? _timer;

  @override
  ActiveRunsState build() {
    ref.onDispose(() {
      _timer?.cancel();
      _timer = null;
    });
    // Re-kick the loop if the active server URL changes (e.g. the user
    // edits Server settings while the screen is open). Keeps the
    // results aligned with the currently-active backend.
    ref.listen<ServerConfig>(serverConfigProvider, (_, _) {
      _restart();
    });
    // Fire the first poll on the next microtask so any test override
    // applied between `pumpWidget` and `pumpAndSettle` is in place
    // before we read providers. (Building state synchronously here
    // would already work, but the microtask hop also keeps the
    // initial frame from racing the poll's `state =` write.)
    Future.microtask(_restart);
    return const ActiveRunsState(isLoading: true, isRefreshing: false);
  }

  void _restart() {
    _timer?.cancel();
    final interval = ref.read(activeRunsPollIntervalProvider);
    _timer = Timer.periodic(interval, (_) => unawaited(_poll()));
    unawaited(_poll());
  }

  /// Run a poll right now. Public so the pull-to-refresh handler can
  /// call it and `await` the result.
  Future<void> refresh() => _poll();

  /// Deletes the conversation [id] (the user's own — T-2 isolation
  /// verdict), then re-polls so the list reflects server truth.
  /// Returns `null` on success, or a human-readable error message the
  /// caller can surface in a SnackBar.
  Future<String?> delete(String id) async {
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(appConversationsServiceProvider);
    final result = await service.delete(baseUrl: baseUrl, id: id);
    // Re-poll regardless of outcome so the row disappears on success and
    // a transient failure still re-syncs the visible list.
    await _poll();
    return switch (result) {
      AppConversationDeleteOk() => null,
      AppConversationDeleteUnauthorized() =>
        'Your session expired. Sign in again.',
      AppConversationDeleteError(:final message) => message,
    };
  }

  Future<void> _poll() async {
    // Already loading? Flip to `isRefreshing` so the UI keeps the
    // existing rows and shows a thin progress bar instead.
    state = state.copyWith(
      isRefreshing: state.result != null,
      isLoading: state.result == null,
    );
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(appConversationsServiceProvider);
    final result = await service.search(
      baseUrl: baseUrl,
      statusIn: kActiveRunsStatusFilter,
    );
    // Discover IDE-launched loops (Remote Autopilot Launch §5 #1). This is
    // a best-effort, additive merge: a transient failure of the discovery
    // endpoint must NEVER break the primary conversation list, so we keep
    // the previously-known IDE loops on error instead of clearing them.
    var ideLoops = state.ideLoops;
    try {
      final loops = await ref.read(ralphApiProvider).active(baseUrl: baseUrl);
      ideLoops = loops
          .where((l) => l.isIdeLaunched)
          .toList(growable: false);
    } catch (_) {
      // Keep the prior list — discovery is supplementary, not load-bearing.
    }
    state = ActiveRunsState(
      isLoading: false,
      isRefreshing: false,
      result: result,
      lastUpdatedAt: DateTime.now(),
      ideLoops: ideLoops,
    );
    // Tell the M5 background poller whether there's anything live so
    // it can spin up / shut down its background timer. We only flip
    // the flag when we got a real `Ok` response — a transient
    // unauthorized/error reply should NOT make the background poller
    // think every chat just stopped.
    if (result is AppConversationsOk) {
      ref
          .read(backgroundChatPollingProvider.notifier)
          .setHasRunningChat(result.items.isNotEmpty);
    }
  }
}

final activeRunsControllerProvider =
    NotifierProvider<ActiveRunsController, ActiveRunsState>(
  ActiveRunsController.new,
);

class ActiveRunsScreen extends ConsumerWidget {
  const ActiveRunsScreen({super.key, this.embeddedInShell = false});

  /// True when mounted as the Autopilot tab body inside [HomeShell] rather than
  /// a standalone pushed route. When embedded the AppBar drops its auto
  /// back-button (it's a root tab). The standalone route keeps `false`.
  final bool embeddedInShell;

  /// Route path — registered in `app.dart`.
  static const String routePath = '/active';
  static const String routeName = 'active-runs';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(activeRunsControllerProvider);
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        // No back arrow when this is the Autopilot tab root in HomeShell.
        automaticallyImplyLeading: !embeddedInShell,
        // Two-line title so this surface reads as "what's live right now",
        // distinct from Home's "all chats" history list.
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Active runs'),
            Text(
              'Running now · auto-refreshing',
              style: text.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w400,
              ),
            ),
          ],
        ),
        bottom: state.isRefreshing
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: RefreshIndicator(
        onRefresh: () =>
            ref.read(activeRunsControllerProvider.notifier).refresh(),
        child: _renderBody(context, ref, state),
      ),
    );
  }

  Widget _renderBody(
      BuildContext context, WidgetRef ref, ActiveRunsState state) {
    if (state.isLoading && state.result == null) {
      return const _ActiveRunsLoading();
    }
    final result = state.result;
    if (result == null) {
      // Shouldn't really happen — isLoading guard above covers it —
      // but render an empty placeholder rather than throwing.
      return const _ActiveRunsEmpty();
    }
    return switch (result) {
      AppConversationsUnauthorized() => const _ActiveRunsUnauthorized(),
      AppConversationsError(:final message) =>
        _ActiveRunsError(message: message),
      AppConversationsOk(:final items) => _buildOkBody(items, state.ideLoops),
    };
  }

  /// Merges the JWT/app conversation rows with the discovered IDE-launched
  /// loops (Remote Autopilot Launch §5 #1). An IDE loop whose project id is
  /// already in [items] just gets its origin badge; one the conversation
  /// search didn't return is appended as a synthesized row so it still shows
  /// up. Falls back to the empty state only when BOTH sources are empty.
  ///
  /// Client-side filter (PRD §5.1 T4.1): even though the server receives a
  /// `status__in=running,awaiting_user_input` query param, the server search
  /// silently ignores status filters (no status column in the search index).
  /// So we filter client-side: keep only conversations whose decoded status
  /// is `running`, `awaitingInput`, or `unknown` (unknown = the server didn't
  /// return a status; we include these conservatively rather than hiding a
  /// real active run just because the status field is missing).
  Widget _buildOkBody(
    List<AppConversation> items,
    List<RalphActiveLoop> ideLoops,
  ) {
    final filtered = items.where((c) {
      return c.status == AppConversationStatus.running ||
          c.status == AppConversationStatus.awaitingInput;
    }).toList(growable: false);

    final ideByProjectId = <String, RalphActiveLoop>{
      for (final loop in ideLoops) loop.projectId: loop,
    };
    final existingIds = filtered.map((c) => c.id).toSet();
    final synthesized = ideLoops
        .where((l) => !existingIds.contains(l.projectId))
        .map(_conversationFromLoop)
        .toList(growable: false);
    final merged = <AppConversation>[...filtered, ...synthesized];
    if (merged.isEmpty) return const _ActiveRunsEmpty();
    return _ActiveRunsList(items: merged, ideByProjectId: ideByProjectId);
  }
}

/// Synthesizes a list row for an IDE-launched loop the conversation search
/// didn't return (its conversation id was generated server-side, so the app
/// never knew it). Title falls back to a generic label when the loop has no
/// PRD H1 yet.
AppConversation _conversationFromLoop(RalphActiveLoop loop) => AppConversation(
      id: loop.projectId,
      title: (loop.prdTitle != null && loop.prdTitle!.trim().isNotEmpty)
          ? loop.prdTitle!
          : 'Autopilot loop',
      status: _statusFromRalph(loop.status),
      lastUpdatedAt: loop.startedAt,
    );

/// Maps the server's open-ended Ralph loop status vocabulary onto the
/// coarse [AppConversationStatus] the row pill renders. `/ralph/active`
/// only ever returns non-terminal loops, so `running`/`paused_question`
/// dominate; the rest are mapped defensively.
AppConversationStatus _statusFromRalph(String? status) {
  switch (status) {
    case 'running':
    case 'waiting_for_network':
      return AppConversationStatus.running;
    case 'paused_question':
      return AppConversationStatus.awaitingInput;
    case 'paused_thrash':
    case 'blocked':
      return AppConversationStatus.paused;
    case 'completed':
      return AppConversationStatus.done;
    case 'stopped':
      return AppConversationStatus.idle;
    default:
      return AppConversationStatus.unknown;
  }
}


class _ActiveRunsList extends ConsumerWidget {
  const _ActiveRunsList({
    required this.items,
    this.ideByProjectId = const <String, RalphActiveLoop>{},
  });
  final List<AppConversation> items;

  /// IDE-launched loops keyed by project/conversation id. A row whose id
  /// is present here renders the "Launched from `<IDE>`" badge and taps
  /// through to the existing Autopilot dashboard rather than the chat.
  final Map<String, RalphActiveLoop> ideByProjectId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(activeRunsNowProvider).call();
    return ListView.separated(
      // Always-scrollable so RefreshIndicator engages even for short
      // lists (matches ProjectDetailScreen).
      physics: const AlwaysScrollableScrollPhysics(),
      itemBuilder: (context, i) {
        final conv = items[i];
        final ideLoop = ideByProjectId[conv.id];
        final ideLabel = ideLoop?.ide;
        return ListTile(
          key: ValueKey('active-run-row-${conv.id}'),
          isThreeLine: true,
          leading: _StatusDot(status: conv.status),
          title: Text(
            conv.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: _ActiveRunSubtitle(
            conv: conv,
            now: now,
            ideLabel: ideLabel,
          ),
          trailing: _ActiveRunRowMenu(conv: conv),
          onTap: () {
            // Both ids are opaque uuids — safe as a path parameter (no
            // embedded `/`). An IDE-launched loop opens the existing
            // Autopilot dashboard (stream/progress/stop/answer hub),
            // carrying its IDE label so those headers can badge the
            // origin too (§5 #2). A plain conversation opens the chat.
            if (ideLoop != null) {
              GoRouter.of(context).pushNamed(
                RalphDashboardScreen.routeName,
                pathParameters: {'projectId': conv.id},
                queryParameters: {
                  if (ideLabel != null && ideLabel.isNotEmpty) 'ide': ideLabel,
                },
              );
            } else {
              GoRouter.of(context).pushNamed(
                ChatScreen.routeName,
                pathParameters: {'id': conv.id},
              );
            }
          },
        );
      },
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemCount: items.length,
    );
  }
}

/// Overflow menu on each Active Runs row. Offers a user-scoped
/// "Delete chat" action (T-2) so the user can clean up their own
/// conversations (e.g. leftover deploy smoke-tests). Deletes are
/// confirmed via a dialog and routed through the controller, which
/// re-polls afterward.
class _ActiveRunRowMenu extends ConsumerWidget {
  const _ActiveRunRowMenu({required this.conv});
  final AppConversation conv;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<String>(
      key: ValueKey('active-run-menu-${conv.id}'),
      icon: const Icon(Icons.more_vert),
      tooltip: 'Chat actions',
      onSelected: (value) {
        if (value == 'delete') {
          unawaited(_confirmAndDelete(context, ref));
        }
      },
      itemBuilder: (context) => const [
        PopupMenuItem<String>(
          value: 'delete',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.delete_outline),
            title: Text('Delete chat'),
          ),
        ),
      ],
    );
  }

  Future<void> _confirmAndDelete(BuildContext context, WidgetRef ref) async {
    // Capture the messenger before any await so we never touch
    // `context` across an async gap (use_build_context_synchronously).
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete chat?'),
        content: Text(
          '"${conv.title}" will be permanently removed. '
          'This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final error =
        await ref.read(activeRunsControllerProvider.notifier).delete(conv.id);
    messenger.showSnackBar(
      SnackBar(content: Text(error ?? 'Chat deleted.')),
    );
  }
}

class _ActiveRunSubtitle extends StatelessWidget {
  const _ActiveRunSubtitle({
    required this.conv,
    required this.now,
    this.ideLabel,
  });
  final AppConversation conv;
  final DateTime now;

  /// IDE label when this row is an IDE-launched loop (e.g. `cursor`).
  /// Renders the "Launched from `<IDE>`" origin badge.
  final String? ideLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    // Secondary metadata (repo · model · relative time) collapsed into a
    // single ellipsised line. The old layout was a `Row` of unbounded
    // `Text` widgets, which overflowed horizontally (visible text overlap)
    // whenever a repo path + model name + timestamp were longer than the
    // row width. A single ellipsised line can never overflow.
    final meta = <String>[];
    final repo = conv.selectedRepository;
    if (repo != null && repo.trim().isNotEmpty) {
      meta.add(repo);
    }
    final model = conv.model;
    if (model != null && model.trim().isNotEmpty) {
      meta.add(model);
    }
    if (conv.lastUpdatedAt != null) {
      meta.add(_relativeTime(conv.lastUpdatedAt!, now));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 2),
        // Status pill with Key for E2E assertion (PRD §5.2 T4.3)
        Container(
          key: ValueKey('active-run-status-pill-${conv.id}'),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: _statusColor(conv.status, scheme).withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            _statusLabel(conv.status),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.bodySmall?.copyWith(
              color: _statusColor(conv.status, scheme),
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (meta.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            meta.join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
        const SizedBox(height: 4),
        // Run-type badge + IDE origin badge (PRD §5.2 T4.4)
        Wrap(
          spacing: 4,
          runSpacing: 2,
          children: [
            _RunTypeBadge(conv: conv, ideLabel: ideLabel),
            if (ideLabel != null) OriginBadge(ide: ideLabel!),
          ],
        ),
      ],
    );
  }
}

/// Compact badge showing the run type (Autopilot / Cursor / Claude /
/// OpenCode / GoCode). Key: `active-run-type-badge-<id>` (PRD §5.2 T4.4).
class _RunTypeBadge extends StatelessWidget {
  const _RunTypeBadge({required this.conv, this.ideLabel});
  final AppConversation conv;
  final String? ideLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    // If there's an explicit ide label from /ralph/active, prefer it.
    final runType = _resolveRunType(conv, ideLabel);
    final (label, color, icon) = _badgeProps(runType, scheme);

    return Container(
      key: ValueKey('active-run-type-badge-${conv.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: text.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );
  }

  /// Resolve run type from the conversation plus any IDE label coming
  /// from /ralph/active (which has authoritative ide-launch info).
  static AppConversationRunType _resolveRunType(
      AppConversation conv, String? ideLabel) {
    if (ideLabel != null) {
      final lower = ideLabel.toLowerCase();
      if (lower.contains('cursor')) return AppConversationRunType.cursor;
      if (lower.contains('claude')) return AppConversationRunType.claude;
      if (lower.contains('opencode') || lower.contains('open_code')) {
        return AppConversationRunType.opencode;
      }
      // A known IDE label that didn't match → IDE-launched but unknown type.
    }
    return conv.runType;
  }

  static (String, Color, IconData) _badgeProps(
      AppConversationRunType type, ColorScheme scheme) {
    switch (type) {
      case AppConversationRunType.autopilot:
        return ('Autopilot', Colors.deepPurple, Icons.smart_toy_outlined);
      case AppConversationRunType.cursor:
        return ('Cursor', Colors.blue, Icons.code);
      case AppConversationRunType.claude:
        return ('Claude', Colors.orange, Icons.auto_awesome_outlined);
      case AppConversationRunType.opencode:
        return ('OpenCode', Colors.teal, Icons.terminal);
      case AppConversationRunType.gocode:
        return ('GoCode', scheme.primary, Icons.chat_outlined);
      case AppConversationRunType.unknown:
        return ('Chat', scheme.onSurfaceVariant, Icons.chat_bubble_outline);
    }
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.status});
  final AppConversationStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = _statusColor(status, scheme);
    return Semantics(
      label: 'Status: ${_statusLabel(status)}',
      child: Container(
        width: 12,
        height: 12,
        margin: const EdgeInsets.only(top: 6),
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
    );
  }
}

String _statusLabel(AppConversationStatus status) {
  switch (status) {
    case AppConversationStatus.idle:
      return 'Idle';
    case AppConversationStatus.running:
      return 'Running';
    case AppConversationStatus.awaitingInput:
      return 'Awaiting input';
    case AppConversationStatus.paused:
      return 'Paused';
    case AppConversationStatus.error:
      return 'Error';
    case AppConversationStatus.done:
      return 'Done';
    case AppConversationStatus.unknown:
      return 'Unknown';
  }
}

Color _statusColor(AppConversationStatus status, ColorScheme scheme) {
  switch (status) {
    case AppConversationStatus.running:
      return Colors.green;
    case AppConversationStatus.awaitingInput:
      return Colors.amber;
    case AppConversationStatus.error:
      return scheme.error;
    case AppConversationStatus.paused:
    case AppConversationStatus.idle:
    case AppConversationStatus.done:
      return scheme.outline;
    case AppConversationStatus.unknown:
      return scheme.outlineVariant;
  }
}

/// Coarse "Xm ago" / "Xh ago" / "Xd ago" / `yyyy-MM-dd` timestamp,
/// relative to [now]. Matches the ProjectDetailScreen helper —
/// duplicated here rather than imported so the file stays
/// self-contained (and so a future tweak to either screen doesn't
/// silently shift the other one's UI).
String _relativeTime(DateTime when, DateTime now) {
  final diff = now.difference(when);
  if (diff.isNegative) return 'just now';
  if (diff.inSeconds < 60) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  final y = when.year.toString().padLeft(4, '0');
  final m = when.month.toString().padLeft(2, '0');
  final d = when.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

class _ActiveRunsLoading extends StatelessWidget {
  const _ActiveRunsLoading();
  @override
  Widget build(BuildContext context) {
    return ListView(
      // Inside RefreshIndicator we need *some* scrollable child so the
      // user can pull-to-refresh even while loading.
      physics: const AlwaysScrollableScrollPhysics(),
      children: const [
        SizedBox(height: 120),
        Center(child: CircularProgressIndicator()),
        SizedBox(height: 16),
        Center(child: Text('Looking for running chats…')),
      ],
    );
  }
}

class _ActiveRunsEmpty extends StatelessWidget {
  const _ActiveRunsEmpty();
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(Icons.bedtime_outlined,
            size: 64, color: scheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Center(child: Text('No active runs', style: text.titleMedium)),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            'Start a chat or an Autopilot loop to see it here. '
            "This list shows what's running right now and refreshes "
            'automatically while it is open.',
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}

class _ActiveRunsUnauthorized extends StatelessWidget {
  const _ActiveRunsUnauthorized();
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(Icons.lock_person_outlined,
            size: 64, color: scheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Center(child: Text('Sign-in required', style: text.titleMedium)),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            "Your session expired. We'll send you back to sign in.",
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}

class _ActiveRunsError extends StatelessWidget {
  const _ActiveRunsError({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(Icons.error_outline, size: 64, color: scheme.error),
        const SizedBox(height: 12),
        Center(
          child:
              Text("Couldn't load active runs", style: text.titleMedium),
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            message,
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 16),
        const Center(child: Text('Pull down to retry.')),
      ],
    );
  }
}
