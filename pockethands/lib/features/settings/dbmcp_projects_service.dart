// Thin client for the Part-2 "DBMCP — Your databases" sub-screen —
// T-AP2-FL2, PRD §6.4 / §4.4.
//
// DBMCP is the only category-B catalog MCP: its secret IS the SQL
// Server connection string, so a "DB project" is one container per
// user per project. Toggling Master DBMCP ON (the T-AP2-FL1 screen)
// does NOT spin a container — it just unlocks this sub-screen, where
// the user adds individual databases.
//
// The connected-projects LIST lives in the caller's settings JSON
// under `agent_settings.mcp_resources.dbmcp.projects` (PRD §7 — each
// entry is `{name, friendly_name, host, database, auth_type,
// container, port, added_at}`, written by T-AP2-API3). There is no
// dedicated list route, so — exactly like `global_mcps_service.dart`
// reads `mcp_opt_ins` — this service reads the project list straight
// out of `GET /api/v1/settings`.
//
// Add / remove fire the real Part-2 routes (PRD §6.4 / §4.4):
//   POST   /api/users/me/mcp_opt_ins/dbmcp/projects        — add  (API3)
//   DELETE /api/users/me/mcp_opt_ins/dbmcp/projects/{name}  — remove (API4)
//
// The add route test-connects the supplied credentials from a
// transient container BEFORE persisting any secret (PRD §6.4 "server
// connects from container BEFORE saving creds"); a connection failure
// comes back as an HTTP 400 whose `detail` is surfaced verbatim so the
// form can show "bad creds" inline.
//
// Per-user isolation is handled by the auth interceptor (PRD §3.6):
// every call lands against the active account's settings file.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';

// ─── Model ───────────────────────────────────────────────────────────

/// One connected DBMCP database project, as stored under
/// `mcp_resources.dbmcp.projects` (PRD §7 / T-AP2-API3).
@immutable
class DbmcpProject {
  const DbmcpProject({
    required this.safeId,
    required this.friendlyName,
    required this.host,
    required this.database,
    required this.authType,
    required this.port,
  });

  /// Path-safe project id — the `{name}` segment the remove route
  /// (T-AP2-API4) takes. Stored as the entry's `name` field.
  final String safeId;

  /// User-facing label (the §6.4 form's "Friendly name"). Legacy
  /// entries that predate `friendly_name` fall back to [safeId].
  final String friendlyName;

  /// SQL Server host the project connects to (display only).
  final String host;

  /// Database name on that host (display only).
  final String database;

  /// `sql` (SQL auth) or `windows` (NTLM) — PRD §6.4.
  final String authType;

  /// Reconciler-allocated container port; null until the reconciler
  /// has provisioned the container.
  final int? port;
}

// ─── Result types ────────────────────────────────────────────────────

/// Outcome of [DbmcpProjectsService.getProjects].
sealed class GetDbmcpProjectsResult {
  const GetDbmcpProjectsResult();
}

class GetDbmcpProjectsOk extends GetDbmcpProjectsResult {
  const GetDbmcpProjectsOk(this.projects);

  /// Connected projects, in settings-file order.
  final List<DbmcpProject> projects;
}

class GetDbmcpProjectsUnauthorized extends GetDbmcpProjectsResult {
  const GetDbmcpProjectsUnauthorized();
}

class GetDbmcpProjectsError extends GetDbmcpProjectsResult {
  const GetDbmcpProjectsError(this.message);
  final String message;
}

/// Outcome of [DbmcpProjectsService.addProject] /
/// [DbmcpProjectsService.removeProject].
sealed class DbmcpProjectMutationResult {
  const DbmcpProjectMutationResult();
}

class DbmcpProjectMutationOk extends DbmcpProjectMutationResult {
  const DbmcpProjectMutationOk();
}

class DbmcpProjectMutationUnauthorized extends DbmcpProjectMutationResult {
  const DbmcpProjectMutationUnauthorized();
}

class DbmcpProjectMutationError extends DbmcpProjectMutationResult {
  const DbmcpProjectMutationError(this.message);

  /// Human-readable reason. For a bad-credentials add this carries the
  /// server's `database connection test failed: …` detail verbatim.
  final String message;
}

// ─── Service ─────────────────────────────────────────────────────────

class DbmcpProjectsService {
  DbmcpProjectsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  static const Duration _sendTimeout = Duration(seconds: 5);
  static const Duration _getReceiveTimeout = Duration(seconds: 15);

  /// The add route runs a transient test-connect container server-side
  /// (PRD §4.4 caps the in-container connect at 30s, plus docker-run
  /// overhead); give the client a comfortably wider budget.
  static const Duration _addReceiveTimeout = Duration(seconds: 60);
  static const Duration _removeReceiveTimeout = Duration(seconds: 30);

