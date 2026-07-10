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
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/cache/cache_scope.dart';
import '../../core/connectivity/connectivity_controller.dart';
import '../../core/diagnostics/perf_log.dart';
import 'package:path_provider/path_provider.dart';
import '../ide_chats/resume_seed.dart';
import '../ide_chats/resume_summarizer.dart';
import '../local_models/chat_routing.dart';
import '../local_models/local_ask_agent.dart';
import '../local_models/llama_cpp_inference_engine.dart'
    show LlamaCppInferenceEngine;
import '../local_models/local_inference_engine.dart'
    show LocalEngineUnavailable, LocalInferenceEngine;
import '../local_models/local_chat_providers.dart';
import '../local_models/local_chat_repository.dart';
import '../local_models/local_model_enabled_provider.dart';
import '../local_models/offline_files_policy.dart' show OfflineFilesPolicy;
import '../local_models/model_manager_service.dart';
import '../local_models/read_only_tools.dart';
import 'profiles_service.dart';
import '../../core/server/server_config.dart';
import '../../services/autopilot_classifier_api.dart';
import '../../services/clipboard_image_service.dart';
import '../../services/git_ops_api.dart';
import '../../services/file_attachment_service.dart';
import '../../services/image_attachment_service.dart';
import '../../services/push_notification_service.dart';
import '../../services/slash_command_handler.dart';
import '../../services/structured_questions.dart';
import '../../screens/ralph_stream_screen.dart';
import '../../widgets/ralph_status_tile.dart';
import 'mic_button_controller.dart';
import '../settings/dynamic_workflow_defaults_screen.dart';
import '../settings/project_settings/project_settings_screen.dart';
import '../settings/rules/rules_project_screen.dart';
import '../share_intake/share_intake_screen.dart';
import 'answer_round_service.dart';
import 'at_autocomplete_controller.dart';
import 'autopilot_appbar_action.dart';
import 'autopilot_loop_active.dart';
import 'autopilot_roof_banner.dart';
import 'autopilot_routing.dart';
import 'autopilot_suggestion_chip.dart';
import 'chat_branch_chip.dart';
import 'composer_draft_store.dart';
import 'events_repository.dart';
import 'git_bar_host.dart';
import 'git_conflict_banner.dart';
import 'ralph_theme.dart';
import 'event.dart';
import 'events_service.dart';
import 'file_upload_service.dart';
import 'manual_autopilot_action.dart';
import 'manual_dynamic_workflow_action.dart';
import 'message_bubble.dart';
import 'model_badge.dart';
import 'outbox_repository.dart';
import 'pending_messages_service.dart';
import 'pending_queue_ops.dart';
import 'question_card.dart';
import 'ralph_composer_status_strip.dart';
import 'repo_identity.dart';
import 'ralph_prd_sheet.dart';
import '../../services/ralph_api.dart';
import 'sandbox_actions_service.dart';
import 'sandbox_fs_service.dart';
import 'send_message_service.dart';
import 'new_chat/local_chat_title.dart';
import 'new_chat/new_chat_screen.dart' show NewChatHandoff;
import 'new_chat/sandbox_warmup_controller.dart';
import 'status_pill.dart';

/// PRD §4.4: "max 10 queued per conversation". Surfaced as a const so
/// the composer can pre-emptively disable enqueue once we've already
/// got 10 unconfirmed pendings on screen — the server would 429
/// anyway, but the local cap avoids a wasted round-trip and gives the
/// user immediate feedback ("queue full").
const int kPendingMessagesLimit = 10;

/// T13b: how long an optimistic user bubble may stay in-flight (faded,
/// awaiting a server echo) before the client gives up and flips it to a
/// Failed state with Retry / Discard. The server normally echoes the
/// canonical `kind=message` / `role=user` event within a poll or two
/// (~2s cadence); 45s is comfortably past that while still bounding how
/// long a silently-dropped message can sit greyed forever. Overridable
/// in tests via [ChatEventsController.armOptimisticTimeout].
const Duration kOptimisticSendTimeout = Duration(seconds: 45);

/// Family-keyed controller. The key is the conversation id; one
/// controller per open chat. `autoDispose` is what stops the poll
/// when the user navigates away from this screen.
final chatEventsControllerProvider =
    AutoDisposeStateNotifierProvider.family<
      ChatEventsController,
      ChatEventsState,
      String
    >((ref, conversationId) {
      return ChatEventsController(ref: ref, conversationId: conversationId);
    });

class ChatEventsController extends StateNotifier<ChatEventsState> {
  ChatEventsController({required Ref ref, required this.conversationId})
    : _ref = ref,
      super(const ChatEventsState(events: <ConversationEvent>[])) {
    // T-L6b2: a `local:`-prefixed conversation lives ONLY in the on-device
    // local-chat store — it has no server-side transcript, so polling the
    // events endpoint would just 404 every 2s. Hydrate its transcript from
    // [LocalChatRepository] and RETURN before wiring any server poll: no Dio
    // fetch, no 2s timer, no connectivity listener. Every NON-local
    // conversation falls through to the byte-for-byte-unchanged server flow
    // below.
    if (LocalChatRepository.isLocalId(conversationId)) {
      unawaited(_hydrateLocal());
      return;
    }
    // T-C6: seed the transcript from the offline cache IN PARALLEL with the
    // first network poll. The cache read is local (fast) so on a real device it
    // wins the race and paints the last-known transcript instantly; offline it
    // is the ONLY source (the poll fails with no events). Whichever returns
    // first, server events take precedence by id on merge. Fired unawaited so a
    // slow/unavailable SQLite open never delays the poll.
    unawaited(_hydrateFromCache());
    // T-C8 FOLLOW-UP: resume the 2s poll the instant the device regains a
    // network link. While offline [_pollOnce]/[_scheduleNext] short-circuit
    // (no timer is armed), so without this listener the poll would stay dead
    // until the screen is reopened. Only an offline→online edge re-kicks a
    // poll; an [unknown]→online settle is a no-op (the constructor already
    // fired the first poll). Tied to [_ref] so it's torn down on auto-dispose.
    _connectivitySub = _ref.listen<ConnectivityStatus>(
      connectivityControllerProvider,
      (previous, next) {
        if (next.isOnline && (previous?.isOffline ?? false)) {
          _pollOnce();
        }
      },
    );
    // Defunct-listener flood fix (2026-06-18): this provider is `autoDispose`.
    // When the screen is popped (notably the Continue-in-GoCode handoff, which
    // pushes a NEW ChatScreen over this one), the watching ConsumerElements go
    // *defunct synchronously*, but Riverpod DEFERS the provider's `dispose()`
    // past the current frame. An in-flight 2s poll that resolves inside that
    // window calls `state = …`, which synchronously notifies the now-defunct
    // ConsumerElement → `markNeedsBuild` on a defunct element assertion
    // (the hundreds of identical `_lifecycleState != defunct` crashes in the
    // logs). `onCancel` fires the INSTANT the last listener detaches — i.e. at
    // the START of that window, well before the deferred `dispose()` — so
    // flipping `_paused` here makes [_apply] drop the late batch instead of
    // notifying a dead element. `onResume` clears it if the provider is
    // re-listened before disposal (kept-alive re-entry).
    _ref.onCancel(() {
      _paused = true;
      // Stop the wasted work immediately: abort the in-flight fetch and the
      // pending 2s tick. Both are cheap to re-arm on resume.
      _inflight?.cancel();
      _scheduled?.cancel();
      _scheduled = null;
    });
    _ref.onResume(() {
      if (_disposed) return;
      _paused = false;
      // Re-listened before disposal — repaint promptly rather than waiting on a
      // timer we just cancelled.
      _pollOnce();
    });
    // Kick off the first poll immediately — don't make the user wait
    // 2s to see the backlog. Subsequent polls are scheduled by
    // [_scheduleNext].
    _pollOnce();
  }

  final Ref _ref;
  final String conversationId;

  CancelToken? _inflight;
  Timer? _scheduled;
  ProviderSubscription<ConnectivityStatus>? _connectivitySub;
  bool _disposed = false;

  /// True between the last listener detaching (`onCancel`) and either the
  /// provider being re-listened (`onResume`) or fully disposed. While paused,
  /// [_apply] drops poll results instead of writing `state` — writing would
  /// notify the just-unmounted (defunct) ConsumerElement and crash. See the
  /// `onCancel`/`onResume` wiring in the constructor for the full rationale.
  bool _paused = false;

  /// Open response-timing span: started when the agent transitions into
  /// `running` (first sign the server picked up the turn) and closed when it
  /// settles back to idle / awaiting-input / error. Measures end-to-end
  /// "time the agent spent responding" as seen by the client. Null when the
  /// agent is not currently working.
  PerfSpan? _responseSpan;

  /// Monotonic counter for optimistic-message ids — every add gets a
  /// unique `optimistic-N` so the value-equality check against
  /// server-issued event ids can never collide.
  int _optimisticSeq = 0;

  /// Monotonic counter for pending (queued) message ids. Disjoint
  /// from [_optimisticSeq] so a stray dedup never crosses streams.
  int _pendingSeq = 0;

  /// T13b: per-optimistic-id send-timeout timers. Armed by the composer
  /// after a successful POST and cancelled when the row reconciles (a
  /// server echo arrives), is discarded, or has already failed. Keyed by
  /// the synthesized `optimistic-…` id so each in-flight bubble times out
  /// independently.
  final Map<String, Timer> _optimisticTimeouts = <String, Timer>{};

  /// T13b: optimistic ids whose Retry re-send is currently in flight.
  /// Guards against a double-send when the user taps Retry twice before
  /// the first re-POST returns (tracker: "Retry re-enqueues exactly
  /// once").
  final Set<String> _retrying = <String>{};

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
  String addOptimisticUserMessage(
    String text, {
    List<String> imageUrls = const <String>[],
  }) {
    final id = 'optimistic-$conversationId-${_optimisticSeq++}';
    final event = ConversationEvent.optimisticUserMessage(
      id: id,
      text: text,
      imageUrls: imageUrls,
      timestamp: DateTime.now(),
    );
    state = state.copyWith(
      optimistic: <ConversationEvent>[...state.optimistic, event],
    );
    return id;
  }

  /// Insert a pending (queued-via-`/pending-messages`) user message
  /// into the state and return its synthesized id (PRD §4.4 +
  /// tracker line "Pending-messages queue UI"). The bubble renders
  /// in the PendingMessagesBar above the composer until either:
  ///   - the server echoes the matching `kind=message` /
  ///     `role=user` event in a poll batch (then it's reconciled
  ///     into the regular message list), or
  ///   - the user taps the × button on the chip and we call
  ///     [removePending] to drop it from the local view.
  ///
  /// Pending rows are tagged `isOptimistic=true` so they share the
  /// faded-bubble visual treatment with the in-flight optimistic
  /// row — to the user they are both "this has not yet been seen
  /// in the agent's transcript".
  ///
  /// [isOffline] tags the row as buffered to the durable offline outbox
  /// (PRD §4.6, T-C9 follow-up) so the PendingMessagesBar renders it with a
  /// distinct "⤴ queued offline" chip instead of the normal "agent is busy"
  /// pending look. The flusher reconciles the bubble away once it delivers
  /// the prompt server-side, exactly like an ordinary pending row.
  String addPendingMessage(String text, {bool isOffline = false}) {
    final id = 'pending-$conversationId-${_pendingSeq++}';
    final event = ConversationEvent.optimisticUserMessage(
      id: id,
      text: text,
      timestamp: DateTime.now(),
      isOffline: isOffline,
    );
    state = state.copyWith(
      pending: <ConversationEvent>[...state.pending, event],
    );
    return id;
  }

  /// Remove a previously-added pending message by its synthesized
  /// id. Used by the composer (on enqueue failure) and by the user
  /// tapping the × on a queued chip.
  ///
  /// NOTE: PRD §4.4 documents only POST for the pending-messages
  /// endpoint — there is no documented DELETE. Tapping × removes
  /// the chip from local state but the server may still deliver
  /// the message when the agent next idles. A future tracker line
  /// can wire a real DELETE once the server exposes one. We
  /// surface this caveat in the UI via the chip's tooltip.
  void removePending(String pendingId) {
    final current = state.pending;
    if (current.isEmpty) return;
    final filtered = <ConversationEvent>[
      for (final e in current)
        if (e.id != pendingId) e,
    ];
    if (filtered.length == current.length) return;
    state = state.copyWith(pending: filtered);
  }

  // ===================================================================
  // T13c — pending queue: reorder + edit + real delete.
  //
  // The on-screen `pending` list is the source of truth for queue
  // order/text; the server drains in insert order. The server exposes
  // no per-message DELETE/PATCH/reorder, so every user mutation here
  // (1) updates the local mirror immediately for snappy UX, then
  // (2) best-effort re-syncs the server via clear + re-add of the
  // survivors in the new order/text ([_resyncServerQueue]). If the
  // server lacks the DELETE route the re-sync degrades to local-only
  // (the documented gap) instead of duplicating messages.
  // ===================================================================

  /// True while a server re-sync is in flight; [_resyncDirty] coalesces
  /// rapid mutations (e.g. drag then edit) into a single trailing
  /// re-sync so we never interleave a clear with a half-finished
  /// re-add.
  bool _resyncInFlight = false;
  bool _resyncDirty = false;

  /// Reorder the queue: move the chip at [oldIndex] to [newIndex].
  /// Indices follow the ReorderableListView.onReorder convention
  /// (newIndex is the pre-removal insertion slot); we apply the
  /// standard adjustment before delegating to the pure helper.
  void reorderPending(int oldIndex, int newIndex) {
    final current = state.pending;
    if (oldIndex < 0 || oldIndex >= current.length) return;
    var to = newIndex;
    if (to > oldIndex) to -= 1;
    if (to == oldIndex) return;
    state = state.copyWith(
      pending: PendingQueueOps.move(current, oldIndex, to),
    );
    unawaited(_resyncServerQueue());
  }

  /// Edit the text of the queued row [pendingId] in place. A blank
  /// edit is ignored (deletion is its own explicit action).
  void editPending(String pendingId, String newText) {
    final current = state.pending;
    final updated = PendingQueueOps.editText(current, pendingId, newText);
    if (identical(updated, current)) return;
    state = state.copyWith(pending: updated);
    unawaited(_resyncServerQueue());
  }

  /// User-intent delete of a queued row: drop it from the local mirror
  /// AND re-sync the server so it does NOT get delivered later (T13c
  /// acceptance: "delete one and confirm it does NOT later get
  /// delivered"). Distinct from [removePending], which is the silent
  /// local-only removal used by the composer's enqueue-failure paths.
  void deletePending(String pendingId) {
    final current = state.pending;
    final filtered = PendingQueueOps.removeById(current, pendingId);
    if (identical(filtered, current)) return;
    state = state.copyWith(pending: filtered);
    unawaited(_resyncServerQueue());
  }

  /// Best-effort: clear the server's pending queue then re-add the
  /// current local survivors in order, so the server's delivery order
  /// matches the on-screen order after a reorder/edit/delete. Coalesces
  /// concurrent calls. If the server has no DELETE route
  /// ([ClearPendingMessagesUnsupported]) we leave the server untouched
  /// and keep the local mirror as the UX truth (documented gap) — we
  /// must NOT re-add on top of an un-cleared queue or we'd duplicate.
  Future<void> _resyncServerQueue() async {
    if (_disposed) return;
    _resyncDirty = true;
    if (_resyncInFlight) return;
    _resyncInFlight = true;
    try {
      final service = _ref.read(pendingMessagesServiceProvider);
      final baseUrl = _ref.read(serverConfigProvider).baseUrl;
      while (_resyncDirty) {
        _resyncDirty = false;
        final texts = PendingQueueOps.sendTexts(state.pending);
        final cleared = await service.clearAll(
          baseUrl: baseUrl,
          conversationId: conversationId,
        );
        if (_disposed) return;
        if (cleared is! ClearPendingMessagesOk) {
          // Server can't clear (no route / auth / error) — degrade to a
          // local-only mirror rather than risk duplicating messages.
          return;
        }
        for (final t in texts) {
          if (_disposed) return;
          await service.enqueue(
            baseUrl: baseUrl,
            conversationId: conversationId,
            text: t,
          );
          if (_disposed) return;
        }
      }
    } catch (e) {
      // Best-effort re-sync: clearAll/enqueue already map every failure
      // to a typed result and don't throw, but guard anyway so this
      // unawaited future can never surface an uncaught async error.
      // The local mirror stays as the UX truth (documented gap).
      debugPrint('[ChatScreen] pending-queue resync failed: $e');
    } finally {
      _resyncInFlight = false;
    }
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
    _cancelOptimisticTimeout(optimisticId);
    _retrying.remove(optimisticId);
    state = state.copyWith(optimistic: filtered);
  }

  /// T13b — arm the client-side send timeout for an in-flight optimistic
  /// bubble. Called by the composer right after a successful
  /// `/send-message` POST (the row is now waiting on the events poll to
  /// echo it back). If no matching server `kind=message` / `role=user`
  /// event reconciles the row within [timeout] (default
  /// [kOptimisticSendTimeout]), [_failOptimistic] flips the bubble to a
  /// Failed state so it no longer sticks greyed forever. Re-arming an
  /// already-armed id replaces the prior timer (the Retry path re-arms).
  void armOptimisticTimeout(
    String optimisticId, {
    Duration timeout = kOptimisticSendTimeout,
  }) {
    if (_disposed) return;
    _optimisticTimeouts.remove(optimisticId)?.cancel();
    _optimisticTimeouts[optimisticId] = Timer(
      timeout,
      () => _failOptimistic(optimisticId),
    );
  }

  void _cancelOptimisticTimeout(String optimisticId) {
    _optimisticTimeouts.remove(optimisticId)?.cancel();
  }

  /// Flip the optimistic row [optimisticId] to its Failed state (T13b):
  /// full-opacity bubble with a "Failed to send" line + Retry / Discard.
  /// No-op if the row is gone (already reconciled / discarded) or already
  /// failed. Cancels the timer so it never double-fires.
  void _failOptimistic(String optimisticId) {
    _cancelOptimisticTimeout(optimisticId);
    if (_disposed) return;
    final current = state.optimistic;
    var changed = false;
    final updated = <ConversationEvent>[
      for (final e in current)
        if (e.id == optimisticId && !e.sendFailed)
          () {
            changed = true;
            return e.copyWith(sendFailed: true);
          }()
        else
          e,
    ];
    if (!changed) return;
    state = state.copyWith(optimistic: updated);
  }

