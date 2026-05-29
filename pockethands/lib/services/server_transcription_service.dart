// ServerTranscriptionService — the real (non-stub) transcription
// client for the chat composer's mic flow (PRD §3.3, task T8).
//
// This replaces the `SystemTranscriptionService` stub (which always
// returned `''`) with a thin client that POSTs the recorded clip to
// the server-side Whisper endpoint the overlay exposes:
//
//   POST /api/v1/transcription   (multipart)
//     - audio          : the recorded clip bytes
//     - conversation_id : (optional) for history-based context
//     - cursor_context  : (optional) composer text near the cursor,
//                         biases Whisper toward code symbols (§3.4)
//   → 200 { "text": "...", "detectedLanguage": "...", "durationMs": N }
//
// It follows the established thin-client pattern in this repo
// (`McpCatalogService` / `FileUploadService`): take a `Dio` at
// construction (the caller wires `authenticatedDioProvider` so the
// JWT is attached by `AuthInterceptor`), inspect the status code
// ourselves (`validateStatus: (_) => true`), and translate failures
// into a [MicButtonException] so the [MicButtonController] surfaces a
// non-blocking SnackBar and NEVER discards the user's typed text
// (tracker acceptance: "On permission-denied / empty / network
// failure, the user's typed text is NEVER discarded").
//
// Scope note (T8 vs T6/T7): the *recording* half (the `record` /
// `permission_handler` native plugins) needs a build host with the
// iOS / Android SDKs and is wired in a follow-up host step — see
// `docs/test-reports/2026-05-30-voice-input-real-phone-joseph-e2e-script.md`.
// Until that lands, `SystemMicButtonService.stop()` returns empty
// bytes, so this client short-circuits an empty clip to `''` (no
// pointless network round-trip).

import 'package:dio/dio.dart';

import '../core/api/api_client.dart';
import 'mic_button_service.dart';

/// Real server-backed [TranscriptionService]. Construct with the
/// authenticated [Dio] and the active account's [baseUrl] (same
/// source the chat screen uses for every other server call:
/// `serverConfigProvider.baseUrl`).
class ServerTranscriptionService implements TranscriptionService {
  ServerTranscriptionService({
    required Dio dio,
    required String baseUrl,
    String? conversationId,
    String? cursorContext,
  })  : _dio = dio,
        _baseUrl = baseUrl,
        _conversationId = conversationId,
        _cursorContext = cursorContext;

  final Dio _dio;
  final String _baseUrl;

  /// Optional conversation id — lets the server pull recent-turn
  /// context for accuracy (§1.1). Threaded by the mic flow in a
  /// later step (T9); null is a valid "no extra context" value.
  final String? _conversationId;

  /// Optional composer text near the cursor (§3.4) — biases the
  /// Whisper decoder toward the symbols the user is already typing.
  final String? _cursorContext;

  static const Duration _sendTimeout = Duration(seconds: 30);
  static const Duration _receiveTimeout = Duration(seconds: 30);

  @override
  Future<String> transcribe(RecordedClip clip) async {
    // Empty clip (the recording stub, or a cancelled press) → there
    // is nothing to transcribe. Return '' so the controller shows
    // its "couldn't catch that" path without a wasted POST.
    if (clip.bytes.isEmpty) return '';

    final normalized = ApiClient.normalizeBaseUrl(_baseUrl);
    if (normalized == null) {
      throw MicButtonException('Server URL is not configured.');
    }

    final form = FormData.fromMap(<String, Object>{
      'audio': MultipartFile.fromBytes(
        clip.bytes,
        filename: _filenameFor(clip.mimeType),
        contentType: _mediaTypeFor(clip.mimeType),
      ),
      if (_conversationId != null && _conversationId.isNotEmpty)
        'conversation_id': _conversationId,
      if (_cursorContext != null && _cursorContext.isNotEmpty)
        'cursor_context': _cursorContext,
    });

    try {
      final response = await _dio.post<dynamic>(
        '$normalized/api/v1/transcription',
        data: form,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _receiveTimeout,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        throw MicButtonException('Sign in again to use voice');
      }
      if (code < 200 || code >= 300) {
        throw MicButtonException(
          _extractServerMessage(response.data) ??
              'Transcription failed ($code)',
        );
      }
      final body = response.data;
      if (body is! Map) return '';
      final text = body['text'];
      return text is String ? text.trim() : '';
    } on DioException catch (e) {
      throw MicButtonException(_humanize(e));
    }
  }

  /// Give the multipart part a sensible filename + extension so a
  /// server that sniffs by name still routes correctly. The actual
  /// content type is set explicitly via [_mediaTypeFor].
  static String _filenameFor(String mimeType) {
    final m = mimeType.toLowerCase();
    if (m.contains('opus') || m.contains('ogg')) return 'clip.ogg';
    if (m.contains('wav')) return 'clip.wav';
    if (m.contains('mp3') || m.contains('mpeg')) return 'clip.mp3';
    if (m.contains('webm')) return 'clip.webm';
    // aac / mp4 / m4a and anything unknown → the iOS-default container.
    return 'clip.m4a';
  }

  /// Parse the clip's MIME into a [DioMediaType]; fall back to
  /// `audio/aac` (the recorder stub's default) if the string is
  /// malformed so we never throw before the request even fires.
  static DioMediaType _mediaTypeFor(String mimeType) {
    try {
      return DioMediaType.parse(mimeType);
    } catch (_) {
      return DioMediaType('audio', 'aac');
    }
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
        return 'Transcription timed out. Check your connection and try again.';
      case DioExceptionType.badCertificate:
        return 'TLS certificate rejected.';
      case DioExceptionType.connectionError:
        return 'Could not reach the server. Is your connection up?';
      case DioExceptionType.cancel:
        return 'Transcription cancelled.';
      case DioExceptionType.badResponse:
        return 'Server returned an unexpected response.';
      case DioExceptionType.unknown:
        return e.message ?? 'Unknown network error.';
    }
  }
}
