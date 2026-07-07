// Thin client for `POST /api/v1/app-conversations/{id}/send-message`
// (PRD §4.2 — "Send a follow-up message to a running chat").
//
// Request body shape, per PRD §4.2:
//   { "role": "user",
//     "content": [{ "type": "text", "text": "..." }],
//     "run": true }
//
// The endpoint is auth-gated: the auth interceptor attaches the
// active account's JWT and OpenHands scopes the message to that
// user's conversation (PRD §3.6, §5.3). Server replies are not
// rendered into the chat by this service — the agent's response
// arrives via the existing events poll (PRD §4.3) and is rendered
// by `ChatEventsController` / `MessageBubble`.
//
// Deliberate scope cuts (NOT in this task per the tracker line —
// they belong to later M4/M5 items):
//   - Status pills wired to agent_state_change: sibling M4 line.
//   - Optimistic UI (user bubble appears instantly, reconciles
//     with the server event): sibling M4 line.
//   - Pending-messages queue when the agent is busy
//     (`POST /conversations/{id}/pending-messages`): M5.
//   - File content parts (sandbox upload + path chip): sibling M7
//     tracker line ("+ button → file picker → file uploaded …").
//
// Image content parts (added in the M7 image-picker tracker line):
//   - Each [PickedAttachment] is appended after the text part as
//     `{type:"image", image_url:"data:<mime>;base64,…"}` per PRD
//     §4.2 send-message body shape. The text part is omitted from
//     the array entirely when the user only attached images (i.e.
//     no typed text), so the agent isn't sent a stray empty
//     `text:""` part.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../services/image_attachment_service.dart';

/// Outcome of [SendMessageService.send]. Mirrors the typed-result
/// pattern used by the other services in this codebase.
sealed class SendMessageResult {
  const SendMessageResult();
}

class SendMessageOk extends SendMessageResult {
  const SendMessageOk();
}

/// 401 / 403 — the auth interceptor will also fire and bounce the
/// user back to onboarding, but we still want a typed result so the
/// composer can surface a clean "Sign in again" hint.
class SendMessageUnauthorized extends SendMessageResult {
  const SendMessageUnauthorized();
}

/// 429 — OpenHands returns 429 when the pending-messages queue is
/// full (PRD §4.4: "max 10 queued per conversation"). Surfaced as a
/// distinct result so a later iteration (M5 pending-messages queue)
/// can react with the right UX without re-shaping the service.
class SendMessageBusy extends SendMessageResult {
  const SendMessageBusy(this.message);
  final String message;
}

class SendMessageError extends SendMessageResult {
  const SendMessageError(this.message);
  final String message;
}

class SendMessageService {
  SendMessageService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Hits `POST /api/v1/app-conversations/{id}/send-message` (PRD
  /// §4.2). Returns immediately once the server accepts the message;
  /// the agent's reply flows back through the events poll.
  ///
  /// [baseUrl] is the OpenHands server URL (no trailing slash — see
  /// [ApiClient.normalizeBaseUrl]).
  /// [conversationId] is the conversation UUID (path segment).
  /// [text] is the user message body. Trimmed; empty input is
  /// rejected with an [SendMessageError] before any HTTP call.
  Future<SendMessageResult> send({
    required String baseUrl,
    required String conversationId,
    required String text,
    List<PickedAttachment> attachments = const <PickedAttachment>[],
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SendMessageError('Server URL is not configured.');
    }
    final id = conversationId.trim();
    if (id.isEmpty) {
      return const SendMessageError('Conversation id is empty.');
    }
    final body = text.trim();
    if (body.isEmpty && attachments.isEmpty) {
      return const SendMessageError('Message is empty.');
    }
    final url = '$normalized/api/v1/app-conversations/$id/send-message';
    // Build the multipart `content` array per PRD §4.2:
    //   [{type:"text", text:"…"}, {type:"image", image_url:"…"}].
    // The text part is only included when the user actually typed
    // something — an attachment-only message ships with an
    // image-only content array. That matches how OpenAI's vision
    // API + LiteLLM treat the request.
    final parts = <Map<String, Object>>[];
    if (body.isNotEmpty) {
      parts.add({'type': 'text', 'text': body});
    }
    for (final att in attachments) {
      parts.add({'type': 'image', 'image_url': att.toDataUrl()});
    }
    final payload = <String, Object>{
      'role': 'user',
      'content': parts,
      'run': true,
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
        return const SendMessageUnauthorized();
      }
      if (code == 429) {
        return SendMessageBusy(
          _extractServerMessage(response.data) ??
              'Agent is busy — try again in a moment.',
        );
      }
      if (code < 200 || code >= 300) {
        return SendMessageError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const SendMessageOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const SendMessageError('Send cancelled.');
      }
      return SendMessageError(_humanize(e));
    } catch (e) {
      return SendMessageError(e.toString());
    }
  }

