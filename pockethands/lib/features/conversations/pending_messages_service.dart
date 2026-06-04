// Thin client for `POST /api/v1/conversations/{id}/pending-messages`
// (PRD §4.4 — "Queue a message for later delivery").
//
// Request body shape, mirroring `/send-message` (PRD §4.2 / §4.4):
//   { "role": "user",
//     "content": [{ "type": "text", "text": "..." }] }
//
// Behaviour quoted from PRD §4.4:
//   - Works even when the conversation is still spinning up.
//   - Drains to the agent the moment it returns to
//     `awaiting_user_input`.
//   - Max 10 queued per conversation — 429 if exceeded.
//   - Persists across server restarts (server-side DB).
//
// This service is invoked by the Composer when the agent is BUSY
// (PRD §7.4 — "if agent is running, queues to pending-messages").
// When the agent is idle / awaiting input, the composer keeps using
// the existing `/send-message` path (see `send_message_service.dart`).
//
// T13c — reorder / edit / real delete:
//   The server exposes no per-message DELETE / PATCH / reorder, but it
//   DOES expose a conversation-level clear
//   (`delete_messages_for_conversation`). [clearAll] wires the
//   `DELETE /pending-messages` collection route; the chat controller
//   keeps a local mirror as the source of truth and re-syncs the
//   server on every mutation by clearing then re-adding the survivors
//   in the new order/text (PRD §T13c). If the deployed server lacks
//   the DELETE route, [clearAll] returns
//   [ClearPendingMessagesUnsupported] and the controller degrades to a
//   local-only mirror (the documented gap) rather than duplicating
//   messages.
//
// Deliberate scope cuts (NOT in this task — explicit per tracker
// order):
//   - Image / file content parts: M7.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';

/// Outcome of [PendingMessagesService.enqueue]. Mirrors the typed
/// result pattern used by the sibling services
/// (`send_message_service`, `events_service`).
sealed class EnqueuePendingMessageResult {
  const EnqueuePendingMessageResult();
}

class EnqueuePendingMessageOk extends EnqueuePendingMessageResult {
  const EnqueuePendingMessageOk();
}

/// 401 / 403 — auth interceptor will also fire and bounce the user to
/// onboarding, but we surface a typed result so the composer can show
/// a clean message.
class EnqueuePendingMessageUnauthorized extends EnqueuePendingMessageResult {
  const EnqueuePendingMessageUnauthorized();
}

/// 429 — queue is full (PRD §4.4: "max 10 queued per conversation").
/// The composer surfaces a SnackBar telling the user to wait.
class EnqueuePendingMessageFull extends EnqueuePendingMessageResult {
  const EnqueuePendingMessageFull(this.message);
  final String message;
}

class EnqueuePendingMessageError extends EnqueuePendingMessageResult {
  const EnqueuePendingMessageError(this.message);
  final String message;
}

/// Outcome of [PendingMessagesService.clearAll] — the "clear" half of
/// the T13c reorder/edit/delete strategy. The server documents no
/// per-message DELETE / PATCH / reorder, but it DOES expose a
/// conversation-level clear (`delete_messages_for_conversation` in
/// `app_server/pending_messages/pending_message_service.py`). T13c
/// keeps a local mirror as the source of truth for queue order/text
/// and, on every mutation, re-syncs the server by clearing then
/// re-adding the survivors in the new order (PRD §T13c: "if reorder/
/// edit can be done by delete+re-add against existing endpoints, do
/// that"). [ClearPendingMessagesUnsupported] flags a server that lacks
/// the DELETE route so the caller can degrade to local-only (the
/// documented gap) instead of duplicating messages by re-adding on top
/// of an un-cleared queue.
sealed class ClearPendingMessagesResult {
  const ClearPendingMessagesResult();
}

class ClearPendingMessagesOk extends ClearPendingMessagesResult {
  const ClearPendingMessagesOk();
}

class ClearPendingMessagesUnauthorized extends ClearPendingMessagesResult {
  const ClearPendingMessagesUnauthorized();
}

/// 404 / 405 — the deployed server build has no DELETE route for the
/// pending-messages collection. The caller MUST NOT re-add survivors
/// (that would duplicate the still-present server queue); it degrades
/// to a local-only mirror and surfaces the gap.
class ClearPendingMessagesUnsupported extends ClearPendingMessagesResult {
  const ClearPendingMessagesUnsupported();
}

class ClearPendingMessagesError extends ClearPendingMessagesResult {
  const ClearPendingMessagesError(this.message);
  final String message;
}

