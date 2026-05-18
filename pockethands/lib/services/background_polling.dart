// Background polling service — the M5 "lightweight isolate" task.
//
// Tracker line:
//   "Background polling isolate (lightweight, only when there's a
//    running chat)"
//
// PRD §7.4 (Chat screen, "Critical behaviour"):
//   "Background polling: When the app is backgrounded with a running
//    conversation, a lightweight isolate polls every 30s and shows a
//    notification when status changes to `awaiting_input` or `error`
//    or when the agent stops with new content. (FCM push notifications
//    are the real solution here — fire them from a server-side `Stop`
//    hook.)"
//
// What this file ships
// ====================
//
//   * A lifecycle-aware polling controller that only does work when:
//
//       1. The Flutter app is in the background
//          (`AppLifecycleState.paused` or `.hidden`), AND
//       2. At least one signed-in account's chat is in a "live"
//          server status (`running` / `awaiting_user_input`).
//
//     When BOTH conditions hold the controller starts a periodic
//     `Timer` that re-queries
//     `GET /api/v1/app-conversations/search?status__in=running,
//     awaiting_user_input` (PRD §4.2 / §7.5) every 30 seconds.
//     The moment either condition flips back to "false" the timer
//     is cancelled and the controller goes idle — zero ongoing work
//     while the user is actively in the app or while no chat is
//     running. This is what "lightweight" buys us: no work when no
//     work is needed.
//
//   * A `NotificationSink` interface that the controller drives on
//     status transitions. The default `_NoopNotificationSink` is
//     used until M8 wires real local-notifications + FCM (PRD §8 M8).
//     Tests inject a `_RecordingNotificationSink` to assert the
//     transition semantics without an OS plugin.
//
//     Transitions that fire a notification:
//
//       * A chat moves to `awaiting_user_input` (the agent is
//         actively waiting on the user — PRD §7.4 "awaiting_input").
//       * A chat moves to `error` (something blew up — PRD §7.4
//         "error").
//       * A chat that was previously `running` is no longer in the
//         active-runs list, OR moved to `idle` / `done` (PRD §7.4
//         "the agent stops with new content"). We treat "left the
//         running set" as "stopped" — the chat's events stream
//         will have the actual content when the user re-opens it.
//
//     A transition is fired AT MOST ONCE per poll cycle per chat —
//     we keep a per-conversation last-known status map and only
//     notify when the new status differs from the previously seen
//     one.
//
//   * A `WidgetsBindingObserver` adapter (`BackgroundLifecycleNotifier`)
//     so the controller can be hooked up to the real app shell with
//     a single `ref.read(...).attach()` call in `PocketHandsApp`.
//
// What this file deliberately does NOT do
// =======================================
//
//   * It does NOT spawn a real `dart:isolate`. On iOS the OS suspends
//     the entire process (every isolate included) shortly after the
//     app is backgrounded; on Android a separate isolate doesn't
//     survive Doze either. The only reliable "keep working while the
//     phone is locked" path is FCM (PRD's own note above). Calling
//     this a "lightweight isolate" in the PRD is a metaphor for
//     "off-screen worker that costs little", which is exactly what a
//     `Timer.periodic` gated by lifecycle gives us — and it composes
//     correctly with the FCM path that lands in M8 (the FCM handler
//     will route through the same `NotificationSink`).
//
//   * It does NOT actually display platform notifications. The
//     `NotificationSink` is the seam — wiring it to
//     `flutter_local_notifications` (or FCM's `onMessage` for
//     foreground reception) is an M8 task and explicitly out of
//     scope for this checkbox.
//
//   * It does NOT poll the per-conversation events stream. That
//     would be much heavier (one extra HTTP per active chat) and
//     PRD §7.4 only requires we know *that* the status changed —
//     the contents are picked up by the foreground `ChatScreen`'s
//     own poll loop on resume.

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/auth/account.dart';
import '../core/auth/auth_controller.dart';
import '../core/server/server_config.dart';
import '../features/projects/app_conversation.dart';
import '../features/projects/app_conversations_service.dart';

/// How often the background poller hits `/app-conversations/search`
/// while it is active. Provider-scoped so widget/unit tests can pin
/// it to a tiny duration for fast assertions.
final backgroundPollIntervalProvider =
    Provider<Duration>((_) => const Duration(seconds: 30));