  /// T13b — re-send a Failed optimistic bubble's held text. Reuses the
  /// SAME bubble (no second row): clears its Failed flag, re-arms the
  /// timeout, and re-POSTs via [SendMessageService]. Guarded by
  /// [_retrying] so a double-tap enqueues the send exactly once. On a
  /// non-OK result the bubble flips straight back to Failed.
  Future<void> retryOptimistic(String optimisticId) async {
    if (_disposed) return;
    if (_retrying.contains(optimisticId)) return; // no double-send
    final row = _findOptimistic(optimisticId);
    if (row == null) return;
    final text = row.text?.trim() ?? '';
    if (text.isEmpty) return; // nothing re-sendable (image-only edge case)
    _retrying.add(optimisticId);
    // Visually return to the in-flight (faded) look and re-arm the timer.
    _setOptimisticFailed(optimisticId, false);
    armOptimisticTimeout(optimisticId);
    final service = _ref.read(sendMessageServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.send(
      baseUrl: baseUrl,
      conversationId: conversationId,
      text: text,
    );
    _retrying.remove(optimisticId);
    if (_disposed) return;
    switch (result) {
      case SendMessageOk():
        // The reconcile pass will drop the bubble once the server echoes
        // it; pull the next poll forward so that happens promptly.
        unawaited(refresh());
      default:
        // Couldn't re-send — flip back to Failed so Retry stays offered.
        _failOptimistic(optimisticId);
    }
  }

  /// T13b — user tapped Discard on a Failed optimistic bubble: drop it
  /// from the view (alias of [removeOptimistic], named for the UI intent).
  void discardOptimistic(String optimisticId) => removeOptimistic(optimisticId);

  ConversationEvent? _findOptimistic(String optimisticId) {
    for (final e in state.optimistic) {
      if (e.id == optimisticId) return e;
    }
    return null;
  }

  void _setOptimisticFailed(String optimisticId, bool failed) {
    final current = state.optimistic;
    var changed = false;
    final updated = <ConversationEvent>[
      for (final e in current)
        if (e.id == optimisticId && e.sendFailed != failed)
          () {
            changed = true;
            return e.copyWith(sendFailed: failed);
          }()
        else
          e,
    ];
    if (!changed) return;
    state = state.copyWith(optimistic: updated);
  }

  /// Build a multiset (bag) of trimmed server user-message texts
  /// from a merged event list. Used to reconcile both the optimistic
  /// (in-flight `/send-message`) and pending (queued via
  /// `/pending-messages`) bubbles against the canonical transcript.
  /// The bag is consumed in-place by [_reconcileAgainstBag] so two
  /// callers can drain a single bag jointly — if a user typed the
  /// same text twice (once queued, once sent) only one server echo
  /// will arrive, so we must NOT clear both placeholders.
  static Map<String, int> _userMessageBag(
    List<ConversationEvent> serverEvents,
  ) {
    final bag = <String, int>{};
    for (final e in serverEvents) {
      if (e.isOptimistic) continue;
      if (e.kind != ConversationEventKind.message) continue;
      if (e.role != MessageRole.user) continue;
      final t = e.text?.trim();
      if (t == null || t.isEmpty) continue;
      bag[t] = (bag[t] ?? 0) + 1;
    }
    return bag;
  }

  /// Drop any [rows] whose trimmed text has a positive count in
  /// [bag], decrementing the bag entry in-place. Sending the same
  /// text twice produces two placeholder rows and they reconcile
  /// against two server rows one-for-one, not greedily.
  static List<ConversationEvent> _reconcileAgainstBag(
    List<ConversationEvent> rows,
    Map<String, int> bag,
  ) {
    if (rows.isEmpty) return rows;
    final survivors = <ConversationEvent>[];
    for (final r in rows) {
      final t = r.text?.trim() ?? '';
      final count = bag[t] ?? 0;
      if (count > 0) {
        bag[t] = count - 1;
        continue; // server has echoed it — drop the placeholder.
      }
      survivors.add(r);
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

  /// T-C6: seed the transcript from the offline cache (drift `cache_events`).
  /// Best-effort + non-blocking: only seeds when the cache returns events AND
  /// the live poll hasn't already populated the list (server events are fresher
  /// and complete, so we never append older cached rows beneath them — that
  /// would break chronological order). When it DOES seed first, it also primes
  /// [ChatEventsState.lastCursor] from the newest cached timestamp so the first
  /// poll fetches only NEW events (incremental append) instead of the whole
  /// backlog again.
  Future<void> _hydrateFromCache() async {
    final scope = _ref.read(cacheScopeProvider);
    final cached = await _ref
        .read(eventsRepositoryProvider)
        .cached(scope: scope, conversationId: conversationId);
    if (_disposed || _paused || cached.isEmpty) return;
    // The poll already returned a batch → it owns the (fresher) transcript.
    if (state.events.isNotEmpty) return;
    DateTime? cursor = state.lastCursor;
    AgentStatus status = state.agentStatus;
    for (final e in cached) {
      final t = e.timestamp;
      if (t != null && (cursor == null || t.isAfter(cursor))) cursor = t;
      if (e.kind == ConversationEventKind.agentStateChange) {
        status = agentStatusFromRaw(e.agentState);
      }
    }
    state = state.copyWith(
      events: _mergeEvents(state.events, cached),
      lastCursor: cursor,
      agentStatus: status,
      // We have content to show — drop the initial spinner even if the live
      // poll is still in flight (the offline + perf win).
      bootstrapping: false,
    );
  }

  /// T-L6b2: hydrate a `local:` conversation's transcript from the on-device
  /// [LocalChatRepository] — a read-only resume on reopen (PRD §4.7 "resumes
  /// exactly like a cached server chat"). Local chats live only in the local
  /// tables and NEVER touch the network, so this is the SOLE source of their
  /// transcript; the constructor has already skipped the server poll for them.
  /// Account-scoped via [cacheScopeProvider] so two accounts on one device
  /// never see each other's local chats; when signed out there is nothing to
  /// read.
  Future<void> _hydrateLocal() async {
    final scope = _ref.read(cacheScopeProvider);
    if (scope == null) {
      if (_disposed || _paused) return;
      state = state.copyWith(bootstrapping: false);
      return;
    }
    // D2.2 reopen-fix: re-establish the per-conversation local-model selection
    // from the persisted `local_conversations.modelId`. Without this, reopening
    // a local chat from the recents list leaves [selectedModelProfileProvider]
    // null, so the NEXT send would route through [resolveChatLane] to the SERVER
    // lane instead of on-device — i.e. an existing local chat silently stops
    // being local after a reopen. The selection survives in drift (only local
    // choices persist, per [persistLocalModelId]); we lift it back into the
    // session provider so the local lane "resumes exactly like it was left".
    final localId = LocalChatRepository.ensureLocalId(conversationId);
    final convRow = await _ref
        .read(localConversationsDaoProvider)
        .getById(scope, localId);
    final restored = localProfileFromPersistedModelId(convRow?.modelId);
    if (!_disposed &&
        restored != null &&
        _ref.read(selectedModelProfileProvider(conversationId)) == null) {
      _ref.read(selectedModelProfileProvider(conversationId).notifier).state =
          restored;
    }
    final rows = await _ref
        .read(localChatRepositoryProvider)
        .hydrate(scope, conversationId);
    if (_disposed || _paused) return;
    state = state.copyWith(
      events: <ConversationEvent>[
        for (final e in rows)
          ConversationEvent(
            id: e.eventId,
            kind: ConversationEventKind.message,
            role: _localRole(e.role),
            text: e.content,
            timestamp: e.createdAt,
          ),
      ],
      bootstrapping: false,
    );
  }

  /// Public re-hydrate hook for the local lane: re-reads the on-device
  /// transcript from drift after a local turn is persisted (see
  /// `_ChatScreenState._sendLocalTurn`). Distinct from [refresh], which polls
  /// the SERVER — a local chat has no server transcript.
  Future<void> reloadLocal() => _hydrateLocal();

  /// Map a stored local-chat role string (`user`/`assistant`/`tool`/…) onto a
  /// [MessageRole] for rendering. Unknown roles (e.g. `tool` traces) fall
  /// through to [MessageRole.unknown] so they still surface in the transcript.
  static MessageRole _localRole(String raw) {
    switch (raw.toLowerCase()) {
      case 'user':
        return MessageRole.user;
      case 'assistant':
      case 'agent':
        return MessageRole.assistant;
      case 'system':
        return MessageRole.system;
      default:
        return MessageRole.unknown;
    }
  }

  /// T-C6: write the full chronological transcript back to the offline cache
  /// after a successful poll so the NEXT open can hydrate it. Best-effort +
  /// unawaited by the caller — a cache write never blocks the live chat.
  Future<void> _persistTranscript(List<ConversationEvent> events) async {
    final scope = _ref.read(cacheScopeProvider);
    await _ref
        .read(eventsRepositoryProvider)
        .persist(scope: scope, conversationId: conversationId, events: events);
  }

  Future<void> _pollOnce() async {
    if (_disposed || _paused) return;
    // T-L6b2: a `local:` conversation never has a server transcript — belt-and-
    // braces guard so a stray caller (e.g. [refresh]) can't fire a 404-looping
    // server fetch for an on-device chat. The constructor already skips the
    // poll for local ids; this keeps that invariant if any other path calls in.
    if (LocalChatRepository.isLocalId(conversationId)) return;
    // T-C8 FOLLOW-UP: skip the network fetch entirely when the device is
    // CONFIRMED offline — the cache already serves the transcript, so a
    // fail-fast Dio attempt every 2s only burns battery and spams the log.
    // We deliberately do NOT re-arm the timer here; the constructor's
    // connectivity listener kicks a fresh poll on reconnect. [unknown] counts
    // as online (see [ConnectivityStatusX.isOffline]) so a slow first probe
    // never suppresses the opening poll.
    if (_ref.read(connectivityControllerProvider).isOffline) return;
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
    // Belt-and-braces: a poll future can resolve in the async window between
    // the `_disposed` check in [_pollOnce] and this synchronous apply (the
    // provider is `autoDispose`, so navigating away tears the controller down
    // mid-flight). Writing `state` here would notify a now-defunct Consumer
    // Element → `markNeedsBuild` on a defunct element assertion. Re-check so a
    // late batch is dropped instead of crashing the frame.
    //
    // `_paused` covers the autoDispose deferred-teardown window: the last
    // ConsumerElement has unmounted (so notifying it would assert) but Riverpod
    // hasn't run `dispose()` yet, so `_disposed` is still false. Dropping the
    // batch here is safe — a re-listen repaints from the merged event list on
    // the next poll; a dispose makes the batch moot anyway.
    //
    // T33 FOLLOW-UP: the iter-044 flutter-run.log still showed the
    // `_lifecycleState != _ElementLifecycle.defunct` assertion firing at the
    // `state = copyWith(...)` write inside this method's EventsOk case even
    // though `5d34b96d` already added the `_disposed`/`_paused` guard above.
    // The residual window is StateNotifier's OWN teardown: after Riverpod
    // begins disposing the provider, `mounted` flips to false a beat before our
    // `dispose()` sets `_disposed`, so a late poll batch resolving in that gap
    // still calls `state=` and notifies a now-defunct Consumer Element. Guard
    // on the notifier's own `mounted` flag too — it is the authoritative
    // "can I write state without asserting?" signal for a StateNotifier.
    if (_disposed || _paused || !mounted) return;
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
        final AgentStatus prevStatus = state.agentStatus;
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
        //
        // The bag of server user-message texts is consumed jointly
        // by [optimistic] (in-flight `/send-message`) AND [pending]
        // (queued via `/pending-messages`) — if the same text was
        // both queued and (later) sent, only one server echo will
        // arrive, so we drain the bag in a single pass to avoid
        // double-clearing.
        final bag = _userMessageBag(merged);
        final reconciledOptimistic = _reconcileAgainstBag(
          state.optimistic,
          bag,
        );
        final reconciledPending = _reconcileAgainstBag(state.pending, bag);
        // T13b: a reconciled-away optimistic row means the server finally
        // echoed it — cancel its armed send-timeout (and clear any Retry
        // guard) so a stale timer can't flip a now-confirmed message to
        // Failed. Surviving rows keep their timers.
        if (_optimisticTimeouts.isNotEmpty || _retrying.isNotEmpty) {
          final survivingIds = <String>{
            for (final e in reconciledOptimistic) e.id,
          };
          final goneIds = <String>[
            for (final id in _optimisticTimeouts.keys)
              if (!survivingIds.contains(id)) id,
          ];
          for (final id in goneIds) {
            _cancelOptimisticTimeout(id);
          }
          _retrying.removeWhere((id) => !survivingIds.contains(id));
        }
        state = state.copyWith(
          events: merged,
          optimistic: reconciledOptimistic,
          pending: reconciledPending,
          lastCursor: cursor,
          bootstrapping: false,
          lastResult: result,
          agentStatus: status,
          clearError: true,
        );
        // Response-cycle timing: emit a perf span for how long the agent spent
        // "running" between user turns — i.e. server response time as observed
        // by the client poll. idle/awaiting → running opens it; running →
        // anything-else closes it.
        _trackResponseTiming(prevStatus, status);
        // T-C6: persist the freshly-merged transcript for offline re-open. Only
        // when this batch actually brought new events (an empty poll is a
        // no-op) and unawaited so the cache write never blocks the chat.
        if (items.isNotEmpty) {
          unawaited(_persistTranscript(merged));
        }
    }
  }

  /// Open/close [_responseSpan] on agent-status transitions so each agent
  /// response cycle gets a `chat.response` timing line. Called from [_apply]
  /// with the status BEFORE and AFTER applying the latest poll batch.
  void _trackResponseTiming(AgentStatus prev, AgentStatus next) {
    if (prev == next) return;
    final startedWorking =
        prev != AgentStatus.running && next == AgentStatus.running;
    final stoppedWorking =
        prev == AgentStatus.running && next != AgentStatus.running;
    if (startedWorking) {
      // Don't leak a prior span if we somehow missed the close edge.
      _responseSpan?.stop(phase: 'superseded');
      _responseSpan = PerfLog.start('chat.response', fields: {
        'conv': _shortConv(conversationId),
      });
    } else if (stoppedWorking) {
      // `error` closes as a failure so a failed agent run is visible in the
      // [PERF] stream; idle/awaiting-input close as a normal `done`.
      if (next == AgentStatus.error) {
        _responseSpan?.fail('agent error', phase: 'error');
      } else {
        _responseSpan?.stop(phase: next.name);
      }
      _responseSpan = null;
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

  /// Testing seam for [_mergeEvents] — the dedup-by-id transcript merge that
  /// backs J1 "resume a server chat" (history + pagination correct, no
  /// jump/duplication). Older paged-in rows and cache-hydrated rows both flow
  /// through this merge, so exercising it here proves the no-duplicate /
  /// order-preserving invariant without a live server.
  @visibleForTesting
  static List<ConversationEvent> mergeEventsForTest(
    List<ConversationEvent> existing,
    List<ConversationEvent> incoming,
  ) =>
      _mergeEvents(existing, incoming);

  void _scheduleNext() {
    if (_disposed || _paused) return;
    if (state.unauthorized) return; // No point polling — auth is gone.
    // T-C8 FOLLOW-UP: don't arm the 2s timer while offline — the connectivity
    // listener re-kicks [_pollOnce] on the offline→online edge, which re-arms
    // the cadence. Belt-and-braces with the guard in [_pollOnce]: even if a
    // timer were already pending when we go offline, the poll it fires no-ops.
    if (_ref.read(connectivityControllerProvider).isOffline) return;
    final interval = _ref.read(chatEventsPollIntervalProvider);
    _scheduled?.cancel();
    _scheduled = Timer(interval, _pollOnce);
  }

  @override
  void dispose() {
    _disposed = true;
    // Close any open response span so a chat torn down mid-agent-run records
    // that the run was abandoned (visible in [PERF]) rather than leaking.
    if (_responseSpan != null) {
      _responseSpan!.stop(phase: 'screen-closed');
      _responseSpan = null;
    }
    _scheduled?.cancel();
    _scheduled = null;
    _inflight?.cancel();
    _inflight = null;
    // T-C8 FOLLOW-UP: close the connectivity-resume listener so a transition
    // can't fire a poll after the controller is gone.
    _connectivitySub?.close();
    _connectivitySub = null;
    // T13b: tear down any armed send-timeout timers so they can't fire
    // after the controller is gone.
    for (final t in _optimisticTimeouts.values) {
      t.cancel();
    }
    _optimisticTimeouts.clear();
    super.dispose();
  }
}

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({
    super.key,
    required this.conversationId,
    this.newChatHandoff,
  });

  /// Conversation UUID — passed in via the route path parameter.
  final String conversationId;

  /// Optimistic new-chat hand-off (Issues 7+8). Non-null only when this chat
  /// was opened straight from the new-chat launcher for a pre-minted id whose
  /// sandbox is still warming up in the background. When set, the chat shows a
  /// "warming up" pill and HOLDS the first send until warmup reaches READY,
  /// then flushes the carried [NewChatHandoff.initialMessage] (if any).
  final NewChatHandoff? newChatHandoff;

  /// Route registered in `app.dart`. The `:id` segment is captured
  /// via `state.pathParameters['id']`.
  static const String routePath = '/conversations/:id';
  static const String routeName = 'chat';

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  // Captured at first `didChangeDependencies` (when an `InheritedWidget`
  // lookup is still valid) and reused in `dispose` (when it is not).
  // Riverpod's `ConsumerStatefulElement` invalidates its `ref` before
  // `State.dispose` runs, so we keep a direct container handle here
  // to clear the foregrounded marker on teardown.
  ProviderContainer? _container;

  /// Guards the optimistic-warmup hand-off message flush so it fires AT MOST
  /// once when the sandbox reaches READY (Issue 8). Set true the moment we
  /// attempt the flush so a rebuild can't double-send.
  bool _handoffFlushed = false;

  @override
  void initState() {
    super.initState();
    // PRD §9: when a push notification fires for a chat the user
    // is already viewing, suppress it. We publish the currently-
    // foregrounded conversation id on a post-frame callback so
    // the provider mutation doesn't happen inside `initState`
    // (Riverpod forbids that — modifying a provider mid-build
    // throws). The post-frame callback fires once the first
    // build settles, which is in-time for any push that arrives
    // after the screen is visible. See [PushNotificationListener].
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(foregroundedConversationIdProvider.notifier).state =
          widget.conversationId;
      // Instant local title (AI-free): when this chat was opened straight from
      // the picker with a first message, show a <=5-word interim title in the
      // app bar / list NOW — before the hidden server-side AI title callback
      // lands and supersedes it. Prefer the precomputed handoff hint; else
      // derive it here from the carried first message. Display-only; idempotent
      // (first hint per id wins). See [conversationTitleProvider] resolution.
      final handoff = widget.newChatHandoff;
      if (handoff != null) {
        final hint = handoff.localTitleHint?.trim().isNotEmpty == true
            ? handoff.localTitleHint!.trim()
            : deriveLocalChatTitle(handoff.initialMessage);
        if (hint != null && hint.isNotEmpty) {
          ref
              .read(localChatTitleProvider.notifier)
              .set(widget.conversationId, hint);
        }
      }
      // Phase 7: subscribe this device to the per-conversation FCM
      // topic (`conversations.<id>`) so the server-side Stop / ralph
      // hooks can fan a push out to every device interested in THIS
      // chat. Fire-and-forget (the stub no-ops; the real Firebase
      // impl subscribes the topic). Mirror-unsubscribed in `dispose`.
      // Best-effort: swallow async failures (transient FCM / network /
      // token errors) so they don't surface as uncaught zone errors —
      // a failed subscribe just means this device won't get this
      // chat's pushes until next open, never a crash.
      unawaited(
        ref
            .read(pushNotificationServiceProvider)
            .subscribeToConversation(widget.conversationId)
            .catchError((Object _) {}),
      );

      // Warm-on-open (reaped-sandbox recovery, 2026-06-05): when the user opens
      // an EXISTING chat (no new-chat handoff), proactively re-warm its sandbox
      // so it's hot by the time they type. The server reaps idle sandboxes after
      // ~30 min, so a chat opened hours/days later would otherwise dead-end on
      // the first send with "Sandbox not found". Re-running stream-start for the
      // same conversation id find-or-creates the sandbox (re-cloning the repo;
      // full history replays into the new agent's context) and resumes-if-paused
      // — it's idempotent for a still-running sandbox. New chats are skipped
      // (their warmup is already driven by the new-chat flow via the handoff).
      if (widget.newChatHandoff == null) {
        unawaited(_maybeWarmExistingChat());
      }
    });
  }

  /// Best-effort proactive warmup for an already-existing conversation opened
  /// from the list. Resolves the conversation's repo (via the same
  /// `/app-conversations/search`-backed [conversationRepoIdentityProvider] the
  /// branch chip uses) and kicks the idempotent [SandboxWarmupController]. No-op
  /// when the conversation has no repo, when warmup is already in flight for
  /// this id, or on any error — warming is an optimisation, never a hard
  /// dependency (the first send still recovers via "Restart & continue").
  Future<void> _maybeWarmExistingChat() async {
    if (!mounted) return;
    // Local-lane guard (2026-06-20): a chat bound to an on-device model NEVER
    // touches a server sandbox. Warming one would boot a Docker sandbox the
    // local lane never uses AND surface the "Warming up your sandbox…" pill on
    // a chat that runs entirely on-device. Skip warmup for any chat whose
    // selected profile is local (the badge's default-rebind / reopen-hydrate
    // both set this before the post-frame warm-on-open runs).
    final selProfile =
        ref.read(selectedModelProfileProvider(widget.conversationId));
    if (selProfile?.kind == ProfileKind.local) {
      debugPrint('[ChatScreen] warm-on-open: local lane — skipping warmup for '
          '${widget.conversationId}');
      return;
    }
    // D5.2 (offline break-fix): warming spins up a server-side sandbox, which
    // is pointless and noisy when the device has no network path. Skip warmup
    // entirely when offline — recovery-on-send still kicks warmup once the user
    // is back online and actually sends.
    if (ref.read(connectivityControllerProvider).isOffline) {
      debugPrint('[ChatScreen] warm-on-open: offline — skipping warmup for '
          '${widget.conversationId}');
      return;
    }
    final ChatRepoIdentity? identity;
    try {
      identity = await ref.read(
        conversationRepoIdentityProvider(widget.conversationId).future,
      );
    } catch (e) {
      // Swallow but breadcrumb: a regression resolving the repo would otherwise
      // look like normal UI until the first send hits a cold sandbox.
      debugPrint(
        '[ChatScreen] warm-on-open: repo lookup failed for '
        '${widget.conversationId}: $e — skipping warmup',
      );
      return; // recovery-on-send still works
    }
    if (!mounted) return;
    if (identity == null || identity.repoFullName.trim().isEmpty) {
      debugPrint(
        '[ChatScreen] warm-on-open: no repo for '
        '${widget.conversationId} — skipping warmup',
      );
      return;
    }
    debugPrint(
      '[ChatScreen] warm-on-open: warming ${widget.conversationId} '
      '(${identity.repoFullName})',
    );
    // `warmUp` is guarded internally (`_started`) so calling it for a chat whose
    // sandbox is already live just no-ops after the first invocation per id.
    ref
        .read(sandboxWarmupControllerProvider(widget.conversationId).notifier)
        .warmUp(
          conversationId: widget.conversationId,
          selectedRepository: identity.repoFullName,
          gitProvider: identity.gitProvider,
        );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Cache the container while the widget is still mounted so
    // `dispose` can read from it without going through `ref`.
    _container = ProviderScope.containerOf(context, listen: false);
  }

  @override
  void dispose() {
    // Clear the foregrounded pointer ONLY if it's still pointing
    // at us — a fast push-routed nav (Chat A → Chat B) may have
    // overwritten it in the meantime, and we don't want to clear
    // someone else's marker.
    final container = _container;
    if (container != null) {
      final notifier = container.read(
        foregroundedConversationIdProvider.notifier,
      );
      if (notifier.state == widget.conversationId) {
        notifier.state = null;
      }
      // Phase 7: mirror the `initState` subscribe — leave the
      // per-conversation FCM topic on close so a backgrounded /
      // archived chat stops fanning out pushes to this device. Read
      // through the cached container because Riverpod's `ref` is
      // already invalidated by the time `dispose` runs. Fire-and-
      // forget (stub no-ops; real impl unsubscribes the topic); swallow
      // async failures so a transient unsubscribe error can't surface
      // as an uncaught zone error during teardown.
      unawaited(
        container
            .read(pushNotificationServiceProvider)
            .unsubscribeFromConversation(widget.conversationId)
            .catchError((Object _) {}),
      );
    }
    super.dispose();
  }

  /// Send the optimistic new-chat hand-off first message once the sandbox is
  /// READY (Issue 8). Uses the same [sendMessageServiceProvider] the composer
  /// uses, then nudges the events poll so the bubble appears promptly. Failures
  /// are swallowed to a SnackBar — the user can always retype in the composer.
  Future<void> _flushHandoffMessage(String conversationId, String text) async {
    final service = ref.read(sendMessageServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await service.send(
      baseUrl: baseUrl,
      conversationId: conversationId,
      text: text,
    );
    if (!mounted) return;
    if (result is SendMessageOk) {
      ref.read(chatEventsControllerProvider(conversationId).notifier).refresh();
    } else if (result is! SendMessageUnauthorized) {
      // Leave the typed message in the composer is not possible here (it was on
      // the launcher), so surface a gentle retry hint.
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            "Couldn't send your first message — type it again to retry.",
          ),
        ),
      );
    }
  }

  /// Local-first new project (PRD §2.6 / deliverable 6): once the no-repo
  /// sandbox is READY, `git init` a real local repo in it via
  /// `POST /api/v1/git/local-init` so the agent creates files in a true git
  /// work tree (and a later Push can just add a remote). Idempotent server-side,
  /// so a duplicate call is harmless. Best-effort: any failure (incl. the 404
  /// before the server overlay is rebuilt) is swallowed — it must never break
  /// the chat. Runs once per chat (guarded by the [_handoffFlushed] latch set by
  /// the caller).
  Future<void> _localInitForHandoff(String conversationId) async {
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      final result = await ref
          .read(gitOpsApiProvider)
          .localInit(baseUrl: baseUrl, conversationId: conversationId);
      debugPrint(
        '[ChatScreen] local-init for $conversationId: '
        'initialized=${result.initialized} branch=${result.branch}',
      );
    } on GitOpException catch (e) {
      // Endpoint not live yet (operator rebuild pending) or a transient error —
      // the chat still works; the user just won't have a git repo until the
      // overlay ships. Breadcrumb only.
      debugPrint(
        '[ChatScreen] local-init skipped for $conversationId: '
        '${e.message}',
      );
    } catch (e) {
      debugPrint('[ChatScreen] local-init error for $conversationId: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final conversationId = widget.conversationId;
    final s = ref.watch(chatEventsControllerProvider(conversationId));

    // Optimistic new-chat flush (Issues 7+8): when this chat was opened from
    // the launcher with a carried first message, send it the instant the
    // background warmup reaches READY. Once-only (guarded by [_handoffFlushed]).
    final handoff = widget.newChatHandoff;
    if (handoff != null && !_handoffFlushed) {
      ref.listen<
        SandboxWarmupState
      >(sandboxWarmupControllerProvider(conversationId), (prev, next) {
        if (!_handoffFlushed && next.isReady) {
          _handoffFlushed = true;
          // Local-first new project (PRD §2.6): the sandbox booted with NO
          // repo, so `git init` a real local repo in it now that it's READY,
          // before any first message runs — the agent then creates files in
          // a true git work tree. Fire-and-forget + swallow (best-effort, like
          // warm-on-open): until the server overlay is rebuilt the endpoint
          // 404s, which must not break the chat.
          if (handoff.isLocalFirst) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              unawaited(_localInitForHandoff(conversationId));
            });
          }
          final msg = handoff.initialMessage?.trim();
          if (msg != null && msg.isNotEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              unawaited(_flushHandoffMessage(conversationId, msg));
            });
          }
        }
      });
    }

    // PRD §6.4: re-theme the whole chat page to Autopilot's orange brand while a
    // loop is LIVE for this conversation. The Agent⇄Autopilot toggle is gone
    // (Phase 5), so the orange chrome is re-keyed off "is an Autopilot loop
    // active?" instead of the removed mode flag — watching
    // [autopilotLoopActiveProvider] means the page re-themes the moment a loop
    // starts or finishes. The orange is scoped to this chat subtree only
    // (B-AC3) — wrapping the returned Scaffold in a `Theme` override recolours
    // every widget that reads `colorScheme` (the composer OutlineInputBorder,
    // accent text) without per-widget edits.
    final loopActive =
        ref.watch(autopilotLoopActiveProvider(conversationId)).valueOrNull ??
        false;
    // Conversation → stable repo identity for the auto-push branch chip
    // (GOCODE_NOTIFY PRD §2.5 / §5.3 / T-A7 follow-up). Resolves asynchronously
    // (one `/app-conversations/search` match-by-id); null while loading or when
    // the conversation has no repo → the chip falls back to GLOBAL settings.
    final repoIdentity = ref
        .watch(conversationRepoIdentityProvider(conversationId))
        .valueOrNull;
    final scaffold = Scaffold(
      appBar: AppBar(
        // Real conversation title (e.g. "Count Top-Level Headings in
        // AGENTS.md"), resolved from /app-conversations/search and matching the
        // home-recents row the user tapped. The AppBar has only ~5 chars of
        // single-line room once the branch/model/autopilot/overflow actions are
        // laid out, so we render the title SMALLER + up to 2 LINES + ellipsis
        // only past line 2 — the user asked to see the full name even if it has
        // to wrap and shrink, never the old "Chat d…" 5-char clip. Falls back
        // to "Conversation <id-prefix>" while the title loads or is unknown.
        titleSpacing: 0,
        title: Builder(
          builder: (context) {
            final title =
                ref
                    .watch(conversationTitleProvider(conversationId))
                    .valueOrNull ??
                fallbackConversationLabel(conversationId);
            return Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              softWrap: true,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
                height: 1.1,
              ),
            );
          },
        ),
        // Keep the top AppBar title-first. The branch/model selectors live in
        // the slim sub-app-bar below so long conversation names are no longer
        // squeezed by three action pills (F7).
        bottom: s.unauthorized
            ? null
            : _ChatSubAppBar(
                conversationId: conversationId,
                repoIdentity: repoIdentity,
              ),
        actions: [
          // PRD §6.1/§6.2 + Phase 5: the manual Agent⇄Autopilot toggle is
          // removed. Routing is now automatic on send (heuristic + classifier)
          // with an always-on manual "Run on Autopilot" override in the
          // composer (see ManualAutopilotAction), so no AppBar mode switch is
          // needed.
          // UX fix batch 2026-06-04 (#4/#6): a circular Autopilot pill that
          // appears ONLY while a loop is live for this conversation and opens
          // the dashboard as a fullscreen dialog layered over the chat. This
          // replaces the always-visible "Autopilot dashboard" overflow row,
          // which pushed a whole route even when no loop was running.
          if (!s.unauthorized)
            AutopilotAppBarAction(conversationId: conversationId),
          if (!s.unauthorized)
            ChatOverflowMenu(
              conversationId: conversationId,
              repoIdentity: repoIdentity,
            ),
        ],
      ),
      // Stacked column: message list (scrollable) on top, sticky
      // composer at the bottom. We don't show the composer when the
      // session is unauthorized — sending while signed-out would just
      // 401 again and the user is about to be bounced to /onboarding.
      body: Column(
        children: [
          // PRD §5.1 (D4.1): sticky roof banner pinned under the AppBar,
          // showing Autopilot loop status, mini progress bar, iter/branch.
          // Only visible when a loop is active for this conversation.
          if (loopActive)
            _RoofBannerWrapper(conversationId: widget.conversationId),
          Expanded(
            child: SafeArea(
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
                  // PRD §2.2 (deliverable 2 polish): a "pending question" indicator
                  // that appears while a question round is unanswered and clears once
                  // the user answers (the optimistic answer bubble flips
                  // `conversationHasPendingQuestion` to false, so this stops
                  // mounting). Sits under the status pill, above the transcript.
                  if (!s.unauthorized && conversationHasPendingQuestion(s))
                    const _PendingQuestionIndicator(
                      key: ValueKey('chat-pending-question-indicator'),
                    ),
                  // Optimistic-warmup pill (Issues 7+8): only when this chat was
                  // opened straight from the new-chat launcher for a still-booting
                  // sandbox. Shows "Warming up…"/"Sandbox ready" without blocking the
                  // composer. Self-removes once warmup is READY (and after the
                  // hand-off message has flushed). Tapping retry re-fires warmup.
                  if (widget.newChatHandoff != null)
                    _WarmupPill(
                      conversationId: conversationId,
                      handoff: widget.newChatHandoff!,
                    ),
                  Expanded(
                    child: RefreshIndicator(
                      onRefresh: () => ref
                          .read(
                            chatEventsControllerProvider(
                              conversationId,
                            ).notifier,
                          )
                          .refresh(),
                      child: _body(context, s, loopActive),
                    ),
                  ),
                  // Pending-messages bar (PRD §4.4 + §7.4 — tracker line
                  // "Pending-messages queue UI"). Renders the queued ghost
                  // bubbles + "N queued — agent is busy" header directly
                  // above the composer. Hidden when the queue is empty so
                  // the composer sits flush against the message list.
                  if (!s.unauthorized && s.pending.isNotEmpty)
                    PendingMessagesBar(
                      key: const ValueKey('chat-pending-bar'),
                      conversationId: conversationId,
                    ),
                  // Pull-before-push conflict banner (PRD §6): when the auto-push
                  // flow aborted on a real conflict it persisted a record and
                  // deep-linked here. Mounts above the git bar with Acknowledge /
                  // AI-Solve when an open/resolving conflict exists; self-clears
                  // (renders nothing) when there is none.
                  if (!s.unauthorized)
                    GitConflictBannerHost(conversationId: conversationId),
                  // PRD §11.1/§11.6 — the collapsible git bar sits below the message
                  // list and above the composer: Pull/Push always (when a repo is
                  // attached), Review & Merge once an Autopilot loop has finished. It
                  // also wires auto-publish-on-finish (§11.6). Collapses while the
                  // user types (driven by [composerActiveProvider]).
                  if (!s.unauthorized)
                    GitBarHost(
                      conversationId: conversationId,
                      // PRD §2.6 — telling the AI to push: when the agent emits a
                      // push-request signal, route it through the same `_push()` flow
                      // the Push button uses (name → provider → create-remote → push).
                      pushRequestId: conversationPendingPushRequest(s),
                    ),
                  if (!s.unauthorized) Composer(conversationId: conversationId),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    return loopActive
        ? Theme(data: ralphChatTheme(Theme.of(context)), child: scaffold)
        : scaffold;
  }

  Widget _body(BuildContext context, ChatEventsState s, bool loopActive) {
    if (s.unauthorized) return const _ChatUnauthorized();
    // Continue-in-GoCode resume (2026-06-18): when this chat was promoted from
    // a read-only IDE transcript, render that transcript as read-only history
    // bubbles at the TOP — so a resumed chat scrolls back/forth exactly like an
    // existing conversation, with an empty composer for the next question. The
    // transcript is NOT re-sent as bubbles; it's display-only here and folded
    // into the model's context once, on the user's first send (see
    // [_consumeResumeContext]). The seed survives only until real server events
    // arrive — once the agent's reply lands the real transcript takes over.
    final seed = ref.watch(resumeSeedProvider(widget.conversationId));
    final allSeeded = _seededHistoryEvents(seed);
    // Paginate: render only the most-recent window of seeded turns so the chat
    // opens fast and the auto-scroll lands at the bottom reliably (measuring 30
    // bubbles, not 300). Older turns are revealed by the "Load earlier messages"
    // header (see [_MessageList.hasMoreSeeded] / [onLoadEarlier]).
    final hasMoreSeeded = allSeeded.length > _seededVisibleCount;
    final seededHistory = hasMoreSeeded
        ? allSeeded.sublist(allSeeded.length - _seededVisibleCount)
        : allSeeded;

    // INSTANT-OPEN (2026-06-18): the resume seed is already in memory the moment
    // "Continue in GoCode" is tapped (the preview page had the full transcript).
    // Do NOT hide it behind the bootstrapping spinner — that spinner waits for
    // the first server events poll, which for a brand-new conversation does not
    // return until the sandbox finishes booting/cloning (~20s). When we have
    // seeded history we paint it immediately and let live events stream in on
    // top; only fall back to the full-screen loader when there is genuinely
    // nothing to show yet (no seed AND still bootstrapping).
    if (s.bootstrapping && seededHistory.isEmpty) {
      return const _ChatLoading();
    }
    // One-time observability for the instant-resume win (Sentinel zp3qn): log
    // when we paint the seeded transcript BEFORE the first server poll returns,
    // so we can confirm in production that a resumed chat opens instantly rather
    // than waiting ~20s for the sandbox-boot poll. Guarded so it fires once.
    if (s.bootstrapping && seededHistory.isNotEmpty && !_loggedInstantResume) {
      _loggedInstantResume = true;
      debugPrint(
        '[ChatScreen] instant-resume: painted ${seededHistory.length}/'
        '${allSeeded.length} seeded history bubble(s) for '
        '${widget.conversationId} before first events poll '
        '(paginated; skipped the bootstrapping spinner)',
      );
    }
    // Combine server events (already-confirmed) with any still-pending
    // optimistic user bubbles (PRD §7.4 tracker "Optimistic UI") —
    // optimistic rows render after the server rows so the user sees
    // their just-sent message at the bottom of the list, just like
    // a real one.

    final messages = <ConversationEvent>[
      ...seededHistory,
      for (final e in s.events)
        if (e.isRenderableMessage || e.isQuestionRound) _stripResumeEcho(e),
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
      return _ChatEmpty(isRalph: loopActive);
    }
    return _MessageList(
      messages: messages,
      conversationId: widget.conversationId,
      // Pagination of the imported transcript (resume only): when older seeded
      // turns are hidden, the list shows a "Load earlier messages" header that
      // reveals another page. `seededShown` lets the list keep the viewport
      // stable when a page is prepended (so loading older history doesn't yank
      // the user away from where they were reading).
      hasMoreSeeded: hasMoreSeeded,
      seededShown: seededHistory.length,
      onLoadEarlier: hasMoreSeeded
          ? () => setState(() {
              _seededVisibleCount += _kSeededPageSize;
            })
          : null,
    );
  }

  /// Memoised result of [_seededHistoryEvents]. The resume seed is effectively
  /// immutable for the life of the screen, but `_body()` runs on EVERY events
  /// poll (~every 2s) — without this cache we'd re-trim + re-allocate the whole
  /// transcript into `ConversationEvent`s on each rebuild (Sentinel dwb2m: O(n)
  /// work in build). We key the cache on the seed instance so it recomputes
  /// only if the seed identity ever changes, and reuse the same list otherwise.
  ResumeSeed? _seededHistoryCacheKey;
  List<ConversationEvent> _seededHistoryCache = const <ConversationEvent>[];

  /// One-shot latch so the instant-resume observability log (see [_body]) fires
  /// once per screen, not on every poll-driven rebuild.
  bool _loggedInstantResume = false;

  /// How many of the (tail-most) seeded history bubbles are currently rendered.
  /// A long imported IDE transcript (Cursor chats can be hundreds of records)
  /// is paginated so the resumed chat OPENS fast and reliably lands at the
  /// bottom: we render only the most-recent [_kSeededPageSize] turns first, with
  /// a "Load earlier messages" header that prepends another page on demand
  /// (scroll-up-to-load-more). Materialising/laying-out the whole transcript at
  /// once was the cause of both the slow open AND the "disappears when it scrolls
  /// down" symptom (the auto-scroll had to measure every tall bubble before it
  /// could settle). Grows by [_kSeededPageSize] per tap; never shrinks.
  int _seededVisibleCount = _kSeededInitialPage;

  /// Initial number of seeded tail-messages shown on open (the "last part of the
  /// chat", where the user left off). Sized so the bottom-anchor settles fast.
  static const int _kSeededInitialPage = 30;

  /// How many older seeded messages each "Load earlier messages" tap reveals.
  static const int _kSeededPageSize = 30;

  /// Build read-only display events from a [ResumeSeed] so a resumed
  /// Continue-in-GoCode chat shows its imported transcript as scrollable
  /// history bubbles. Returns an empty list when there's no seed. Ids are
  /// `resume-seed-<i>` so they never collide with real server event ids.
  /// Memoised per seed instance (see [_seededHistoryCache]) so the O(n)
  /// materialisation runs once, not on every poll-driven rebuild.
  List<ConversationEvent> _seededHistoryEvents(ResumeSeed? seed) {
    if (seed == null || seed.isEmpty) return const <ConversationEvent>[];
    // Reuse the cached materialisation when the seed instance is unchanged.
    if (identical(seed, _seededHistoryCacheKey)) return _seededHistoryCache;
    final out = <ConversationEvent>[];
    var i = 0;
    for (final m in seed.messages) {
      final content = m.content.trim();
      if (content.isEmpty) continue;
      out.add(ConversationEvent(
        id: 'resume-seed-${i++}',
        kind: ConversationEventKind.message,
        role: _resumeRole(m.role),
        text: content,
      ));
    }
    final result = List<ConversationEvent>.unmodifiable(out);
    _seededHistoryCacheKey = seed;
    _seededHistoryCache = result;
    return result;
  }

  MessageRole _resumeRole(String role) {
    switch (role) {
      case 'user':
        return MessageRole.user;
      case 'assistant':
      case 'agent':
        return MessageRole.assistant;
      case 'system':
        return MessageRole.system;
      default:
        return MessageRole.unknown;
    }
  }

  /// Strip the hidden resume-context block (if any) from a server-echoed user
  /// message so the bubble shows just what the user typed — not the giant
  /// transcript we prepended as model context on the first resumed send. No-op
  /// for every ordinary event (no sentinels present).
  ConversationEvent _stripResumeEcho(ConversationEvent e) {
    final t = e.text;
    if (t == null || !t.contains(kResumeContextOpen)) return e;
    final stripped = stripResumeContext(t);
    if (stripped == t) return e;
    return e.copyWith(text: stripped);
  }
}

class _ChatSubAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _ChatSubAppBar({
    required this.conversationId,
    required this.repoIdentity,
  });

  final String conversationId;
  final ChatRepoIdentity? repoIdentity;

  @override
  Size get preferredSize => const Size.fromHeight(44);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      key: const ValueKey('chat-subappbar'),
      color: scheme.surface,
      elevation: 1,
      child: SafeArea(
        top: false,
        bottom: false,
        child: SizedBox(
          height: preferredSize.height,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            children: [
              ChatBranchChip(
                conversationId: conversationId,
                repoKey: repoIdentity?.repoKey,
                repoLabel: repoIdentity?.repoLabel,
                repoFullName: repoIdentity?.repoFullName,
                gitProvider: repoIdentity?.gitProvider,
              ),
              ModelBadge(conversationId: conversationId),
            ],
          ),
        ),
      ),
    );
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
// Composer behaviour (live as of M5 "Pending-messages queue UI"):
//   - Routes to `/send-message` (PRD §4.2) when the agent is idle /
//     awaiting input / paused / error / unknown.
//   - Routes to `/conversations/{id}/pending-messages` (PRD §4.4)
//     when the agent's status is `running`. Adds a ghost chip to
//     the PendingMessagesBar above the composer; the chip is
//     reconciled against the canonical user-message event once the
//     server drains it to the agent and our events poll picks it up.
//   - Locally enforces the PRD §4.4 "max 10 queued" cap so the user
//     gets an immediate "queue full" message instead of round-
//     tripping a 429.
//
// Deliberate scope cuts (explicit per future tracker lines — DO NOT
// add these here without a corresponding tracker item):
//   - Server-side cancel of a queued message: PRD §4.4 documents
//     POST only; tapping × is a client-side display remove.
//   - Mic button: M7.
//   - + button (attach image / file / `@file`): M7.