class PendingMessagesService {
  PendingMessagesService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Hits `POST /api/v1/conversations/{id}/pending-messages`
  /// (PRD §4.4). Returns as soon as the server accepts (or rejects)
  /// the enqueue request — actual delivery happens server-side when
  /// the agent next returns to `awaiting_user_input`.
  ///
  /// [baseUrl] — OpenHands server URL.
  /// [conversationId] — conversation UUID. Per PRD §4.4 a sandbox
  /// `task-<uuid>` boot-task id is also acceptable; we don't enforce
  /// a UUID shape so the boot-time queue use-case keeps working.
  /// [text] — message body. Trimmed; empty rejected before any HTTP.
  Future<EnqueuePendingMessageResult> enqueue({
    required String baseUrl,
    required String conversationId,
    required String text,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const EnqueuePendingMessageError(
        'Server URL is not configured.',
      );
    }
    final id = conversationId.trim();
    if (id.isEmpty) {
      return const EnqueuePendingMessageError('Conversation id is empty.');
    }
    final body = text.trim();
    if (body.isEmpty) {
      return const EnqueuePendingMessageError('Message is empty.');
    }
    final url = '$normalized/api/v1/conversations/$id/pending-messages';
    final payload = <String, Object>{
      'role': 'user',
      'content': <Map<String, Object>>[
        {'type': 'text', 'text': body},
      ],
    };
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: payload,
        cancelToken: cancelToken,
        options: Options(
          contentType: 'application/json',
          // Inspect the status code ourselves so 401 / 429 map cleanly
          // to typed results.
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const EnqueuePendingMessageUnauthorized();
      }
      if (code == 429) {
        return EnqueuePendingMessageFull(
          _extractServerMessage(response.data) ??
              'Queue is full — wait for the agent to catch up.',
        );
      }
      if (code < 200 || code >= 300) {
        return EnqueuePendingMessageError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const EnqueuePendingMessageOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const EnqueuePendingMessageError('Enqueue cancelled.');
      }
      return EnqueuePendingMessageError(_humanize(e));
    } catch (e) {
      return EnqueuePendingMessageError(e.toString());
    }
  }

  /// Hits `DELETE /api/v1/conversations/{id}/pending-messages`
  /// (T13c). Clears the WHOLE pending queue for the conversation —
  /// the server exposes no per-message delete, so reorder/edit/delete
  /// are implemented client-side by clearing then re-adding survivors
  /// in the desired order via [enqueue].
  ///
  /// Returns [ClearPendingMessagesUnsupported] on 404/405 so the
  /// caller can avoid re-adding on top of an un-cleared server queue
  /// (which would duplicate messages) and degrade to a local mirror.
  Future<ClearPendingMessagesResult> clearAll({
    required String baseUrl,
    required String conversationId,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ClearPendingMessagesError('Server URL is not configured.');
    }
    final id = conversationId.trim();
    if (id.isEmpty) {
      return const ClearPendingMessagesError('Conversation id is empty.');
    }
    final url = '$normalized/api/v1/conversations/$id/pending-messages';
    try {
      final response = await _dio.delete<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const ClearPendingMessagesUnauthorized();
      }
      // 404 (no route) / 405 (method not allowed on the collection) —
      // this server build predates the clear endpoint. Degrade.
      if (code == 404 || code == 405) {
        return const ClearPendingMessagesUnsupported();
      }
      if (code < 200 || code >= 300) {
        return ClearPendingMessagesError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const ClearPendingMessagesOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ClearPendingMessagesError('Clear cancelled.');
      }
      return ClearPendingMessagesError(_humanize(e));
    } catch (e) {
      return ClearPendingMessagesError(e.toString());
    }
  }

  /// Best-effort extraction of a human-readable error message from
  /// an OpenHands error body. Same shapes as
  /// `SendMessageService._extractServerMessage`.
  static String? _extractServerMessage(Object? body) {
    if (body is Map) {
      for (final key in const ['detail', 'message', 'error']) {
        final v = body[key];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
    }
    if (body is String && body.trim().isNotEmpty) return body.trim();
    return null;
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
        return 'Enqueue cancelled.';
      case DioExceptionType.badResponse:
        return 'Server returned an unexpected response.';
      case DioExceptionType.unknown:
        return e.message ?? 'Unknown network error.';
    }
  }
}

/// Riverpod-injectable singleton — built on top of
/// [authenticatedDioProvider] so requests automatically carry the
/// active account's JWT (PRD §3.6).
final pendingMessagesServiceProvider = Provider<PendingMessagesService>((ref) {
  return PendingMessagesService(dio: ref.watch(authenticatedDioProvider));
});
