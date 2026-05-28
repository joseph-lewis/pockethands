// Thin client for the MCP catalog admin endpoints — PocketHands
// Phase G, T-AP-G5.
//
// The server-side router (`.pockethands-patches/v0/openhands/server/
// mcp_catalog/router.py`) exposes four endpoints under
// `/api/v1/admin/mcp-catalog`, all JWT-gated by the auth interceptor:
//
//   POST /reload                  → ReconcileReport
//   GET  /                        → list of catalog ∪ docker-ps entries
//   GET  /{name}/logs?tail=N      → build-log + runtime-log for one entry
//   GET  /{name}/build-status     → last-known build hash + log file name
//
// Per PRD §10 T-AP-G5 each method maps to one HTTP call. The catalog
// itself is GLOBAL (one fleet serves every user); per-user isolation
// happens at the MCP-call layer.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

/// One row of the catalog list. Matches `current_status()` shape in
/// `reconciler.py` (T-AP-G3). Tolerant of missing fields so a
/// half-populated entry survives the parse.
@immutable
class McpCatalogEntry {
  const McpCatalogEntry({
    required this.name,
    required this.image,
    required this.port,
    required this.description,
    required this.status,
    required this.disabled,
    this.statusLabel,
    this.lastHealth,
    this.errors = const <String>[],
  });

  final String name;
  final String image;
  final int port;
  final String description;

  /// Raw docker-status string. `'stopped'` means no container; otherwise
  /// docker's "Up 3 minutes" / "Restarting" / etc. Use [isRunning] for
  /// the green/red dot logic.
  final String status;

  final bool disabled;

  /// Curated, user-safe health label ∈
  /// `{active, inactive, restarting, disabled}`. Preferred over [status]
  /// for display (AC-CAT-1/CAT-4). The server now sends this as
  /// `status_label`; for back-compat with an older server that omits it,
  /// the parser derives it client-side from [status] + [disabled] using
  /// the same table as the server's `_status_label` (T-MP-4). `null` only
  /// when an entry is constructed directly without going through the parser.
  final String? statusLabel;

  /// Last health-check timestamp from the server (ISO-8601, UTC).
  /// `null` when no health check has ever been recorded.
  final String? lastHealth;

  /// Per-entry validation errors surfaced by the server (rare). Distinct
  /// from the top-level `_catalog_errors` entry.
  final List<String> errors;

  /// True when docker reports the container as "Up …". Anything else
  /// (stopped / restarting / exited) renders red.
  bool get isRunning => status.toLowerCase().startsWith('up');
}

/// Result of `POST /reload`. The server returns the full
/// `ReconcileReport` dict from `reconciler.py`.
@immutable
class ReconcileReport {
  const ReconcileReport({
    required this.validEntries,
    required this.built,
    required this.pulled,
    required this.started,
    required this.unchanged,
    required this.buildFailed,
    required this.validationErrors,
    required this.runtimeErrors,
    required this.durationSeconds,
  });

  final int validEntries;
  final List<String> built;
  final List<String> pulled;
  final List<String> started;
  final List<String> unchanged;

  /// Map of `entry name → trimmed error tail`.
  final Map<String, String> buildFailed;
  final List<String> validationErrors;
  final List<String> runtimeErrors;
  final double durationSeconds;

  bool get hasErrors =>
      buildFailed.isNotEmpty ||
      validationErrors.isNotEmpty ||
      runtimeErrors.isNotEmpty;

  int get errorCount =>
      buildFailed.length + validationErrors.length + runtimeErrors.length;
}

/// Result of `GET /{name}/logs`. Both bodies may be empty strings.
@immutable
class McpCatalogLogs {
  const McpCatalogLogs({
    required this.name,
    required this.buildLog,
    required this.runtimeLog,
    this.runtimeReturncode,
  });

  final String name;
  final String buildLog;
  final String runtimeLog;
  final int? runtimeReturncode;
}

/// Result of `GET /{name}/build-status`.
@immutable
class McpCatalogBuildStatus {
  const McpCatalogBuildStatus({
    required this.name,
    required this.builtAtLeastOnce,
    this.lastBuildHash,
    this.lastBuildLog,
  });

  final String name;
  final bool builtAtLeastOnce;
  final String? lastBuildHash;
  final String? lastBuildLog;
}

// ─── Sealed result types ─────────────────────────────────────────────

sealed class ListCatalogResult {
  const ListCatalogResult();
}

class ListCatalogOk extends ListCatalogResult {
  const ListCatalogOk(this.entries, {this.catalogErrors = const <String>[]});
  final List<McpCatalogEntry> entries;

  /// Top-level `_catalog_errors` field from `current_status()`. Empty
  /// when the catalog YAML parsed cleanly.
  final List<String> catalogErrors;
}

