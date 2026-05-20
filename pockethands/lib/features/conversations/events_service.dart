// Thin client for `GET /api/v1/conversation/{id}/events/search` (PRD §4.3).
//
// The endpoint is auth-gated: the auth interceptor attaches the active
// account's JWT and the OpenHands server scopes the result to that
// user (PRD §3.6, §5.3). Per PRD §4.3 we poll this REST endpoint
// every 1–2s while the user is on the ChatScreen — Option A.
//
// Two filters this iter exercises:
//   - `timestamp__gte`: cursor used to fetch only events newer than
//     the last one we've seen. Empty on the first poll (we want the
//     full backlog) and bumped after every successful poll.
//   - `sort_order=TIMESTAMP`: keeps the server's response in
//     chronological order so the dedup loop on the screen side stays
//     O(n).

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import 'event.dart';
import 'status_pill.dart';

/// Outcome of an [EventsService.fetch] call. Pulled out into a value
/// type so the chat screen can distinguish "auth expired" (401) from
/// "no new events yet" (empty list) without inspecting `DioException`.
sealed class EventsResult {
  const EventsResult();
}

class EventsOk extends EventsResult {
  const EventsOk(this.items);
  final List<ConversationEvent> items;
}

class EventsUnauthorized extends EventsResult {
  const EventsUnauthorized();
}

class EventsError extends EventsResult {
  const EventsError(this.message);
  final String message;
}

class EventsService {
  EventsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Hits `GET /api/v1/conversation/{id}/events/search` (PRD §4.3).
  ///
  /// [baseUrl] is the OpenHands server URL (no trailing slash — see
  /// [ApiClient.normalizeBaseUrl]).
  /// [conversationId] is the conversation UUID (path segment).
  /// [sinceTimestamp] — when non-null, sent as `timestamp__gte` so
  /// we only fetch events newer than this cursor.
  /// [limit] — max rows per poll. Defaults to 100 per PRD §4.3 example.
  Future<EventsResult> fetch({
    required String baseUrl,
    required String conversationId,
    DateTime? sinceTimestamp,
    int limit = 100,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const EventsError('Server URL is not configured.');
    }
    final id = conversationId.trim();
    if (id.isEmpty) {
      return const EventsError('Conversation id is empty.');
    }
    final url = '$normalized/api/v1/conversation/$id/events/search';
    final params = <String, dynamic>{
      'sort_order': 'TIMESTAMP',
      'limit': limit,
    };
    if (sinceTimestamp != null) {
      // OpenHands accepts ISO-8601 with a `Z` suffix — match what the
      // server itself emits (PRD §4.3 example uses an ISO string).
      params['timestamp__gte'] = sinceTimestamp.toUtc().toIso8601String();
    }
    try {
      final response = await _dio.get<dynamic>(
        url,
        queryParameters: params,
        cancelToken: cancelToken,
        options: Options(
          // Inspect the status code ourselves so 401 maps cleanly to
          // `Unauthorized` (the auth interceptor will also fire and
          // bounce the user back to onboarding, but we still want a
          // typed result for tests / non-router callers).
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const EventsUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return EventsError('Server replied with HTTP $code.');
      }
      final items = ConversationEvent.listFromJson(response.data);
      return EventsOk(items);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const EventsOk(<ConversationEvent>[]);
      }
      return EventsError(_humanize(e));
    } catch (e) {
      return EventsError(e.toString());
    }
  }

  static String _humanize(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return 'Connection timed out. Check Tailscale is up and try again.';
      case DioExceptionType.badCertificate:
        return 'TLS certificate rejected.';
      case DioExceptionType.connectionError:
        return 'Could not reach the server. Is Tailscale connected?';
      case DioExceptionType.cancel:
        return 'Request cancelled.';
      case DioExceptionType.badResponse:
        return 'Server returned an unexpected response.';
      case DioExceptionType.unknown:
        return e.message ?? 'Unknown network error.';
    }
  }
}

/// Riverpod-injectable singleton — built on top of
/// [authenticatedDioProvider] so requests automatically carry the
/// active account's JWT.
final eventsServiceProvider = Provider<EventsService>((ref) {
  return EventsService(dio: ref.watch(authenticatedDioProvider));
});

