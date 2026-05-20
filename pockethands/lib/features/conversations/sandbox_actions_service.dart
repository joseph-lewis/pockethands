// Thin client for the sandbox pause/resume actions used by the
// chat-screen overflow menu (tracker line: "Pause/Resume sandbox
// actions in overflow menu"). PRD §4.5 + §7.4.
//
// PRD §4.5 documents four sandbox endpoints:
//
//   GET    /api/v1/sandboxes/search             — list running sandboxes
//   POST   /api/v1/sandboxes/{id}/pause         — pause without deleting
//   POST   /api/v1/sandboxes/{id}/resume        — resume a paused sandbox
//   DELETE /api/v1/sandboxes/{id}               — tear down
//
// This service exposes the pause + resume pair only — the overflow
// menu in PRD §7.4 lists "Pause sandbox / Resume sandbox / Export
// trajectory / Delete". Export + Delete are explicit scope cuts for
// this tracker line; they belong to future iterations alongside the
// "Rename" / sandbox-cleanup work.
//
// The chat screen knows the *conversation* id (the path parameter for
// the chat route), not the *sandbox* id. PRD §4.2 gives us a clean
// way to bridge: `GET /api/v1/app-conversations?ids=<uuid>` returns
// the conversation row(s), which include `sandbox_id`. The lookup is
// a per-action one-shot; we don't cache it on the ChatScreen because
// the user can pause → resume → pause across long idle gaps and the
// sandbox id is allowed to change if the server tore one down (PRD
// §9 "Sandbox was restarted" gotcha).
//
// All public functions return typed result wrappers so the widget
// layer can switch on `Ok` / `Unauthorized` / `NotFound` / `Error`
// without inspecting `DioException`, matching the sibling services
// in this codebase (send_message_service, profiles_service,
// pending_messages_service).
//
// Deliberate scope cuts (NOT in this task — they belong to later
// tracker lines):
//   - Delete sandbox / DELETE /sandboxes/{id}: future PRD §9
//     "Cleanup" Settings action.
//   - GET /sandboxes/search list view: not on the tracker today
//     (active runs are listed via /app-conversations/search status
//     filter — PRD §7.5).
//   - Auto-pause on idle (PRD §4.5 "pause when a chat is idle for
//     15+ minutes"): not on the tracker — explicit user action only.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../projects/app_conversation.dart';

/// Outcome of [SandboxActionsService.lookupSandboxId]. Pulled out
/// into a value type so callers can distinguish:
///   - the conversation exists but has no sandbox id yet (sandbox
///     still booting per PRD §4.2 — surfaced as a typed error so
///     the UI can prompt "wait for the sandbox to finish booting"),
///   - the conversation itself wasn't found (404),
///   - the session is unauthorized (401/403),
///   - a transport-level failure (network, 5xx).
sealed class LookupSandboxIdResult {
  const LookupSandboxIdResult();
}

class LookupSandboxIdOk extends LookupSandboxIdResult {
  const LookupSandboxIdOk(this.sandboxId);
  final String sandboxId;
}

class LookupSandboxIdUnauthorized extends LookupSandboxIdResult {
  const LookupSandboxIdUnauthorized();
}

/// Conversation row wasn't returned (server gave us a 404 OR the
/// batch response simply didn't contain the requested id).
class LookupSandboxIdNotFound extends LookupSandboxIdResult {
  const LookupSandboxIdNotFound(this.message);
  final String message;
}

/// Conversation found but its `sandbox_id` field is missing/null
/// — typical when the sandbox is still booting (PRD §4.2 "sandbox
/// boot is async"). Distinct from [LookupSandboxIdNotFound] so the
/// UI can surface a friendlier "Sandbox isn't ready yet" message.
class LookupSandboxIdMissing extends LookupSandboxIdResult {
  const LookupSandboxIdMissing(this.message);
  final String message;
}

class LookupSandboxIdError extends LookupSandboxIdResult {
  const LookupSandboxIdError(this.message);
  final String message;
}

/// Outcome of [SandboxActionsService.pause] / [resume]. Pause and
/// resume share the same shape — they're symmetric server-side and
/// the UI surfaces the same set of success/failure cases for both.
sealed class SandboxActionResult {
  const SandboxActionResult();
}

class SandboxActionOk extends SandboxActionResult {
  const SandboxActionOk();
}

class SandboxActionUnauthorized extends SandboxActionResult {
  const SandboxActionUnauthorized();
}

/// 404 — the sandbox id we resolved a moment ago is no longer
/// known to the server (it was torn down between the lookup and
/// the action). Surfaced separately so the UI can suggest
/// "starting a new chat" per the PRD §9 gotcha.
class SandboxActionNotFound extends SandboxActionResult {
  const SandboxActionNotFound(this.message);
  final String message;
}

/// 409 — server rejected the transition (e.g. trying to pause a
/// sandbox that is already paused, or resume one that is already
/// running). Distinct from a hard error so the UI can soften the
/// SnackBar wording.
class SandboxActionConflict extends SandboxActionResult {
  const SandboxActionConflict(this.message);
  final String message;
}

class SandboxActionError extends SandboxActionResult {
  const SandboxActionError(this.message);
  final String message;
}