  /// Reads the caller's connected DBMCP projects out of
  /// `GET /api/v1/settings`.
  Future<GetDbmcpProjectsResult> getProjects({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GetDbmcpProjectsError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/settings';
    try {
      final response = await _dio.get<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _getReceiveTimeout,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const GetDbmcpProjectsUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return GetDbmcpProjectsError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return GetDbmcpProjectsOk(_parseProjects(response.data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const GetDbmcpProjectsError('Request cancelled.');
      }
      return GetDbmcpProjectsError(_humanize(e));
    } catch (e) {
      return GetDbmcpProjectsError(e.toString());
    }
  }

  /// `POST /api/users/me/mcp_opt_ins/dbmcp/projects` — add a project.
  ///
  /// The server derives the path-safe project id from [name], builds
  /// the ODBC DSN, test-connects from a transient container, and only
  /// then persists the credentials. A failed test-connect returns 400.
  Future<DbmcpProjectMutationResult> addProject({
    required String baseUrl,
    required String name,
    required String host,
    required String database,
    required String username,
    required String password,
    required String authType,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const DbmcpProjectMutationError('Server URL is not configured.');
    }
    final url = '$normalized/api/users/me/mcp_opt_ins/dbmcp/projects';
    try {
      final response = await _dio.post<dynamic>(
        url,
        cancelToken: cancelToken,
        data: <String, Object?>{
          'name': name,
          'host': host,
          'database': database,
          'username': username,
          'password': password,
          'auth_type': authType,
        },
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _addReceiveTimeout,
        ),
      );
      return _mutationOutcome(response);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const DbmcpProjectMutationError('Request cancelled.');
      }
      return DbmcpProjectMutationError(_humanize(e));
    } catch (e) {
      return DbmcpProjectMutationError(e.toString());
    }
  }

  /// `DELETE /api/users/me/mcp_opt_ins/dbmcp/projects/{name}` — remove
  /// a single project. [name] is the project's path-safe [DbmcpProject.safeId].
  Future<DbmcpProjectMutationResult> removeProject({
    required String baseUrl,
    required String name,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const DbmcpProjectMutationError('Server URL is not configured.');
    }
    // `{name}` is path-encoded so a stray character can never break out
    // of the route segment; the server re-validates it against its own
    // safe-id regex regardless.
    final url = '$normalized/api/users/me/mcp_opt_ins/dbmcp/projects/'
        '${Uri.encodeComponent(name)}';
    try {
      final response = await _dio.delete<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _removeReceiveTimeout,
        ),
      );
      return _mutationOutcome(response);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const DbmcpProjectMutationError('Request cancelled.');
      }
      return DbmcpProjectMutationError(_humanize(e));
    } catch (e) {
      return DbmcpProjectMutationError(e.toString());
    }
  }

  // ─── Parse helpers ─────────────────────────────────────────────────

  static DbmcpProjectMutationResult _mutationOutcome(Response<dynamic> r) {
    final code = r.statusCode ?? 0;
    if (code == 401 || code == 403) {
      return const DbmcpProjectMutationUnauthorized();
    }
    if (code < 200 || code >= 300) {
      return DbmcpProjectMutationError(
        _extractServerMessage(r.data) ?? 'Server replied with HTTP $code.',
      );
    }
    return const DbmcpProjectMutationOk();
  }

  /// Pulls `mcp_resources.dbmcp.projects` out of the GET-settings body.
  /// Looks under `agent_settings` first (the canonical PRD §7 location)
  /// then a flat top-level `mcp_resources`, mirroring the tolerant
  /// dual-shape parse `global_mcps_service.dart` uses for `mcp_opt_ins`.
  static List<DbmcpProject> _parseProjects(Object? body) {
    if (body is! Map) return const <DbmcpProject>[];
    Object? resources = body['mcp_resources'];
    if (resources is! Map) {
      final agent = body['agent_settings'];
      if (agent is Map) resources = agent['mcp_resources'];
    }
    if (resources is! Map) return const <DbmcpProject>[];
    final dbmcp = resources['dbmcp'];
    if (dbmcp is! Map) return const <DbmcpProject>[];
    final projects = dbmcp['projects'];
    if (projects is! List) return const <DbmcpProject>[];

    final out = <DbmcpProject>[];
    for (final raw in projects) {
      if (raw is! Map) continue;
      final name = raw['name'];
      if (name is! String || name.trim().isEmpty) continue;
      final safeId = name.trim();
      final friendly = raw['friendly_name'];
      out.add(DbmcpProject(
        safeId: safeId,
        friendlyName: (friendly is String && friendly.trim().isNotEmpty)
            ? friendly.trim()
            : safeId,
        host: _str(raw['host']),
        database: _str(raw['database']),
        authType: _str(raw['auth_type']),
        port: raw['port'] is int ? raw['port'] as int : null,
      ));
    }
    return List<DbmcpProject>.unmodifiable(out);
  }

  static String _str(Object? v) => v is String ? v.trim() : '';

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
/// [authenticatedDioProvider] so requests carry the active account's
/// JWT (PRD §3.6).
final dbmcpProjectsServiceProvider = Provider<DbmcpProjectsService>((ref) {
  return DbmcpProjectsService(dio: ref.watch(authenticatedDioProvider));
});