/// Server-side status filter used by the background poller. Identical
/// to the one used by the foreground [ActiveRunsScreen] so the two
/// stay in lock-step on what "live" means.
const List<String> kBackgroundPollStatusFilter = <String>[
  'running',
  'awaiting_user_input',
];

/// Why a notification is being fired. Public so callers (M8 plumbing,
/// tests) can branch on the cause.
enum BackgroundNotificationKind {
  /// The agent moved into `awaiting_user_input` — the user needs to
  /// come back and answer something. (PRD §7.4 "awaiting_input")
  awaitingInput,

  /// The conversation moved into `error`. (PRD §7.4 "error")
  error,

  /// The conversation is no longer in the live-runs list — the agent
  /// "stopped" (finished / idle / done / paused / dropped off the
  /// server's `status__in=running,awaiting_user_input` result).
  /// (PRD §7.4 "the agent stops with new content")
  stopped,
}

/// Value type passed to the [NotificationSink]. Kept small on purpose —
/// the M8 platform-notification layer will use the conversation id
/// to build a deep link (`oh://conversations/<id>` per PRD §6.3).
@immutable
class BackgroundNotification {
  const BackgroundNotification({
    required this.conversationId,
    required this.title,
    required this.kind,
    this.selectedRepository,
  });

  final String conversationId;
  final String title;
  final BackgroundNotificationKind kind;
  final String? selectedRepository;

  @override
  bool operator ==(Object other) =>
      other is BackgroundNotification &&
      other.conversationId == conversationId &&
      other.title == title &&
      other.kind == kind &&
      other.selectedRepository == selectedRepository;

  @override
  int get hashCode =>
      Object.hash(conversationId, title, kind, selectedRepository);

  @override
  String toString() =>
      'BackgroundNotification($conversationId, $kind, "$title")';
}

/// Sink the background poller drives when a chat's status transitions.
/// Will be implemented against `flutter_local_notifications` and FCM
/// in M8 (PRD §8); for now the default sink is a no-op so the poller
/// itself is shippable and testable in isolation.
abstract class NotificationSink {
  Future<void> fire(BackgroundNotification notification);
}

class _NoopNotificationSink implements NotificationSink {
  const _NoopNotificationSink();
  @override
  Future<void> fire(BackgroundNotification notification) async {}
}

/// Provider-scoped sink. Tests override with a recording sink.
final notificationSinkProvider =
    Provider<NotificationSink>((_) => const _NoopNotificationSink());

/// Tracks app lifecycle state for the [BackgroundChatPolling]
/// controller. Provider-scoped so widget tests can pin the value
/// without registering a real [WidgetsBindingObserver].
final appLifecycleStateProvider =
    StateProvider<AppLifecycleState>((_) => AppLifecycleState.resumed);

/// State of the background poller. Read by tests / dev-overlay; not
/// rendered in the UI today (the foreground `ActiveRunsScreen` is the
/// user-facing surface).
@immutable
class BackgroundPollingState {
  const BackgroundPollingState({
    required this.isPolling,
    required this.hasRunningChat,
    required this.lifecycle,
    required this.knownStatuses,
  });

  /// True when the periodic timer is currently scheduled.
  final bool isPolling;

  /// Mirrors what the active-runs poll last reported — set by callers
  /// (foreground ActiveRunsScreen) so we don't have to also poll while
  /// foregrounded. False forces the background timer off.
  final bool hasRunningChat;

  /// Most recent lifecycle value the controller has been told about.
  final AppLifecycleState lifecycle;

  /// Last-known status per conversation id. Used to detect
  /// transitions across polls. Kept in [BackgroundPollingState] (not
  /// in a private field) so tests can introspect it.
  final Map<String, AppConversationStatus> knownStatuses;

  BackgroundPollingState copyWith({
    bool? isPolling,
    bool? hasRunningChat,
    AppLifecycleState? lifecycle,
    Map<String, AppConversationStatus>? knownStatuses,
  }) {
    return BackgroundPollingState(
      isPolling: isPolling ?? this.isPolling,
      hasRunningChat: hasRunningChat ?? this.hasRunningChat,
      lifecycle: lifecycle ?? this.lifecycle,
      knownStatuses: knownStatuses ?? this.knownStatuses,
    );
  }
}

