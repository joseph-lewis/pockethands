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
//   - Markdown rendering, code blocks: done in a sibling tracker
//     line — see [MessageBubble] in `message_bubble.dart`. Syntax
//     highlighting (flutter_highlight per PRD §6.1) is not in
//     scope for that line either and stays deferred until a future
//     tracker item asks for it.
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
import 'message_bubble.dart';
import 'send_message_service.dart';
import 'status_pill.dart';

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

  /// Monotonic counter for optimistic-message ids — every add gets a
  /// unique `optimistic-N` so the value-equality check against
  /// server-issued event ids can never collide.
  int _optimisticSeq = 0;

  /// Insert an optimistic user message bubble into the state and
  /// return its synthesized id so the composer can later remove it
  /// if the POST fails (tracker line "Optimistic UI: user bubble
  /// appears instantly, then reconciles with the server event").
  ///
  /// The bubble is added to a separate `optimistic` queue so the
  /// polled `lastCursor` is never moved by a local-clock timestamp.
  /// The next successful events poll calls [_reconcileOptimistic]
  /// which drops any optimistic row whose trimmed text matches a
  /// real server `kind=message` / `role=user` event.
  String addOptimisticUserMessage(String text) {
    final id = 'optimistic-$conversationId-${_optimisticSeq++}';
    final event = ConversationEvent.optimisticUserMessage(
      id: id,
      text: text,
      timestamp: DateTime.now(),
    );
    state = state.copyWith(
      optimistic: <ConversationEvent>[...state.optimistic, event],
    );
    return id;
  }

  /// Remove a previously-added optimistic message by its synthesized
  /// id. Used by the composer when the POST fails so the failed
  /// bubble doesn't linger in the chat.
  void removeOptimistic(String optimisticId) {
    final current = state.optimistic;
    if (current.isEmpty) return;
    final filtered = <ConversationEvent>[
      for (final e in current)
        if (e.id != optimisticId) e,
    ];
    if (filtered.length == current.length) return;
    state = state.copyWith(optimistic: filtered);
  }

  /// Drop any optimistic user-message rows whose trimmed text now
  /// appears as a real server `kind=message` / `role=user` event in
  /// [serverEvents]. Each server event consumes at most one optimistic
  /// row — sending the same text twice creates two optimistic rows
  /// and they reconcile against two server rows, not one.
  static List<ConversationEvent> _reconcileOptimistic(
    List<ConversationEvent> optimistic,
    List<ConversationEvent> serverEvents,
  ) {
    if (optimistic.isEmpty) return optimistic;
    // Bag of server user-message texts (trimmed). Decrement as we
    // match each optimistic row against it so duplicates pair up
    // one-to-one rather than collapsing.
    final bag = <String, int>{};
    for (final e in serverEvents) {
      if (e.isOptimistic) continue;
      if (e.kind != ConversationEventKind.message) continue;
      if (e.role != MessageRole.user) continue;
      final t = e.text?.trim();
      if (t == null || t.isEmpty) continue;
      bag[t] = (bag[t] ?? 0) + 1;
    }
    final survivors = <ConversationEvent>[];
    for (final opt in optimistic) {
      final t = opt.text?.trim() ?? '';
      final count = bag[t] ?? 0;
      if (count > 0) {
        bag[t] = count - 1;
        continue; // server has echoed it — drop the placeholder.
      }
      survivors.add(opt);
    }
    return survivors;
  }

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
        AgentStatus status = state.agentStatus;
        for (final e in items) {
          final t = e.timestamp;
          if (t != null && (cursor == null || t.isAfter(cursor))) {
            cursor = t;
          }
          // Walk the batch in arrival (chronological) order; the
          // last `agent_state_change` event wins. PRD §4.3 lists
          // `agent_state_change` as the canonical pill source.
          if (e.kind == ConversationEventKind.agentStateChange) {
            status = agentStatusFromRaw(e.agentState);
          }
        }
        // Reconcile pending optimistic bubbles: drop any whose text
        // is now echoed by a real server user-message event. Done
        // against the freshly-merged event list (not just `items`)
        // so a reconciliation that depends on an earlier batch still
        // resolves on the next poll.
        final reconciled = _reconcileOptimistic(state.optimistic, merged);
        state = state.copyWith(
          events: merged,
          optimistic: reconciled,
          lastCursor: cursor,
          bootstrapping: false,
          lastResult: result,
          agentStatus: status,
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
      // Stacked column: message list (scrollable) on top, sticky
      // composer at the bottom. We don't show the composer when the
      // session is unauthorized — sending while signed-out would just
      // 401 again and the user is about to be bounced to /onboarding.
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            // Status pill — thin strip directly under the app bar
            // showing the agent's current state (PRD §7.4 "Status
            // strip"). Driven by the latest `agent_state_change`
            // event in the polled stream; collapses to zero height
            // when idle so a quiet chat doesn't carry a banner.
            StatusPill(
              key: const ValueKey('chat-status-pill'),
              status: s.agentStatus,
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => ref
                    .read(chatEventsControllerProvider(conversationId).notifier)
                    .refresh(),
                child: _body(context, s),
              ),
            ),
            if (!s.unauthorized)
              Composer(conversationId: conversationId),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context, ChatEventsState s) {
    if (s.unauthorized) return const _ChatUnauthorized();
    if (s.bootstrapping) return const _ChatLoading();
    // Combine server events (already-confirmed) with any still-pending
    // optimistic user bubbles (PRD §7.4 tracker "Optimistic UI") —
    // optimistic rows render after the server rows so the user sees
    // their just-sent message at the bottom of the list, just like
    // a real one.
    final messages = <ConversationEvent>[
      for (final e in s.events)
        if (e.isRenderableMessage) e,
      for (final e in s.optimistic)
        if (e.isRenderableMessage) e,
    ];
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

// =====================================================================
//                           COMPOSER
// =====================================================================
//
// Tracker line: "Composer with plain text send + /send-message".
//
// This is the minimal version of the composer per PRD §7.4:
//   - Multi-line text field (1–5 lines, then internal scroll).
//   - "Send" icon button on the right that POSTs to
//     `/api/v1/app-conversations/{id}/send-message` (PRD §4.2) via
//     [SendMessageService].
//   - Disabled when the field is empty or a send is in flight.
//   - Surfaces 401 / 429 / network errors as a non-blocking SnackBar.
//     401 also tears down the active account via the existing auth
//     interceptor (so the router redirect kicks the user back to
//     onboarding) — we don't double-handle it here.
//   - After a successful send, the field clears and the message
//     appears in the chat the next time the events poll completes
//     (PRD §4.3 — typically within 2s). The composer also triggers
//     an immediate `refresh()` on the events controller so the user
//     doesn't have to wait for the next scheduled tick.
//
// Deliberate scope cuts (explicit per tracker order — DO NOT add
// these here without a tracker line):
//   - Status pills wired to `agent_state_change` events: next M4 line.
//   - Optimistic UI (user bubble appears instantly, then reconciles
//     with the server event): next M4 line. This iter waits for the
//     server event to arrive via the events poll.
//   - Pending-messages queue (composer detects busy state, queues
//     via `/pending-messages`): M5.
//   - Mic button: M7.
//   - + button (attach image / file / `@file`): M7.

/// Family-keyed controller for the composer. Holds the text field's
/// current value, the in-flight `isSending` flag, and any transient
/// error. Family-keyed by conversation id so two open chats don't
/// share state (currently we only ever show one at a time, but the
/// family keeps `autoDispose` semantics consistent with the events
/// controller).
final composerControllerProvider = AutoDisposeStateNotifierProvider.family<
    ComposerController, ComposerState, String>((ref, conversationId) {
  return ComposerController(ref: ref, conversationId: conversationId);
});

class ComposerController extends StateNotifier<ComposerState> {
  ComposerController({
    required Ref ref,
    required this.conversationId,
  })  : _ref = ref,
        super(const ComposerState());

  final Ref _ref;
  final String conversationId;

  CancelToken? _inflight;
  bool _disposed = false;

  /// Update the in-progress text. Called from the text field's
  /// `onChanged` so the send button's enabled state stays in sync.
  void updateText(String text) {
    if (state.text == text) return;
    state = state.copyWith(text: text);
  }

  /// POST the current text to `/send-message`. No-op when the field
  /// is empty or a previous send is still in flight.
  ///
  /// Drops an optimistic user bubble into the chat the instant we
  /// start the request (PRD §7.4, tracker line "Optimistic UI: user
  /// bubble appears instantly, then reconciles with the server
  /// event"). On success the bubble stays — it will be reconciled
  /// (de-duplicated) against the real server event once the next
  /// poll lands. On any failure (4xx / 5xx / network) we revoke the
  /// bubble so a failed send doesn't leave a ghost in the list.
  Future<SendMessageResult?> send() async {
    if (_disposed) return null;
    final trimmed = state.text.trim();
    if (trimmed.isEmpty) return null;
    if (state.isSending) return null;

    final cancel = CancelToken();
    _inflight = cancel;
    state = state.copyWith(isSending: true, clearError: true);

    // Insert the optimistic bubble BEFORE awaiting the POST so it
    // renders on the very next frame — that is the "appears
    // instantly" half of the tracker line. The id is captured so we
    // can revoke this exact bubble on failure even if the user
    // queued another send in the meantime.
    final chatNotifier =
        _ref.read(chatEventsControllerProvider(conversationId).notifier);
    final optimisticId = chatNotifier.addOptimisticUserMessage(trimmed);

    final service = _ref.read(sendMessageServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.send(
      baseUrl: baseUrl,
      conversationId: conversationId,
      text: trimmed,
      cancelToken: cancel,
    );

    if (_disposed) return result;
    _inflight = null;

    switch (result) {
      case SendMessageOk():
        state = const ComposerState();
        // Trigger an immediate poll so the just-sent message and the
        // agent's first reply appear without waiting for the next
        // scheduled tick. The optimistic bubble will be reconciled
        // against the server event by [ChatEventsController._apply].
        unawaited(chatNotifier.refresh());
      case SendMessageUnauthorized():
        // The auth interceptor will route the user back to
        // onboarding. Revoke the optimistic bubble — there is no
        // session for the server to echo it back through.
        chatNotifier.removeOptimistic(optimisticId);
        state = state.copyWith(
          isSending: false,
          lastError: 'Your session expired. Please sign in again.',
        );
      case SendMessageBusy(:final message):
        // 429 / pending-queue full. Drop the placeholder — the
        // message did not land on the server.
        chatNotifier.removeOptimistic(optimisticId);
        state = state.copyWith(isSending: false, lastError: message);
      case SendMessageError(:final message):
        chatNotifier.removeOptimistic(optimisticId);
        state = state.copyWith(isSending: false, lastError: message);
    }
    return result;
  }

  /// Clear the last error after the UI has surfaced it. Lets us hide
  /// the SnackBar without re-shaping the state on the next keystroke.
  void clearError() {
    if (state.lastError == null) return;
    state = state.copyWith(clearError: true);
  }

  @override
  void dispose() {
    _disposed = true;
    _inflight?.cancel();
    _inflight = null;
    super.dispose();
  }
}

@immutable
class ComposerState {
  const ComposerState({
    this.text = '',
    this.isSending = false,
    this.lastError,
  });

  /// Current text-field contents. Mirrors what the user has typed
  /// but not yet sent.
  final String text;

  /// True while a `/send-message` POST is in flight. The send button
  /// shows a spinner and is disabled.
  final bool isSending;

  /// Most recent error message (from a 4xx / 5xx / network failure).
  /// Surfaced once via SnackBar, then cleared by [ComposerController.clearError].
  final String? lastError;

  /// The send button is enabled when there's something to send and
  /// we're not already mid-flight.
  bool get canSend => text.trim().isNotEmpty && !isSending;

  ComposerState copyWith({
    String? text,
    bool? isSending,
    String? lastError,
    bool clearError = false,
  }) {
    return ComposerState(
      text: text ?? this.text,
      isSending: isSending ?? this.isSending,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Sticky composer at the bottom of the chat. Multi-line text field
/// + send button. See file-header comment for scope.
class Composer extends ConsumerStatefulWidget {
  const Composer({super.key, required this.conversationId});

  final String conversationId;

  @override
  ConsumerState<Composer> createState() => _ComposerState();
}

class _ComposerState extends ConsumerState<Composer> {
  late final TextEditingController _textController;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(
      text: ref.read(composerControllerProvider(widget.conversationId)).text,
    );
    _focusNode = FocusNode();
  }

  @override
  void dispose() {
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final notifier =
        ref.read(composerControllerProvider(widget.conversationId).notifier);
    final result = await notifier.send();
    if (!mounted) return;
    if (result is SendMessageOk) {
      _textController.clear();
      // Keep focus so dictation / fast follow-up works naturally.
      _focusNode.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(composerControllerProvider(widget.conversationId));
    // Surface a transient error once. Hide it from state after we've
    // shown it so the next keystroke doesn't re-trigger the SnackBar.
    final err = state.lastError;
    if (err != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final messenger = ScaffoldMessenger.maybeOf(context);
        messenger?.hideCurrentSnackBar();
        messenger?.showSnackBar(SnackBar(content: Text(err)));
        ref
            .read(composerControllerProvider(widget.conversationId).notifier)
            .clearError();
      });
    }

    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      elevation: 4,
      child: Padding(
        // Bottom inset = keyboard + system gesture area, so the
        // composer floats above the on-screen keyboard cleanly.
        padding: EdgeInsets.fromLTRB(
          12,
          8,
          12,
          8 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('composer-text-field'),
                controller: _textController,
                focusNode: _focusNode,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.newline,
                enabled: !state.isSending,
                decoration: const InputDecoration(
                  hintText: 'Message',
                  border: OutlineInputBorder(),
                  isDense: true,
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
                onChanged: (v) => ref
                    .read(composerControllerProvider(widget.conversationId)
                        .notifier)
                    .updateText(v),
              ),
            ),
            const SizedBox(width: 8),
            // Send button — fixed footprint regardless of state so the
            // composer doesn't jump when a send is in flight.
            SizedBox(
              width: 48,
              height: 48,
              child: state.isSending
                  ? const Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : IconButton(
                      key: const ValueKey('composer-send-button'),
                      tooltip: 'Send',
                      icon: const Icon(Icons.send),
                      onPressed: state.canSend ? _send : null,
                    ),
            ),
          ],
        ),
      ),
    );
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
      itemBuilder: (context, i) => MessageBubble(
        key: ValueKey('event-${messages[i].id}'),
        event: messages[i],
      ),
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemCount: messages.length,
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