/// Unified outcome wrapper so the Composer widget doesn't have to
/// fork on which underlying service ran. The widget only cares
/// "did this succeed enough to clear the field?".
sealed class SendOutcome {
  const SendOutcome();
  const factory SendOutcome.queueFull() = _SendOutcomeQueueFull;

  /// True when the action succeeded — the composer field is cleared.
  bool get cleared;

  static SendOutcome fromImmediate(SendMessageResult r) {
    return _SendOutcomeImmediate(r);
  }

  static SendOutcome fromEnqueue(EnqueuePendingMessageResult r) {
    return _SendOutcomeEnqueue(r);
  }
}

class _SendOutcomeImmediate extends SendOutcome {
  const _SendOutcomeImmediate(this.result);
  final SendMessageResult result;
  @override
  bool get cleared => result is SendMessageOk;
}

class _SendOutcomeEnqueue extends SendOutcome {
  const _SendOutcomeEnqueue(this.result);
  final EnqueuePendingMessageResult result;
  @override
  bool get cleared => result is EnqueuePendingMessageOk;
}

class _SendOutcomeQueueFull extends SendOutcome {
  const _SendOutcomeQueueFull();
  @override
  bool get cleared => false;
}

/// User-facing copy shown when a send fails because the conversation's
/// sandbox is paused (PRD T-12). Deliberately omits the API path / the
/// `POST .../resume` verb that the raw server `detail` leaks — the
/// "Resume" SnackBar action does the work instead.
const String kPausedSandboxMessage =
    'This sandbox is paused. Resume it to keep chatting.';

/// Friendly copy shown when a send fails because the conversation's sandbox
/// was REAPED (deleted) by the server's idle TTL reaper after ~30 min of
/// inactivity — distinct from merely paused. The "Restart & continue" SnackBar
/// action re-warms a fresh sandbox for this conversation (re-cloning the repo,
/// with full chat history as context) and then re-sends the held message. The
/// raw server `Sandbox not found: <id>` string is swapped out so the user sees
/// an actionable prompt, not an opaque error.
const String kReapedSandboxMessage =
    'This chat went to sleep after being idle. Restart it to continue where '
    'you left off.';

/// Family-keyed controller for the composer. Holds the text field's
/// current value, the in-flight `isSending` flag, and any transient
/// error. Family-keyed by conversation id so two open chats don't
/// share state (currently we only ever show one at a time, but the
/// family keeps `autoDispose` semantics consistent with the events
/// controller).
final composerControllerProvider =
    AutoDisposeStateNotifierProvider.family<
      ComposerController,
      ComposerState,
      String
    >((ref, conversationId) {
      return ComposerController(ref: ref, conversationId: conversationId);
    });

/// Short conversation id for the [PerfLog] send lines.
String _shortConv(String id) => id.length <= 8 ? id : id.substring(0, 8);

/// Human-readable label for a non-Ok send result, for the [PerfLog] ERROR
/// field (so failed sends surface in the same timing stream).
String _sendResultLabel(SendMessageResult result) => switch (result) {
      SendMessageUnauthorized() => 'unauthorized',
      SendMessageBusy(:final message) => 'busy: $message',
      SendMessageError(:final message) => message,
      SendMessageOk() => 'ok',
    };

class ComposerController extends StateNotifier<ComposerState> {
  ComposerController({required Ref ref, required this.conversationId})
    : _ref = ref,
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

  /// Splice [transcribed] into the composer text at the current
  /// [selection] (PRD §4 — mid-prompt dictation). The fragment is
  /// inserted AT the cursor (or over the selected range), NOT appended
  /// to the end, and the returned `caret` lands immediately after the
  /// inserted text so the user can keep typing in place. A single
  /// space is added on either side only when needed so a dictation
  /// doesn't collide with the surrounding words.
  ///
  /// When [selection] is not valid (e.g. the field has never been
  /// focused so there is no cursor) the fragment is appended at the
  /// end — preserving the original dictate-additions behaviour.
  ///
  /// Returns the new composed text plus the caret offset so the
  /// composer widget can mirror both into the [TextEditingController]
  /// in one shot.
  ({String text, int caret}) insertTranscriptionAtSelection(
    String transcribed,
    TextSelection selection,
  ) {
    final existing = state.text;
    if (_disposed) return (text: existing, caret: existing.length);
    // No active cursor → append at end (original behaviour).
    final hasCursor = selection.isValid && selection.start >= 0;
    final fragment = transcribed.trim();
    if (fragment.isEmpty) {
      final caret = hasCursor
          ? selection.baseOffset.clamp(0, existing.length)
          : existing.length;
      return (text: existing, caret: caret);
    }
    final start = hasCursor
        ? selection.start.clamp(0, existing.length)
        : existing.length;
    final end = hasCursor
        ? selection.end.clamp(0, existing.length)
        : existing.length;
    final before = existing.substring(0, start);
    final after = existing.substring(end);
    final needLeading = before.isNotEmpty && !before.endsWith(' ');
    final needTrailing = after.isNotEmpty && !after.startsWith(' ');
    final glued =
        '${needLeading ? '$before ' : before}$fragment${needTrailing ? ' $after' : after}';
    final caret =
        (needLeading ? before.length + 1 : before.length) + fragment.length;
    state = state.copyWith(text: glued);
    return (text: glued, caret: caret);
  }

  /// Add a picked image to the composer's attachment list. Wired
  /// from the + bottom sheet's "Photo from camera" / "Photo from
  /// library" actions (PRD §7.4, tracker line "+ button → image
  /// picker → image inline in chat (uses `ImageContent` part)").
  /// Caller resolves the bytes via [ImageAttachmentService]; this
  /// method just commits them to local state. The composer's image
  /// preview row picks them up on the next rebuild.
  void addAttachment(PickedAttachment attachment) {
    if (_disposed) return;
    state = state.copyWith(
      attachments: <PickedAttachment>[...state.attachments, attachment],
    );
  }

  /// Remove a previously-attached image by reference. Called from
  /// the × button on each preview thumbnail. No-op when the
  /// attachment is no longer present (defensive — the user could
  /// double-tap the × on a slow build).
  void removeAttachment(PickedAttachment attachment) {
    if (_disposed) return;
    final current = state.attachments;
    if (current.isEmpty) return;
    final filtered = <PickedAttachment>[
      for (final a in current)
        if (!identical(a, attachment)) a,
    ];
    if (filtered.length == current.length) return;
    state = state.copyWith(attachments: filtered);
  }

