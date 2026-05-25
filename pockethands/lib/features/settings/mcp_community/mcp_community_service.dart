// API client for the community MCP catalog endpoints. Mirrors the
// pattern of `mcp_catalog_service.dart` — sealed result types per
// endpoint so call sites can `switch` exhaustively. Subsequent
// iterations flesh out the seven endpoints listed in §2.3 of the
// PRD. For now this file establishes the shape and the Riverpod
// provider so other code can import it without churn.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import 'models/community_submission.dart';

// ─── Sealed result types ─────────────────────────────────────────────

sealed class ListSubmissionsResult {
  const ListSubmissionsResult();
}

class ListSubmissionsOk extends ListSubmissionsResult {
  const ListSubmissionsOk(this.submissions);
  final List<CommunitySubmission> submissions;
}

class ListSubmissionsUnauthorized extends ListSubmissionsResult {
  const ListSubmissionsUnauthorized();
}

class ListSubmissionsForbidden extends ListSubmissionsResult {
  const ListSubmissionsForbidden();
}

class ListSubmissionsError extends ListSubmissionsResult {
  const ListSubmissionsError(this.message);
  final String message;
}

sealed class GetSubmissionResult {
  const GetSubmissionResult();
}

class GetSubmissionOk extends GetSubmissionResult {
  const GetSubmissionOk(this.submission);
  final CommunitySubmission submission;
}

class GetSubmissionUnauthorized extends GetSubmissionResult {
  const GetSubmissionUnauthorized();
}

class GetSubmissionNotFound extends GetSubmissionResult {
  const GetSubmissionNotFound();
}

class GetSubmissionError extends GetSubmissionResult {
  const GetSubmissionError(this.message);
  final String message;
}

sealed class CreateSubmissionResult {
  const CreateSubmissionResult();
}

class CreateSubmissionOk extends CreateSubmissionResult {
  const CreateSubmissionOk(this.submission);
  final CommunitySubmission submission;
}

class CreateSubmissionUnauthorized extends CreateSubmissionResult {
  const CreateSubmissionUnauthorized();
}

class CreateSubmissionForbidden extends CreateSubmissionResult {
  const CreateSubmissionForbidden();
}

class CreateSubmissionValidationFailed extends CreateSubmissionResult {
  const CreateSubmissionValidationFailed(this.errors);
  final List<String> errors;
}

class CreateSubmissionNameConflict extends CreateSubmissionResult {
  const CreateSubmissionNameConflict(this.name);
  final String name;
}

class CreateSubmissionRateLimited extends CreateSubmissionResult {
  const CreateSubmissionRateLimited();
}

class CreateSubmissionError extends CreateSubmissionResult {
  const CreateSubmissionError(this.message);
  final String message;
}

sealed class SimpleActionResult {
  const SimpleActionResult();
}

class SimpleActionOk extends SimpleActionResult {
  const SimpleActionOk({this.reconcilerStarted = false});
  final bool reconcilerStarted;
}

class SimpleActionUnauthorized extends SimpleActionResult {
  const SimpleActionUnauthorized();
}

class SimpleActionForbidden extends SimpleActionResult {
  const SimpleActionForbidden();
}

class SimpleActionNotFound extends SimpleActionResult {
  const SimpleActionNotFound();
}

class SimpleActionConflict extends SimpleActionResult {
  const SimpleActionConflict(this.message);
  final String message;
}

class SimpleActionError extends SimpleActionResult {
  const SimpleActionError(this.message);
  final String message;
}

// ─── Service ─────────────────────────────────────────────────────────

class McpCommunityService {
  McpCommunityService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  static const Duration _sendTimeout = Duration(seconds: 5);
  static const Duration _receiveTimeout = Duration(seconds: 30);

  Options _opts() => Options(
        validateStatus: (_) => true,
        sendTimeout: _sendTimeout,
        receiveTimeout: _receiveTimeout,
      );

  String? _normalize(String baseUrl) => ApiClient.normalizeBaseUrl(baseUrl);

