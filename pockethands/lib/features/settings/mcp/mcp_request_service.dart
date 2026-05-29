// Thin client for the "Request a global MCP" form (PRD §6.1–§6.2, tracker T14).
//
// The form (`mcp_request_form_screen.dart`) lets a user ask the admin to add a
// tool that isn't in the catalog — reached either from the §4.2 non-portable
// block dialog ("Request this MCP", pre-filled from the rejected entry) or from
// the "Don't see what you need?" button on the Recommended MCPs screen.
//
// Submitting POSTs to the T11 endpoint:
//
//   POST /api/users/me/mcp_requests
//   body: { mcp_name, source_info, transport_hint?, reason?, raw_entry_json? }
//
// `mcp_name` + `source_info` are the only required fields (matching the
// `CreateMcpRequest` pydantic shape); `transport_hint` is the optional
// remote/stdio/unknown radio; `raw_entry_json` carries the blocked entry when
// the form was opened from the block dialog. The endpoint inserts a `new` row
// scoped to the caller and is rate-limited to ≤10/day/user (429 on overflow).
//
// Per-user isolation: the call rides the active account's JWT via
// `authenticatedDioProvider`, so a request row is only ever created under the
// caller's own `user_safe_id` (AGENTS.md rule #3 / PRD §8).

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

/// Outcome of [McpRequestService.submitRequest].
sealed class SubmitMcpRequestResult {
  const SubmitMcpRequestResult();
}

/// The request row was created (HTTP 201).
class SubmitMcpRequestOk extends SubmitMcpRequestResult {
  const SubmitMcpRequestOk();
}

/// The per-user daily rate limit tripped (HTTP 429, PRD §6.2 "≤10/day/user").
class SubmitMcpRequestRateLimited extends SubmitMcpRequestResult {
  const SubmitMcpRequestRateLimited(this.message);
  final String message;
}

/// 401/403 — the session is no longer valid.
class SubmitMcpRequestUnauthorized extends SubmitMcpRequestResult {
  const SubmitMcpRequestUnauthorized();
}

/// Any other failure (network, validation 422, unexpected status) carrying a
/// human-readable message.
class SubmitMcpRequestError extends SubmitMcpRequestResult {
  const SubmitMcpRequestError(this.message);
  final String message;
}

class McpRequestService {
  McpRequestService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  static const Duration _sendTimeout = Duration(seconds: 5);
  static const Duration _receiveTimeout = Duration(seconds: 15);

  /// `POST /api/users/me/mcp_requests` — submit one request row (T11).
  ///
  /// [mcpName] and [sourceInfo] are required (the server rejects empty values
  /// as 422); [transportHint] must be one of `remote` / `stdio` / `unknown`
  /// when present; [reason] and [rawEntryJson] are optional. Only non-null
  /// optional fields are sent so the body matches `CreateMcpRequest`'s
  /// `extra='forbid'` shape exactly.
  Future<SubmitMcpRequestResult> submitRequest({
    required String baseUrl,
    required String mcpName,
    required String sourceInfo,
    String? transportHint,
    String? reason,
    String? rawEntryJson,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SubmitMcpRequestError('Server URL is not configured.');
    }
    final url = '$normalized/api/users/me/mcp_requests';
    final body = <String, Object?>{
      'mcp_name': mcpName,
      'source_info': sourceInfo,
      'transport_hint': ?transportHint,
      if (reason != null && reason.isNotEmpty) 'reason': reason,
      if (rawEntryJson != null && rawEntryJson.isNotEmpty)
        'raw_entry_json': rawEntryJson,
    };
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: body,
        cancelToken: cancelToken,
        options: Options(
          contentType: 'application/json',
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _receiveTimeout,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const SubmitMcpRequestUnauthorized();
      }
      if (code == 429) {
        return SubmitMcpRequestRateLimited(
          _extractServerMessage(response.data) ??
              "You've hit the daily request limit. Try again tomorrow.",
        );
      }
      if (code < 200 || code >= 300) {
        return SubmitMcpRequestError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const SubmitMcpRequestOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const SubmitMcpRequestError('Request cancelled.');
      }
      return SubmitMcpRequestError(_humanize(e));
    } catch (e) {
      return SubmitMcpRequestError(e.toString());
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

/// Riverpod-injectable singleton, built on the authenticated Dio so requests
/// carry the active account's JWT (PRD §3.6). Tests override this provider with
/// a fake to exercise the submit action without a live server.
final mcpRequestServiceProvider = Provider<McpRequestService>((ref) {
  return McpRequestService(dio: ref.watch(authenticatedDioProvider));
});