  /// Pick a file via the system file picker, upload its bytes into
  /// the conversation's sandbox, and stage the returned path as a
  /// chip in the composer (PRD §7.4 + tracker line "+ button →
  /// file picker → file uploaded to sandbox + path inserted as
  /// chip"). Surfaces the entire flow as a single state-machine
  /// step so the widget can show a spinner over the + button while
  /// the upload is in flight.
  ///
  /// Returns the resulting [FileUploadResult] (or null when the
  /// picker was cancelled / the controller was disposed mid-flight)
  /// so widget tests can drive the failure paths deterministically.
  /// No-op when an upload is already in flight (the + button is
  /// disabled in that case, but we guard defensively).
  Future<FileUploadResult?> pickAndUploadFile() async {
    if (_disposed) return null;
    if (state.isUploadingFile) return null;
    final picker = _ref.read(fileAttachmentServiceProvider);
    PickedFile? picked;
    try {
      picked = await picker.pickFile();
    } on FileAttachmentException catch (e) {
      if (_disposed) return null;
      state = state.copyWith(lastError: e.message);
      return null;
    }
    if (_disposed) return null;
    if (picked == null) return null; // user cancelled
    state = state.copyWith(isUploadingFile: true, clearError: true);

    final cancel = CancelToken();
    _inflight = cancel;
    final service = _ref.read(fileUploadServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.upload(
      baseUrl: baseUrl,
      conversationId: conversationId,
      file: picked,
      cancelToken: cancel,
    );
    if (_disposed) return result;
    _inflight = null;
    switch (result) {
      case FileUploadOk(:final sandboxPath, :final name):
        state = state.copyWith(
          isUploadingFile: false,
          files: <UploadedFile>[
            ...state.files,
            UploadedFile(
              sandboxPath: sandboxPath,
              name: name,
              sizeBytes: picked.sizeBytes,
            ),
          ],
        );
      case FileUploadUnauthorized():
        state = state.copyWith(
          isUploadingFile: false,
          lastError: 'Your session expired. Please sign in again.',
        );
      case FileUploadTooLarge(:final message):
        state = state.copyWith(isUploadingFile: false, lastError: message);
      case FileUploadNotSupported(:final message):
        state = state.copyWith(isUploadingFile: false, lastError: message);
      case FileUploadError(:final message):
        state = state.copyWith(isUploadingFile: false, lastError: message);
    }
    return result;
  }

  /// Remove a previously-uploaded file chip by reference. Called
  /// from the × on each chip. The bytes already live in the sandbox
  /// — this is a client-side display remove only (mirrors the
  /// pending-messages × behaviour). The agent never sees the path
  /// once it's removed before send.
  void removeUploadedFile(UploadedFile file) {
    if (_disposed) return;
    final current = state.files;
    if (current.isEmpty) return;
    final filtered = <UploadedFile>[
      for (final f in current)
        if (!identical(f, file)) f,
    ];
    if (filtered.length == current.length) return;
    state = state.copyWith(files: filtered);
  }

  /// POST the current text. Routes to one of two endpoints depending
  /// on the agent's current state (PRD §7.4: "if agent is idle, sends
  /// immediately; if agent is running, queues to pending-messages"):
  ///
  ///   - [AgentStatus.running] → `POST /conversations/{id}/pending-messages`
  ///     (PRD §4.4). Drops a `pending` ghost bubble into the
  ///     PendingMessagesBar above the composer until the server
  ///     echoes the message in the events transcript.
  ///   - Everything else (idle / awaiting input / paused / error)
  ///     → `POST /app-conversations/{id}/send-message` (PRD §4.2)
  ///     with an optimistic bubble in the main list.
  ///
  /// Returns the underlying `SendMessageResult` for the immediate-
  /// send path or `null` for the enqueue path so the widget can
  /// keep using a single "did this succeed?" check (the field is
  /// cleared in both success paths regardless).
  ///
  /// No-op when the field is empty or a previous send is still in
  /// flight. Also no-op (with a typed error) when the agent is busy
  /// AND we already have [kPendingMessagesLimit] pendings on screen
  /// — the server would 429 anyway and the local cap gives the user
  /// immediate feedback.
  /// [prefixContext] (Continue-in-GoCode resume, 2026-06-18): hidden context
  /// prepended to the text actually SENT to the model on the FIRST send of a
  /// resumed chat (the imported IDE transcript, or a summary of it). It is NOT
  /// shown in the optimistic user bubble — the user only sees what they typed;
  /// the transcript is already visible as read-only history above. Null/empty
  /// for every ordinary send.
  Future<SendOutcome?> send({String? prefixContext}) async {
    if (_disposed) return null;
    final trimmed = state.text.trim();
    final attachments = state.attachments;
    final files = state.files;
    // Allow attachment-only or file-only sends (PRD §4.2 — `content`
    // may be an image-only array; file paths are inlined as chips
    // in the text part). We still bail if everything is empty.
    if (trimmed.isEmpty && attachments.isEmpty && files.isEmpty) return null;
    if (state.isSending) return null;
    if (state.isUploadingFile) return null;

    // Compose the outgoing text by prepending one `📎 <path>` line
    // per uploaded file (PRD §7.4 + tracker line "+ button → file
    // picker → file uploaded to sandbox + path inserted as chip" —
    // the chip is the composer's preview AND a literal text token
    // in the message body so the agent's transcript records which
    // file the user attached). The order is: file chips first,
    // then a blank line, then the user's typed text. When no text
    // was typed, the file-chip lines stand alone.
    final composed = composeOutgoingTextWithFiles(trimmed, files);

    // The optimistic bubble shows ONLY the user's composed text. The hidden
    // resume context (if any) is wrapped in zero-width sentinels and prepended
    // to what we SEND/QUEUE so the model gets the prior transcript as
    // background — while the chat UI strips the sentinel block from the echoed
    // event so the bubble the user sees is just their text (the transcript is
    // already shown as read-only history above).
    final ctx = prefixContext?.trim();
    final outgoingText = (ctx != null && ctx.isNotEmpty)
        ? wrapResumeContextForSend(ctx, composed)
        : composed;
    final bubbleText = composed;

    final chatNotifier = _ref.read(
      chatEventsControllerProvider(conversationId).notifier,
    );
    final chatState = _ref.read(chatEventsControllerProvider(conversationId));

    // Route decision: agent busy → queue via pending-messages. Any
    // other state (idle / awaiting input / paused / error / unknown)
    // goes through the regular send-message path. We deliberately
    // use the LIVE `AgentStatus` value from ChatEventsState so a
    // status_change event that lands between polls is honoured.
    //
    // Exception: if the user has attached one or more images we
    // always go through /send-message — the pending-messages
    // endpoint (PRD §4.4) is documented as text-only and the
    // server's `ImageContent` plumbing lives on the send-message
    // route. File chips (sandbox paths) are pure text and CAN go
    // through pending-messages; we don't change routing for them.
    // The + button is disabled while the agent is running (see
    // Composer widget below) so we don't expect to hit the
    // "attachments + busy" combination from real users; this guard
    // is a defensive fall-through.
    final isBusy = chatState.agentStatus == AgentStatus.running;
    if (isBusy && attachments.isEmpty) {
      return _enqueuePending(
        outgoingText,
        chatNotifier,
        chatState,
        bubbleText: bubbleText,
      );
    }
    return _sendImmediate(
      outgoingText,
      attachments,
      chatNotifier,
      bubbleText: bubbleText,
    );
  }

  /// Immediate-send path. Same behaviour the composer has always
  /// had — POST `/send-message` with an optimistic bubble. The
  /// [attachments] list is forwarded verbatim and rendered into the
  /// optimistic bubble so the user sees their attached image(s)
  /// before the server echoes the canonical message event.
  Future<SendOutcome?> _sendImmediate(
    String trimmed,
    List<PickedAttachment> attachments,
    ChatEventsController chatNotifier, {
    String? bubbleText,
  }) async {
    // The optimistic bubble shows what the USER typed ([bubbleText]); the POST
    // carries [trimmed] (which may have hidden resume context prepended). They
    // are identical for ordinary sends.
    final shownText = (bubbleText ?? trimmed);
    // T-C9 offline outbox: when the device is CONFIRMED offline, don't even
    // attempt the network — buffer the prompt durably and show it as a queued
    // bubble. The OutboxFlusher delivers it on reconnect. Image attachments are
    // NOT buffered offline (the flusher's send seam is text-only — see N3 /
    // outbox_flusher.dart); surface a clear hint instead of dropping them.
    if (_ref.read(connectivityControllerProvider).isOffline) {
      if (attachments.isNotEmpty) {
        state = state.copyWith(
          lastError: 'You’re offline. Reconnect to send images.',
        );
        return null;
      }
      return _enqueueOffline(trimmed, chatNotifier, bubbleText: shownText);
    }

    // Times the server-lane send: optimistic bubble → warmup wait → POST
    // accepted. The warmup wait (`_awaitWarmupIfPending`) is usually the
    // dominant cost for a resumed/new chat's FIRST send; this span splits it
    // from the POST so you can tell "slow because the sandbox was booting" from
    // "slow because the POST itself was slow".
    final span = PerfLog.start('chat.send', fields: {
      'conv': _shortConv(conversationId),
      'attach': attachments.length,
    });

    final cancel = CancelToken();
    _inflight = cancel;
    state = state.copyWith(isSending: true, clearError: true);

    // Insert the optimistic bubble BEFORE awaiting the POST so it
    // renders on the very next frame — "appears instantly" half of
    // the optimistic-UI tracker line. Carries the same data URLs we
    // are about to send so the bubble shows the picked image
    // immediately.
    final optimisticId = chatNotifier.addOptimisticUserMessage(
      shownText,
      imageUrls: <String>[for (final a in attachments) a.toDataUrl()],
    );
    span.mark('optimistic-shown');

    // Exception-safety net for the perf span. `service.send()` returns a typed
    // result and never throws, and `_awaitWarmupIfPending` only reads providers
    // — but if EITHER ever throws unexpectedly (e.g. a disposed provider read),
    // the explicit stop/fail calls below would be skipped and the span would
    // leak with no terminal `[PERF]` line. This try/catch guarantees the throw
    // still lands in the perf stream as an ERROR line (the user explicitly asked
    // "are errors logged?") before rethrowing. `stop`/`fail` are idempotent, so
    // the normal explicit closes inside the try stay authoritative.
    try {
      // Continue-in-GoCode race gate (2026-06-18): the conversation is created
      // server-side ONLY by the background warmup's `stream-start`. A resumed
      // synced chat opens with an empty composer and paints its transcript
      // instantly (no bootstrapping spinner) — so the user can hit Send within
      // ~1s, while the sandbox boot routinely takes 20–60s. Without this gate
      // the POST 404s with "Conversation not found". Wait here for the in-flight
      // warmup to reach READY before the POST. Works for ALL model types on the
      // server lane (local-lane sends never reach _sendImmediate — they
      // self-create in drift, see _sendLocalTurn).
      //
      // FAIL-SOFT by design: this only WAITS; it never hard-blocks the POST. If
      // the warmup fails/times out we still fall through and POST. That
      // preserves the "warming is an optimisation, never a hard dependency"
      // contract (`_maybeWarmExistingChat`): an EXISTING live chat whose
      // warm-on-open re-warm fails must still send (the conversation already
      // exists server-side). A genuinely-uncreated conversation will then 404,
      // which `_errorState` maps to the "Restart & continue" reaped recovery.
      // No-op (zero latency) when no warmup was ever started for this id.
      await _awaitWarmupIfPending(cancel);
      span.mark('warmup-waited');
      if (_disposed) {
        span.stop(phase: 'disposed');
        return null;
      }
      if (cancel.isCancelled) {
        span.stop(phase: 'cancelled');
        chatNotifier.removeOptimistic(optimisticId);
        _inflight = null;
        state = state.copyWith(isSending: false);
        return null;
      }

      span.mark('post-start');
      final service = _ref.read(sendMessageServiceProvider);
      final baseUrl = _ref.read(serverConfigProvider).baseUrl;
      final result = await service.send(
        baseUrl: baseUrl,
        conversationId: conversationId,
        text: trimmed,
        attachments: attachments,
        cancelToken: cancel,
      );

      if (_disposed) {
        span.stop(phase: 'disposed-after-post');
        return SendOutcome.fromImmediate(result);
      }
      _inflight = null;
      // Close the send span with the POST outcome. A non-Ok result lands in the
      // [PERF] stream as an ERROR line (answers "do these logs show errors?").
      if (result is SendMessageOk) {
        span.stop(phase: 'post-ok');
      } else {
        span.fail(_sendResultLabel(result), phase: 'post-failed');
      }

      switch (result) {
        case SendMessageOk():
          state = const ComposerState();
          // T13b: the POST was accepted but the bubble is still optimistic
          // until a poll echoes it. Arm a send-timeout so that if the echo
          // never arrives (server normalised the text / errored / polling
          // halted) the bubble flips to Failed+Retry instead of sticking
          // greyed forever. Reconciliation cancels this timer.
          chatNotifier.armOptimisticTimeout(optimisticId);
          // Trigger an immediate poll so the just-sent message and the
          // agent's first reply appear without waiting for the next
          // scheduled tick. The optimistic bubble will be reconciled
          // against the server event by [ChatEventsController._apply].
          unawaited(chatNotifier.refresh());
        case SendMessageUnauthorized():
          chatNotifier.removeOptimistic(optimisticId);
          state = state.copyWith(
            isSending: false,
            lastError: 'Your session expired. Please sign in again.',
          );
        case SendMessageBusy(:final message):
          chatNotifier.removeOptimistic(optimisticId);
          state = _errorState(message);
        case SendMessageError(:final message):
          chatNotifier.removeOptimistic(optimisticId);
          // T-C9: if the send failed because the link dropped (device now
          // confirmed offline) buffer it to the outbox instead of surfacing a
          // dead-end error — it flushes on reconnect. Only for text-only sends
          // (attachments aren't buffered offline; see _sendImmediate guard).
          if (attachments.isEmpty &&
              _ref.read(connectivityControllerProvider).isOffline) {
            return _enqueueOffline(
              trimmed,
              chatNotifier,
              bubbleText: shownText,
            );
          }
          state = _errorState(message);
      }
      return SendOutcome.fromImmediate(result);
    } catch (e, st) {
      // Unexpected throw (not a typed SendMessageResult). Make sure it lands in
      // the [PERF] stream as an ERROR line before propagating, so a crash on the
      // send path still leaves a timing+error breadcrumb. Idempotent — a no-op
      // if the span was already closed by one of the branches above.
      span.fail(e, phase: 'threw');
      // Also emit the stack trace as a separate debug line so an unexpected
      // crash here is actually diagnosable (the [PERF] line only carries the
      // error string). Debug-only — `debugPrint` is a no-op in release.
      debugPrint('[PERF] chat.send threw — stack:\n$st');
      rethrow;
    }
  }

  /// Wait (fail-soft) for the conversation's background warmup (`stream-start`)
  /// to reach READY before a server-lane send POSTs. NEVER hard-blocks — it only
  /// delays the POST until the sandbox/conversation is live (or the warmup ends
  /// terminally / a ceiling elapses), then returns so the caller proceeds.
  ///
  /// Why this exists (Continue-in-GoCode race, 2026-06-18): a resumed synced
  /// chat (and any optimistic new chat) is created server-side ONLY by the
  /// background warmup. The chat screen paints instantly, so a manual send can
  /// race ahead of the boot and 404 with "Conversation not found". This applies
  /// the SAME readiness wait the launcher's carried first-message uses to the
  /// user's MANUAL first send.
  ///
  /// Fast no-op for the common case: if no warmup was ever kicked for this id
  /// (`!warm.started`) — an already-live conversation — return immediately, zero
  /// added latency. Likewise returns the instant warmup is already READY or has
  /// already ended (failed). On failure/timeout we deliberately fall through so
  /// the POST still happens (warming is an optimisation, not a hard dependency).
  Future<void> _awaitWarmupIfPending(CancelToken cancel) async {
    final notifier = _ref.read(
      sandboxWarmupControllerProvider(conversationId).notifier,
    );
    // No warmup was ever started for this id → ordinary live conversation,
    // don't wait. (The default family state is `warming`, indistinguishable by
    // phase, so we MUST consult `started` here, not the phase.)
    if (!notifier.started) return;
    var w = _ref.read(sandboxWarmupControllerProvider(conversationId));
    if (w.isReady || w.isFailed) return;

    debugPrint(
      '[ChatScreen] send waiting on warmup for $conversationId — '
      'holding POST until sandbox READY',
    );

    // Poll the family-keyed warmup state to a terminal phase. Same 60s ceiling
    // and 1s cadence as restartAndContinue so the two paths behave identically.
    // The warmup pill (mounted for handoff chats) shows the live "Booting
    // sandbox / Cloning repo…" progress during this wait, and the composer keeps
    // `isSending: true` so the send button stays a spinner — that IS the
    // "starting up / server responding" feedback for the first send.
    const maxWaits = 60; // ~60 * 1s = 60s ceiling
    for (var i = 0; i < maxWaits; i++) {
      if (_disposed || cancel.isCancelled) return;
      w = _ref.read(sandboxWarmupControllerProvider(conversationId));
      if (w.isReady) {
        debugPrint(
          '[ChatScreen] warmup READY for $conversationId — releasing held send',
        );
        return;
      }
      if (w.isFailed) {
        debugPrint(
          '[ChatScreen] warmup FAILED for $conversationId while holding send '
          '(${w.errorMessage}) — POSTing anyway (fail-soft)',
        );
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    debugPrint(
      '[ChatScreen] warmup TIMEOUT (${maxWaits}s) holding send for '
      '$conversationId — POSTing anyway (fail-soft)',
    );
  }

  /// T-C9 offline-enqueue. Buffer [trimmed] in the durable outbox and show it as
  /// a queued bubble (reusing the pending ghost-bubble that the events poll
  /// reconciles away once the flusher delivers the message server-side). Mirrors
  /// the server's 10/conv cap locally so the buffer can't outpace it. Clears the
  /// composer on success exactly like a normal send (the user expressed intent;
  /// the prompt is now durably queued).
  Future<SendOutcome?> _enqueueOffline(
    String trimmed,
    ChatEventsController chatNotifier, {
    String? bubbleText,
  }) async {
    final scope = _ref.read(cacheScopeProvider);
    final repo = _ref.read(outboxRepositoryProvider);
    final queued = await repo.countForConversation(scope, conversationId);
    if (_disposed) return null;
    if (queued >= kPendingMessagesLimit) {
      state = state.copyWith(
        isSending: false,
        lastError:
            'Queued offline limit reached ($kPendingMessagesLimit). '
            'Reconnect to send.',
      );
      return const SendOutcome.queueFull();
    }
    final id = await repo.enqueue(
      scope: scope,
      conversationId: conversationId,
      body: trimmed,
    );
    if (_disposed) return null;
    if (id == null) {
      // Couldn't buffer (signed out / DB unavailable / per-account cap) — fail
      // visibly rather than silently dropping the prompt.
      state = state.copyWith(
        isSending: false,
        lastError: 'You’re offline and the message couldn’t be queued.',
      );
      return null;
    }
    chatNotifier.addPendingMessage(bubbleText ?? trimmed, isOffline: true);
    state = const ComposerState();
    return null;
  }

  /// Map a raw server send-error message to composer error state.
  /// A paused-sandbox detail (PRD T-12) is swapped for the friendly
  /// [kPausedSandboxMessage] + `isPaused` flag so the SnackBar offers
  /// a "Resume" action instead of leaking the raw `POST .../resume`
  /// string; every other error passes through verbatim.
  ComposerState _errorState(String message) {
    if (SendMessageService.isPausedSandboxError(message)) {
      return state.copyWith(
        isSending: false,
        lastError: kPausedSandboxMessage,
        isPaused: true,
        clearReaped: true,
      );
    }
    // A reaped (deleted) sandbox: the chat went idle and the server reaped it.
    // Keep the user's typed text in the field so "Restart & continue" can
    // re-send it once the fresh sandbox is warm (the optimistic bubble was
    // already removed by the caller).
    //
    // The same recovery applies to a bare "Conversation not found" (the
    // Continue-in-GoCode race, 2026-06-18): the resumed chat's first send beat
    // the background warmup that creates the conversation server-side. The
    // _awaitWarmupIfPending gate below normally prevents this, but if the
    // warmup failed/never fired we still land here — and "Restart & continue"
    // re-runs the warmup and re-sends, which is exactly the right recovery.
    if (SendMessageService.isSandboxNotFoundError(message) ||
        SendMessageService.isConversationNotFoundError(message)) {
      return state.copyWith(
        isSending: false,
        lastError: kReapedSandboxMessage,
        isReaped: true,
        clearPaused: true,
      );
    }
    return state.copyWith(
      isSending: false,
      lastError: message,
      clearPaused: true,
      clearReaped: true,
    );
  }

  /// Resume the paused sandbox behind this conversation, then clear
  /// the paused-error state so the user can send again (PRD T-12).
  /// Delegates to the existing [ChatOverflowController.resume] so the
  /// send path and the overflow menu share one resume implementation.
  /// On failure the error surfaces via [lastError] (a fresh SnackBar).
  Future<void> resumeSandbox() async {
    if (_disposed) return;
    final outcome = await _ref
        .read(chatOverflowControllerProvider(conversationId).notifier)
        .resume();
    if (_disposed) return;
    if (outcome != null && outcome.success) {
      state = state.copyWith(clearError: true, clearPaused: true);
    } else {
      state = state.copyWith(
        lastError:
            outcome?.message ?? 'Could not resume the sandbox. Try again.',
        clearPaused: true,
      );
    }
  }

  /// Recover from a REAPED sandbox (the chat went idle and the server's TTL
  /// reaper deleted its sandbox). Unlike [resumeSandbox] — which only un-pauses
  /// a still-existing sandbox — this RE-CREATES a fresh sandbox for the same
  /// conversation id by re-running the stream-start flow (re-cloning the repo;
  /// the full chat history is replayed into the new agent's context server-side,
  /// so it "remembers" the conversation). Once the sandbox is warm we re-send
  /// the message the user still has in the composer, so the recovery feels like
  /// one tap rather than "restart, then retype".
  ///
  /// Reuses [SandboxWarmupController] (the exact same machinery the optimistic
  /// new-chat flow uses) so the wire contract + retry/backoff stay single-
  /// sourced. The repo + provider come from [conversationRepoIdentityProvider]
  /// (matched off `/app-conversations/search`). If we can't resolve a repo for
  /// the conversation we surface a clear error instead of silently failing.
  Future<void> restartAndContinue() async {
    if (_disposed) return;
    // Resolve the repo this conversation is bound to so we can re-clone it into
    // the fresh sandbox. Without a repo the server can't boot a sandbox.
    final identity = await _ref
        .read(conversationRepoIdentityProvider(conversationId).future)
        .catchError((Object _) => null);
    if (_disposed) return;
    if (identity == null || identity.repoFullName.trim().isEmpty) {
      debugPrint(
        '[ChatScreen] restartAndContinue: no repo for '
        '$conversationId — cannot restart',
      );
      state = state.copyWith(
        lastError:
            'Could not find this chat\u2019s repository to restart it. '
            'Open the project and start a new chat instead.',
        clearReaped: true,
      );
      return;
    }

    debugPrint(
      '[ChatScreen] restartAndContinue: re-warming $conversationId '
      '(${identity.repoFullName})',
    );
    // Surface a "warming" hint in the composer while the new sandbox boots.
    state = state.copyWith(
      isSending: true,
      clearError: true,
      clearReaped: true,
    );

    final warmup = _ref.read(
      sandboxWarmupControllerProvider(conversationId).notifier,
    );
    // `warmUp` is idempotent per id; `retry` resets + re-fires so a second
    // "Restart & continue" after a transient failure works. `retry` is
    // synchronous (it sets state + fires an internal `unawaited(_attempt())`),
    // so there is no future to await here; any boot failure surfaces via the
    // warmup provider's `isFailed` phase, which we poll for below.
    warmup.retry(
      conversationId: conversationId,
      selectedRepository: identity.repoFullName,
      gitProvider: identity.gitProvider,
    );

    // Wait for the warmup to reach a terminal phase (ready / failed). We poll
    // the family-keyed warmup state rather than subscribe so this stays a
    // simple awaitable with a hard ceiling (the controller itself caps retries).
    const maxWaits = 60; // ~60 * 1s = 60s ceiling
    for (var i = 0; i < maxWaits; i++) {
      if (_disposed) return;
      final w = _ref.read(sandboxWarmupControllerProvider(conversationId));
      if (w.isReady) break;
      if (w.isFailed) {
        debugPrint(
          '[ChatScreen] restartAndContinue: warmup FAILED for '
          '$conversationId: ${w.errorMessage}',
        );
        state = state.copyWith(
          isSending: false,
          lastError:
              w.errorMessage ??
              'Could not restart this chat. Please try again.',
          isReaped: true, // let the user tap "Restart & continue" again
        );
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (_disposed) return;

    final warm = _ref.read(sandboxWarmupControllerProvider(conversationId));
    if (!warm.isReady) {
      debugPrint(
        '[ChatScreen] restartAndContinue: warmup TIMEOUT (${maxWaits}s) '
        'for $conversationId',
      );
      state = state.copyWith(
        isSending: false,
        lastError: 'Restarting is taking longer than expected. Try again.',
        isReaped: true,
      );
      return;
    }
    debugPrint(
      '[ChatScreen] restartAndContinue: sandbox READY for '
      '$conversationId — re-sending held message',
    );

    // Sandbox is live again — clear the sending flag and re-send the held text
    // (send() reads state.text, which we deliberately never cleared on the
    // reaped error).
    state = state.copyWith(
      isSending: false,
      clearError: true,
      clearReaped: true,
    );
    await send();
  }

  /// Pending-queue path. POST `/conversations/{id}/pending-messages`
  /// (PRD §4.4) — used when the agent is mid-turn. Adds a pending
  /// ghost bubble to the PendingMessagesBar; on success the
  /// composer clears the field exactly like a regular send (the
  /// user has expressed intent; the message will land on the
  /// agent's queue server-side).
  Future<SendOutcome?> _enqueuePending(
    String trimmed,
    ChatEventsController chatNotifier,
    ChatEventsState chatState, {
    String? bubbleText,
  }) async {
    // Local cap: PRD §4.4 says the server holds at most 10 queued
    // messages. We track local pendings (the ones we've added since
    // the chat opened, not yet reconciled). If we already have the
    // limit on screen, refuse the enqueue with a clean error — the
    // server would 429 us anyway.
    if (chatState.pending.length >= kPendingMessagesLimit) {
      state = state.copyWith(
        lastError:
            'Queue is full ($kPendingMessagesLimit pending). '
            'Wait for the agent to catch up.',
      );
      return const SendOutcome.queueFull();
    }

    final cancel = CancelToken();
    _inflight = cancel;
    state = state.copyWith(isSending: true, clearError: true);

    // Drop the ghost bubble into the pending bar BEFORE awaiting
    // the POST so the user sees their queued message immediately. The ghost
    // shows the USER's text ([bubbleText]); the POST carries [trimmed] (which
    // may include hidden resume context).
    final pendingId = chatNotifier.addPendingMessage(bubbleText ?? trimmed);

    final service = _ref.read(pendingMessagesServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.enqueue(
      baseUrl: baseUrl,
      conversationId: conversationId,
      text: trimmed,
      cancelToken: cancel,
    );

    if (_disposed) return SendOutcome.fromEnqueue(result);
    _inflight = null;

    switch (result) {
      case EnqueuePendingMessageOk():
        // Keep the pending ghost bubble — it will be reconciled
        // out by the next events poll once the server hands the
        // message to the agent and the user-message event lands.
        state = const ComposerState();
        // Trigger an immediate poll so the chip drops as soon as
        // the server echoes the queued message (rather than after
        // the next scheduled tick). Same pattern the /send-message
        // path uses for its optimistic bubble.
        unawaited(chatNotifier.refresh());
      case EnqueuePendingMessageUnauthorized():
        chatNotifier.removePending(pendingId);
        state = state.copyWith(
          isSending: false,
          lastError: 'Your session expired. Please sign in again.',
        );
      case EnqueuePendingMessageFull(:final message):
        chatNotifier.removePending(pendingId);
        state = state.copyWith(isSending: false, lastError: message);
      case EnqueuePendingMessageError(:final message):
        chatNotifier.removePending(pendingId);
        state = state.copyWith(isSending: false, lastError: message);
    }
    return SendOutcome.fromEnqueue(result);
  }

  /// Clear the last error after the UI has surfaced it. Lets us hide
  /// the SnackBar without re-shaping the state on the next keystroke.
  void clearError() {
    if (state.lastError == null && !state.isPaused && !state.isReaped) return;
    state = state.copyWith(
      clearError: true,
      clearPaused: true,
      clearReaped: true,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _inflight?.cancel();
    _inflight = null;
    super.dispose();
  }
}

/// A file the user picked + uploaded into the sandbox via the +
/// bottom sheet (PRD §7.4 + tracker line "+ button → file picker
/// → file uploaded to sandbox + path inserted as chip").
/// Immutable value type — once the upload completes we hold the
/// sandbox path and the original filename for chip display.
@immutable
class UploadedFile {
  const UploadedFile({
    required this.sandboxPath,
    required this.name,
    required this.sizeBytes,
  });

  /// In-sandbox path returned by `/files/upload`. Inserted verbatim
  /// into the outgoing message body so the agent sees the same path
  /// when it `cat`s / `read`s the file from its workspace.
  final String sandboxPath;

  /// Original filename — used as the chip's primary label.
  final String name;

  /// Size of the upload — used as the chip subtitle so the user
  /// can confirm they picked the right thing.
  final int sizeBytes;
}

/// Build the outgoing message text by inlining one `📎 <path>`
/// line per uploaded file ahead of the user's typed body. The
/// 📎 prefix is a visual marker the agent can recognise in the
/// transcript (and the same glyph the composer chip uses, so the
/// rendered chat matches the composer preview).
///
/// Behaviour:
///   - Empty files list → returns [typed] verbatim (no change).
///   - Files present + non-empty text → `📎 <path1>\n📎 <path2>\n\n<typed>`.
///   - Files present + empty text → `📎 <path1>\n📎 <path2>` (no
///     trailing newline; we don't want to ship a stray "\n" the
///     agent has to ignore).
///
/// Pulled out as a top-level pure function so unit tests can pin
/// the formatting without spinning up a full Riverpod controller.
String composeOutgoingTextWithFiles(String typed, List<UploadedFile> files) {
  if (files.isEmpty) return typed;
  final buf = StringBuffer();
  for (var i = 0; i < files.length; i++) {
    buf.write('📎 ${files[i].sandboxPath}');
    if (i < files.length - 1) buf.write('\n');
  }
  if (typed.isNotEmpty) {
    buf.write('\n\n');
    buf.write(typed);
  }
  return buf.toString();
}

@immutable
class ComposerState {
  const ComposerState({
    this.text = '',
    this.isSending = false,
    this.lastError,
    this.isPaused = false,
    this.isReaped = false,
    this.attachments = const <PickedAttachment>[],
    this.files = const <UploadedFile>[],
    this.isUploadingFile = false,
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

  /// True when [lastError] is the friendly "sandbox is paused" prompt
  /// (PRD T-12). Drives the SnackBar's "Resume" action button so the
  /// user can resume the sandbox inline instead of seeing the raw
  /// server `POST .../resume` string.
  final bool isPaused;

  /// True when [lastError] is the friendly "sandbox was reaped" prompt — the
  /// conversation's sandbox was deleted by the server's idle TTL reaper. Drives
  /// the SnackBar's "Restart & continue" action, which re-warms a fresh sandbox
  /// for this conversation and re-sends the held message. Mutually exclusive
  /// with [isPaused] (a reaped sandbox cannot be resumed).
  final bool isReaped;

  /// Image attachments staged by the + button (PRD §6.1 / §7.4 +
  /// tracker line "+ button → image picker → image inline in
  /// chat"). Each entry is included on the next /send-message POST
  /// as an `{type:"image", image_url:"data:…;base64,…"}` content
  /// part (PRD §4.2) and rendered into the optimistic bubble
  /// alongside the typed text. Cleared on successful send.
  final List<PickedAttachment> attachments;

  /// Sandbox-resident files staged by the + button's "File from
  /// device" row (PRD §7.4 + tracker line "+ button → file picker
  /// → file uploaded to sandbox + path inserted as chip"). Each
  /// entry was already uploaded to the conversation's sandbox via
  /// [FileUploadService]; on send, the entry's [UploadedFile.sandboxPath]
  /// is appended to the outgoing message text as a chip
  /// (`📎 path`) so the agent sees the path in the canonical
  /// transcript. Cleared on successful send.
  final List<UploadedFile> files;

  /// True while a file upload is in flight. The + button shows a
  /// spinner so the user can't double-tap a second upload while we
  /// still have bytes on the wire.
  final bool isUploadingFile;

  /// The send button is enabled when there's something to send
  /// (typed text OR at least one staged image attachment OR at
  /// least one uploaded sandbox file) and we're not already mid-
  /// flight (sending or uploading).
  bool get canSend =>
      (text.trim().isNotEmpty || attachments.isNotEmpty || files.isNotEmpty) &&
      !isSending &&
      !isUploadingFile;

  ComposerState copyWith({
    String? text,
    bool? isSending,
    String? lastError,
    bool clearError = false,
    bool? isPaused,
    bool clearPaused = false,
    bool? isReaped,
    bool clearReaped = false,
    List<PickedAttachment>? attachments,
    List<UploadedFile>? files,
    bool? isUploadingFile,
  }) {
    return ComposerState(
      text: text ?? this.text,
      isSending: isSending ?? this.isSending,
      lastError: clearError ? null : (lastError ?? this.lastError),
      isPaused: clearPaused ? false : (isPaused ?? this.isPaused),
      isReaped: clearReaped ? false : (isReaped ?? this.isReaped),
      attachments: attachments ?? this.attachments,
      files: files ?? this.files,
      isUploadingFile: isUploadingFile ?? this.isUploadingFile,
    );
  }
}

/// Discriminator returned by the + bottom sheet so the composer
/// knows which downstream picker to invoke. Internal — never
/// surfaces in widget tests directly; tests drive the sheet rows
/// by their `ValueKey`s.
enum _AttachSource { camera, gallery, file, clipboard, autopilot, workflow }

/// Canonical copy + timing for the §3.3 auto-fire "Undo" snackbar. Centralized
/// here (Phase 4) so the message, the ~8s window, and the action label have a
/// single source of truth and the §3.3 guarantee is unit-testable.
const String kAutopilotUndoMessage = 'Building this on Autopilot';
const Duration kAutopilotUndoDuration = Duration(seconds: 8);
const String kAutopilotUndoActionLabel = 'Undo';

/// Builds the §3.3 "Building this on Autopilot — Undo" snackbar shown right
/// after the auto-fire path starts a loop. Tapping the action runs [onUndo]
/// (force-stop the loop + restore the original message to the composer). Kept as
/// a pure top-level builder so the canonical copy/timing can be verified without
/// standing up the whole chat widget tree.
SnackBar buildAutopilotUndoSnackBar({required VoidCallback onUndo}) {
  return SnackBar(
    content: const Text(kAutopilotUndoMessage),
    duration: kAutopilotUndoDuration,
    action: SnackBarAction(label: kAutopilotUndoActionLabel, onPressed: onUndo),
  );
}

/// Inline "Drafting a plan…" indicator shown above the composer while a
/// Ralph-mode `synthesize` round-trip is in flight (PRD §3.2 step 2). Stable
/// key so widget tests can assert it appears/disappears across the call.
class _RalphDraftingBubble extends StatelessWidget {
  const _RalphDraftingBubble();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      key: const ValueKey('ralph-drafting-bubble'),
      padding: const EdgeInsets.only(bottom: 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                'Drafting a plan…',
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A controlled local-lane failure carrying a user-facing [message]. Used so
/// `_sendLocalTurn` can short-circuit (e.g. empty/cap-stopped answer) through
/// the same SnackBar+restore failure path as engine/timeout errors.
class _LocalTurnException implements Exception {
  const _LocalTurnException(this.message);
  final String message;
  @override
  String toString() => 'LocalTurnException: $message';
}

/// Inline "On-device model is replying…" indicator shown above the composer
/// while a local-lane ASK turn is generating (2026-06-18 UX ask). Mirrors the
/// [_RalphDraftingBubble] treatment but with an animated three-dot "typing"
/// pulse so a slower on-device answer never looks frozen. Removed the instant
/// the answer is persisted (or the turn fails / times out).
class _LocalThinkingBubble extends StatelessWidget {
  const _LocalThinkingBubble();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      label: 'On-device model is replying',
      child: Padding(
      key: const ValueKey('local-thinking-bubble'),
      padding: const EdgeInsets.only(bottom: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text('🟢 ', style: TextStyle(color: scheme.onSurfaceVariant)),
              const _TypingDots(),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'On-device model is replying…',
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }
}

/// Inline "responding…" indicator for the CLOUD (server) lane (2026-06-18).
/// Shown the instant a `/send-message` POST is accepted and cleared the moment
/// the agent reports a real state (the StatusPill takes over) or the safety
/// timer fires. Mirrors [_LocalThinkingBubble] so both lanes give the user the
/// same "typing…" feedback between Send and the first reply/error — closing the
/// dead gap that felt like "nothing's happening" on a freshly-resumed chat
/// whose sandbox is still warming.
class _CloudThinkingBubble extends StatelessWidget {
  const _CloudThinkingBubble();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      label: 'Assistant is responding',
      child: Padding(
        key: const ValueKey('cloud-thinking-bubble'),
        padding: const EdgeInsets.only(bottom: 6),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const _TypingDots(),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    'Working on it…',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A small three-dot "typing" animation (each dot fades in/out on a staggered
/// loop). Pure-Flutter, no package; self-contained so it can be reused by any
/// "the assistant is composing a reply" affordance.
class _TypingDots extends StatefulWidget {
  const _TypingDots();

  @override
  State<_TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<_TypingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List<Widget>.generate(3, (i) {
            // Stagger each dot by 1/3 of the cycle, fading 0.3 → 1.0 → 0.3.
            final phase = (_controller.value - i * 0.2) % 1.0;
            final t = phase < 0.5 ? phase * 2 : (1 - phase) * 2;
            final opacity = 0.3 + 0.7 * t.clamp(0.0, 1.0);
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1.5),
              child: Opacity(
                opacity: opacity,
                child: Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            );
          }),
        );
      },
    );
  }
}

/// Per-conversation soft bias toward plain chat (PRD §3.4). Set to `true` once
/// the user taps "Just chat" on an [AutopilotSuggestionChip] for a conversation;
/// while set, the router downgrades a borderline `autopilotSuggest` verdict to a
/// plain agent turn so we stop surfacing the chip ("stop nagging") for the rest
/// of the session.
///
/// In-memory and session-scoped on purpose (NOT autoDispose, NOT persisted): it
/// survives the composer remounting on navigation within a session, but a fresh
/// app launch starts unbiased. Keyed by `conversationId` so one chat's choice
/// never leaks into another. (§6.2 explicitly allows an in-memory soft bias and
/// forbids resurrecting the removed Agent/Ralph toggle for this.)
final autopilotSuggestSoftBiasProvider = StateProvider.family<bool, String>(
  (ref, conversationId) => false,
);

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

  /// Drives the git bar's collapse-on-typing (PRD §11.1): publishes `true` while
  /// the composer is focused OR holds text, `false` when idle/empty, to
  /// [composerActiveProvider]. [GitBarHost] (mounted above the composer at the
  /// chat-screen level) reads it. Updated from a [_focusNode] listener and the
  /// text field's `onChanged`.
  void _syncComposerActive() {
    if (!mounted) return;
    final active = _focusNode.hasFocus || _textController.text.isNotEmpty;
    final ctrl = ref.read(
      composerActiveProvider(widget.conversationId).notifier,
    );
    if (ctrl.state != active) ctrl.state = active;
  }

  /// True while a Ralph-mode `synthesize` round-trip is in flight. Drives the
  /// inline "Drafting a plan…" bubble above the composer (PRD §3.2 step 2).
  bool _drafting = false;

  /// True while an on-device (local-lane) ASK turn is generating. Drives the
  /// inline "On-device model is replying…" typing indicator above the composer
  /// so a local answer (which can take a few seconds to load + generate) never
  /// looks frozen. Cleared when the answer is persisted, the turn errors, or it
  /// hits the wall-clock cap.
  bool _localThinking = false;

  /// Cloud-lane "server is responding…" typing indicator (2026-06-18). Set the
  /// instant a server-lane send is accepted (`/send-message` 2xx) and cleared
  /// the moment the agent's real state arrives — `running` (the StatusPill takes
  /// over), `awaiting_input`/`error`/`paused`/`finished`, or a new assistant
  /// event lands. Mirrors [_localThinking] for the cloud lane so the user always
  /// gets "typing…" feedback between hitting Send and the first reply/error,
  /// across ALL model types (local AND cloud). Without it there's a dead gap
  /// after the optimistic bubble while the server boots/queues the turn — which
  /// felt like "nothing's happening" on a freshly-resumed (Continue-in-GoCode)
  /// chat whose sandbox is still warming.
  bool _cloudThinking = false;

  /// Wall-clock safety timer for [_cloudThinking]. Armed when the bubble is
  /// shown; if no real agent state arrives within the ceiling (a turn that
  /// `finished` faster than a poll, a silently-dropped turn, etc.) it force-
  /// clears the bubble so it can never stick forever.
  Timer? _cloudThinkingTimer;

  /// Continue-in-GoCode resume (2026-06-18): latch so the imported-transcript
  /// CONTEXT is folded into the model's input exactly once — on the FIRST send
  /// of a resumed chat. The display seed (read-only history bubbles) persists
  /// for the screen's lifetime regardless; only the hidden context is one-shot.
  bool _resumeContextConsumed = false;

  /// True while the Stage-2 auto-routing classifier round-trip is in flight
  /// (PRD §3.1 / R3). Drives the subtle send-affordance spinner so a send that
  /// is being classified looks like it's working — never blocks beyond the 12s
  /// client cap, then resolves.
  bool _classifying = false;

  /// Non-null when the auto-router landed on [AutopilotRoute.autopilotSuggest]
  /// (a borderline big job, PRD §3.4) — holds the classifier's short reason and
  /// drives the [AutopilotSuggestionChip] above the composer. The send is held
  /// until the user taps "Run on Autopilot" or "Just chat" ("Just chat" also
  /// sets [autopilotSuggestSoftBiasProvider] so the chip stops suggesting for
  /// the rest of the session).
  String? _pendingSuggestionReason;

  /// Stable per-conversation draft key. Unsent text is persisted under this
  /// key (Issue 4) so it survives chat-switching / app-close.
  String get _draftKey =>
      composerDraftKeyForConversation(widget.conversationId);

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(
      text: ref.read(composerControllerProvider(widget.conversationId)).text,
    );
    _focusNode = FocusNode();
    // PRD §11.1 — the git bar collapses while the composer is focused; keep the
    // shared [_composerActive] signal in sync with focus changes.
    _focusNode.addListener(_syncComposerActive);
    // Issue 4 — restore any locally-persisted draft for this conversation.
    // Only seed it when the in-memory composer is still empty (the controller
    // is `autoDispose`, so re-entering a chat starts blank). Pushed to a
    // post-frame callback so we never mutate provider state during build.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final store = ref.read(composerDraftStoreProvider);
      final draft = await store.load(_draftKey);
      if (!mounted || draft == null || draft.isEmpty) return;
      final current = ref
          .read(composerControllerProvider(widget.conversationId))
          .text;
      if (current.isNotEmpty) return; // user already typed something fresh
      _textController.text = draft;
      ref
          .read(composerControllerProvider(widget.conversationId).notifier)
          .updateText(draft);
      _syncComposerActive();
    });
    // M7 tracker line: "Share-sheet target for images (see §7.8)".
    // Drain any images staged by the share-intake flow into the
    // composer's attachment slot, then clear the staging area so a
    // second mount (back-and-forward navigation) can't re-attach
    // the same images. Pushed to a post-frame callback so the
    // composer is fully built before we touch its state — calling
    // `addAttachment` synchronously inside `initState` would
    // mutate a provider during a build phase. Empty list → no-op.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final pending = ref.read(pendingShareImagesProvider);
      if (pending.isEmpty) return;
      final notifier = ref.read(
        composerControllerProvider(widget.conversationId).notifier,
      );
      for (final att in pending) {
        notifier.addAttachment(att);
      }
      ref.read(pendingShareImagesProvider.notifier).state =
          const <PickedAttachment>[];
    });
  }

  @override
  void dispose() {
    // Cloud-lane "responding…" safety timer (2026-06-18).
    _cloudThinkingTimer?.cancel();
    _focusNode.removeListener(_syncComposerActive);
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final notifier = ref.read(
      composerControllerProvider(widget.conversationId).notifier,
    );

    // Slash-command interception (PRD §6.2 "Option A", §3.1): `/ralph*` (and,
    // once Phase 6 lands, `/autopilot*` / `/auto*`) commands bypass the
    // auto-router and route straight to the Autopilot REST API. Non-command
    // text falls through to the hybrid auto-router below.
    final composerText = ref
        .read(composerControllerProvider(widget.conversationId))
        .text;
    final slash = SlashCommandParser.parse(composerText);
    if (slash != null) {
      await _handleSlashCommand(slash);
      return;
    }

    // Instant local title (AI-free) from the FIRST real message the user sends.
    // The store is idempotent (first hint per id wins), so this only "takes" for
    // the first send of a brand-new chat — later sends no-op. This covers the
    // PRIMARY flow (open an empty chat → type → send) that the handoff-time
    // derivation can't, since there's no first message at open. Placed after the
    // slash-command return so a `/ralph …` launch never becomes the title.
    // Display-only; the hidden server-side AI title supersedes it within seconds.
    //
    // NOTE (merge 2026-06-13, local-llm-offline): set the instant title BEFORE
    // the local-lane early-return below so a brand-new LOCAL chat still gets the
    // same instant client-side title as a server chat (the title is idempotent
    // and display-only, so it's safe + correct for both lanes).
    ref
        .read(localChatTitleProvider.notifier)
        .set(widget.conversationId, deriveLocalChatTitle(composerText));

    // Continue-in-GoCode resume (2026-06-18): on the FIRST send of a chat that
    // was promoted from a read-only IDE transcript, build the hidden context
    // (full transcript when it fits, else a summary of the earlier part + the
    // recent slice) and consume the one-shot seed so later sends are normal.
    // Runs BEFORE lane routing so both the server and local lanes get it. Never
    // throws — a summary failure degrades to the recent-slice context.
    final resumeContext = await _consumeResumeContext();
    if (!mounted) return;

    // D3.1: local-lane routing. If the user selected a local model, route to
    // LocalAskAgent + LocalChatRepository — no server POST.
    final selProfile = ref.read(selectedModelProfileProvider(widget.conversationId));
    final localOn = await ref.read(localModelEnabledProvider.future);
    if (mounted && resolveChatLane(selProfile, localModelEnabled: localOn) == ChatLane.local) {
      await _sendLocalTurn(composerText, selProfile!, resumeContext: resumeContext);
      return;
    }

    // Hybrid auto-route on send (PRD §3): a pure Stage-1 heuristic decides
    // most messages instantly; only when it can't, one bounded Stage-2 LLM
    // classification turn runs and the two fold into the §3.2 confidence→
    // outcome mapping. The resolved route is one of three (§3):
    //   - `agent`           → today's normal turn-by-turn send.
    //   - `autopilotAuto`   → auto-fire the loop + an Undo snackbar (§3.3).
    //   - `autopilotSuggest`→ hold the send and surface the §3.4 chip.
    final (AutopilotRoute route, String reason) = await _resolveAutopilotRoute(
      composerText,
    );
    if (!mounted) return;

    switch (route) {
      case AutopilotRoute.agent:
        await _sendAgentTurn(notifier, resumeContext: resumeContext);
      case AutopilotRoute.autopilotAuto:
        await _autoFireAutopilot(composerText.trim());
      case AutopilotRoute.autopilotSuggest:
        // Borderline big job — surface the §3.4 suggestion chip and do NOT send
        // yet; the user's tap on the chip ("Run on Autopilot" / "Just chat")
        // resolves it.
        setState(() => _pendingSuggestionReason = reason);
    }
  }

  /// Build + consume the one-shot Continue-in-GoCode resume context for this
  /// chat's FIRST send. Returns null when there's no staged seed (every
  /// ordinary chat). Reads the [resumeSeedProvider] seed, builds the budgeted
  /// context (summarizing the earlier part via the on-device engine when the
  /// transcript is too big — works offline AND online), then clears the seed so
  /// it's used exactly once. Never throws: any summarizer failure degrades to
  /// the recent-slice context.
  Future<String?> _consumeResumeContext() async {
    if (_resumeContextConsumed) return null; // one-shot: first send only
    final seed = ref.read(resumeSeedProvider(widget.conversationId));
    if (seed == null || seed.isEmpty) return null;

    String? summary;
    if (resumeNeedsSummary(
      sourceLabel: seed.sourceLabel,
      messages: seed.messages,
      title: seed.title,
    )) {
      // Summarize the earlier part with the on-device engine (offline-capable).
      // Best-effort: if no engine is loadable or it fails, summary stays null
      // and buildResumeContext falls back to the recent-slice form.
      summary = await _summarizeEarlier(seed);
    }
    if (!mounted) return null;

    final context = buildResumeContext(
      sourceLabel: seed.sourceLabel,
      messages: seed.messages,
      title: seed.title,
      summary: summary,
    );

    // One-shot the CONTEXT (so later sends are normal) but KEEP the display
    // seed: the imported transcript stays visible as read-only history for the
    // life of the screen (server events only carry the NEW turns; drift only
    // holds the clean local turns). The latch — not nulling the provider — is
    // what makes the context fire exactly once while history persists.
    _resumeContextConsumed = true;
    return context.isEmpty ? null : context;
  }

  /// Summarize the earlier portion of a resume seed via the on-device engine.
  /// Returns null on any failure (no engine, native binding absent, timeout) so
  /// the caller degrades gracefully. Builds a throwaway engine bound to the
  /// user's currently-selected local model when one exists; otherwise returns
  /// null immediately (no local model → no offline summary; the recent-slice
  /// context still gives the model the resume point).
  Future<String?> _summarizeEarlier(ResumeSeed seed) async {
    final earlier = resumeEarlierMessages(messages: seed.messages);
    if (earlier.isEmpty) return null;

    // Need a local model to load an engine for summarization. Use this chat's
    // selected profile's local model when present (the offline / local-LLM
    // case). No on-device model → no summary; the recent-slice context still
    // gives the model the resume point (graceful degrade).
    final selProfile =
        ref.read(selectedModelProfileProvider(widget.conversationId));
    final modelId = selProfile?.localModelId;
    if (modelId == null) return null;
    LocalInferenceEngine? engine;
    var done = false;
    try {
      final manager = await ref.read(modelManagerServiceProvider.future);
      if (!mounted) return null;
      final buildEngine = ref.read(localInferenceEngineBuilderProvider);
      engine = buildEngine(modelPath: manager.ggufFileFor(modelId).path);
      final summary = await summarizeEarlierTranscript(
        engine: engine,
        earlier: earlier,
      );
      done = true;
      return summary;
    } catch (_) {
      return null;
    } finally {
      if (done && engine is LlamaCppInferenceEngine) {
        try {
          await engine.dispose();
        } catch (_) {}
      }
    }
  }

  /// Hard ceiling for one on-device ASK turn (engine load + generation). The
  /// agent itself caps iterations/elapsed, but that check only fires BETWEEN
  /// engine round-trips — it can't interrupt a single native `completion()`
  /// that wedges (e.g. a big model still mmap-loading). This outer timeout
  /// guarantees the UI never hangs forever: we surface a friendly error and
  /// restore the composer instead of leaving the message greyed indefinitely.
  static const Duration _localTurnTimeout = Duration(seconds: 90);

  /// D3.1: Run a local-lane turn via [LocalAskAgent] and persist both turns.
  ///
  /// UX (2026-06-18): shows the user's message at full opacity immediately,
  /// drives the inline "On-device model is replying…" typing indicator while
  /// the engine generates, bounds the whole turn with [_localTurnTimeout], and
  /// surfaces any failure as a SnackBar + restored composer text instead of a
  /// silent forever-grey bubble.
  Future<void> _sendLocalTurn(
    String text,
    LlmProfile profile, {
    String? resumeContext,
  }) async {
    if (!mounted) return;
    final accountId = ref.read(cacheScopeProvider);
    if (accountId == null) return; // no account — bail silently

    final modelId = profile.localModelId;
    if (modelId == null) return; // no local model id — bail
    final conversationId = widget.conversationId;

    final chatNotifier = ref.read(
      chatEventsControllerProvider(conversationId).notifier,
    );

    // Optimistically show the user's message + clear the composer NOW, so the
    // local lane feels as instant as the server lane (the user bubble is added
    // before we touch the engine). We DON'T arm the optimistic-timeout/Failed
    // affordance here — the local lane reconciles via the drift re-hydrate
    // below, not a server echo.
    final optimisticId = chatNotifier.addOptimisticUserMessage(text);
    _textController.clear();
    ref
        .read(composerControllerProvider(conversationId).notifier)
        .updateText('');
    unawaited(ref.read(composerDraftStoreProvider).clear(_draftKey));
    setState(() => _localThinking = true);

    // Tracks whether BOTH turns were durably persisted, so a later UI-only
    // failure (e.g. reloadLocal throwing) is NOT misreported as a failed LLM
    // turn and the user's text is NOT restored (which would let a retry append
    // the same user turn twice). Sentinel s7ad/cx2q.
    var persisted = false;
    // Engine handle hoisted so the `finally` can release the native llama.cpp
    // context after the turn (Sentinel m175/iztw). Guarded by [generationDone]:
    // we ONLY dispose once `generateReply`/`ask` has actually RETURNED. On a
    // TimeoutException the native completion is still running and still owns the
    // context, so releasing it then would race the in-flight native call
    // (Sentinel z4xnb91x) — instead we leave the abandoned engine to be GC'd
    // once its native call finishes.
    LocalInferenceEngine? engine;
    var generationDone = false;

    try {
      // Resolve repoKey from the conversation's persisted metadata.
      final repo = ref.read(localChatRepositoryProvider);
      final localId = LocalChatRepository.ensureLocalId(conversationId);
      final dao = ref.read(localConversationsDaoProvider);
      final conv = await dao.getById(accountId, localId);
      final repoKey = conv?.repoKey ?? conversationId;

      // Build the offline root path via the SAME canonical policy the offline
      // file writer uses (OfflineFilesPolicy.offlineRootPath), which sanitizes
      // both segments into one safe path each — so the reader's root always
      // matches the writer's, and a malformed repoKey can't `..`-escape the
      // per-account base (Sentinel pmmd3muy).
      final appSupport = await getApplicationSupportDirectory();
      final rootPath = OfflineFilesPolicy.offlineRootPath(
        appSupportPath: appSupport.path,
        accountId: accountId,
        repoKey: repoKey,
      );
      await Directory(rootPath).create(recursive: true);

      // Construct the engine host-safely (returns unavailable off device) via
      // the injectable builder so tests can supply a scripted engine — the
      // default builder yields the real native-backed LlamaCppInferenceEngine.
      final manager = await ref.read(modelManagerServiceProvider.future);
      if (!mounted) {
        // The composer unmounted mid-turn. The controller can outlive the
        // widget, so reconcile its state here rather than leaving a stuck
        // optimistic bubble + thinking flag (Sentinel prb4). `finally` still
        // disposes the (not-yet-built) engine harmlessly.
        chatNotifier.removeOptimistic(optimisticId);
        return;
      }
      final buildEngine = ref.read(localInferenceEngineBuilderProvider);
      engine = buildEngine(
        modelPath: manager.ggufFileFor(modelId).path,
      );

      // Run the agent under a hard wall-clock cap (see [_localTurnTimeout]).
      // On a RESUMED chat's first turn, prepend the imported-transcript context
      // to the question the model sees (so it has the prior conversation as
      // background) — but persist the user's CLEAN text below, so the saved
      // transcript shows only what they typed (the imported history is shown as
      // read-only seed bubbles, not re-persisted).
      final ctx = resumeContext?.trim();
      final question = (ctx != null && ctx.isNotEmpty) ? '$ctx\n\n$text' : text;
      final tools = ReadOnlyToolRegistry(rootPath);
      final agent = LocalAskAgent(engine: engine, tools: tools);
      final result =
          await agent.ask(repoKey, question).timeout(_localTurnTimeout);
      // The native completion has returned — disposing its context is now safe.
      generationDone = true;

      final answer = result.answer.trim();
      if (answer.isEmpty) {
        // A cap (iteration / time budget) stopped the loop before an answer, or
        // the model returned nothing usable. Tell the user instead of silently
        // persisting a blank assistant turn.
        throw const _LocalTurnException(
          'The on-device model didn\'t return an answer. Try a shorter '
          'question or a smaller model.',
        );
      }

      // Ensure the local conversation row exists before appending turns (D3.3).
      // For a NEW local chat the row is absent; startConversation is an
      // idempotent upsert that creates it (preserving createdAt on reopen).
      await repo.startConversation(
        accountId: accountId,
        id: conversationId,
        repoKey: repoKey,
        modelId: modelId,
      );

      // Persist user + assistant turns ATOMICALLY (single drift transaction) so
      // a failure can never leave the user turn half-written — which would let a
      // retry append the same user message twice (Sentinel locm1412). The seq is
      // computed inside the transaction from the existing transcript, so it's
      // monotonic + collision-free. Only after it completes is [persisted] set,
      // so any throw takes the error path with nothing half-written.
      await repo.appendUserAndAssistantTurn(
        accountId: accountId,
        conversationId: conversationId,
        userContent: text,
        assistantContent: answer,
      );
      persisted = true;
    } on TimeoutException {
      _failLocalTurn(
        chatNotifier,
        optimisticId,
        text,
        'The on-device model took too long to respond. It may be too large '
        'for this device — try a smaller model.',
      );
    } on LocalEngineUnavailable catch (e) {
      _failLocalTurn(chatNotifier, optimisticId, text, e.message);
    } on _LocalTurnException catch (e) {
      _failLocalTurn(chatNotifier, optimisticId, text, e.message);
    } catch (e) {
      _failLocalTurn(
        chatNotifier,
        optimisticId,
        text,
        'On-device reply failed: $e',
      );
    } finally {
      // Release the native context ONLY when the generation has returned
      // ([generationDone]); on a timeout the native call is still running and
      // owns the context, so we must not free it out from under it (Sentinel
      // z4xnb91x). Only the concrete native engine holds a context worth
      // freeing; scripted/unavailable engines are no-ops. Swallow dispose errors
      // — cleanup must never mask the turn's real outcome.
      if (generationDone && engine is LlamaCppInferenceEngine) {
        try {
          await engine.dispose();
        } catch (_) {}
      }
    }

    if (!persisted) return; // a catch branch already handled the failure UX.
    // Success. Re-hydrate from drift FIRST (the local lane's source of truth),
    // THEN drop the optimistic bubble — so if the reload throws, the optimistic
    // user bubble stays visible rather than leaving an empty-looking chat until
    // reopen (Sentinel oc9ngf0/tvhf9e9). reloadLocal lives OUTSIDE the try so a
    // UI-refresh failure is never misreported as a failed LLM turn (Sentinel
    // cx2q). The controller can outlive the widget, so reconcile it even if
    // unmounted; only the setState is mount-gated.
    var reloaded = false;
    try {
      await chatNotifier.reloadLocal();
      reloaded = true;
    } catch (_) {
      // The turn IS persisted; a transient reload failure self-heals on the
      // next hydrate (e.g. reopening the chat). Keep the optimistic bubble so
      // the user still sees their message. Don't restore composer text.
    }
    if (reloaded) chatNotifier.removeOptimistic(optimisticId);
    if (mounted) setState(() => _localThinking = false);
  }

  /// Shared local-lane failure path: clear the thinking state, remove the
  /// optimistic bubble, restore the user's text into the composer (so nothing
  /// is lost), and surface a SnackBar.
  void _failLocalTurn(
    ChatEventsController chatNotifier,
    String optimisticId,
    String text,
    String message,
  ) {
    // ALWAYS reconcile the controller first — it can outlive the widget, so the
    // optimistic bubble must be removed even when the composer has unmounted
    // mid-generation (Sentinel rpczl041). Only the widget-bound UX
    // (setState/composer/SnackBar) is gated on `mounted`.
    chatNotifier.removeOptimistic(optimisticId);
    if (!mounted) return;
    setState(() => _localThinking = false);
    // Restore the composer text so the user can retry/edit.
    _textController.text = text;
    ref
        .read(composerControllerProvider(widget.conversationId).notifier)
        .updateText(text);
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Runs the §3 hybrid auto-router for [message] and returns the resolved
  /// [AutopilotRoute] plus a short reason (for the §3.4 chip).
  ///
  /// Stage 1 is the pure, instant local heuristic ([classifyHeuristically]).
  /// When it short-circuits (`skipLlm`) its route is used directly. Otherwise we
  /// run the Stage-2 classifier (`POST /api/v1/ralph/classify`) — which NEVER
  /// throws, degrading to a fail-safe `agent` verdict on any error (PRD §3.1 /
  /// A9) — and fold the two via [resolveRoute] using the §3.2 thresholds.
  Future<(AutopilotRoute, String)> _resolveAutopilotRoute(
    String message,
  ) async {
    final heuristic = classifyHeuristically(message);
    if (heuristic.skipLlm) {
      return (heuristic.provisionalRoute, heuristic.reason);
    }

    // Subtle send-affordance spinner while the bounded classifier turn runs
    // (PRD §3.1 / R3). The client cap is 12s; on timeout/error it degrades.
    setState(() => _classifying = true);
    AutopilotClassification classification;
    try {
      final api = ref.read(autopilotClassifierApiProvider);
      final baseUrl = ref.read(serverConfigProvider).baseUrl;
      classification = await api.classify(
        baseUrl: baseUrl,
        message: message,
        conversationId: widget.conversationId,
      );
    } finally {
      if (mounted) setState(() => _classifying = false);
    }

    var route = resolveRoute(
      llmRoute: classification.route,
      confidence: classification.confidence,
      heuristic: heuristic,
    );
    // §3.4 soft bias: once the user has chosen "Just chat" for this
    // conversation, stop surfacing the borderline suggestion chip — downgrade a
    // `autopilotSuggest` verdict to a plain agent turn. The auto-fire path
    // (very-high confidence, with its own Undo) is intentionally left alone.
    if (route == AutopilotRoute.autopilotSuggest &&
        ref.read(autopilotSuggestSoftBiasProvider(widget.conversationId))) {
      route = AutopilotRoute.agent;
    }
    final reason = classification.reason.isNotEmpty
        ? classification.reason
        : heuristic.reason;
    return (route, reason);
  }

  /// The normal turn-by-turn send (Agent mode). Posts the message, then on
  /// a cleared result drops the local draft and re-focuses for fast
  /// follow-up.
  Future<void> _sendAgentTurn(
    ComposerController notifier, {
    String? resumeContext,
  }) async {
    final result = await notifier.send(prefixContext: resumeContext);
    if (!mounted) return;
    if (result != null && result.cleared) {
      _textController.clear();
      // Draft is now committed to the conversation — drop the local copy.
      unawaited(ref.read(composerDraftStoreProvider).clear(_draftKey));
      // Keep focus so dictation / fast follow-up works naturally.
      _focusNode.requestFocus();
      // Cloud-lane "responding…" feedback (2026-06-18): the POST was accepted
      // but the agent hasn't reported `running` yet (sandbox may still be
      // queuing the turn). Show the typing bubble now; build()'s agentStatus
      // watcher clears it the moment the real agent state arrives.
      _showCloudThinking();
    }
  }

  /// Show the cloud-lane "responding…" typing bubble and arm its safety timer.
  /// Idempotent — re-arming the timer on a rapid second send is harmless.
  void _showCloudThinking() {
    _cloudThinkingTimer?.cancel();
    // 45s ceiling: longer than a normal sandbox queue/first-token latency but
    // short enough that a silently-dropped turn doesn't leave the bubble up.
    _cloudThinkingTimer = Timer(const Duration(seconds: 45), () {
      if (!mounted) return;
      if (_cloudThinking) setState(() => _cloudThinking = false);
    });
    if (!_cloudThinking) {
      setState(() => _cloudThinking = true);
    }
  }

  /// Start the autonomous Autopilot loop (PRD §3.2, formerly `_sendRalphMode`):
  /// a plain request is turned into a checkbox PRD and an autonomous loop is
  /// auto-started — it does NOT go through [SendMessageService]. This is the
  /// shared body behind the auto-fire route (§3.2 `autopilot_auto`), the §3.4
  /// "Run on Autopilot" chip action, and the §3.5 manual override; logic is
  /// kept here, not duplicated.
  ///
  /// Flow: drop the user's request in as an optimistic bubble, show an inline
  /// "Drafting a plan…" indicator, then call [RalphApi.synthesize]. On success
  /// the loop is already running, so the composer Autopilot status strip
  /// surfaces itself on its next poll and a "View PRD" affordance (snackbar
  /// action + the strip button) reveals the synthesized PRD on demand — never
  /// unprompted. If the synthesis turn asked clarifying questions instead, the
  /// inline question card arrives via the normal event poll (Phase 2 widget).
  /// On failure the composer text is restored so nothing is lost.
  ///
  /// Returns `true` only when the autonomous loop actually started (synthesis
  /// succeeded and did NOT stop to ask clarifying questions). The auto-fire
  /// path (§3.3) gates its "Building this on Autopilot — Undo" snackbar on this
  /// so it never offers an Undo for a loop that isn't running. Pass
  /// [showReadySnackbar] `false` to suppress the "Plan ready — View PRD"
  /// success snackbar (the auto-fire path shows the Undo snackbar instead).
  Future<bool> _startAutopilot({bool showReadySnackbar = true}) async {
    final text = ref
        .read(composerControllerProvider(widget.conversationId))
        .text
        .trim();
    if (text.isEmpty) {
      // UX fix batch 2026-06-04 (#12): the manual "Run on Autopilot" entry in
      // the + sheet (and the send-button long-press) used to silently no-op
      // when the composer was empty — the user tapped it and "nothing
      // happened". Autopilot needs a request to turn into a plan, so tell the
      // user that instead of failing silently. (The auto-fire path passes
      // non-empty text, so this branch only fires for an explicit manual tap
      // on an empty composer.)
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'Type your request first, then tap Run on Autopilot — it turns '
              'your message into a plan and runs it autonomously.',
            ),
          ),
        );
      return false;
    }

    final chatNotifier = ref.read(
      chatEventsControllerProvider(widget.conversationId).notifier,
    );
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;

    // Optimistic request bubble + clear the field, mirroring the agent send.
    final optimisticId = chatNotifier.addOptimisticUserMessage(text);
    _textController.clear();
    ref
        .read(composerControllerProvider(widget.conversationId).notifier)
        .updateText('');
    unawaited(ref.read(composerDraftStoreProvider).clear(_draftKey));
    setState(() => _drafting = true);

    try {
      final result = await api.synthesize(
        baseUrl: baseUrl,
        message: text,
        conversationId: widget.conversationId,
      );
      if (!mounted) return false;
      // Guard a malformed 2xx: the server always returns a non-empty PRD on
      // success (it falls back to a deterministic checkbox PRD), so an empty
      // body means the response was unexpected. Treat it as a failure rather
      // than showing a "Plan ready" + empty View-PRD (Sentinel
      // y3phowim/error_handling). Skip the guard when questions were asked
      // (no PRD is expected yet in that branch).
      if (!result.askedQuestions && result.prdMarkdown.trim().isEmpty) {
        throw const RalphApiException(
          200,
          'The server returned an empty plan. Please try again.',
        );
      }
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (result.askedQuestions) {
        // The synthesis turn needs input first — the question round renders
        // inline via the event poll (Phase 2 widget). Nothing to reveal yet.
        messenger?.showSnackBar(
          const SnackBar(
            content: Text(
              'A couple of quick questions before I build the plan.',
            ),
          ),
        );
        // The loop has NOT started — it's waiting on answers — so the auto-fire
        // caller must not offer a §3.3 Undo for a loop that isn't running.
        return false;
      }
      // Loop is auto-started. Offer an immediate "View PRD" without
      // showing the PRD unprompted (PRD §3.2 step 4) — it opens the
      // markdown sheet from the in-hand text. The auto-fire path (§3.3)
      // suppresses this success snackbar so its own "Building this on
      // Autopilot — Undo" snackbar is the sole receipt; the chip/manual
      // paths keep the "View PRD" affordance.
      if (showReadySnackbar) {
        messenger?.showSnackBar(
          SnackBar(
            content: const Text('Plan ready — building it autonomously now.'),
            action: SnackBarAction(
              label: 'View PRD',
              onPressed: () => unawaited(
                showRalphPrdSheet(
                  context,
                  projectId: result.ralphProjectId.isNotEmpty
                      ? result.ralphProjectId
                      : widget.conversationId,
                  initialMarkdown: result.prdMarkdown,
                  initialTitle: result.prdTitle,
                ),
              ),
            ),
          ),
        );
      }
      return true;
    } on RalphApiException catch (e) {
      if (!mounted) return false;
      // Drop the optimistic bubble and put the text back so the user can
      // retry / switch to Agent without retyping.
      chatNotifier.removeOptimistic(optimisticId);
      _textController.text = text;
      ref
          .read(composerControllerProvider(widget.conversationId).notifier)
          .updateText(text);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('Could not draft a plan: ${e.message}')),
      );
      return false;
    } finally {
      if (mounted) setState(() => _drafting = false);
    }
  }