  Future<ListSubmissionsResult> listMine({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = _normalize(baseUrl);
    if (normalized == null) {
      return const ListSubmissionsError('Server URL is not configured.');
    }
    final url = '$normalized/api/users/me/mcp-community/submissions';
    try {
      final response = await _dio.get<dynamic>(
        url,
        cancelToken: cancelToken,
        options: _opts(),
      );
      return _parseList(response);
    } on DioException catch (e) {
      return ListSubmissionsError(_humanize(e));
    } catch (e) {
      return ListSubmissionsError(e.toString());
    }
  }

  Future<GetSubmissionResult> getMine({
    required String baseUrl,
    required String id,
    CancelToken? cancelToken,
  }) async {
    final normalized = _normalize(baseUrl);
    if (normalized == null) {
      return const GetSubmissionError('Server URL is not configured.');
    }
    final url =
        '$normalized/api/users/me/mcp-community/submissions/$id';
    try {
      final response = await _dio.get<dynamic>(
        url,
        cancelToken: cancelToken,
        options: _opts(),
      );
      return _parseSingle(response);
    } on DioException catch (e) {
      return GetSubmissionError(_humanize(e));
    } catch (e) {
      return GetSubmissionError(e.toString());
    }
  }

  Future<CreateSubmissionResult> create({
    required String baseUrl,
    required String yamlBody,
    CancelToken? cancelToken,
  }) async {
    final normalized = _normalize(baseUrl);
    if (normalized == null) {
      return const CreateSubmissionError('Server URL is not configured.');
    }
    final url = '$normalized/api/users/me/mcp-community/submissions';
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: <String, dynamic>{'yaml_body': yamlBody},
        cancelToken: cancelToken,
        options: _opts(),
      );
      final code = response.statusCode ?? 0;
      if (code == 401) return const CreateSubmissionUnauthorized();
      if (code == 403) return const CreateSubmissionForbidden();
      if (code == 409) {
        return CreateSubmissionNameConflict(
          _extractName(response.data) ?? '',
        );
      }
      if (code == 422) {
        return CreateSubmissionValidationFailed(
          _extractErrors(response.data),
        );
      }
      if (code == 429) return const CreateSubmissionRateLimited();
      if (code < 200 || code >= 300) {
        return CreateSubmissionError(
          _extractMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      final body = response.data;
      if (body is! Map) {
        return const CreateSubmissionError('Bad response shape.');
      }
      return CreateSubmissionOk(CommunitySubmission.fromJson(body));
    } on DioException catch (e) {
      return CreateSubmissionError(_humanize(e));
    } catch (e) {
      return CreateSubmissionError(e.toString());
    }
  }

  Future<SimpleActionResult> withdraw({
    required String baseUrl,
    required String id,
    CancelToken? cancelToken,
  }) async {
    final normalized = _normalize(baseUrl);
    if (normalized == null) {
      return const SimpleActionError('Server URL is not configured.');
    }
    final url =
        '$normalized/api/users/me/mcp-community/submissions/$id';
    try {
      final response = await _dio.delete<dynamic>(
        url,
        cancelToken: cancelToken,
        options: _opts(),
      );
      return _parseSimple(response);
    } on DioException catch (e) {
      return SimpleActionError(_humanize(e));
    } catch (e) {
      return SimpleActionError(e.toString());
    }
  }

  Future<ListSubmissionsResult> listAdmin({
    required String baseUrl,
    String? statusFilter,
    CancelToken? cancelToken,
  }) async {
    final normalized = _normalize(baseUrl);
    if (normalized == null) {
      return const ListSubmissionsError('Server URL is not configured.');
    }
    final url =
        '$normalized/api/v1/admin/mcp-community/submissions';
    try {
      final response = await _dio.get<dynamic>(
        url,
        queryParameters: statusFilter == null
            ? null
            : <String, Object>{'status': statusFilter},
        cancelToken: cancelToken,
        options: _opts(),
      );
      return _parseList(response);
    } on DioException catch (e) {
      return ListSubmissionsError(_humanize(e));
    } catch (e) {
      return ListSubmissionsError(e.toString());
    }
  }

  Future<SimpleActionResult> approve({
    required String baseUrl,
    required String id,
    CancelToken? cancelToken,
  }) async {
    return _adminPost(
      baseUrl: baseUrl,
      id: id,
      action: 'approve',
      body: const <String, dynamic>{},
      cancelToken: cancelToken,
    );
  }

  Future<SimpleActionResult> reject({
    required String baseUrl,
    required String id,
    required String reason,
    CancelToken? cancelToken,
  }) async {
    return _adminPost(
      baseUrl: baseUrl,
      id: id,
      action: 'reject',
      body: <String, dynamic>{'reason': reason},
      cancelToken: cancelToken,
    );
  }

  Future<SimpleActionResult> _adminPost({
    required String baseUrl,
    required String id,
    required String action,
    required Map<String, dynamic> body,
    CancelToken? cancelToken,
  }) async {
    final normalized = _normalize(baseUrl);
    if (normalized == null) {
      return const SimpleActionError('Server URL is not configured.');
    }
    final url =
        '$normalized/api/v1/admin/mcp-community/submissions/$id/$action';
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: body,
        cancelToken: cancelToken,
        options: _opts(),
      );
      return _parseSimple(response);
    } on DioException catch (e) {
      return SimpleActionError(_humanize(e));
    } catch (e) {
      return SimpleActionError(e.toString());
    }
  }

  // ─── Parse helpers ────────────────────────────────────────────────

  static ListSubmissionsResult _parseList(Response<dynamic> response) {
    final code = response.statusCode ?? 0;
    if (code == 401) return const ListSubmissionsUnauthorized();
    if (code == 403) return const ListSubmissionsForbidden();
    if (code < 200 || code >= 300) {
      return ListSubmissionsError(
        _extractMessage(response.data) ??
            'Server replied with HTTP $code.',
      );
    }
    final body = response.data;
    final raw = body is Map ? body['submissions'] : body;
    if (raw is! List) {
      return const ListSubmissionsError('Bad response shape from server.');
    }
    final parsed = <CommunitySubmission>[];
    for (final entry in raw) {
      if (entry is Map) {
        parsed.add(CommunitySubmission.fromJson(entry));
      }
    }
    return ListSubmissionsOk(List<CommunitySubmission>.unmodifiable(parsed));
  }

  static GetSubmissionResult _parseSingle(Response<dynamic> response) {
    final code = response.statusCode ?? 0;
    if (code == 401 || code == 403) {
      return const GetSubmissionUnauthorized();
    }
    if (code == 404) return const GetSubmissionNotFound();
    if (code < 200 || code >= 300) {
      return GetSubmissionError(
        _extractMessage(response.data) ??
            'Server replied with HTTP $code.',
      );
    }
    final body = response.data;
    if (body is! Map) {
      return const GetSubmissionError('Bad response shape from server.');
    }
    return GetSubmissionOk(CommunitySubmission.fromJson(body));
  }

  static SimpleActionResult _parseSimple(Response<dynamic> response) {
    final code = response.statusCode ?? 0;
    if (code == 401) return const SimpleActionUnauthorized();
    if (code == 403) return const SimpleActionForbidden();
    if (code == 404) return const SimpleActionNotFound();
    if (code == 409) {
      return SimpleActionConflict(
        _extractMessage(response.data) ?? 'Conflict.',
      );
    }
    if (code < 200 || code >= 300) {
      return SimpleActionError(
        _extractMessage(response.data) ??
            'Server replied with HTTP $code.',
      );
    }
    final body = response.data;
    final reconcilerStarted =
        body is Map && body['reconciler_started'] == true;
    return SimpleActionOk(reconcilerStarted: reconcilerStarted);
  }

  static String? _extractMessage(Object? body) {
    if (body is Map) {
      for (final key in const ['detail', 'message', 'error']) {
        final v = body[key];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
    }
    if (body is String && body.trim().isNotEmpty) return body.trim();
    return null;
  }

  static String? _extractName(Object? body) {
    if (body is Map) {
      final v = body['name'];
      if (v is String && v.isNotEmpty) return v;
    }
    return null;
  }

  static List<String> _extractErrors(Object? body) {
    if (body is Map) {
      final v = body['errors'];
      if (v is List) {
        return List<String>.unmodifiable(
          v.whereType<String>().toList(growable: false),
        );
      }
      final m = _extractMessage(body);
      if (m != null) return <String>[m];
    }
    return const <String>[];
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

/// Riverpod-injectable singleton, built on top of [authenticatedDioProvider]
/// so requests carry the active account's JWT.
final mcpCommunityServiceProvider = Provider<McpCommunityService>((ref) {
  return McpCommunityService(dio: ref.watch(authenticatedDioProvider));
});