class ListCatalogUnauthorized extends ListCatalogResult {
  const ListCatalogUnauthorized();
}

class ListCatalogError extends ListCatalogResult {
  const ListCatalogError(this.message);
  final String message;
}

sealed class ReloadCatalogResult {
  const ReloadCatalogResult();
}

class ReloadCatalogOk extends ReloadCatalogResult {
  const ReloadCatalogOk(this.report);
  final ReconcileReport report;
}

class ReloadCatalogUnauthorized extends ReloadCatalogResult {
  const ReloadCatalogUnauthorized();
}

class ReloadCatalogError extends ReloadCatalogResult {
  const ReloadCatalogError(this.message);
  final String message;
}

sealed class GetLogsResult {
  const GetLogsResult();
}

class GetLogsOk extends GetLogsResult {
  const GetLogsOk(this.logs);
  final McpCatalogLogs logs;
}

class GetLogsUnauthorized extends GetLogsResult {
  const GetLogsUnauthorized();
}

class GetLogsError extends GetLogsResult {
  const GetLogsError(this.message);
  final String message;
}

sealed class GetBuildStatusResult {
  const GetBuildStatusResult();
}

class GetBuildStatusOk extends GetBuildStatusResult {
  const GetBuildStatusOk(this.status);
  final McpCatalogBuildStatus status;
}

class GetBuildStatusUnauthorized extends GetBuildStatusResult {
  const GetBuildStatusUnauthorized();
}

class GetBuildStatusError extends GetBuildStatusResult {
  const GetBuildStatusError(this.message);
  final String message;
}

// ─── Service ─────────────────────────────────────────────────────────

class McpCatalogService {
  McpCatalogService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Reconcile is intentionally generous — the server runs docker
  /// build + compose-up under the hood, which can take minutes.
  static const Duration _reloadReceiveTimeout = Duration(minutes: 10);
  static const Duration _stdReceiveTimeout = Duration(seconds: 30);
  static const Duration _sendTimeout = Duration(seconds: 5);