  /// Auto-fire path (PRD §3.2 `autopilot_auto`, §3.3): start the loop right away
  /// for a very-high-confidence big job (so the magical case is fast), then show
  /// the non-blocking "Building this on Autopilot — Undo" snackbar so even the
  /// auto-fire is recoverable in one tap (anti-hijack, G5). [message] is the
  /// original request, restored to the composer on Undo.
  ///
  /// The Undo snackbar is shown ONLY when the loop actually started — if
  /// synthesis failed (its own error snackbar already shows and the text is
  /// restored) or stopped to ask clarifying questions, there is no running loop
  /// to undo, so we stay quiet. The success snackbar is suppressed
  /// (`showReadySnackbar: false`) so the §3.3 Undo snackbar is the sole receipt.
  Future<void> _autoFireAutopilot(String message) async {
    final started = await _startAutopilot(showReadySnackbar: false);
    if (!mounted || !started) return;
    _showAutopilotUndoSnackbar(message);
  }

  /// The §3.3 "Building this on Autopilot — Undo" snackbar (~8s). Tapping Undo
  /// force-stops the just-started loop and restores [message] to the composer.
  /// Copy/timing live in [buildAutopilotUndoSnackBar] (canonical source of
  /// truth).
  void _showAutopilotUndoSnackbar(String message) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      buildAutopilotUndoSnackBar(
        onUndo: () => unawaited(_undoAutopilot(message)),
      ),
    );
  }

  /// Undo the auto-fire (§3.3): force-stop the loop for this conversation and
  /// restore [message] into the composer so the user can resend as plain chat.
  /// Best-effort — a stop failure (the loop may have already finished) still
  /// restores the text.
  Future<void> _undoAutopilot(String message) async {
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      await api.stop(
        baseUrl: baseUrl,
        projectId: widget.conversationId,
        graceful: false, // force — anti-hijack (§3.3).
      );
    } on RalphApiException {
      // Loop may already have stopped; still restore the message below.
    }
    if (!mounted) return;
    _textController.text = message;
    ref
        .read(composerControllerProvider(widget.conversationId).notifier)
        .updateText(message);
  }

  /// Dispatches a parsed `/ralph*` command to the Ralph API and
  /// surfaces the outcome as a SnackBar. The Ralph supervisor keys
  /// loops by an opaque project id; the chat [Composer.conversationId]
  /// is the stable per-project key on the Pockethands side, so it is
  /// passed through as `projectId`.
  ///
  /// Commands that need a PRD file ([SlashCommandNeedsPrd]) are
  /// surfaced as a hint — the shared attach widget (T-RP-K3.5) wires
  /// the actual file picker; live streams ([SlashCommandStreamOpened])
  /// open the dedicated stream screen (T-RP-K3.2). For now both are
  /// acknowledged so the command is never silently dropped.
  Future<void> _handleSlashCommand(ParsedSlashCommand command) async {
    final handler = ref.read(slashCommandHandlerProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await handler.dispatch(
      command,
      baseUrl: baseUrl,
      projectId: widget.conversationId,
    );
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final String message;
    var clearField = false;
    var openStream = false;
    switch (result) {
      case SlashCommandSuccess(message: final m):
        message = m;
        clearField = true;
      case SlashCommandFailure(message: final m):
        message = m;
      case SlashCommandNeedsPrd(message: final m):
        message = m;
      case SlashCommandStreamOpened():
        message = 'Autopilot stream opened.';
        clearField = true;
        openStream = true;
      case SlashCommandWorkflowRequested(task: final t):
        // Lane B (T-DW4): clear the `/workflow …` command out of the composer,
        // then hand the bare task to the shared launcher (confirm sheet +
        // `run_workflow` framing). Returns early so we don't also flash a
        // SnackBar over the confirm sheet.
        _textController.clear();
        ref
            .read(composerControllerProvider(widget.conversationId).notifier)
            .updateText('');
        unawaited(ref.read(composerDraftStoreProvider).clear(_draftKey));
        await _runAsDynamicWorkflow(taskOverride: t);
        return;
    }
    if (clearField) {
      _textController.clear();
      ref
          .read(composerControllerProvider(widget.conversationId).notifier)
          .updateText('');
      unawaited(ref.read(composerDraftStoreProvider).clear(_draftKey));
      _focusNode.requestFocus();
    }
    // T05 (PRD §6 Phase 1) — a `/ralph stream` command now performs real
    // navigation to the dedicated live-SSE viewer instead of only flashing a
    // SnackBar. The screen opens its own stream via `RalphApi.stream` from the
    // `projectId` (= conversation id), so the already-dispatched
    // `SlashCommandStreamOpened` events are not threaded through. Push (not go)
    // so the back button returns to the chat.
    if (openStream) {
      // Re-guard: the workflow branch above can `await`, so the analyzer now
      // sees this `context` use as flowing past an async gap.
      if (!mounted) return;
      GoRouter.of(context).pushNamed(
        RalphStreamScreen.routeName,
        pathParameters: {'projectId': widget.conversationId},
      );
      return;
    }
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  /// Open the + bottom sheet (PRD §7.4 "Composer: + button (left) →
  /// bottom sheet: Photo from camera / Photo from library / File
  /// from device / …" + PRD §7.8 "Clipboard image paste"). Four
  /// rows wired today — camera, gallery, file, and clipboard
  /// paste. The share-sheet sibling sits on a separate tracker
  /// line. We split the picker call into typed per-source handlers
  /// so widget tests can drive each path independently (and so we
  /// don't have to mock the sheet's `showModalBottomSheet`
  /// future).
  Future<void> _openAttachmentSheet() async {
    final scheme = Theme.of(context).colorScheme;
    final source = await showModalBottomSheet<_AttachSource>(
      context: context,
      builder: (sheetCtx) {
        return SafeArea(
          // Scrollable so the sheet degrades gracefully instead of overflowing
          // on short surfaces: PRD §3.5 (T10) added the "Run on Autopilot" row
          // (+ Divider) below the four attachment rows, which can tip the column
          // past the default modal-sheet max height on small viewports (a 16px
          // bottom RenderFlex overflow). A SingleChildScrollView lets the extra
          // row scroll into view rather than clip.
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  key: const ValueKey('composer-attach-camera'),
                  leading: Icon(Icons.photo_camera, color: scheme.primary),
                  title: const Text('Photo from camera'),
                  onTap: () => Navigator.of(sheetCtx).pop(_AttachSource.camera),
                ),
                ListTile(
                  key: const ValueKey('composer-attach-gallery'),
                  leading: Icon(Icons.photo_library, color: scheme.primary),
                  title: const Text('Photo from library'),
                  onTap: () =>
                      Navigator.of(sheetCtx).pop(_AttachSource.gallery),
                ),
                ListTile(
                  key: const ValueKey('composer-attach-file'),
                  leading: Icon(Icons.attach_file, color: scheme.primary),
                  title: const Text('File from device'),
                  subtitle: const Text(
                    'Uploaded to the sandbox, path inserted as a chip',
                  ),
                  onTap: () => Navigator.of(sheetCtx).pop(_AttachSource.file),
                ),
                // PRD §7.8 "Clipboard image paste (M7)": this row is the
                // explicit invocation surface for reading an image off
                // the system clipboard. Same code path as the gallery
                // route on the controller side — both end up calling
                // `addAttachment` with a [PickedAttachment].
                ListTile(
                  key: const ValueKey('composer-attach-clipboard'),
                  leading: Icon(Icons.content_paste, color: scheme.primary),
                  title: const Text('Paste image from clipboard'),
                  subtitle: const Text(
                    'Reads a copied image (PNG / JPEG / HEIC)',
                  ),
                  onTap: () =>
                      Navigator.of(sheetCtx).pop(_AttachSource.clipboard),
                ),
                // PRD §3.5 (G4) path 2: an always-on manual "Run on Autopilot"
                // entry that bypasses the classifier and starts the loop
                // directly.
                const Divider(height: 1),
                // UX fix batch 2026-06-04 (#12): the "Run on Autopilot" row is
                // loop-aware. Wrapped in a Consumer so it WATCHES
                // autopilotLoopActiveProvider live — if a loop starts (or the
                // provider finishes loading) while the sheet is open, the row
                // updates to the disabled "Autopilot is running" state instead
                // of going stale (Sentinel ufsktce0).
                Consumer(
                  builder: (context, sheetRef, _) {
                    final loopActive =
                        sheetRef
                            .watch(
                              autopilotLoopActiveProvider(
                                widget.conversationId,
                              ),
                            )
                            .valueOrNull ??
                        false;
                    return AutopilotOverflowMenuItem(
                      loopActive: loopActive,
                      onRunAutopilot: () =>
                          Navigator.of(sheetCtx).pop(_AttachSource.autopilot),
                    );
                  },
                ),
                // Dynamic Workflows PRD §3.2 Lane B (T-DW4): the explicit
                // "Run as Dynamic Workflow" entry — one tap opens the
                // cost-guardrail confirm sheet, then fans the message out via
                // the `run_workflow` MCP tool.
                DynamicWorkflowOverflowMenuItem(
                  onRunWorkflow: () =>
                      Navigator.of(sheetCtx).pop(_AttachSource.workflow),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || source == null) return;
    switch (source) {
      case _AttachSource.camera:
        await _pickImageFrom(ImagePickerSource.camera);
      case _AttachSource.gallery:
        await _pickImageFrom(ImagePickerSource.gallery);
      case _AttachSource.file:
        await _pickAndUploadFile();
      case _AttachSource.clipboard:
        await _pasteImageFromClipboard();
      case _AttachSource.autopilot:
        await _startAutopilot();
      case _AttachSource.workflow:
        await _runAsDynamicWorkflow();
    }
  }

  /// Explicit Lane B launch of a Dynamic Workflow (Dynamic Workflows PRD §3.2,
  /// T-DW4). Shared by the "Run as Dynamic Workflow" overflow entry and the
  /// `/workflow` / `/fanout` slash commands (which pass the task via
  /// [taskOverride]).
  ///
  /// Flow: resolve the task (the slash arg, or the current composer text), show
  /// the cost-guardrail confirm sheet (which surfaces the auto-suggested
  /// `maxAgents` cap), and on confirm frame the message into a `run_workflow`
  /// call with [buildRunWorkflowMessage] and send it as a normal agent turn —
  /// the agent then invokes the `run_workflow` MCP tool (T-DW1). Nothing is sent
  /// if the task is empty or the user cancels.
  Future<void> _runAsDynamicWorkflow({String? taskOverride}) async {
    final task =
        (taskOverride ??
                ref
                    .read(composerControllerProvider(widget.conversationId))
                    .text)
            .trim();
    if (task.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('Type a request first, then run it as a workflow.'),
        ),
      );
      return;
    }
    // T-DW6: bound the launch suggestion by the user's per-user maxAgents
    // ceiling so Lane B can never suggest a fan-out above the cost guardrail
    // (the bridge enforces the same clamp server-side regardless).
    final ceiling = ref
        .read(dynamicWorkflowDefaultsControllerProvider)
        .defaults
        .maxMaxAgents;
    final maxAgents = await showDynamicWorkflowConfirmSheet(
      context,
      task: task,
      ceiling: ceiling,
    );
    if (!mounted || maxAgents == null) return; // cancelled / dismissed.

    final framed = buildRunWorkflowMessage(task, maxAgents: maxAgents);
    final notifier = ref.read(
      composerControllerProvider(widget.conversationId).notifier,
    );
    _textController.text = framed;
    notifier.updateText(framed);
    await _sendAgentTurn(notifier);
  }

  Future<void> _pickImageFrom(ImagePickerSource source) async {
    final service = ref.read(imageAttachmentServiceProvider);
    PickedAttachment? picked;
    try {
      switch (source) {
        case ImagePickerSource.camera:
          picked = await service.pickFromCamera();
          break;
        case ImagePickerSource.gallery:
          picked = await service.pickFromGallery();
          break;
      }
    } on ImageAttachmentException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(e.message)));
      return;
    }
    if (!mounted || picked == null) return;
    ref
        .read(composerControllerProvider(widget.conversationId).notifier)
        .addAttachment(picked);
  }

  /// Read an image off the system clipboard and stage it as a
  /// composer attachment (PRD §7.8 "Clipboard image paste (M7)" +
  /// tracker line "Clipboard image paste in the composer"). Shares
  /// the gallery / camera route's downstream code path — the
  /// clipboard read produces the same [PickedAttachment] type, so
  /// `addAttachment` handles preview, dedup, and send identically
  /// regardless of where the bytes came from.
  ///
  /// User-facing failure modes:
  ///   - Empty clipboard / non-image data → inline SnackBar
  ///     ("Clipboard is empty — copy an image first") so the user
  ///     knows the paste was attempted and got nothing back.
  ///   - Plugin / OS error ([ClipboardImageException]) → SnackBar
  ///     with the wrapped message; composer state is untouched
  ///     (typed text + other staged attachments survive).
  Future<void> _pasteImageFromClipboard() async {
    final service = ref.read(clipboardImageServiceProvider);
    PickedAttachment? picked;
    try {
      picked = await service.readImage();
    } on ClipboardImageException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(e.message)));
      return;
    }
    if (!mounted) return;
    if (picked == null) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Clipboard is empty — copy an image first.'),
          ),
        );
      return;
    }
    ref
        .read(composerControllerProvider(widget.conversationId).notifier)
        .addAttachment(picked);
  }

  /// Drive the file picker → upload → chip flow via the controller.
  /// The controller surfaces failures via [ComposerState.lastError]
  /// (rendered as a SnackBar by the existing post-frame callback)
  /// and the chip preview row is rebuilt by Riverpod when the
  /// upload completes. This widget-side method exists only so the
  /// "+ → File from device" tap has a clean call-site.
  Future<void> _pickAndUploadFile() async {
    final notifier = ref.read(
      composerControllerProvider(widget.conversationId).notifier,
    );
    await notifier.pickAndUploadFile();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(composerControllerProvider(widget.conversationId));

    // Cloud-lane "responding…" auto-clear (2026-06-18): the instant the agent
    // reports a real non-idle state (running / awaiting input / error / paused)
    // the StatusPill + message stream take over the feedback, so drop our
    // interim typing bubble. The `finished` case (→ idle) and any
    // silently-dropped turn are covered by the wall-clock safety timer armed in
    // [_showCloudThinking], so the bubble can never stick. ref.listen fires
    // outside build so this is setState-safe.
    ref.listen<AgentStatus>(
      chatEventsControllerProvider(
        widget.conversationId,
      ).select((s) => s.agentStatus),
      (prev, next) {
        if (_cloudThinking && next != AgentStatus.idle) {
          _cloudThinkingTimer?.cancel();
          if (mounted) setState(() => _cloudThinking = false);
        }
      },
    );

    // Surface a transient error once. Hide it from state after we've
    // shown it so the next keystroke doesn't re-trigger the SnackBar.
    final err = state.lastError;
    final paused = state.isPaused;
    final reaped = state.isReaped;
    if (err != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final messenger = ScaffoldMessenger.maybeOf(context);
        final notifier = ref.read(
          composerControllerProvider(widget.conversationId).notifier,
        );
        messenger?.hideCurrentSnackBar();
        messenger?.showSnackBar(
          SnackBar(
            key: reaped
                ? const Key('composer-reaped-snackbar')
                : (paused ? const Key('composer-paused-snackbar') : null),
            content: Text(err),
            // Paused- and reaped-sandbox sends get an actionable button and a
            // longer dwell so the user has time to tap. Paused → "Resume" (un-
            // pause the existing sandbox); reaped → "Restart & continue" (re-warm
            // a fresh sandbox + re-send). Mutually exclusive.
            duration: (paused || reaped)
                ? const Duration(seconds: 8)
                : const Duration(seconds: 4),
            action: reaped
                ? SnackBarAction(
                    label: 'Restart & continue',
                    onPressed: notifier.restartAndContinue,
                  )
                : paused
                ? SnackBarAction(
                    label: 'Resume',
                    onPressed: notifier.resumeSandbox,
                  )
                : null,
          ),
        );
        // Clear the transient error text but PRESERVE the reaped/paused flags
        // are already consumed (we read them above); clearError nulls lastError
        // so the SnackBar doesn't re-trigger on the next keystroke.
        notifier.clearError();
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // PRD §3.2 step 2 — inline "Drafting a plan…" indicator while a
            // Ralph-mode synthesize round-trip is in flight.
            if (_drafting) const _RalphDraftingBubble(),
            // 2026-06-18: on-device (local-lane) reply-in-progress indicator.
            if (_localThinking) const _LocalThinkingBubble(),
            // 2026-06-18: cloud-lane (server) "responding…" indicator. Mutually
            // exclusive with _localThinking (local sends never set it).
            if (_cloudThinking && !_localThinking) const _CloudThinkingBubble(),
            // PRD §3.4 — inline suggestion chip for the borderline auto-route
            // (`autopilotSuggest`). Held above the composer until the user taps
            // "Run on Autopilot" or "Just chat".
            if (_pendingSuggestionReason != null)
              AutopilotSuggestionChip(
                reason: _pendingSuggestionReason!,
                onRunAutopilot: () {
                  setState(() => _pendingSuggestionReason = null);
                  unawaited(_startAutopilot());
                },
                onJustChat: () {
                  final notifier = ref.read(
                    composerControllerProvider(widget.conversationId).notifier,
                  );
                  // §3.4 — remember the "Just chat" choice for the rest of the
                  // session so the chip stops nagging for this conversation.
                  ref
                          .read(
                            autopilotSuggestSoftBiasProvider(
                              widget.conversationId,
                            ).notifier,
                          )
                          .state =
                      true;
                  setState(() => _pendingSuggestionReason = null);
                  unawaited(_sendAgentTurn(notifier));
                },
              ),
            // PRD §3.1 / §6.4 — compact inline Autopilot status strip. The
            // Agent⇄Autopilot toggle is gone (Phase 5), so the strip is now
            // mounted whenever an Autopilot loop is LIVE for this conversation
            // (keyed off [autopilotLoopActiveProvider], the same signal that
            // drives the orange chrome). The strip still self-gates on the live
            // status and collapses when none is running, and it is not mounted
            // at all for a quiet chat so it never adds a second poll.
            if (ref
                    .watch(autopilotLoopActiveProvider(widget.conversationId))
                    .valueOrNull ??
                false)
              RalphComposerStatusStrip(conversationId: widget.conversationId),
            if (state.files.isNotEmpty)
              _FilePreviewRow(
                key: const ValueKey('composer-file-row'),
                files: state.files,
                onRemove: state.isSending
                    ? null
                    : (f) => ref
                          .read(
                            composerControllerProvider(
                              widget.conversationId,
                            ).notifier,
                          )
                          .removeUploadedFile(f),
              ),
            if (state.files.isNotEmpty) const SizedBox(height: 6),
            if (state.attachments.isNotEmpty)
              _AttachmentPreviewRow(
                key: const ValueKey('composer-attachment-row'),
                attachments: state.attachments,
                onRemove: state.isSending
                    ? null
                    : (a) => ref
                          .read(
                            composerControllerProvider(
                              widget.conversationId,
                            ).notifier,
                          )
                          .removeAttachment(a),
              ),
            if (state.attachments.isNotEmpty) const SizedBox(height: 6),
            // PRD §7.8 "@ autocomplete" overlay. Renders directly
            // above the text-row when the controller has a live
            // trigger range; hidden otherwise. Tap a folder to
            // descend, tap a file to splice its sandbox path into
            // the composer text (replacing the `@<query>` slice).
            _AtAutocompleteOverlay(
              conversationId: widget.conversationId,
              onFilePicked: (entry) {
                final controller = ref.read(
                  atAutocompleteControllerProvider(
                    widget.conversationId,
                  ).notifier,
                );
                final replacement = controller.select(
                  entry: entry,
                  composerText: _textController.text,
                );
                if (replacement == null) return;
                _textController.value = TextEditingValue(
                  text: replacement.text,
                  selection: TextSelection.collapsed(
                    offset: replacement.cursor,
                  ),
                );
                ref
                    .read(
                      composerControllerProvider(
                        widget.conversationId,
                      ).notifier,
                    )
                    .updateText(replacement.text);
              },
            ),
            // Mic-recording overlay (PRD §7.8 "A red overlay slides
            // up with a live waveform and elapsed time" / "Slide
            // finger left past a '← Slide to cancel' hint" / "Slide
            // finger up to 'lock' recording → hands-free mode").
            // Renders only when the controller's phase is
            // recording / cancelArmed / lockedHandsFree; collapses
            // to zero-height otherwise so the composer sits flush
            // against the message list in the resting case.
            _MicRecordingOverlay(
              conversationId: widget.conversationId,
              composerNotifier: ref.read(
                composerControllerProvider(widget.conversationId).notifier,
              ),
              textController: _textController,
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                // + button — opens the image-source bottom sheet.
                // Disabled while a send is in flight so an in-flight
                // POST can't get fresh attachments yanked from under
                // it. (PRD §7.4 "Composer: + button (left) → bottom
                // sheet …".)
                SizedBox(
                  width: 40,
                  height: 48,
                  child: state.isUploadingFile
                      ? const Center(
                          child: SizedBox(
                            key: ValueKey('composer-attach-uploading'),
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : IconButton(
                          key: const ValueKey('composer-attach-button'),
                          tooltip: 'Attach image or file',
                          icon: const Icon(Icons.add_circle_outline),
                          onPressed: state.isSending
                              ? null
                              : _openAttachmentSheet,
                        ),
                ),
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
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    onChanged: (v) {
                      ref
                          .read(
                            composerControllerProvider(
                              widget.conversationId,
                            ).notifier,
                          )
                          .updateText(v);
                      // Issue 4 — persist the unsent draft locally so it
                      // survives chat-switching / app-close. The store
                      // deletes the key when `v` is empty, so clearing the
                      // field tidies up after itself.
                      unawaited(
                        ref.read(composerDraftStoreProvider).save(_draftKey, v),
                      );
                      // PRD §11.1 — keep the git bar's collapse-on-typing
                      // signal current as the user types / clears the field.
                      _syncComposerActive();
                      // PRD §7.8 "@ autocomplete" — drive trigger
                      // detection off every keystroke; the controller
                      // will (re-)evaluate visibility + query and
                      // fetch the current directory on first open.
                      final cursor = _textController.selection.baseOffset;
                      ref
                          .read(
                            atAutocompleteControllerProvider(
                              widget.conversationId,
                            ).notifier,
                          )
                          .onTextChanged(v, cursor < 0 ? v.length : cursor);
                    },
                  ),
                ),
                const SizedBox(width: 4),
                // Mic button — press-and-hold to record, slide left
                // to cancel, slide up to lock for hands-free
                // dictation (PRD §7.4 "🎤 Mic button (right of text
                // field)" + PRD §7.8 "Voice input — cancel-on-swipe
                // (M7)" + tracker line "Mic button with cancel-on-
                // swipe + lock-to-hands-free gestures"). All gesture
                // / threshold / haptic logic lives in
                // [MicButtonController]; the widget here only
                // forwards GestureDetector callbacks. Disabled while
                // a send is in flight so a press-and-hold can't
                // race with `/send-message`.
                _ComposerMicButton(
                  conversationId: widget.conversationId,
                  composerNotifier: ref.read(
                    composerControllerProvider(widget.conversationId).notifier,
                  ),
                  textController: _textController,
                  enabled: !state.isSending,
                ),
                const SizedBox(width: 4),
                // Send button — fixed footprint regardless of state
                // so the composer doesn't jump when a send is in
                // flight.
                SizedBox(
                  width: 48,
                  height: 48,
                  // PRD §3.1 — the spinner also covers the in-flight Stage-2
                  // classifier round-trip (`_classifying`), so a send that's
                  // being auto-routed looks like it's working.
                  // PRD §3.5 (G4): a LONG-PRESS on the send button is an
                  // always-on manual override that bypasses the classifier and
                  // starts the loop directly via [_startAutopilot]. A normal tap
                  // still runs the classifier-routed [_send]. Enabled whenever
                  // there's something to send (canSend); inert otherwise.
                  child: (state.isSending || _classifying)
                      ? const Center(
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : SendButtonAutopilotLongPress(
                          onRunAutopilot: state.canSend
                              ? () => unawaited(_startAutopilot())
                              : null,
                          onSend: state.canSend ? _send : null,
                        ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Horizontal scroll of attached-image thumbnails with an × button
/// per item. Rendered directly above the text-field row when
/// [ComposerState.attachments] is non-empty. Tracker line "+
/// button → image picker → image inline in chat". Sibling
/// file-picker / clipboard-paste tracker lines will share this row
/// (file chips render alongside image thumbs in a later iter).
class _AttachmentPreviewRow extends StatelessWidget {
  const _AttachmentPreviewRow({
    super.key,
    required this.attachments,
    required this.onRemove,
  });

  final List<PickedAttachment> attachments;
  final void Function(PickedAttachment)? onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 72,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: attachments.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final att = attachments[index];
          return Stack(
            key: ValueKey('composer-attachment-$index'),
            clipBehavior: Clip.none,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  width: 72,
                  height: 72,
                  color: scheme.surfaceContainerHigh,
                  child: Image.memory(
                    att.bytes,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (context, error, stack) => Icon(
                      Icons.broken_image_outlined,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              Positioned(
                top: -6,
                right: -6,
                child: Material(
                  color: scheme.surface,
                  shape: const CircleBorder(),
                  elevation: 2,
                  child: InkWell(
                    key: ValueKey('composer-attachment-remove-$index'),
                    customBorder: const CircleBorder(),
                    onTap: onRemove == null ? null : () => onRemove!(att),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Icons.close,
                        size: 16,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Horizontal scroll of file chips with an × button per item.
/// Rendered above the image preview row when
/// [ComposerState.files] is non-empty. Tracker line "+ button →
/// file picker → file uploaded to sandbox + path inserted as
/// chip".
///
/// Each chip shows the 📎 attach glyph, the filename (truncated
/// with ellipsis if long), and the file size — enough for the
/// user to confirm "yes, that's the file I want to send" without
/// having to memorise the sandbox path. The full sandbox path is
/// exposed via the tooltip so it's still inspectable if needed.
class _FilePreviewRow extends StatelessWidget {
  const _FilePreviewRow({
    super.key,
    required this.files,
    required this.onRemove,
  });

  final List<UploadedFile> files;
  final void Function(UploadedFile)? onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: files.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final f = files[index];
          return Tooltip(
            message: f.sandboxPath,
            child: Container(
              key: ValueKey('composer-file-$index'),
              constraints: const BoxConstraints(maxWidth: 260),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: scheme.outlineVariant),
              ),
              padding: const EdgeInsets.only(left: 10, right: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('📎', style: textTheme.bodyMedium),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          f.name,
                          style: textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          _prettySize(f.sizeBytes),
                          style: textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: ValueKey('composer-file-remove-$index'),
                    tooltip: 'Remove file',
                    icon: const Icon(Icons.close, size: 16),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    onPressed: onRemove == null ? null : () => onRemove!(f),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Tiny duplicate of [PickedFile.prettySize] — we don't carry the
  /// raw [PickedFile] into the chip (it would retain the bytes
  /// after upload, which is wasteful), so we recompute from the
  /// stored size. Kept private to the widget; if a third caller
  /// emerges this can be hoisted.
  static String _prettySize(int n) {
    if (n < 1024) return '$n B';
    if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(0)} KB';
    if (n < 1024 * 1024 * 1024) {
      return '${(n / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(n / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

// =====================================================================
//                       PENDING MESSAGES BAR
// =====================================================================
//
// Tracker line: "Pending-messages queue UI (composer detects busy
// state, queues via `/pending-messages`)" (PRD §4.4 + §7.4).
//
// PRD §7.4 spec:
//   "Pending messages bar (only if > 0):
//      - Horizontal scroll of queued bubbles with × buttons
//      - 'N queued — agent is busy'"
//
// Behaviour (T13c — reorder + edit + real delete):
//   - Renders directly above the composer, hidden when
//     `ChatEventsState.pending` is empty.
//   - Header text reflects the count and pluralizes correctly.
//   - Chips live in a horizontal ReorderableListView: drag the handle
//     to reorder (changes delivery order, since the server drains in
//     queue order).
//   - Tap a chip to EDIT its text in a dialog
//     (`ChatEventsController.editPending`).
//   - The × button DELETES the chip (`deletePending`): it drops from
//     the local mirror AND re-syncs the server (clear + re-add the
//     survivors) so a deleted message is not delivered later. If the
//     deployed server lacks the DELETE route the re-sync degrades to a
//     local-only mirror (documented gap) — see
//     `pending_messages_service.dart`.

class PendingMessagesBar extends ConsumerStatefulWidget {
  const PendingMessagesBar({super.key, required this.conversationId});

  final String conversationId;

  @override
  ConsumerState<PendingMessagesBar> createState() => _PendingMessagesBarState();
}

class _PendingMessagesBarState extends ConsumerState<PendingMessagesBar> {
  // PRD §2.3 (deliverable 3): the queued-message bar is a slim, tappable COUNT
  // BANNER by default. Collapsed, it shows just the queued count as a thin pill
  // directly above the composer; tapping it reveals the existing
  // reorder/edit/delete chip list. Collapsed-by-default keeps the queue
  // unobtrusive and the composer flush against the message list. The expand
  // sizing/scroll cap + live-append polish are tracked as later tasks; this
  // task introduces the collapsed count banner without changing queue logic.
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final pending = ref
        .watch(chatEventsControllerProvider(widget.conversationId))
        .pending;
    if (pending.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final notifier = ref.read(
      chatEventsControllerProvider(widget.conversationId).notifier,
    );

    // When any row was buffered to the offline outbox (PRD §4.6) the queue is
    // waiting on reconnect, not on a busy agent — say so in the header.
    final anyOffline = pending.any((e) => e.isOffline);
    final headerLabel = anyOffline
        ? (pending.length == 1
              ? '1 queued offline — will send on reconnect'
              : '${pending.length} queued offline — will send on reconnect')
        : (pending.length == 1
              ? '1 queued — agent is busy'
              : '${pending.length} queued — agent is busy');

    return Material(
      color: scheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Slim count banner: a thin, tappable pill showing the queued
            // count. Tap to expand/collapse the queue's chip list below.
            InkWell(
              key: const ValueKey('chat-pending-banner-toggle'),
              onTap: () => setState(() => _expanded = !_expanded),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Icon(
                      _expanded
                          ? Icons.keyboard_arrow_down
                          : Icons.keyboard_arrow_right,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      anyOffline ? Icons.cloud_off : Icons.schedule,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        headerLabel,
                        key: const ValueKey('chat-pending-header'),
                        style: textTheme.labelMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (_expanded && pending.length > 1)
                      Text(
                        'drag to reorder · tap to edit',
                        key: const ValueKey('chat-pending-hint'),
                        style: textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (_expanded) ...[
              const SizedBox(height: 6),
              // PRD §2.3 / resolved O2: the expanded panel sizes to its
              // content so a single queued message shows a small panel, and
              // it grows with the queue until it hits ~65% of the screen
              // height — beyond that the inner list scrolls. A vertical list
              // (rather than the old fixed-height horizontal strip) is what
              // lets the panel grow row-by-row up to the cap then scroll.
              ConstrainedBox(
                key: const ValueKey('chat-pending-expanded-panel'),
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.65,
                ),
                child: ReorderableListView.builder(
                  shrinkWrap: true,
                  buildDefaultDragHandles: false,
                  itemCount: pending.length,
                  // onReorder→onReorderItem migration changes newIndex semantics
                  // across the handler + its widget tests; deferred as a
                  // standalone migration to keep behavior identical.
                  // ignore: deprecated_member_use
                  onReorder: notifier.reorderPending,
                  proxyDecorator: (child, index, animation) => Material(
                    color: Colors.transparent,
                    elevation: 4,
                    child: child,
                  ),
                  itemBuilder: (context, i) {
                    final row = pending[i];
                    return Padding(
                      // The reorderable item key lives on the outer row so the
                      // list tracks identity across reorders.
                      key: ValueKey('chat-pending-chip-${row.id}'),
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _PendingChip(
                          index: i,
                          text: row.text ?? '',
                          isOffline: row.isOffline,
                          onRemove: () => notifier.deletePending(row.id),
                          onEdit: (newText) =>
                              notifier.editPending(row.id, newText),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PendingChip extends StatelessWidget {
  const _PendingChip({
    required this.index,
    required this.text,
    required this.onRemove,
    required this.onEdit,
    this.isOffline = false,
  });

  /// Position in the queue — needed by [ReorderableDragStartListener]
  /// so the drag handle knows which item it moves.
  final int index;
  final String text;

  /// True when this row was buffered to the offline outbox (PRD §4.6):
  /// render a distinct "⤴ queued offline" label so the user can tell it is
  /// waiting on reconnect, not on a busy agent.
  final bool isOffline;
  final VoidCallback onRemove;
  final ValueChanged<String> onEdit;

  Future<void> _openEditDialog(BuildContext context) async {
    // The dialog owns its TextEditingController (a StatefulWidget) so
    // the controller outlives the dialog's exit animation and is
    // disposed exactly once in its own State.dispose — disposing it
    // here in a `finally` would tear it down mid-dismiss and throw
    // "used after being disposed".
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _EditPendingDialog(initialText: text),
    );
    if (result != null && result.trim().isNotEmpty) {
      onEdit(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 260),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: scheme.outlineVariant),
        ),
        padding: const EdgeInsets.only(left: 4, right: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Drag handle to reorder the queue (delivery order).
            ReorderableDragStartListener(
              index: index,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Icon(
                  Icons.drag_indicator,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            // PRD §4.6: offline-buffered rows get a distinct "⤴ queued
            // offline" label so they read differently from a normal busy-agent
            // pending chip — the OutboxFlusher will deliver them on reconnect.
            if (isOffline)
              Flexible(
                child: Tooltip(
                  message: 'Queued offline — will send when you reconnect',
                  child: Padding(
                    padding: const EdgeInsets.only(left: 2, right: 4),
                    child: Text(
                      '⤴ queued offline',
                      key: ValueKey('chat-pending-offline-label-$index'),
                      style: textTheme.labelSmall?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      softWrap: false,
                    ),
                  ),
                ),
              ),
            Flexible(
              child: InkWell(
                // Tap to edit the queued text.
                onTap: () => _openEditDialog(context),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 8,
                  ),
                  child: Opacity(
                    opacity: 0.85,
                    child: Text(
                      text,
                      style: textTheme.bodySmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              // T13c: a real delete — drops locally AND re-syncs the
              // server so the message is not delivered later.
              tooltip: 'Delete from queue',
              icon: const Icon(Icons.close, size: 16),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              onPressed: onRemove,
            ),
          ],
        ),
      ),
    );
  }
}

/// Edit dialog for a queued message (T13c). A StatefulWidget so it owns
/// its [TextEditingController] and disposes it exactly once, after the
/// dialog's exit animation completes. Pops the edited text (or null on
/// cancel).
class _EditPendingDialog extends StatefulWidget {
  const _EditPendingDialog({required this.initialText});

  final String initialText;

  @override
  State<_EditPendingDialog> createState() => _EditPendingDialogState();
}

class _EditPendingDialogState extends State<_EditPendingDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit queued message'),
      content: TextField(
        key: const ValueKey('chat-pending-edit-field'),
        controller: _controller,
        autofocus: true,
        minLines: 1,
        maxLines: 5,
        decoration: const InputDecoration(hintText: 'Message text'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('chat-pending-edit-save'),
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Index of the unanswered question round in [messages], or null when none.
///
/// A round is treated as ANSWERED once a user message follows it in the
/// transcript (the answer summary is echoed as an optimistic user bubble on
/// submit — see `_submitAnswerRound`). Assistant messages after a round do NOT
/// count as an answer, so a question the agent left above its own follow-up
/// chatter still counts as pending. Scans newest → oldest so the most recent
/// pending question is chosen. Shared by the open-time scroll anchor
/// (`_MessageListState`) and the PRD §2.2 "pending question" indicator so both
/// surfaces flip on/off in lock-step.
int? unansweredQuestionRoundIndex(List<ConversationEvent> messages) {
  for (var i = messages.length - 1; i >= 0; i--) {
    if (!messages[i].isQuestionRound) continue;
    var answered = false;
    for (var j = i + 1; j < messages.length; j++) {
      final e = messages[j];
      if (e.role == MessageRole.user &&
          (e.isRenderableMessage || e.isOptimistic)) {
        answered = true;
        break;
      }
    }
    if (!answered) return i;
  }
  return null;
}

/// PRD §2.2 (deliverable 2 polish): true when the chat currently holds an
/// agent question round the user has not yet answered. Builds the same
/// server+optimistic renderable list `_body` shows so the indicator and the
/// transcript never disagree, then reuses [unansweredQuestionRoundIndex].
bool conversationHasPendingQuestion(ChatEventsState s) {
  final messages = <ConversationEvent>[
    for (final e in s.events)
      if (e.isRenderableMessage || e.isQuestionRound) e,
    for (final e in s.optimistic)
      if (e.isRenderableMessage) e,
  ];
  return unansweredQuestionRoundIndex(messages) != null;
}

/// PRD §2.6 (deliverable 6): the [PushRequest.requestId] of the most recent
/// agent-originated push request in the transcript, or null when there is none.
/// Scans the server event stream (push requests only ever arrive from the
/// server/agent, never optimistically) newest-first and returns the first one
/// found. [GitBarHost] watches this and runs the SAME `_push()` flow the Push
/// button uses — once per [requestId] — so telling the AI to push and tapping
/// Push are one code path.
String? conversationPendingPushRequest(ChatEventsState s) {
  for (final e in s.events.reversed) {
    final req = e.pushRequest;
    if (req != null) return req.requestId;
  }
  return null;
}

/// PRD §2.2: a subtle, always-on-while-unanswered strip under the status pill
/// telling the user an agent question is waiting on them. Self-removes (the
/// caller stops mounting it) the moment the round is answered, so it "clears
/// once answered" with no extra state. Tasteful single-line pill, themed off
/// the color scheme so it reads in both light and Autopilot-orange chrome.
class _PendingQuestionIndicator extends StatelessWidget {
  const _PendingQuestionIndicator({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Icon(
              Icons.help_outline,
              size: 16,
              color: scheme.onSecondaryContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Question awaiting your answer',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: scheme.onSecondaryContainer,
                  fontWeight: FontWeight.w600,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Load earlier messages" header for a resumed (Continue-in-GoCode) chat whose
/// imported transcript is paginated. Tapping it reveals another page of older
/// turns (see [_ChatScreenState._seededVisibleCount]). Rendered at index 0 of
/// the message list only while older seeded turns remain hidden.
class _LoadEarlierHeader extends StatelessWidget {
  const _LoadEarlierHeader({super.key, this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Center(
        child: OutlinedButton.icon(
          onPressed: onTap,
          icon: const Icon(Icons.history, size: 18),
          label: const Text('Load earlier messages'),
          style: OutlinedButton.styleFrom(
            foregroundColor: scheme.onSurfaceVariant,
            side: BorderSide(color: scheme.outlineVariant),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
          ),
        ),
      ),
    );
  }
}

class _MessageList extends ConsumerStatefulWidget {
  const _MessageList({
    required this.messages,
    required this.conversationId,
    this.hasMoreSeeded = false,
    this.seededShown = 0,
    this.onLoadEarlier,
  });
  final List<ConversationEvent> messages;
  final String conversationId;

  /// True when older imported-transcript (seeded) turns are still hidden — the
  /// list renders a "Load earlier messages" header at the top (resume only).
  final bool hasMoreSeeded;

  /// How many seeded (resume) bubbles are currently in [messages]. Used to keep
  /// the viewport anchored when a page of OLDER turns is prepended (so "Load
  /// earlier" doesn't jump the user to the top).
  final int seededShown;

  /// Reveals another page of older seeded turns. Null when none remain.
  final VoidCallback? onLoadEarlier;

  @override
  ConsumerState<_MessageList> createState() => _MessageListState();
}

class _MessageListState extends ConsumerState<_MessageList> {
  final ScrollController _scrollController = ScrollController();

  // PRD §2.2 (deliverable 2 polish): when the chat opens with an UNANSWERED
  // question round present, that pending question "wins the scroll target" —
  // we anchor it into view instead of the bottom so the user notices it even
  // when later (assistant) messages sit below it. This key is attached to the
  // pending card so the one-shot open can `Scrollable.ensureVisible` it.
  final GlobalKey _pendingQuestionKey = GlobalKey();

  // PRD §2.1 (deliverable 1): on first open of a chat that already has
  // messages, land on the NEWEST message ("where we left off") instead of
  // the oldest at the top. One-shot — guarded so later poll-driven rebuilds
  // never yank a user who has scrolled up to read history.
  bool _didInitialJump = false;

  @override
  void initState() {
    super.initState();
    _scheduleInitialJump();
  }

  @override
  void didUpdateWidget(covariant _MessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Resume pagination: the user tapped "Load earlier messages", so a page of
    // OLDER seeded turns was prepended. Keep the viewport where they were
    // reading (anchored to the bottom of the content) instead of letting the
    // newly-inserted content above shove everything down / jump them to the top.
    // We restore the same distance-from-bottom after the new rows lay out.
    if (widget.seededShown > oldWidget.seededShown) {
      _preserveOffsetAfterPrepend();
      return;
    }
    // Messages can arrive asynchronously after the first build (the list may
    // be briefly empty, then filled once events load). If we haven't anchored
    // to the bottom yet and there is now something to show, do the one-shot
    // jump.
    if (!_didInitialJump && widget.messages.isNotEmpty) {
      _scheduleInitialJump();
      return;
    }
    // PRD §2.1 (deliverable: auto-stick to bottom). After the one-shot open
    // anchor, when a NEW message arrives AND the user is already parked at the
    // bottom of the transcript, keep them pinned to the newest message. If the
    // user has scrolled up to read history, leave their offset untouched (the
    // `_isAtBottom` check, evaluated against the PRE-rebuild position, is what
    // distinguishes the two cases).
    if (_didInitialJump &&
        widget.messages.length > oldWidget.messages.length &&
        _isAtBottom()) {
      _scheduleStickToBottom();
    }
  }

  /// Keep the viewport visually stable when a page of OLDER seeded turns is
  /// prepended (the "Load earlier messages" tap). Content was inserted ABOVE the
  /// current view, which would otherwise push everything down. We capture the
  /// pre-prepend distance from the bottom and restore it once the new rows have
  /// laid out, so the message the user was looking at stays put.
  void _preserveOffsetAfterPrepend() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final distanceFromBottom = pos.maxScrollExtent - pos.pixels;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final p = _scrollController.position;
      final target = (p.maxScrollExtent - distanceFromBottom).clamp(
        0.0,
        p.maxScrollExtent,
      );
      _scrollController.jumpTo(target);
    });
  }

  void _scheduleInitialJump() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _didInitialJump) return;
      if (!_scrollController.hasClients || widget.messages.isEmpty) return;
      _didInitialJump = true;
      // PRD §2.2: an unanswered question round wins the open scroll target —
      // bring it into view (near the top of the viewport) so the §2.1
      // bottom-anchor does not hide a question that sits above later messages.
      // The first layout pass is top-anchored, so a pending card near the top
      // is already built and has a context to `ensureVisible`. If it is null
      // (no pending question, or it is below the fold and not yet built by the
      // lazy ListView) we fall through to the plain bottom-anchor — which, for
      // the common "question is the latest item" case, lands it in view anyway.
      if (_pendingQuestionIndex(widget.messages) != null) {
        final ctx = _pendingQuestionKey.currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(
            ctx,
            alignment: 0.1,
            duration: Duration.zero,
          );
          return;
        }
      }
      // Land on the newest message. A single post-frame `jumpTo` is enough for
      // SHORT transcripts (a new chat with 1–2 bubbles), but a RESUMED chat —
      // especially a synced IDE chat with a long imported transcript — keeps
      // growing `maxScrollExtent` for several frames as tall markdown / code /
      // image bubbles finish measuring. A one-shot jump captures the extent
      // BEFORE that settles and lands partway up (the "doesn't scroll all the
      // way down" report). So re-assert the bottom across the next few frames
      // until the extent stops growing. Bounded + idempotent; harmless on a
      // short chat (the extent stabilises immediately).
      final max0 = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo(max0);
      // Re-assert the bottom over the next several frames while a long
      // transcript's tall bubbles finish measuring (extent keeps growing). Track
      // the position we anchored to so we can tell "layout grew below us"
      // (re-anchor) from "the user scrolled away to read history" (stop). See
      // [_settleToBottom].
      _settleToBottom(
        attemptsLeft: _kSettleMaxFrames,
        lastExtent: max0,
        anchoredAt: max0,
        stableFrames: 0,
      );
    });
  }

  /// Max post-frame re-anchor attempts for the open-time bottom settle. Sized
  /// generously (a long resumed transcript with tall markdown/code bubbles can
  /// take many frames to fully measure) so the viewport never gets stranded in
  /// an unbuilt/blank region partway down — the "disappears when it scrolls
  /// down" symptom. Pagination keeps the real frame count far below this.
  static const int _kSettleMaxFrames = 24;

  /// How many CONSECUTIVE frames the scroll extent must hold steady before we
  /// consider the layout settled. A single plateau frame is NOT enough — a long
  /// transcript can momentarily stop growing between measurement batches, and
  /// stopping there used to strand the user mid-list. Requiring 2 stable frames
  /// before giving up closes that gap.
  static const int _kSettleStableFrames = 2;

  /// Re-assert the bottom anchor on the next frame, repeating until the scroll
  /// extent stops growing (a long transcript finished laying out) or the bounded
  /// attempt budget runs out. Only ever runs as part of the one-shot open anchor
  /// — never on poll-driven rebuilds.
  ///
  /// Distinguishing the two look-alike cases (both move the viewport "off the
  /// bottom"):
  ///   - **Layout grew below us** — `pixels` stays ≈ where we last anchored
  ///     ([anchoredAt]) while `maxScrollExtent` grows. → re-anchor.
  ///   - **User scrolled to read history** — `pixels` drops well BELOW
  ///     [anchoredAt] (they dragged up). → stop, leave their offset alone.
  /// A small tolerance absorbs sub-pixel/render jitter.
  void _settleToBottom({
    required int attemptsLeft,
    required double lastExtent,
    required double anchoredAt,
    required int stableFrames,
  }) {
    if (attemptsLeft <= 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final pos = _scrollController.position;
      // User dragged up to read history (pixels fell well below our anchor) →
      // respect it and stop re-anchoring.
      const tolerance = 24.0;
      if (pos.pixels < anchoredAt - tolerance) return;
      final extent = pos.maxScrollExtent;
      if (extent <= lastExtent) {
        // Extent didn't grow this frame. It MIGHT be settled — but a long
        // transcript can plateau for a frame between measurement batches, so
        // require [_kSettleStableFrames] consecutive stable frames before
        // giving up. Crucially we ALSO re-pin to the current bottom each stable
        // frame: if `pixels` drifted off the bottom (a row above re-measured
        // and shifted us), this pulls us back so we never strand mid-list.
        if (pos.pixels < extent - tolerance) {
          _scrollController.jumpTo(extent);
        }
        if (stableFrames + 1 >= _kSettleStableFrames) return; // settled
        _settleToBottom(
          attemptsLeft: attemptsLeft - 1,
          lastExtent: extent,
          anchoredAt: extent,
          stableFrames: stableFrames + 1,
        );
        return;
      }
      // Layout grew below us → re-anchor to the new bottom and reset the
      // stable-frame counter.
      _scrollController.jumpTo(extent);
      _settleToBottom(
        attemptsLeft: attemptsLeft - 1,
        lastExtent: extent,
        anchoredAt: extent,
        stableFrames: 0,
      );
    });
  }

  /// Index of the unanswered question round that should win the open scroll
  /// target, or null when there is none. Delegates to the shared top-level
  /// [unansweredQuestionRoundIndex] so the open-scroll anchor (here) and the
  /// PRD §2.2 "pending question" indicator (built at the screen level) agree on
  /// exactly when a round counts as unanswered.
  int? _pendingQuestionIndex(List<ConversationEvent> messages) =>
      unansweredQuestionRoundIndex(messages);

  /// True when the viewport is at (or within a few px of) the very bottom of
  /// the transcript. The fuzz threshold absorbs sub-pixel rounding and the
  /// trailing separator so "essentially at the bottom" still counts.
  bool _isAtBottom() {
    if (!_scrollController.hasClients) return false;
    final position = _scrollController.position;
    const threshold = 80.0;
    return position.pixels >= position.maxScrollExtent - threshold;
  }

  void _scheduleStickToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final messages = widget.messages;
    final conversationId = widget.conversationId;
    // Computed once per build (not per row) so the pending question card can be
    // tagged with `_pendingQuestionKey` for the open-time `ensureVisible`.
    final pendingQuestionIndex = _pendingQuestionIndex(messages);
    // Resume pagination: a "Load earlier messages" header occupies index 0 when
    // older seeded turns are still hidden. All message indices shift by 1.
    final headerCount = widget.hasMoreSeeded ? 1 : 0;
    return ListView.separated(
      controller: _scrollController,
      // Always-scrollable so RefreshIndicator engages even for short
      // lists (matches ProjectDetailScreen).
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
      itemBuilder: (context, rawIndex) {
        if (headerCount == 1 && rawIndex == 0) {
          return _LoadEarlierHeader(
            key: const ValueKey('load-earlier-seeded'),
            onTap: widget.onLoadEarlier,
          );
        }
        final i = rawIndex - headerCount;
        final event = messages[i];
        // A structured `pockethands.question.v1` round renders as an
        // inline answerable card instead of a plain bubble (PRD §4,
        // tracker Phase 2 "render question rounds inline as tappable
        // cards"). On submit we POST the answer round and echo the
        // chosen answers into the transcript as a normal user bubble
        // via the existing optimistic-message path.
        final round = event.questionRound;
        if (round != null) {
          final card = QuestionCard(
            key: ValueKey('question-card-${round.roundId}'),
            round: round,
            onSubmit: (answer, summary) => _submitAnswerRound(answer, summary),
          );
          // The unanswered question that wins the open scroll target is wrapped
          // in a keyed subtree so `_scheduleInitialJump` can ensureVisible it.
          if (i == pendingQuestionIndex) {
            return KeyedSubtree(key: _pendingQuestionKey, child: card);
          }
          return card;
        }
        // T13b: a Failed optimistic row gets Retry / Discard wired to the
        // chat controller so the held text can be re-sent (without a
        // double-send) or dropped. Ordinary rows leave the callbacks null.
        final isFailedOptimistic = event.isOptimistic && event.sendFailed;
        return MessageBubble(
          key: ValueKey('event-${event.id}'),
          event: event,
          onRetry: isFailedOptimistic
              ? () => ref
                    .read(chatEventsControllerProvider(conversationId).notifier)
                    .retryOptimistic(event.id)
              : null,
          onDiscard: isFailedOptimistic
              ? () => ref
                    .read(chatEventsControllerProvider(conversationId).notifier)
                    .discardOptimistic(event.id)
              : null,
        );
      },
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemCount: messages.length + headerCount,
    );
  }

  /// POSTs the answer round to the server and, on success, drops the
  /// chosen answers into the chat as an ordinary user bubble (reusing
  /// the optimistic-message mechanism). Returns true on success so the
  /// card can lock itself.
  Future<bool> _submitAnswerRound(AnswerRound answer, String summary) async {
    final conversationId = widget.conversationId;
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(answerRoundServiceProvider);
    final notifier = ref.read(
      chatEventsControllerProvider(conversationId).notifier,
    );
    final result = await service.submit(
      baseUrl: baseUrl,
      conversationId: conversationId,
      answer: answer,
    );
    if (result is AnswerRoundOk) {
      notifier.addOptimisticUserMessage(summary);
      return true;
    }
    return false;
  }
}

/// Helper widget that polls for Autopilot loop status and passes it to
/// the AutopilotRoofBanner. Manages its own polling so the roof banner
/// can reuse the same status data as the composer strip. Visible only
/// when a loop is active (gate is in ChatScreen.build).
class _RoofBannerWrapper extends ConsumerStatefulWidget {
  const _RoofBannerWrapper({required this.conversationId});

  final String conversationId;

  @override
  ConsumerState<_RoofBannerWrapper> createState() => _RoofBannerWrapperState();
}

class _RoofBannerWrapperState extends ConsumerState<_RoofBannerWrapper> {
  Timer? _timer;
  RalphStatus? _status;

  @override
  void initState() {
    super.initState();
    // Poll at the same cadence as RalphComposerStatusStrip (typically 5s).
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
      // A 404 is authoritative: no loop for this conversation. Keep transient
      // errors so the banner doesn't flicker.
      if (e.statusCode == 404) {
        setState(() => _status = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AutopilotRoofBanner(
      conversationId: widget.conversationId,
      loopStatus: _status,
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

/// Empty-state placeholder for a chat with no renderable messages yet.
///
/// PRD §12.4 B-T4 (Deliverable B): when [isRalph] is true the placeholder
/// reads as Ralph mode (distinct icon + title + body) so it is obvious the
/// autonomous Ralph loop is what this chat will drive; otherwise it shows the
/// original agent-mode copy. Only the strings + the icon glyph branch — the
/// orange accent comes for free from the scoped Ralph [Theme] override in
/// `ChatScreen.build` (B-T3), with the Ralph icon tinted [kRalphOrange]
/// explicitly (the single brand token, B-AC2) so it reads unambiguously orange.
class _ChatEmpty extends StatelessWidget {
  const _ChatEmpty({this.isRalph = false});

  /// Whether the conversation is in Ralph mode (drives the Ralph copy/icon).
  final bool isRalph;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final icon = isRalph ? Icons.autorenew : Icons.chat_bubble_outline;
    final iconColor = isRalph ? kRalphOrange : scheme.onSurfaceVariant;
    final title = isRalph ? 'Autopilot mode' : 'No messages yet';
    final body = isRalph
        ? 'Describe a goal and Autopilot will plan it into a PRD and build it '
              "autonomously. Your prompts and Autopilot's progress will appear here."
        : 'Waiting for the agent. New events will appear here automatically.';
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(icon, size: 64, color: iconColor),
        const SizedBox(height: 12),
        Center(child: Text(title, style: text.titleMedium)),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            body,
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
        Icon(
          Icons.lock_person_outlined,
          size: 64,
          color: scheme.onSurfaceVariant,
        ),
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

// =====================================================================
//                       OVERFLOW MENU (Pause / Resume)
// =====================================================================
//
// Tracker line: "Pause/Resume sandbox actions in overflow menu"
// (PRD §4.5 + §7.4).
//
// PRD §7.4 spec:
//   "Overflow menu: Pause sandbox, Resume sandbox, Export
//    trajectory, Delete"
//
// This iteration ships the Pause + Resume pair. Export trajectory and
// Delete are explicit scope cuts — they'll come along with the
// sandbox-cleanup / export tracker work.
//
// Behaviour:
//   - Renders as the standard Material 3 PopupMenuButton (three dots)
//     on the right of the chat app bar, after the ModelBadge.
//   - Two menu items: "Pause sandbox" and "Resume sandbox". Both are
//     visible at all times — the PRD §4.5 cadence is "pause when a
//     chat is idle 15+ minutes, resume on next message" so the user
//     can want either at any moment regardless of the locally-known
//     status, and we don't have a reliable client-side `paused?`
//     signal (status_change events use `paused` as a coarse string
//     that we don't always observe). We surface a 409 from the
//     server as a friendly SnackBar instead.
//   - On tap, the menu item:
//       1. Resolves the conversation's sandbox id via
//          `GET /app-conversations?ids=<id>` (PRD §4.2).
//       2. POSTs `/sandboxes/{sandbox_id}/<verb>` (PRD §4.5).
//       3. Surfaces success / failure as a SnackBar. Errors are
//          terse and actionable ("Sandbox not found — start a new
//          chat?" etc.).
//   - The two actions can't overlap with each other or themselves
//     — a per-menu lock disables both items while one is in flight.

final chatOverflowControllerProvider =
    AutoDisposeStateNotifierProvider.family<
      ChatOverflowController,
      ChatOverflowState,
      String
    >((ref, conversationId) {
      return ChatOverflowController(ref: ref, conversationId: conversationId);
    });

/// Coarse action the controller is currently performing — null when
/// idle. Surfaced to the widget so it can disable both menu items
/// at once and (optionally) show a tiny indicator next to the
/// in-flight verb.
enum ChatOverflowAction { pause, resume, viewRules, projectSettings }

@immutable
class ChatOverflowState {
  const ChatOverflowState({this.inflight, this.lastError});

  /// Non-null while a pause or resume action is in flight. Drives
  /// the menu's "disabled while busy" state.
  final ChatOverflowAction? inflight;

  /// Most recent error from the controller (network / 5xx / etc.).
  /// Surfaced to the user via a SnackBar then cleared.
  final String? lastError;

  bool get isBusy => inflight != null;

  ChatOverflowState copyWith({
    ChatOverflowAction? inflight,
    bool clearInflight = false,
    String? lastError,
    bool clearError = false,
  }) {
    return ChatOverflowState(
      inflight: clearInflight ? null : (inflight ?? this.inflight),
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Outcome of [ChatOverflowController.pause] / [resume]. Surfaced
/// from the controller so the widget can drive the SnackBar without
/// re-implementing the verbose switch over the underlying service
/// result types.
@immutable
class ChatOverflowOutcome {
  const ChatOverflowOutcome({required this.success, required this.message});

  /// True when the requested action succeeded end-to-end (lookup +
  /// pause/resume both 2xx).
  final bool success;

  /// Human-readable text suitable for a SnackBar. Always populated.
  final String message;
}

class ChatOverflowController extends StateNotifier<ChatOverflowState> {
  ChatOverflowController({required Ref ref, required this.conversationId})
    : _ref = ref,
      super(const ChatOverflowState());

  final Ref _ref;
  final String conversationId;

  CancelToken? _inflight;
  bool _disposed = false;

  Future<ChatOverflowOutcome?> pause() => _run(ChatOverflowAction.pause);
  Future<ChatOverflowOutcome?> resume() => _run(ChatOverflowAction.resume);

  Future<ChatOverflowOutcome?> _run(ChatOverflowAction verb) async {
    if (_disposed) return null;
    if (state.isBusy) return null;
    final cancel = CancelToken();
    _inflight = cancel;
    state = state.copyWith(inflight: verb, clearError: true);

    final service = _ref.read(sandboxActionsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;

    // Step 1: resolve conversation -> sandbox id.
    final lookup = await service.lookupSandboxId(
      baseUrl: baseUrl,
      conversationId: conversationId,
      cancelToken: cancel,
    );
    if (_disposed) return null;
    switch (lookup) {
      case LookupSandboxIdUnauthorized():
        state = state.copyWith(
          clearInflight: true,
          lastError: 'Your session expired. Please sign in again.',
        );
        return const ChatOverflowOutcome(
          success: false,
          message: 'Your session expired. Please sign in again.',
        );
      case LookupSandboxIdNotFound(:final message):
        state = state.copyWith(clearInflight: true, lastError: message);
        return ChatOverflowOutcome(success: false, message: message);
      case LookupSandboxIdMissing(:final message):
        state = state.copyWith(clearInflight: true, lastError: message);
        return ChatOverflowOutcome(success: false, message: message);
      case LookupSandboxIdError(:final message):
        state = state.copyWith(clearInflight: true, lastError: message);
        return ChatOverflowOutcome(success: false, message: message);
      case LookupSandboxIdOk(:final sandboxId):
        // Step 2: pause or resume.
        final action = verb == ChatOverflowAction.pause
            ? await service.pause(
                baseUrl: baseUrl,
                sandboxId: sandboxId,
                cancelToken: cancel,
              )
            : await service.resume(
                baseUrl: baseUrl,
                sandboxId: sandboxId,
                cancelToken: cancel,
              );
        if (_disposed) return null;
        _inflight = null;
        switch (action) {
          case SandboxActionOk():
            state = state.copyWith(clearInflight: true);
            final word = verb == ChatOverflowAction.pause
                ? 'Sandbox paused.'
                : 'Sandbox resumed.';
            return ChatOverflowOutcome(success: true, message: word);
          case SandboxActionUnauthorized():
            const msg = 'Your session expired. Please sign in again.';
            state = state.copyWith(clearInflight: true, lastError: msg);
            return const ChatOverflowOutcome(success: false, message: msg);
          case SandboxActionNotFound(:final message):
            state = state.copyWith(clearInflight: true, lastError: message);
            return ChatOverflowOutcome(success: false, message: message);
          case SandboxActionConflict(:final message):
            state = state.copyWith(clearInflight: true, lastError: message);
            return ChatOverflowOutcome(success: false, message: message);
          case SandboxActionError(:final message):
            state = state.copyWith(clearInflight: true, lastError: message);
            return ChatOverflowOutcome(success: false, message: message);
        }
    }
  }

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

/// AppBar overflow action — the three-dot menu. Sized + keyed for
/// stable widget-test targeting.
class ChatOverflowMenu extends ConsumerWidget {
  const ChatOverflowMenu({
    super.key,
    required this.conversationId,
    this.repoIdentity,
  });

  final String conversationId;

  /// Resolved repo identity for this conversation (null while loading or for
  /// a chat with no repo). Drives the "Project settings" menu row (UX fix
  /// #11): when present, the row opens [ProjectSettingsScreen] scoped to this
  /// repo; when null, the row opens the GLOBAL project-defaults scope so the
  /// setting is still reachable from the chat.
  final ChatRepoIdentity? repoIdentity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(chatOverflowControllerProvider(conversationId));
    return PopupMenuButton<ChatOverflowAction>(
      key: const ValueKey('chat-overflow-menu'),
      tooltip: 'More actions',
      enabled: !s.isBusy,
      icon: s.isBusy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.more_vert),
      onSelected: (action) => _runAction(context, ref, action),
      itemBuilder: (context) => <PopupMenuEntry<ChatOverflowAction>>[
        // UX fix batch 2026-06-04 (#11): "Project settings" is now reachable
        // from the chat (it previously lived only on the project chat-list
        // screen's AppBar). Opens ProjectSettingsScreen scoped to this repo
        // (default models, git publishing, notify, phone push) — or the
        // global defaults scope when the chat has no repo.
        //
        // The label/subtitle are dynamic so the destination is never a
        // surprise (Sentinel UX note): when the repo identity is known the row
        // reads "Project settings" + the repo name; when it's absent (chat
        // with no repo, or identity not yet hydrated) it reads "Project
        // defaults (global)" so the user knows they're landing on the global
        // scope rather than a specific project's settings.
        PopupMenuItem<ChatOverflowAction>(
          key: const ValueKey('chat-overflow-project-settings'),
          value: ChatOverflowAction.projectSettings,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.tune_outlined),
            title: Text(
              repoIdentity != null
                  ? 'Project settings'
                  : 'Project defaults (global)',
            ),
            subtitle: repoIdentity != null
                ? Text(
                    repoIdentity!.repoLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                : null,
          ),
        ),
        // UX fix batch 2026-06-04 (#10): the "Pause sandbox" / "Resume
        // sandbox" menu rows were REMOVED. Manually pausing/resuming the
        // sandbox is confusing — to stop a run, use the stop control on the
        // composer; idle sandboxes are reaped server-side automatically. The
        // ChatOverflowController.resume() path is kept ONLY for the inline
        // "Resume" SnackBar action that recovers from a server-paused-sandbox
        // send error (kPausedSandboxMessage); it is no longer a menu item.
        PopupMenuItem<ChatOverflowAction>(
          key: ValueKey('chat-overflow-view-rules'),
          value: ChatOverflowAction.viewRules,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.rule_folder_outlined),
            title: Text('View rules'),
          ),
        ),
        // UX fix batch 2026-06-04 (#6): the "Autopilot dashboard" overflow
        // row was removed. The dashboard is now reached via the circular
        // Autopilot pill in the AppBar (AutopilotAppBarAction), which is
        // shown ONLY while a loop is live and opens the dashboard as a
        // fullscreen dialog over the chat — rather than a permanently
        // visible menu row that pushed a route even with no loop running.
      ],
    );
  }

  Future<void> _runAction(
    BuildContext context,
    WidgetRef ref,
    ChatOverflowAction action,
  ) async {
    // Menu actions after UX fixes #10/#11 are read-only navigation:
    //   - viewRules → the project-rules viewer (PRD §7.7).
    //   - projectSettings → ProjectSettingsScreen, scoped to this repo when
    //     known (else the global defaults). Matches the query-param contract
    //     the project-detail AppBar uses (`repo`/`repoLabel`).
    // (The pause/resume verbs still exist on ChatOverflowController for the
    // inline paused-sandbox SnackBar recovery, but they are no longer offered
    // as menu items, so the menu's onSelected never carries them.)
    if (action == ChatOverflowAction.viewRules) {
      GoRouter.of(context).pushNamed(
        RulesProjectScreen.routeName,
        pathParameters: {'id': conversationId},
      );
      return;
    }
    if (action == ChatOverflowAction.projectSettings) {
      final id = repoIdentity;
      final fullName = id?.repoFullName.trim();
      GoRouter.of(context).pushNamed(
        ProjectSettingsScreen.routeName,
        queryParameters: {
          // A repo-scoped chat opens that repo's effective settings; a chat
          // with no repo opens the GLOBAL project defaults (empty params →
          // the route resolves repoKey == null).
          if (fullName != null && fullName.isNotEmpty) 'repo': fullName,
          if (id?.repoLabel.trim().isNotEmpty == true)
            'repoLabel': id!.repoLabel.trim(),
        },
      );
      return;
    }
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

/// PRD §7.8 "@ autocomplete" overlay. Renders a bordered, scrollable
/// list of `SandboxFsEntry` rows directly above the composer text
/// field when the autocomplete controller has a live trigger range.
/// Hidden (zero height) otherwise.
///
/// Behaviour:
///   - Header strip shows the current sandbox directory + an "Up"
///     button (disabled at root) so the user can navigate back.
///   - Each row: folder icon + `/` suffix for directories, file icon
///     for files. Tapping a folder → `descend`; tapping a file calls
///     [onFilePicked] which is wired to the parent composer's
///     `select(...)` + text-controller splice.
///   - Reaching the bottom of the list with `hasMore` triggers
///     [AtAutocompleteController.loadMore] (PRD §7.8 "lazy-load on
///     scroll").
///   - Error state shows a "Couldn't load workspace files — tap to
///     retry" affordance per PRD §7.8.
class _AtAutocompleteOverlay extends ConsumerStatefulWidget {
  const _AtAutocompleteOverlay({
    required this.conversationId,
    required this.onFilePicked,
  });

  final String conversationId;
  final void Function(SandboxFsEntry) onFilePicked;

  @override
  ConsumerState<_AtAutocompleteOverlay> createState() =>
      _AtAutocompleteOverlayState();
}

class _AtAutocompleteOverlayState
    extends ConsumerState<_AtAutocompleteOverlay> {
  late final ScrollController _scroll;

  @override
  void initState() {
    super.initState();
    _scroll = ScrollController()..addListener(_maybeLoadMore);
  }

  @override
  void dispose() {
    _scroll.removeListener(_maybeLoadMore);
    _scroll.dispose();
    super.dispose();
  }

  void _maybeLoadMore() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    if (pos.pixels >= pos.maxScrollExtent - 48) {
      ref
          .read(
            atAutocompleteControllerProvider(widget.conversationId).notifier,
          )
          .loadMore();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(
      atAutocompleteControllerProvider(widget.conversationId),
    );
    if (!state.visible) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final notifier = ref.read(
      atAutocompleteControllerProvider(widget.conversationId).notifier,
    );
    final filtered = state.filteredEntries;
    final atRoot =
        state.currentDirectory.isEmpty || state.currentDirectory == '/';
    return Container(
      key: const ValueKey('composer-at-overlay'),
      margin: const EdgeInsets.only(bottom: 6),
      constraints: const BoxConstraints(maxHeight: 240),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header — current directory + up button + close.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('composer-at-up'),
                  tooltip: 'Up one folder',
                  icon: const Icon(Icons.arrow_upward, size: 18),
                  visualDensity: VisualDensity.compact,
                  onPressed: atRoot ? null : notifier.ascend,
                ),
                Expanded(
                  child: Text(
                    state.currentDirectory,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('composer-at-close'),
                  tooltip: 'Close',
                  icon: const Icon(Icons.close, size: 18),
                  visualDensity: VisualDensity.compact,
                  onPressed: notifier.dismiss,
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Flexible(child: _buildBody(state, filtered, notifier, scheme)),
        ],
      ),
    );
  }

  Widget _buildBody(
    AtAutocompleteState state,
    List<SandboxFsEntry> filtered,
    AtAutocompleteController notifier,
    ColorScheme scheme,
  ) {
    if (state.errorMessage != null) {
      return InkWell(
        key: const ValueKey('composer-at-error'),
        onTap: notifier.reload,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Icon(Icons.error_outline, size: 18, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  state.errorMessage!,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (state.isLoading && filtered.isEmpty) {
      return const Padding(
        key: ValueKey('composer-at-loading'),
        padding: EdgeInsets.all(12),
        child: Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 12),
            Text('Loading workspace files…'),
          ],
        ),
      );
    }
    if (filtered.isEmpty) {
      return Padding(
        key: const ValueKey('composer-at-empty'),
        padding: const EdgeInsets.all(12),
        child: Text(
          state.query.isEmpty
              ? 'Folder is empty.'
              : 'No matches for "${state.query}".',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      );
    }
    return ListView.builder(
      controller: _scroll,
      shrinkWrap: true,
      itemCount: filtered.length + (state.hasMore ? 1 : 0),
      itemBuilder: (context, i) {
        if (i >= filtered.length) {
          return const Padding(
            padding: EdgeInsets.all(12),
            child: Center(
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        final e = filtered[i];
        return ListTile(
          key: ValueKey('composer-at-entry-${e.path}'),
          dense: true,
          visualDensity: VisualDensity.compact,
          leading: Icon(
            e.isDirectory ? Icons.folder : Icons.insert_drive_file,
            size: 18,
            color: e.isDirectory ? scheme.primary : scheme.onSurfaceVariant,
          ),
          title: Text(
            e.isDirectory ? '${e.name}/' : e.name,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          ),
          onTap: () {
            if (e.isDirectory) {
              notifier.descend(e);
            } else {
              widget.onFilePicked(e);
            }
          },
        );
      },
    );
  }
}

// =====================================================================
//                         MIC BUTTON WIDGETS
// =====================================================================
//
// PRD §7.4 + §7.8 + tracker line "Mic button with cancel-on-swipe +
// lock-to-hands-free gestures". Two widgets:
//
//   _ComposerMicButton — the press-and-hold button in the composer
//                        row, between the text field and Send. Forwards
//                        gesture callbacks to [MicButtonController].
//   _MicRecordingOverlay — the red banner above the composer that shows
//                          the live elapsed time + "← Slide to cancel" /
//                          "↑ Lock" hints while recording. Collapses to
//                          zero height when the controller is idle.
//
// Both widgets register an effect-sink on the controller via
// [MicButtonController.onEffect] so the controller can ask the
// composer to append transcribed text or surface a SnackBar without
// the controller having to depend on this widget tree.

class _ComposerMicButton extends ConsumerStatefulWidget {
  const _ComposerMicButton({
    required this.conversationId,
    required this.composerNotifier,
    required this.textController,
    required this.enabled,
  });

  final String conversationId;
  final ComposerController composerNotifier;
  final TextEditingController textController;
  final bool enabled;

  @override
  ConsumerState<_ComposerMicButton> createState() => _ComposerMicButtonState();
}

class _ComposerMicButtonState extends ConsumerState<_ComposerMicButton> {
  Offset _pressOrigin = Offset.zero;

  @override
  void initState() {
    super.initState();
    // Wire the controller's effect sink once the widget mounts so
    // transcription-success / cancel / error effects route to the
    // composer's text field + a SnackBar without the controller
    // needing a Ref into the composer's provider family.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final notifier = ref.read(
        micButtonControllerProvider(widget.conversationId).notifier,
      );
      notifier.onEffect = _handleEffect;
    });
  }

  void _handleEffect(MicEffect effect) {
    if (!mounted) return;
    switch (effect) {
      case MicEffectAppendTranscription(:final text):
        // Insert at the current cursor / selection (PRD §4 —
        // mid-prompt dictation) and drop the caret right after the
        // inserted text so the user can keep typing in place.
        final result = widget.composerNotifier.insertTranscriptionAtSelection(
          text,
          widget.textController.selection,
        );
        widget.textController.value = TextEditingValue(
          text: result.text,
          selection: TextSelection.collapsed(offset: result.caret),
        );
      case MicEffectEmptyTranscription():
        final messenger = ScaffoldMessenger.maybeOf(context);
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text("Couldn't catch that — try again.")),
          );
      case MicEffectPermissionDenied():
        final messenger = ScaffoldMessenger.maybeOf(context);
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text(
                'Microphone access denied. Enable it in Settings to dictate.',
              ),
            ),
          );
      case MicEffectError(:final message):
        final messenger = ScaffoldMessenger.maybeOf(context);
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
      case MicEffectCancelled():
        // Intentional no-op — the overlay disappearance + cancel
        // haptic are the user-facing receipt; no SnackBar needed
        // (PRD §7.8 — cancel is silent).
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final notifier = ref.read(
      micButtonControllerProvider(widget.conversationId).notifier,
    );
    final state = ref.watch(micButtonControllerProvider(widget.conversationId));
    final isActive = state.isActive;
    return SizedBox(
      width: 40,
      height: 48,
      child: GestureDetector(
        key: const ValueKey('composer-mic-button'),
        behavior: HitTestBehavior.opaque,
        // Tap-to-toggle (Wispr-style): a quick tap starts recording
        // (resting in hands-free with Stop/Cancel buttons) and a
        // second tap stops + transcribes. Long-press still drives
        // the press-and-hold + slide-to-cancel/lock flow below.
        onTap: widget.enabled ? () => notifier.onToggleTap() : null,
        onLongPressStart: widget.enabled
            ? (details) {
                _pressOrigin = details.localPosition;
                notifier.onPressStart();
              }
            : null,
        onLongPressMoveUpdate: widget.enabled
            ? (details) {
                final offset = details.localPosition - _pressOrigin;
                notifier.onPressMove(dx: offset.dx, dy: offset.dy);
              }
            : null,
        onLongPressEnd: widget.enabled
            ? (_) => notifier.onPressRelease()
            : null,
        onLongPressCancel: widget.enabled
            ? () => notifier.onPressRelease()
            : null,
        child: Center(
          child: Icon(
            isActive ? Icons.mic : Icons.mic_none,
            color: widget.enabled
                ? (isActive
                      ? Theme.of(context).colorScheme.error
                      : Theme.of(context).colorScheme.primary)
                : Theme.of(context).disabledColor,
          ),
        ),
      ),
    );
  }
}

class _MicRecordingOverlay extends ConsumerWidget {
  const _MicRecordingOverlay({
    required this.conversationId,
    required this.composerNotifier,
    required this.textController,
  });

  final String conversationId;
  final ComposerController composerNotifier;
  final TextEditingController textController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(micButtonControllerProvider(conversationId));
    if (!state.isActive) {
      return const SizedBox.shrink(key: ValueKey('mic-overlay-hidden'));
    }
    final scheme = Theme.of(context).colorScheme;
    final elapsed = _formatElapsed(state.elapsedMs);
    if (state.phase == MicState.lockedHandsFree) {
      final notifier = ref.read(
        micButtonControllerProvider(conversationId).notifier,
      );
      return Container(
        key: const ValueKey('mic-overlay-locked'),
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(Icons.fiber_manual_record, color: scheme.error, size: 14),
            const SizedBox(width: 8),
            Text(
              'Recording $elapsed',
              style: TextStyle(color: scheme.onErrorContainer),
            ),
            const Spacer(),
            TextButton(
              key: const ValueKey('mic-overlay-cancel-tap'),
              onPressed: notifier.onCancelLockedTap,
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('mic-overlay-stop-tap'),
              onPressed: notifier.onStopLockedTap,
              child: const Text('Stop'),
            ),
          ],
        ),
      );
    }
    final armed = state.isCancelArmed;
    return Container(
      key: const ValueKey('mic-overlay-recording'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: armed ? scheme.error : scheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            Icons.fiber_manual_record,
            color: armed ? scheme.onError : scheme.error,
            size: 14,
          ),
          const SizedBox(width: 8),
          Text(
            armed ? 'Release to cancel' : elapsed,
            style: TextStyle(
              color: armed ? scheme.onError : scheme.onErrorContainer,
              fontWeight: armed ? FontWeight.bold : FontWeight.normal,
            ),
          ),
          const Spacer(),
          if (!armed)
            Text(
              '← Slide to cancel    ↑ Lock',
              style: TextStyle(
                color: scheme.onErrorContainer.withValues(alpha: 0.7),
                fontSize: 12,
              ),
            ),
        ],
      ),
    );
  }

  static String _formatElapsed(int ms) {
    final totalSeconds = ms ~/ 1000;
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}

/// Inline warmup status strip (Issues 7+8) shown over a chat that was opened
/// optimistically from the new-chat launcher while its sandbox is still
/// booting. Non-blocking: the composer below stays fully usable. Renders
/// nothing once warmup is READY; offers a Retry on terminal failure.
class _WarmupPill extends ConsumerWidget {
  const _WarmupPill({required this.conversationId, required this.handoff});

  final String conversationId;
  final NewChatHandoff handoff;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final warm = ref.watch(sandboxWarmupControllerProvider(conversationId));
    // Once ready, collapse to nothing — the chat is fully live now.
    if (warm.isReady) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    if (warm.isFailed) {
      return Material(
        color: scheme.errorContainer,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Icon(
                Icons.error_outline,
                size: 18,
                color: scheme.onErrorContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  warm.errorMessage ?? 'Sandbox warmup failed.',
                  style: text.bodySmall?.copyWith(
                    color: scheme.onErrorContainer,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: () => ref
                    .read(
                      sandboxWarmupControllerProvider(conversationId).notifier,
                    )
                    .retry(
                      conversationId: conversationId,
                      selectedRepository: handoff.repository,
                      gitProvider: handoff.gitProvider,
                      selectedBranch: handoff.selectedBranch,
                      llmModel: handoff.llmModel,
                    ),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    // Warming.
    return Material(
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                warm.latestMessage ?? 'Warming up your sandbox…',
                style: text.bodySmall?.copyWith(
                  color: scheme.onSecondaryContainer,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