class SandboxActionsService {
  SandboxActionsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Resolve a conversation id to its server-assigned sandbox id by
  /// hitting `GET /api/v1/app-conversations?ids=<id>` (PRD §4.2).
  ///
  /// Returns:
  ///   - [LookupSandboxIdOk] with the resolved sandbox id,
  ///   - [LookupSandboxIdMissing] when the conversation exists but
  ///     hasn't been bound to a sandbox yet (booting),
  ///   - [LookupSandboxIdNotFound] when the server's batch response
  ///     omits our id (or returns 404),
  ///   - [LookupSandboxIdUnauthorized] / [LookupSandboxIdError]
  ///     for the auth / transport failure cases.
  Future<LookupSandboxIdResult> lookupSandboxId({
    required String baseUrl,
    required String conversationId,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const LookupSandboxIdError('Server URL is not configured.');
    }
    final id = conversationId.trim();
    if (id.isEmpty) {
      return const LookupSandboxIdError('Conversation id is empty.');
    }
    final url = '$normalized/api/v1/app-conversations';
    try {
      final response = await _dio.get<dynamic>(
        url,
        // PRD §4.2 documents the filter as `ids=[uuid,...]`. The
        // most-deployed OpenHands builds accept a comma-joined
        // value via `ids=<a>,<b>`; passing the single id as a
        // bare string is the simplest shape that works against
        // both `?ids=<id>` and `?ids[]=<id>` server styles.
        queryParameters: <String, dynamic>{'ids': id},
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const LookupSandboxIdUnauthorized();
      }
      if (code == 404) {
        return LookupSandboxIdNotFound(
          _extractServerMessage(response.data) ??
              'Conversation not found.',
        );
      }
      if (code < 200 || code >= 300) {
        return LookupSandboxIdError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      // Server returns either a list or an `{items:[...]}` envelope
      // (PRD §4.2). Reuse the existing decoder so any future schema
      // additions to AppConversation come along for free.
      final rows = AppConversation.listFromJson(response.data);
      // Find the row matching our id. We tolerate a server that
      // returns extra rows (defensive) and one that returns the
      // requested row anywhere in the list.
      AppConversation? match;
      for (final row in rows) {
        if (row.id == id) {
          match = row;
          break;
        }
      }
      // Fallback: if the server returned exactly one row and the
      // id field didn't round-trip (some early OpenHands builds
      // returned the row without an `id` key when filtered by id),
      // accept it as the match.
      if (match == null && rows.length == 1) {
        match = rows.single;
      }
      if (match == null) {
        return LookupSandboxIdNotFound(
          'Conversation not found.',
        );
      }
      final sb = match.sandboxId;
      if (sb == null || sb.isEmpty) {
        return const LookupSandboxIdMissing(
          'Sandbox is still booting. Try again in a moment.',
        );
      }
      return LookupSandboxIdOk(sb);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const LookupSandboxIdError('Request cancelled.');
      }
      return LookupSandboxIdError(_humanize(e));
    } catch (e) {
      return LookupSandboxIdError(e.toString());
    }
  }

  /// Hits `POST /api/v1/sandboxes/{id}/pause` (PRD §4.5).
  Future<SandboxActionResult> pause({
    required String baseUrl,
    required String sandboxId,
    CancelToken? cancelToken,
  }) {
    return _action(
      baseUrl: baseUrl,
      sandboxId: sandboxId,
      verb: 'pause',
      cancelToken: cancelToken,
    );
  }

  /// Hits `POST /api/v1/sandboxes/{id}/resume` (PRD §4.5).
  Future<SandboxActionResult> resume({
    required String baseUrl,
    required String sandboxId,
    CancelToken? cancelToken,
  }) {
    return _action(
      baseUrl: baseUrl,
      sandboxId: sandboxId,
      verb: 'resume',
      cancelToken: cancelToken,
    );
  }

  /// Shared implementation for pause / resume. The verb is appended
  /// directly to the path; the server's request body is empty.
  Future<SandboxActionResult> _action({
    required String baseUrl,
    required String sandboxId,
    required String verb,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SandboxActionError('Server URL is not configured.');
    }
    final id = sandboxId.trim();
    if (id.isEmpty) {
      return const SandboxActionError('Sandbox id is empty.');
    }
    final url = '$normalized/api/v1/sandboxes/$id/$verb';
    try {
      final response = await _dio.post<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          contentType: 'application/json',
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          // Pause/resume can briefly block while Docker pauses
          // the container — give it a generous receive timeout
          // but not so long that a stuck server hangs the UI.
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const SandboxActionUnauthorized();
      }
      if (code == 404) {
        return SandboxActionNotFound(
          _extractServerMessage(response.data) ??
              'Sandbox not found.',
        );
      }
      if (code == 409) {
        return SandboxActionConflict(
          _extractServerMessage(response.data) ??
              (verb == 'pause'
                  ? 'Sandbox is already paused.'
                  : 'Sandbox is already running.'),
        );
      }
      if (code < 200 || code >= 300) {
        return SandboxActionError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const SandboxActionOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const SandboxActionError('Request cancelled.');
      }
      return SandboxActionError(_humanize(e));
    } catch (e) {
      return SandboxActionError(e.toString());
    }
  }

  /// Best-effort extraction of a human-readable error message from
  /// an OpenHands error body — same shape probing the other
  /// services use.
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
final sandboxActionsServiceProvider =
    Provider<SandboxActionsService>((ref) {
  return SandboxActionsService(dio: ref.watch(authenticatedDioProvider));
});
