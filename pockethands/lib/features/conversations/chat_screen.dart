// ChatScreen — message list with REST polling (PRD §4.3, §7.4, tracker M3).
//
// What this iteration ships (tracker line: "ChatScreen rendering
// messages from /conversation/{id}/events/search (poll every 2s while
// open)"):
//   - App bar showing the conversation id (renamable UX is later work).
//   - Message list rendering `kind=message` events as bubbles (user
//     right, assistant left). Other event kinds (action, observation,
//     agent_state_change, metrics) are decoded and held in state but
//     not visually rendered yet — see the next tracker lines for
//     markdown / composer / status pill.
//   - Polling: every 2s (overridable via [chatEventsPollIntervalProvider])
//     the screen fires `GET /api/v1/conversation/{id}/events/search`
//     with a `timestamp__gte` cursor that advances after each batch.
//   - Loading / empty / error / unauthorized placeholders so the user
//     never sees a half-broken list. Matches the placeholder model
//     used by ProjectDetailScreen for consistency.
//   - Pull-to-refresh forces an immediate re-poll from the current
//     cursor.
//
// Deliberate scope cuts (NOT in this task — explicit per tracker
// order):
//   - Markdown rendering, code-block syntax highlighting: NEXT
//     tracker line ("Markdown rendering, code blocks, basic message
//     UI"). Today we render `Text` widgets so the rendering layer
//     can be swapped in cleanly.
//   - Composer (text field, send button): M4 ("Composer with plain
//     text send + /send-message").
//   - Status pill wired to `agent_state_change`: M4 ("Status pills
//     wired to agent_state_change events").
//   - Tool-call / observation blocks: M4-ish, listed as part of the
//     basic message UI / status pill work.
//   - Model badge → switch_profile bottom sheet: M5.
//   - Pause/Resume / overflow menu / export: M5+.
//
// Polling lifecycle:
//   - The state notifier registered via `chatEventsControllerProvider`
//     is family-keyed by conversation id and `autoDispose`. Riverpod
//     calls `dispose` when the ChatScreen is popped, which cancels
//     the in-flight Dio call and the next-tick Timer. This is the
//     "while open" half of the tracker line — no polling once you
//     leave the screen.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import 'event.dart';
import 'events_service.dart';

/// Family-keyed controller. The key is the conversation id; one
/// controller per open chat. `autoDispose` is what stops the poll
/// when the user navigates away from this screen.
final chatEventsControllerProvider = AutoDisposeStateNotifierProvider.family<
    ChatEventsController, ChatEventsState, String>((ref, conversationId) {
  return ChatEventsController(
    ref: ref,
    conversationId: conversationId,
  );
});

class ChatEventsController extends StateNotifier<ChatEventsState> {
  ChatEventsController({
    required Ref ref,
    required this.conversationId,
  })  : _ref = ref,
        super(const ChatEventsState(events: <ConversationEvent>[])) {
    // Kick off the first poll immediately — don't make the user wait
    // 2s to see the backlog. Subsequent polls are scheduled by
    // [_scheduleNext].
    _pollOnce();
  }

  final Ref _ref;
  final String conversationId;

  CancelToken? _inflight;
  Timer? _scheduled;
  bool _disposed = false;

  /// Public hook for pull-to-refresh — fires an immediate poll without
  /// disturbing the 2s cadence. Returns the future so the
  /// [RefreshIndicator] knows when to drop its spinner.
  Future<void> refresh() async {
    _scheduled?.cancel();
    _scheduled = null;
    _inflight?.cancel();
    await _pollOnce();
  }