  Future<ListCatalogResult> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ListCatalogError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/admin/mcp-catalog';
    try {
      final response = await _dio.get<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _stdReceiveTimeout,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const ListCatalogUnauthorized();
      if (code < 200 || code >= 300) {
        return ListCatalogError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      final body = response.data;
      if (body is! List) {
        return const ListCatalogError('Bad response shape from server.');
      }
      return _parseList(body);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ListCatalogError('Request cancelled.');
      }
      return ListCatalogError(_humanize(e));
    } catch (e) {
      return ListCatalogError(e.toString());
    }
  }

  Future<ReloadCatalogResult> reload({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ReloadCatalogError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/admin/mcp-catalog/reload';
    try {
      final response = await _dio.post<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _reloadReceiveTimeout,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const ReloadCatalogUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return ReloadCatalogError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      final body = response.data;
      if (body is! Map) {
        return const ReloadCatalogError('Bad response shape from server.');
      }
      return ReloadCatalogOk(_parseReconcileReport(body));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ReloadCatalogError('Request cancelled.');
      }
      return ReloadCatalogError(_humanize(e));
    } catch (e) {
      return ReloadCatalogError(e.toString());
    }
  }

  Future<GetLogsResult> getLogs({
    required String baseUrl,
    required String name,
    int tail = 200,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GetLogsError('Server URL is not configured.');
    }
    final clampedTail = tail < 1 ? 1 : (tail > 10000 ? 10000 : tail);
    final url = '$normalized/api/v1/admin/mcp-catalog/$name/logs';
    try {
      final response = await _dio.get<dynamic>(
        url,
        queryParameters: <String, Object>{'tail': clampedTail},
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _stdReceiveTimeout,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const GetLogsUnauthorized();
      if (code < 200 || code >= 300) {
        return GetLogsError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      final body = response.data;
      if (body is! Map) {
        return const GetLogsError('Bad response shape from server.');
      }
      return GetLogsOk(
        McpCatalogLogs(
          name: _str(body['name']) ?? name,
          buildLog: _str(body['build_log']) ?? '',
          runtimeLog: _str(body['runtime_log']) ?? '',
          runtimeReturncode: _intOrNull(body['runtime_returncode']),
        ),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const GetLogsError('Request cancelled.');
      }
      return GetLogsError(_humanize(e));
    } catch (e) {
      return GetLogsError(e.toString());
    }
  }

  Future<GetBuildStatusResult> getBuildStatus({
    required String baseUrl,
    required String name,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GetBuildStatusError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/admin/mcp-catalog/$name/build-status';
    try {
      final response = await _dio.get<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _stdReceiveTimeout,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const GetBuildStatusUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return GetBuildStatusError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      final body = response.data;
      if (body is! Map) {
        return const GetBuildStatusError(
          'Bad response shape from server.',
        );
      }
      return GetBuildStatusOk(
        McpCatalogBuildStatus(
          name: _str(body['name']) ?? name,
          builtAtLeastOnce: body['built_at_least_once'] == true,
          lastBuildHash: _str(body['last_build_hash']),
          lastBuildLog: _str(body['last_build_log']),
        ),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const GetBuildStatusError('Request cancelled.');
      }
      return GetBuildStatusError(_humanize(e));
    } catch (e) {
      return GetBuildStatusError(e.toString());
    }
  }

  // ─── Parse helpers ────────────────────────────────────────────────

  static ListCatalogOk _parseList(List<dynamic> body) {
    final entries = <McpCatalogEntry>[];
    final catalogErrors = <String>[];
    for (final raw in body) {
      if (raw is! Map) continue;
      // The server appends a final `{ "_catalog_errors": [...] }` entry
      // when validate_catalog_dir() surfaced YAML-level issues; the
      // entry has no `name` and is otherwise opaque.
      final ce = raw['_catalog_errors'];
      if (ce is List) {
        for (final e in ce) {
          if (e is String) catalogErrors.add(e);
        }
        continue;
      }
      final parsed = _parseEntry(raw);
      if (parsed != null) entries.add(parsed);
    }
    entries.sort((a, b) =>
        a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return ListCatalogOk(
      List<McpCatalogEntry>.unmodifiable(entries),
      catalogErrors: List<String>.unmodifiable(catalogErrors),
    );
  }

  static McpCatalogEntry? _parseEntry(Map<dynamic, dynamic> raw) {
    final name = _str(raw['name']);
    if (name == null || name.isEmpty) return null;
    final image = _str(raw['image']) ?? '';
    final port = _intOrNull(raw['port']) ?? 0;
    final description = _str(raw['description']) ?? '';
    final status = _str(raw['status']) ?? 'stopped';
    final disabled = raw['disabled'] == true;
    // Prefer the server-curated label (T-MP-4/T-MP-5); fall back to a
    // client-side derivation for back-compat with an older server.
    final statusLabel =
        _str(raw['status_label']) ?? deriveStatusLabel(status, disabled);
    final lastHealth = _str(raw['last_health']);
    final errors = <String>[];
    final rawErrors = raw['errors'];
    if (rawErrors is List) {
      for (final e in rawErrors) {
        if (e is String) errors.add(e);
      }
    }
    return McpCatalogEntry(
      name: name,
      image: image,
      port: port,
      description: description,
      status: status,
      disabled: disabled,
      statusLabel: statusLabel,
      lastHealth: lastHealth,
      errors: List<String>.unmodifiable(errors),
    );
  }

  /// Mirror of the server's `_status_label` pure function (router.py,
  /// T-MP-4). Maps a raw docker `{{.Status}}` string + the disabled flag to
  /// one of `active` / `inactive` / `restarting` / `disabled`. Used only as
  /// a back-compat fallback when the server omits `status_label`.
  @visibleForTesting
  static String deriveStatusLabel(String rawStatus, bool disabled) {
    if (disabled) return 'disabled';
    final s = rawStatus.trim().toLowerCase();
    if (s.startsWith('up')) return 'active';
    if (s.startsWith('restarting')) return 'restarting';
    return 'inactive';
  }

  static ReconcileReport _parseReconcileReport(Map<dynamic, dynamic> body) {
    List<String> stringList(Object? v) {
      if (v is! List) return const <String>[];
      return List<String>.unmodifiable(
        v.whereType<String>().toList(growable: false),
      );
    }

    Map<String, String> stringMap(Object? v) {
      if (v is! Map) return const <String, String>{};
      final out = <String, String>{};
      for (final entry in v.entries) {
        final k = entry.key;
        final val = entry.value;
        if (k is String && val is String) out[k] = val;
      }
      return Map<String, String>.unmodifiable(out);
    }

    double doubleOr(Object? v, double fallback) {
      if (v is num) return v.toDouble();
      return fallback;
    }

    return ReconcileReport(
      validEntries: _intOrNull(body['valid_entries']) ?? 0,
      built: stringList(body['built']),
      pulled: stringList(body['pulled']),
      started: stringList(body['started']),
      unchanged: stringList(body['unchanged']),
      buildFailed: stringMap(body['build_failed']),
      validationErrors: stringList(body['validation_errors']),
      runtimeErrors: stringList(body['runtime_errors']),
      durationSeconds: doubleOr(body['duration_seconds'], 0),
    );
  }

  static String? _str(Object? v) =>
      (v is String && v.isNotEmpty) ? v : null;

  static int? _intOrNull(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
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
final mcpCatalogServiceProvider = Provider<McpCatalogService>((ref) {
  return McpCatalogService(dio: ref.watch(authenticatedDioProvider));
});