/// The poller itself. Owns a single optional [Timer.periodic] gated
/// by lifecycle + "has running chat" flags. Wired in `app.dart` via
/// [BackgroundLifecycleNotifier].
class BackgroundChatPolling extends Notifier<BackgroundPollingState> {
  Timer? _timer;
  bool _pollInFlight = false;
  bool _disposed = false;

  @override
  BackgroundPollingState build() {
    ref.onDispose(() {
      _disposed = true;
      _timer?.cancel();
      _timer = null;
    });
    // React to lifecycle changes pushed via `appLifecycleStateProvider`.
    // (Production wires this from a `WidgetsBindingObserver`; tests
    // poke the provider directly.)
    ref.listen<AppLifecycleState>(appLifecycleStateProvider, (prev, next) {
      state = state.copyWith(lifecycle: next);
      _reconcileTimer();
    });
    // If the server URL or the active account changes we wipe the
    // last-known status map — the previous statuses belonged to a
    // different user's data and would generate spurious "stopped"
    // notifications for chats that simply aren't visible anymore.
    ref.listen<ServerConfig>(serverConfigProvider, (_, _) {
      state = state.copyWith(knownStatuses: const {});
    });
    ref.listen<AsyncValue<Account?>>(authControllerProvider, (prev, next) {
      final prevId = prev?.valueOrNull?.userId;
      final nextId = next.valueOrNull?.userId;
      if (prevId != nextId) {
        state = state.copyWith(knownStatuses: const {});
      }
    });
    return BackgroundPollingState(
      isPolling: false,
      hasRunningChat: false,
      lifecycle: ref.read(appLifecycleStateProvider),
      knownStatuses: const {},
    );
  }

  /// Called by the foreground `ActiveRunsScreen` (or any other future
  /// caller that has fresh ground-truth) to tell the poller whether
  /// any conversation is currently in a live status. When this flips
  /// to `false` the background timer cancels itself.
  void setHasRunningChat(bool value) {
    if (state.hasRunningChat == value) return;
    state = state.copyWith(hasRunningChat: value);
    _reconcileTimer();
  }

  /// Public hook for the lifecycle observer adapter.
  void setLifecycle(AppLifecycleState lifecycle) {
    ref.read(appLifecycleStateProvider.notifier).state = lifecycle;
  }

  /// Run a poll immediately. Public so tests can drive the loop
  /// deterministically without waiting for the timer.
  @visibleForTesting
  Future<void> pollNow() => _poll();

  void _reconcileTimer() {
    final shouldPoll = _shouldPoll();
    if (shouldPoll && _timer == null) {
      final interval = ref.read(backgroundPollIntervalProvider);
      _timer = Timer.periodic(interval, (_) => unawaited(_poll()));
      state = state.copyWith(isPolling: true);
      // Fire the first poll on the next microtask so any state
      // listener has a chance to see `isPolling=true` first.
      Future.microtask(_poll);
    } else if (!shouldPoll && _timer != null) {
      _timer?.cancel();
      _timer = null;
      state = state.copyWith(isPolling: false);
    }
  }