  Future<void> _pollOnce() async {
    if (_disposed) return;
    final cancel = CancelToken();
    _inflight = cancel;
    final service = _ref.read(eventsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.fetch(
      baseUrl: baseUrl,
      conversationId: conversationId,
      sinceTimestamp: state.lastCursor,
      cancelToken: cancel,
    );
    if (_disposed) return;
    _apply(result);
    _scheduleNext();
  }

  void _apply(EventsResult result) {
    switch (result) {
      case EventsUnauthorized():
        state = state.copyWith(
          unauthorized: true,
          bootstrapping: false,
          lastResult: result,
          clearError: true,
        );
      case EventsError(:final message):
        state = state.copyWith(
          bootstrapping: false,
          lastResult: result,
          lastError: message,
        );
      case EventsOk(:final items):
        final merged = _mergeEvents(state.events, items);
        DateTime? cursor = state.lastCursor;
        for (final e in items) {
          final t = e.timestamp;
          if (t != null && (cursor == null || t.isAfter(cursor))) {
            cursor = t;
          }
        }
        state = state.copyWith(
          events: merged,
          lastCursor: cursor,
          bootstrapping: false,
          lastResult: result,
          clearError: true,
        );
    }
  }

  /// Merge a freshly-polled batch into the existing event list:
  ///   - De-duplicate by event id (a poll firing right on the second
  ///     boundary can briefly see the same row twice).
  ///   - Preserve chronological order — incoming batch is appended
  ///     in arrival order; since we request `sort_order=TIMESTAMP`
  ///     the server returns them sorted, so a flat append is correct.
  static List<ConversationEvent> _mergeEvents(
    List<ConversationEvent> existing,
    List<ConversationEvent> incoming,
  ) {
    if (incoming.isEmpty) return existing;
    final seen = <String>{for (final e in existing) e.id};
    final merged = List<ConversationEvent>.of(existing);
    for (final e in incoming) {
      if (seen.add(e.id)) {
        merged.add(e);
      }
    }
    return merged;
  }

  void _scheduleNext() {
    if (_disposed) return;
    if (state.unauthorized) return; // No point polling — auth is gone.
    final interval = _ref.read(chatEventsPollIntervalProvider);
    _scheduled?.cancel();
    _scheduled = Timer(interval, _pollOnce);
  }

  @override
  void dispose() {
    _disposed = true;
    _scheduled?.cancel();
    _scheduled = null;
    _inflight?.cancel();
    _inflight = null;
    super.dispose();
  }
}

class ChatScreen extends ConsumerWidget {
  const ChatScreen({super.key, required this.conversationId});

  /// Conversation UUID — passed in via the route path parameter.
  final String conversationId;

  /// Route registered in `app.dart`. The `:id` segment is captured
  /// via `state.pathParameters['id']`.
  static const String routePath = '/conversations/:id';
  static const String routeName = 'chat';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(chatEventsControllerProvider(conversationId));
    return Scaffold(
      appBar: AppBar(
        title: Text(
          'Chat $conversationId',
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: RefreshIndicator(
        onRefresh: () =>
            ref.read(chatEventsControllerProvider(conversationId).notifier).refresh(),
        child: _body(context, s),
      ),
    );
  }

  Widget _body(BuildContext context, ChatEventsState s) {
    if (s.unauthorized) return const _ChatUnauthorized();
    if (s.bootstrapping) return const _ChatLoading();
    final messages =
        s.events.where((e) => e.isRenderableMessage).toList(growable: false);
    if (messages.isEmpty) {
      // If there are zero events at all AND we had an error, surface
      // the error. If we just have an empty backlog, show the "no
      // messages yet" placeholder so the user knows polling is live.
      if (s.events.isEmpty && s.lastError != null) {
        return _ChatError(message: s.lastError!);
      }
      return const _ChatEmpty();
    }
    return _MessageList(messages: messages);
  }
}

class _MessageList extends StatelessWidget {
  const _MessageList({required this.messages});
  final List<ConversationEvent> messages;

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      // Always-scrollable so RefreshIndicator engages even for short
      // lists (matches ProjectDetailScreen).
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
      itemBuilder: (context, i) =>
          _MessageBubble(key: ValueKey('event-${messages[i].id}'),
              event: messages[i]),
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemCount: messages.length,
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({super.key, required this.event});
  final ConversationEvent event;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isUser = event.role == MessageRole.user;
    final isSystem = event.role == MessageRole.system;
    final alignment =
        isUser ? Alignment.centerRight : Alignment.centerLeft;
    final bubbleColor = isUser
        ? scheme.primaryContainer
        : isSystem
            ? scheme.surfaceContainerHighest
            : scheme.surfaceContainer;
    final textColor = isUser
        ? scheme.onPrimaryContainer
        : isSystem
            ? scheme.onSurface
            : scheme.onSurface;
    return Align(
      alignment: alignment,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.85,
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: bubbleColor,
            borderRadius: BorderRadius.circular(12),
          ),
          // Plain `Text` — the next tracker line swaps this for a
          // markdown renderer with code-block highlighting.
          child: Text(
            event.text ?? '',
            style: TextStyle(color: textColor),
          ),
        ),
      ),
    );
  }
}

class _ChatLoading extends StatelessWidget {
  const _ChatLoading();
  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: const [
        SizedBox(height: 120),
        Center(child: CircularProgressIndicator()),
        SizedBox(height: 16),
        Center(child: Text('Loading messages…')),
      ],
    );
  }
}

class _ChatEmpty extends StatelessWidget {
  const _ChatEmpty();
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(Icons.chat_bubble_outline,
            size: 64, color: scheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Center(child: Text('No messages yet', style: text.titleMedium)),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            'Waiting for the agent. New events will appear here automatically.',
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}

class _ChatUnauthorized extends StatelessWidget {
  const _ChatUnauthorized();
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

class _ChatError extends StatelessWidget {
  const _ChatError({required this.message});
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
        Center(child: Text("Couldn't load messages", style: text.titleMedium)),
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
