// Thin client for uploading a picked file into a conversation's
// sandbox workspace (PRD §2 "File attachments — Sandbox file-upload
// endpoint via agent_server" + tracker M7 line "+ button → file
// picker → file uploaded to sandbox + path inserted as chip").
//
// What this service does:
//   - Wraps the bytes of a [PickedFile] in a `multipart/form-data`
//     POST against
//     `/api/v1/app-conversations/{id}/files/upload`. The server
//     drops the bytes into the conversation's sandbox workspace
//     (e.g. `/workspace/project/<repo>/<filename>` per PRD §2) and
//     returns the path the agent will see.
//   - Returns a typed [FileUploadResult] mirroring the pattern used
//     by [SendMessageService] and [PendingMessagesService] so the
//     composer's switch-on-outcome code stays consistent.
//
// On the endpoint choice:
//   - PRD §2 lists the upload endpoint generically ("Sandbox
//     file-upload endpoint via agent_server"). PRD §5 documents an
//     OPTIONAL helper `POST /api/v1/conversations/{id}/files/upload-and-reference`
//     that returns a referenceable path. Since the OpenHands server
//     we're targeting is stock OSS + a small auth patch (per
//     PRD §5.3, §3.6) and the helper is explicitly out of v1, we
//     use the agent-server's plain multipart upload via the v1
//     prefix at `/api/v1/app-conversations/{id}/files/upload`. The
//     server returns either a `path` / `file_path` string OR a list
//     under `uploaded_files`; we decode both shapes so a small
//     server-side schema drift doesn't break the chip UI.
//   - If the server doesn't expose this endpoint at the v1 prefix
//     yet (e.g. some installs route to the agent_server's
//     unprefixed `/api/conversations/{id}/upload-files`), the
//     composer surfaces a clean 404 error and the user can adjust
//     the server. We don't fall through silently — silently
//     "succeeding" with no upload would put a chip in the message
//     for a path that doesn't exist on disk.
//
// Deliberate scope cuts (NOT in this task per the tracker line):
//   - Progress reporting for large uploads. PRD §3.4 caps request
//     bodies at 50MB; on a phone over Tailscale that's a few
//     seconds. A progress bar is an M8 polish item, not required by
//     this tracker line.
//   - Resumable uploads. Same rationale.
//   - Image data-URL inline path. That's the sibling tracker line
//     ("+ button → image picker → image inline in chat"); the two
//     features share the + bottom sheet but use disjoint code
//     paths intentionally.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../services/file_attachment_service.dart';

/// Outcome of [FileUploadService.upload]. Mirrors the typed-result
/// pattern used by the other services in this codebase.
sealed class FileUploadResult {
  const FileUploadResult();
}

/// Successful upload — [sandboxPath] is the in-sandbox path the
/// agent will see (e.g. `/workspace/project/myrepo/notes.txt`).
/// The composer inserts this verbatim into the message body as a
/// chip the user can review and remove before sending.
class FileUploadOk extends FileUploadResult {
  const FileUploadOk({required this.sandboxPath, required this.name});
  final String sandboxPath;
  final String name;
}

/// 401 / 403 — the auth interceptor will also fire; the composer
/// shows a "Sign in again" hint and the user is bounced back to
/// onboarding by the existing redirect.
class FileUploadUnauthorized extends FileUploadResult {
  const FileUploadUnauthorized();
}

/// 413 — request body exceeded the server's `client_max_body_size`
/// (PRD §3.4 — defaults to 50MB on our nginx). Surfaced as a
/// distinct result so the composer can suggest a smaller file or
/// splitting the upload.
class FileUploadTooLarge extends FileUploadResult {
  const FileUploadTooLarge(this.message);
  final String message;
}

/// 404 — endpoint not exposed (older server build, or the upload
/// path lives under a different prefix). Surfaced cleanly so the
/// user isn't told a fake success.
class FileUploadNotSupported extends FileUploadResult {
  const FileUploadNotSupported(this.message);
  final String message;
}

class FileUploadError extends FileUploadResult {
  const FileUploadError(this.message);
  final String message;
}

class FileUploadService {
  FileUploadService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// POST [file]'s bytes to the conversation's sandbox upload
  /// endpoint. Returns once the server confirms persistence.
  ///
  /// [baseUrl] is the OpenHands server URL (no trailing slash — see
  /// [ApiClient.normalizeBaseUrl]).
  /// [conversationId] is the conversation UUID (path segment).
  Future<FileUploadResult> upload({
    required String baseUrl,
    required String conversationId,
    required PickedFile file,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const FileUploadError('Server URL is not configured.');
    }
    final id = conversationId.trim();
    if (id.isEmpty) {
      return const FileUploadError('Conversation id is empty.');
    }
    if (file.bytes.isEmpty) {
      return const FileUploadError('Picked file is empty.');
    }
    final url = '$normalized/api/v1/app-conversations/$id/files/upload';
    try {
      // Use `MultipartFile.fromBytes` so we work on every platform
      // (Android `content://` URIs don't survive a `File(...)`
      // round-trip; web has no filesystem at all).
      final form = FormData.fromMap(<String, Object>{
        'file': MultipartFile.fromBytes(
          file.bytes,
          filename: file.name,
        ),
      });
      final response = await _dio.post<dynamic>(
        url,
        data: form,
        cancelToken: cancelToken,
        options: Options(
          // Inspect status ourselves so 401 / 404 / 413 map cleanly.
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 60),
          receiveTimeout: const Duration(seconds: 60),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const FileUploadUnauthorized();
      }
      if (code == 404) {
        return FileUploadNotSupported(
          _extractServerMessage(response.data) ??
              'This server does not expose the file-upload endpoint. '
                  'Ask the server owner to update OpenHands.',
        );
      }
      if (code == 413) {
        return FileUploadTooLarge(
          _extractServerMessage(response.data) ??
              'File is too large for the server to accept.',
        );
      }
      if (code < 200 || code >= 300) {
        return FileUploadError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      // Success: the server's response shape varies. Probe in
      // priority order so a small schema drift doesn't break us:
      //   { "path": "/workspace/project/repo/notes.txt" }
      //   { "file_path": "..." }
      //   { "uploaded_files": [ { "path": "..." }, ... ] }   (list)
      //   { "uploaded_files": [ "/path/..." ] }              (string-list)
      final path = _extractSandboxPath(response.data) ?? '/${file.name}';
      return FileUploadOk(sandboxPath: path, name: file.name);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const FileUploadError('Upload cancelled.');
      }
      return FileUploadError(_humanize(e));
    } catch (e) {
      return FileUploadError(e.toString());
    }
  }

  /// Try to pluck a single sandbox path out of any of the response
  /// shapes documented above. Returns null when no shape matched —
  /// the caller falls back to `/<filename>` so the chip still shows
  /// SOMETHING.
  static String? _extractSandboxPath(Object? body) {
    if (body is! Map) return null;
    for (final key in const ['path', 'file_path', 'filepath']) {
      final v = body[key];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    final uploaded = body['uploaded_files'];
    if (uploaded is List && uploaded.isNotEmpty) {
      final first = uploaded.first;
      if (first is String && first.trim().isNotEmpty) return first.trim();
      if (first is Map) {
        for (final key in const ['path', 'file_path', 'filepath', 'name']) {
          final v = first[key];
          if (v is String && v.trim().isNotEmpty) return v.trim();
        }
      }
    }
    return null;
  }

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
        return 'Upload cancelled.';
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
final fileUploadServiceProvider = Provider<FileUploadService>((ref) {
  return FileUploadService(dio: ref.watch(authenticatedDioProvider));
});
