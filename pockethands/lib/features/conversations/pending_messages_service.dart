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
// Deliberate scope cuts (NOT in this task — explicit per tracker
// order):
//   - Image / file content parts: M7.
//   - Server-side cancel of a queued message: the PRD documents
//     POST only. The × button in the Pending bar performs a
//     client-side removal from the visible list; the server may
//     still deliver the message (see comments in
//     `chat_screen.dart`). If a real DELETE endpoint surfaces in a
//     future OpenHands release, wire it here as `cancel(...)`
//     without changing the public Composer contract.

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
