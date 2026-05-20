// Thin Dio client for the knowledge-health admin endpoint —
// PocketHands Phase G, T-AP-G8.
//
// Server-side router (`.pockethands-patches/v0/openhands/server/
// knowledge_health/router.py`, T-AP-G7) exposes one endpoint, JWT-gated
// by the auth interceptor:
//
//   GET  /api/v1/admin/knowledge-health
//       → 200 OK {"obsidian": {...}, "mempalace": {...}, "checked_iso": "..."}
//
// Both `obsidian` and `mempalace` sub-objects are tolerant of missing
// fields (the server returns nulls when stats cannot be gathered) so
// parsing accepts partially-populated shapes.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

/// Obsidian-side stats reported by the server.
@immutable
class ObsidianHealth {
  const ObsidianHealth({
    required this.vaultPath,
    required this.vaultSizeMb,
    required this.obsidianAppReachable,
    this.lastWriteIso,
    required this.backupCount,
    this.newestBackupIso,
  });

  final String vaultPath;
  final double vaultSizeMb;

  /// True when the in-vault Obsidian.app local-REST plugin answered the
  /// probe with a 2xx within the server's 2 s timeout.
  final bool obsidianAppReachable;

  /// Newest file mtime under the vault dir tree (ISO-8601, UTC). Null
  /// when the vault dir is not readable.
  final String? lastWriteIso;

  final int backupCount;

  /// Newest entry mtime in the backups dir (ISO-8601, UTC). Null when
  /// there are no backups OR the backups dir is not readable.
  final String? newestBackupIso;
}

/// MemPalace-side stats reported by the server.
@immutable
class MemPalaceHealth {
  const MemPalaceHealth({
    required this.palacePath,
    required this.dbSizeMb,
    required this.totalDrawers,
    this.lastDrawerAddedIso,
    this.lastMineAgeHours,
    this.miningWarning,
  });

  final String palacePath;
  final double dbSizeMb;
  final int totalDrawers;

  /// `MAX(added_at)` from the drawers table (ISO-8601, UTC). Null when
  /// the DB is missing OR has no drawers yet.
  final String? lastDrawerAddedIso;

  /// Hours since the newest drawer was added. Null when
  /// [lastDrawerAddedIso] is null OR the row's epoch couldn't be parsed.
  final double? lastMineAgeHours;

  /// Server-classified staleness message (`null` when the palace is
  /// fresh; "stale: …" or "very stale: …" strings otherwise).
  final String? miningWarning;
}

/// Combined `GET /api/v1/admin/knowledge-health` response.
@immutable
class KnowledgeHealthReport {
  const KnowledgeHealthReport({
    required this.obsidian,
    required this.mempalace,
    required this.checkedIso,
  });

  final ObsidianHealth obsidian;
  final MemPalaceHealth mempalace;

  /// ISO-8601 UTC timestamp the server gathered the report.
  final String checkedIso;
}

// ─── Sealed result types ─────────────────────────────────────────────

sealed class KnowledgeHealthResult {
  const KnowledgeHealthResult();
}

class KnowledgeHealthOk extends KnowledgeHealthResult {
  const KnowledgeHealthOk(this.report);
  final KnowledgeHealthReport report;
}

class KnowledgeHealthUnauthorized extends KnowledgeHealthResult {
  const KnowledgeHealthUnauthorized();
}

class KnowledgeHealthErr extends KnowledgeHealthResult {
  const KnowledgeHealthErr(this.message);
  final String message;
}

// ─── Service ─────────────────────────────────────────────────────────

class KnowledgeHealthService {
  KnowledgeHealthService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  static const Duration _sendTimeout = Duration(seconds: 5);
  static const Duration _receiveTimeout = Duration(seconds: 30);

  Future<KnowledgeHealthResult> fetch({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const KnowledgeHealthErr('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/admin/knowledge-health';
    try {
      final response = await _dio.get<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _receiveTimeout,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const KnowledgeHealthUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return KnowledgeHealthErr(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      final body = response.data;
      if (body is! Map) {
        return const KnowledgeHealthErr('Bad response shape from server.');
      }
      return KnowledgeHealthOk(_parseReport(body));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const KnowledgeHealthErr('Request cancelled.');
      }
      return KnowledgeHealthErr(_humanize(e));
    } catch (e) {
      return KnowledgeHealthErr(e.toString());
    }
  }

  // ─── Parse helpers ────────────────────────────────────────────────

  static KnowledgeHealthReport _parseReport(Map<dynamic, dynamic> body) {
    final obsidianRaw = body['obsidian'];
    final mempalaceRaw = body['mempalace'];
    return KnowledgeHealthReport(
      obsidian: _parseObsidian(
        obsidianRaw is Map<dynamic, dynamic> ? obsidianRaw : const {},
      ),
      mempalace: _parseMempalace(
        mempalaceRaw is Map<dynamic, dynamic> ? mempalaceRaw : const {},
      ),
      checkedIso: _str(body['checked_iso']) ?? '',
    );
  }

  static ObsidianHealth _parseObsidian(Map<dynamic, dynamic> raw) {
    return ObsidianHealth(
      vaultPath: _str(raw['vault_path']) ?? '',
      vaultSizeMb: _doubleOr(raw['vault_size_mb'], 0),
      obsidianAppReachable: raw['obsidian_app_reachable'] == true,
      lastWriteIso: _str(raw['last_write_iso']),
      backupCount: _intOrNull(raw['backup_count']) ?? 0,
      newestBackupIso: _str(raw['newest_backup_iso']),
    );
  }

  static MemPalaceHealth _parseMempalace(Map<dynamic, dynamic> raw) {
    return MemPalaceHealth(
      palacePath: _str(raw['palace_path']) ?? '',
      dbSizeMb: _doubleOr(raw['db_size_mb'], 0),
      totalDrawers: _intOrNull(raw['total_drawers']) ?? 0,
      lastDrawerAddedIso: _str(raw['last_drawer_added_iso']),
      lastMineAgeHours: _doubleOrNull(raw['last_mine_age_hours']),
      miningWarning: _str(raw['mining_warning']),
    );
  }

  static String? _str(Object? v) =>
      (v is String && v.isNotEmpty) ? v : null;

  static int? _intOrNull(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return null;
  }

  static double _doubleOr(Object? v, double fallback) {
    if (v is num) return v.toDouble();
    return fallback;
  }

  static double? _doubleOrNull(Object? v) {
    if (v is num) return v.toDouble();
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

/// Riverpod-injectable singleton, built on top of
/// [authenticatedDioProvider] so the request carries the active
/// account's JWT (PRD §3.6).
final knowledgeHealthServiceProvider = Provider<KnowledgeHealthService>((ref) {
  return KnowledgeHealthService(dio: ref.watch(authenticatedDioProvider));
});