  /// Best-effort extraction of a human-readable error message from
  /// an OpenHands error body. The server uses several shapes —
  /// `{detail:"..."}`, `{message:"..."}`, `{error:"..."}` — so we
  /// probe each and fall through to null.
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

  /// True when a server send/error message is the raw "sandbox is
  /// paused" detail (PRD T-12). The server surfaces it verbatim as
  /// e.g. "Sandbox is PAUSED. Use POST /api/v1/sandboxes/{id}/resume
  /// to resume it first." — a developer-facing string that leaks an
  /// API path (the `{id}` segment is the sandbox id). Centralized
  /// here so the composer can detect it and swap in a friendly Resume
  /// prompt without re-implementing the match. Requires BOTH "paused"
  /// and "resume" so we don't misfire on unrelated errors that merely
  /// mention one word.
  static bool isPausedSandboxError(String? detail) {
    if (detail == null) return false;
    final d = detail.toLowerCase();
    return d.contains('paused') && d.contains('resume');
  }

  /// True when a send failed because the conversation's sandbox no longer
  /// exists — it was REAPED (deleted, container + workspace volume) by the
  /// server's idle TTL reaper after ~30 min of inactivity, NOT merely paused.
  ///
  /// The server raises a `SandboxError(f'Sandbox not found: {id}')` (see
  /// `live_status_app_conversation_service.py`) which surfaces verbatim in the
  /// send `detail`. We match on "sandbox" + "not found" (case-insensitive).
  /// Deliberately distinct from [isPausedSandboxError]: a reaped sandbox can't
  /// be "resumed" (there's nothing to resume) — it must be re-created/warmed
  /// from scratch, so the composer offers a "Restart & continue" action that
  /// re-runs stream-start for the same conversation id rather than a Resume.
  static bool isSandboxNotFoundError(String? detail) {
    if (detail == null) return false;
    final d = detail.toLowerCase();
    return d.contains('sandbox') &&
        (d.contains('not found') || d.contains('not startable'));
  }

  /// True when a send 404'd because the CONVERSATION itself doesn't exist
  /// server-side yet — the verbatim `{"detail": "Conversation not found"}` the
  /// server returns from `/app-conversations/{id}/send-message` when no
  /// conversation row has been created for that id.
  ///
  /// This is the Continue-in-GoCode race (2026-06-18): the resumed chat mints a
  /// fresh conversation id client-side and kicks a background warmup
  /// (`stream-start`) that is the ONLY thing that creates the conversation
  /// server-side. If the user's first manual send fires before that warmup
  /// reaches READY, the id is unknown to the server → this 404. Treated like a
  /// reaped sandbox by the composer ([_errorState]): the recovery is identical —
  /// re-run the warmup (`restartAndContinue`) and re-send the held message once
  /// the conversation/sandbox is live. Distinct from [isSandboxNotFoundError]
  /// (which is about a once-existing sandbox being reaped) only in WORDING; the
  /// server says "Conversation" not "Sandbox" when nothing was ever created.
  static bool isConversationNotFoundError(String? detail) {
    if (detail == null) return false;
    final d = detail.toLowerCase();
    return d.contains('conversation') && d.contains('not found');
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
        return 'Send cancelled.';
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
final sendMessageServiceProvider = Provider<SendMessageService>((ref) {
  return SendMessageService(dio: ref.watch(authenticatedDioProvider));
});