/// Poll interval used by the ChatScreen. Overridable in tests so they
/// can pin a tighter cadence (e.g. `Duration.zero`) without sleeping.
/// PRD §4.3: "Poll every 1–2s while the user is on the chat screen".
final chatEventsPollIntervalProvider = Provider<Duration>(
  (_) => const Duration(seconds: 2),
);

/// Lightweight clock indirection so widget tests can stub "now" when
/// asserting cursor advancement. Matches the pattern used by
/// `projectDetailNowProvider`.
final chatEventsClockProvider = Provider<DateTime Function()>(
  (_) => DateTime.now,
);

@immutable
class ChatEventsState {
  const ChatEventsState({
    required this.events,
    this.optimistic = const <ConversationEvent>[],
    this.pending = const <ConversationEvent>[],
    this.lastCursor,
    this.lastResult,
    this.lastError,
    this.unauthorized = false,
    this.bootstrapping = true,
    this.agentStatus = AgentStatus.idle,
  });

  /// All events seen so far, in chronological order. De-duplicated by
  /// event id so a poll that briefly overlaps the prior `timestamp__gte`
  /// boundary doesn't double-render anything.
  final List<ConversationEvent> events;

  /// Pending optimistic user messages — bubbles inserted by the
  /// composer the instant Send is tapped, before the server has
  /// echoed them back via the events poll (PRD §7.4, tracker line
  /// "Optimistic UI"). The controller drops a row from here as
  /// soon as a matching server `kind=message` / `role=user` event
  /// appears in [events]. Always appended AFTER [events] in render
  /// order — they are the newest, not-yet-confirmed messages.
  final List<ConversationEvent> optimistic;

  /// Queued (pending) messages — sent via
  /// `POST /api/v1/conversations/{id}/pending-messages` (PRD §4.4)
  /// while the agent is busy. These are server-side committed (the
  /// queue persists across restarts) but not yet delivered to the
  /// agent — delivery happens when the agent next returns to
  /// `awaiting_user_input`. Rendered as ghost bubbles in the
  /// PendingMessagesBar (PRD §7.4) directly above the composer.
  /// Drops a row from here as soon as the server echoes the
  /// matching `kind=message` / `role=user` event (same bag-style
  /// reconciliation used for [optimistic]).
  final List<ConversationEvent> pending;

  /// Cursor used as `timestamp__gte` on the next poll. Advances to
  /// the timestamp of the newest event we've seen. Null until the
  /// first non-empty batch arrives.
  final DateTime? lastCursor;

  /// Most recent `EventsResult` from the service. Used by the UI to
  /// surface transient errors without wiping the already-rendered
  /// backlog.
  final EventsResult? lastResult;

  /// Convenience: last error message (null when the last poll
  /// succeeded). Kept separate from `events` so a hiccup on a single
  /// poll doesn't blank the chat.
  final String? lastError;

  /// True after a 401/403 — the chat screen renders a "Sign-in
  /// required" placeholder. The auth interceptor will also fire and
  /// the router will redirect to `/onboarding`.
  final bool unauthorized;

  /// True until the first poll completes (success OR failure). Used
  /// to show the initial spinner instead of an empty list.
  final bool bootstrapping;

  /// Latest agent state observed via an `agent_state_change` event
  /// (PRD §4.3). Defaults to [AgentStatus.idle] until the first such
  /// event arrives. Drives the [StatusPill] under the app bar
  /// (PRD §7.4 "Status strip").
  final AgentStatus agentStatus;

  ChatEventsState copyWith({
    List<ConversationEvent>? events,
    List<ConversationEvent>? optimistic,
    List<ConversationEvent>? pending,
    DateTime? lastCursor,
    EventsResult? lastResult,
    String? lastError,
    bool? unauthorized,
    bool? bootstrapping,
    AgentStatus? agentStatus,
    bool clearError = false,
  }) {
    return ChatEventsState(
      events: events ?? this.events,
      optimistic: optimistic ?? this.optimistic,
      pending: pending ?? this.pending,
      lastCursor: lastCursor ?? this.lastCursor,
      lastResult: lastResult ?? this.lastResult,
      lastError: clearError ? null : (lastError ?? this.lastError),
      unauthorized: unauthorized ?? this.unauthorized,
      bootstrapping: bootstrapping ?? this.bootstrapping,
      agentStatus: agentStatus ?? this.agentStatus,
    );
  }
}