  bool _shouldPoll() {
    if (!state.hasRunningChat) return false;
    switch (state.lifecycle) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        return true;
      case AppLifecycleState.resumed:
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        // When the user is actively in the app (resumed/inactive) the
        // foreground `ActiveRunsScreen` poll covers the same ground —
        // no need to double up. `detached` means the engine is being
        // torn down; nothing to do.
        return false;
    }
  }

  Future<void> _poll() async {
    // Bail out if the controller has been disposed since the
    // microtask / timer was scheduled — accessing `ref` after
    // dispose would throw.
    if (_disposed) return;
    // Re-evaluate the gate every tick — the lifecycle may have flipped
    // between scheduling and firing.
    if (!_shouldPoll()) return;
    if (_pollInFlight) return; // coalesce overlapping ticks
    _pollInFlight = true;
    try {
      final baseUrl = ref.read(serverConfigProvider).baseUrl;
      final account = ref.read(authControllerProvider).valueOrNull;
      if (account == null) {
        // No active account → no JWT to send → don't poll. We'll
        // re-engage when the user signs back in (account change wipes
        // the known-status map above).
        return;
      }
      final service = ref.read(appConversationsServiceProvider);
      final result = await service.search(
        baseUrl: baseUrl,
        statusIn: kBackgroundPollStatusFilter,
      );
      if (_disposed) return;
      if (result is AppConversationsOk) {
        await _processOk(result.items);
      }
      // Errors / unauthorized are silently dropped — the foreground
      // surfaces will surface them. We deliberately don't fire an
      // "error" notification just because a poll failed.
    } finally {
      _pollInFlight = false;
    }
  }

  Future<void> _processOk(List<AppConversation> liveRows) async {
    final prev = state.knownStatuses;
    final next = <String, AppConversationStatus>{};
    final sink = ref.read(notificationSinkProvider);
    final notifications = <BackgroundNotification>[];

    // Build the next status map and detect awaitingInput / error
    // transitions on chats currently in the live set.
    final liveIds = <String>{};
    for (final conv in liveRows) {
      liveIds.add(conv.id);
      next[conv.id] = conv.status;
      final prevStatus = prev[conv.id];
      if (prevStatus == conv.status) continue;
      switch (conv.status) {
        case AppConversationStatus.awaitingInput:
          notifications.add(BackgroundNotification(
            conversationId: conv.id,
            title: conv.title,
            kind: BackgroundNotificationKind.awaitingInput,
            selectedRepository: conv.selectedRepository,
          ));
        case AppConversationStatus.error:
          notifications.add(BackgroundNotification(
            conversationId: conv.id,
            title: conv.title,
            kind: BackgroundNotificationKind.error,
            selectedRepository: conv.selectedRepository,
          ));
        case AppConversationStatus.running:
        case AppConversationStatus.idle:
        case AppConversationStatus.paused:
        case AppConversationStatus.done:
        case AppConversationStatus.unknown:
          // No-op: only the two "user attention required" transitions
          // above warrant a notification while still in the live set.
          break;
      }
    }

    // Detect chats that previously had a status (we were watching
    // them) but are no longer in the live-runs response — "the agent
    // stopped with new content" (PRD §7.4).
    for (final entry in prev.entries) {
      if (liveIds.contains(entry.key)) continue;
      // Don't notify for previously-known chats that were already in
      // a non-live status — we only want to catch the running →
      // stopped transition. Awaiting-input → stopped is also worth
      // surfacing (the agent decided it was done without further input).
      final prevStatus = entry.value;
      if (prevStatus == AppConversationStatus.running ||
          prevStatus == AppConversationStatus.awaitingInput) {
        notifications.add(BackgroundNotification(
          conversationId: entry.key,
          title: _titleHintFromKnown(entry.key) ?? entry.key,
          kind: BackgroundNotificationKind.stopped,
        ));
      }
    }

    state = state.copyWith(knownStatuses: next);

    for (final n in notifications) {
      await sink.fire(n);
    }
  }

  /// We don't keep titles in the known-status map (it's keyed by
  /// status only — cheap), so a `stopped` notification falls back to
  /// the conversation id as the title. This is fine: the M8
  /// notification layer can resolve the id → title server-side via a
  /// follow-up `/app-conversations/{id}` lookup when it builds the
  /// platform notification payload.
  String? _titleHintFromKnown(String id) => null;
}

final backgroundChatPollingProvider =
    NotifierProvider<BackgroundChatPolling, BackgroundPollingState>(
  BackgroundChatPolling.new,
);

/// `WidgetsBindingObserver` adapter — install this once in the root
/// widget so `BackgroundChatPolling` learns about real lifecycle
/// changes. Production-only; tests poke `appLifecycleStateProvider`
/// directly so they don't need a `WidgetsBinding`.
class BackgroundLifecycleNotifier extends WidgetsBindingObserver {
  BackgroundLifecycleNotifier(this._ref);
  final Ref _ref;

  void attach() {
    WidgetsBinding.instance.addObserver(this);
  }

  void detach() {
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _ref.read(backgroundChatPollingProvider.notifier).setLifecycle(state);
  }
}

final backgroundLifecycleNotifierProvider =
    Provider<BackgroundLifecycleNotifier>((ref) {
  final notifier = BackgroundLifecycleNotifier(ref);
  ref.onDispose(notifier.detach);
  return notifier;
});
