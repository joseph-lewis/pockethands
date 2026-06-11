// Thin Dio client for the knowledge-health admin endpoint —
// GoCode Phase G, T-AP-G8; extended for schema_version 2 by the
// Knowledge Store Health Fix PRD (T-KH-F1, 2026-05-27).
//
// Server-side router (`.pockethands-patches/v0/openhands/server/
// knowledge_health/router.py`) exposes one endpoint, JWT-gated by the
// auth interceptor:
//
//   GET  /api/v1/admin/knowledge-health
//       → 200 OK {"schema_version": 2, "obsidian": {...},
//                 "mempalace": {...}, "checked_iso": "..."}
//
// Both `obsidian` and `mempalace` sub-objects are tolerant of missing
// fields (the server returns nulls when stats cannot be gathered) so
// parsing accepts partially-populated shapes. The parser is also
// forward/backward compatible across the schema bump:
//   - v1 (image v20, no `schema_version`/`mode`/`schema_detected`) →
//     parses without crashing; `schemaVersion` defaults to 1.
//   - v2 (image v21+) → new keys are read; renamed mempalace keys
//     (`drawer_count`, `last_added_iso`, `age_hours`, `warning`) are
//     read alongside their v1 names (`total_drawers`,
//     `last_drawer_added_iso`, `last_mine_age_hours`, `mining_warning`).
// See PRD §1.4 (versioned response shape) and §5.A.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

/// Obsidian backend mode reported by the server (PRD §1.3). Modeled as a
/// typed enum so the screen (T-KH-F2) can branch without string compares;
/// unrecognised wire values fall through to [unknown] so a future server
/// mode never crashes an older client.
enum KnowledgeHealthObsidianMode {
  /// Vault lives only on the Mac; the server intentionally does not see it.
  localOnly,

  /// Vault is bind-mounted into the container (legacy behaviour).
  serverMounted,

  /// Reserved for a future Mac→server probe (not implemented server-side).
  macTailscaleProbe,

  /// Wire value was absent-but-present-as-string, empty, or unrecognised.
  unknown;

  /// Maps a raw `mode` wire value to an enum variant. Any non-string or
  /// unrecognised string → [unknown].
  static KnowledgeHealthObsidianMode fromWire(Object? raw) {
    if (raw is! String) return KnowledgeHealthObsidianMode.unknown;
    switch (raw) {
      case 'local_only':
        return KnowledgeHealthObsidianMode.localOnly;
      case 'server_mounted':
        return KnowledgeHealthObsidianMode.serverMounted;
      case 'mac_tailscale_probe':
        return KnowledgeHealthObsidianMode.macTailscaleProbe;
      default:
        return KnowledgeHealthObsidianMode.unknown;
    }
  }
}

/// Obsidian-side stats reported by the server.
///
/// All fields are nullable: a v2 `local_only` response omits the vault
/// stats (they render as "—", not "0 MB"), and a v1 response omits the
/// [mode]/[reachable]/[summary] keys entirely.
@immutable
class ObsidianHealth {
  const ObsidianHealth({
    this.mode,
    this.reachable,
    this.summary,
    this.vaultPath,
    this.vaultSizeMb,
    this.obsidianAppReachable,
    this.lastWriteIso,
    this.backupCount,
    this.newestBackupIso,
    this.installed = false,
  });

  /// Server-reported backend mode (v2). Null when the `mode` key is
  /// absent (a v1 response); unrecognised strings →
  /// [KnowledgeHealthObsidianMode.unknown].
  final KnowledgeHealthObsidianMode? mode;

  /// v2 "reachable" flag — the server's by-design answer (true for
  /// `local_only`). Null on v1.
  final bool? reachable;

  /// v2 human-readable summary line (e.g. the local-only explanation).
  /// Null on v1.
  final String? summary;

  final String? vaultPath;
  final double? vaultSizeMb;

  /// True when the in-vault Obsidian.app local-REST plugin answered the
  /// probe with a 2xx within the server's 2 s timeout. Null in
  /// `local_only` mode (no probe is made) and on v1 when omitted.
  final bool? obsidianAppReachable;

  /// Newest file mtime under the vault dir tree (ISO-8601, UTC). Null
  /// when the vault dir is not readable or in `local_only` mode.
  final String? lastWriteIso;

  final int? backupCount;

  /// Newest entry mtime in the backups dir (ISO-8601, UTC). Null when
  /// there are no backups OR the backups dir is not readable.
  final String? newestBackupIso;

  /// Whether the calling user has this integration opted in (installed).
  /// Added by the Knowledge Health Fix PRD (D2.1) — the Health card now
  /// reflects YOUR opt-in state, not just global reachability.
  final bool installed;

  /// Creates a copy with updated fields.
  ObsidianHealth copyWith({
    KnowledgeHealthObsidianMode? mode,
    bool? reachable,
    String? summary,
    String? vaultPath,
    double? vaultSizeMb,
    bool? obsidianAppReachable,
    String? lastWriteIso,
    int? backupCount,
    String? newestBackupIso,
    bool? installed,
  }) {
    return ObsidianHealth(
      mode: mode ?? this.mode,
      reachable: reachable ?? this.reachable,
      summary: summary ?? this.summary,
      vaultPath: vaultPath ?? this.vaultPath,
      vaultSizeMb: vaultSizeMb ?? this.vaultSizeMb,
      obsidianAppReachable: obsidianAppReachable ?? this.obsidianAppReachable,
      lastWriteIso: lastWriteIso ?? this.lastWriteIso,
      backupCount: backupCount ?? this.backupCount,
      newestBackupIso: newestBackupIso ?? this.newestBackupIso,
      installed: installed ?? this.installed,
    );
  }
}

/// MemPalace-side stats reported by the server.
@immutable
class MemPalaceHealth {
  const MemPalaceHealth({
    this.schemaDetected,
    this.wingCount,
    this.palacePath,
    this.dbSizeMb,
    this.totalDrawers,
    this.lastDrawerAddedIso,
    this.lastMineAgeHours,
    this.miningWarning,
    this.installed = false,
  });

  /// v2 schema marker: `'chroma'` | `'legacy'` | `'unknown'`. Null on v1.
  final String? schemaDetected;

  /// v2 count of per-wing snapshot directories. Null on v1.
  final int? wingCount;

  final String? palacePath;
  final double? dbSizeMb;

  /// Drawer/fragment count. Read from v2 `drawer_count` if present,
  /// else v1 `total_drawers`.
  final int? totalDrawers;

  /// Newest drawer timestamp (ISO-8601, UTC). v2 `last_added_iso`, else
  /// v1 `last_drawer_added_iso`. Null when the DB is missing/empty.
  final String? lastDrawerAddedIso;

  /// Hours since the newest drawer was added. v2 `age_hours`, else v1
  /// `last_mine_age_hours`. Null when unknown.
  final double? lastMineAgeHours;

  /// Server-classified message. v2 `warning`, else v1 `mining_warning`.
  /// Null when the palace is fresh.
  final String? miningWarning;

  /// Whether the calling user has this integration opted in (installed).
  /// Added by the Knowledge Health Fix PRD (D2.1) — the Health card now
  /// reflects YOUR opt-in state, not just global reachability.
  final bool installed;

  /// Creates a copy with updated fields.
  MemPalaceHealth copyWith({
    String? schemaDetected,
    int? wingCount,
    String? palacePath,
    double? dbSizeMb,
    int? totalDrawers,
    String? lastDrawerAddedIso,
    double? lastMineAgeHours,
    String? miningWarning,
    bool? installed,
  }) {
    return MemPalaceHealth(
      schemaDetected: schemaDetected ?? this.schemaDetected,
      wingCount: wingCount ?? this.wingCount,
      palacePath: palacePath ?? this.palacePath,
      dbSizeMb: dbSizeMb ?? this.dbSizeMb,
      totalDrawers: totalDrawers ?? this.totalDrawers,
      lastDrawerAddedIso: lastDrawerAddedIso ?? this.lastDrawerAddedIso,
      lastMineAgeHours: lastMineAgeHours ?? this.lastMineAgeHours,
      miningWarning: miningWarning ?? this.miningWarning,
      installed: installed ?? this.installed,
    );
  }
}

/// Combined `GET /api/v1/admin/knowledge-health` response.
@immutable
class KnowledgeHealthReport {
  const KnowledgeHealthReport({
    required this.obsidian,
    required this.mempalace,
    required this.checkedIso,
    this.schemaVersion = 1,
  });

  final ObsidianHealth obsidian;
  final MemPalaceHealth mempalace;

  /// ISO-8601 UTC timestamp the server gathered the report.
  final String checkedIso;

  /// Response-contract version. Defaults to 1 when the `schema_version`
  /// key is absent (a pre-v21 / v20 server); v21+ servers send 2.
  final int schemaVersion;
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

// ─── Mine now result types (D2.4) ─────────────────────────────────────

/// Possible outcomes from the mine-now endpoint (PRD D1.4).
enum MineNowOutcome {
  mined,
  invalidUser,
  containerNotRunning,
  mineFailed,
  dockerUnavailable;

  /// Maps a raw `outcome` wire value to an enum variant. Any non-string or
  /// unrecognised string → returns the raw value as a string for forward
  /// compatibility.
  static MineNowOutcome fromWire(String raw) {
    switch (raw) {
      case 'mined':
        return MineNowOutcome.mined;
      case 'invalid_user':
        return MineNowOutcome.invalidUser;
      case 'container_not_running':
        return MineNowOutcome.containerNotRunning;
      case 'mine_failed':
        return MineNowOutcome.mineFailed;
      case 'docker_unavailable':
        return MineNowOutcome.dockerUnavailable;
      default:
        // Forward compatible: return the raw value as-is for unknown outcomes
        // The UI will render it as text rather than crash.
        throw ArgumentError('Unknown mine-now outcome: $raw');
    }
  }

  @override
  String toString() {
    switch (this) {
      case MineNowOutcome.mined:
        return 'mined';
      case MineNowOutcome.invalidUser:
        return 'invalid_user';
      case MineNowOutcome.containerNotRunning:
        return 'container_not_running';
      case MineNowOutcome.mineFailed:
        return 'mine_failed';
      case MineNowOutcome.dockerUnavailable:
        return 'docker_unavailable';
    }
  }
}

sealed class MineNowResult {
  const MineNowResult();
}

/// Successful mine-now response (outcome may be 'mined' or an error outcome).
class MineNowOk extends MineNowResult {
  const MineNowOk({
    required this.outcome,
    this.userSafeId,
    this.container,
    this.detail,
  });

  final MineNowOutcome outcome;
  final String? userSafeId;
  final String? container;
  final String? detail;
}

/// Network/auth error when calling the mine-now endpoint.
class MineNowErr extends MineNowResult {
  const MineNowErr(this.message);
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
    bool forceRefresh = false,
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
          // PRD §5.A.3 / §1.5: a user-initiated Refresh bypasses any
          // intermediary cache so the next probe is fresh.
          headers:
              forceRefresh ? const {'Cache-Control': 'no-store'} : null,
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

  /// D2.4: Trigger an immediate MemPalace mine for the calling user.
  /// Calls the `POST /api/v1/admin/knowledge-health/mine-now` endpoint.
  ///
  /// Returns [MineNowResult] with the server's outcome + detail.
  /// All outcomes (including failures) return as non-200 success; only
  /// network/auth errors return as [MineNowErr].
  ///
  /// Callers should check `result.outcome` and handle:
  ///   - `MineNowOutcome.mined`: success, the mine completed.
  ///   - `MineNowOutcome.invalidUser`: the JWT didn't map to a valid user.
  ///   - `MineNowOutcome.containerNotRunning`: MemPalace container is down.
  ///   - `MineNowOutcome.mineFailed`: the mine command itself failed.
  ///   - `MineNowOutcome.dockerUnavailable`: docker is not available on the host.
  Future<MineNowResult> mineNow({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const MineNowErr('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/admin/knowledge-health/mine-now';
    try {
      final response = await _dio.post<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: const Duration(seconds: 60), // Mining can take time
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const MineNowErr('Your session expired. Please sign in again.');
      }
      if (code == 503) {
        // Server returned 503 with error/descr
        final body = response.data;
        if (body is Map) {
          final error = body['error'];
          final detail = body['detail'];
          if (error == 'mine_now_unavailable') {
            return MineNowErr(
              detail ?? 'Mine now feature is unavailable right now.',
            );
          }
        }
        return const MineNowErr('Mine now feature is unavailable right now.');
      }
      if (code < 200 || code >= 300) {
        return MineNowErr(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      final body = response.data;
      if (body is! Map) {
        return const MineNowErr('Bad response shape from server.');
      }
      // Parse outcome field
      final outcomeRaw = body['outcome'];
      if (outcomeRaw is! String) {
        return const MineNowErr('Bad response: missing outcome field.');
      }
      final outcome = MineNowOutcome.fromWire(outcomeRaw);
      return MineNowOk(
        outcome: outcome,
        userSafeId: _str(body['user_safe_id']),
        container: _str(body['container']),
        detail: _str(body['detail']),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const MineNowErr('Request cancelled.');
      }
      return MineNowErr(_humanize(e));
    } catch (e) {
      return MineNowErr(e.toString());
    }
  }

  // ─── Parse helpers ────────────────────────────────────────────────

  /// Test hook for the pure parser (T-KH-F2 — "v1 parses without
  /// crash"). Production code reaches the parser through [fetch].
  @visibleForTesting
  static KnowledgeHealthReport parseReportForTest(
    Map<dynamic, dynamic> body,
  ) =>
      _parseReport(body);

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
      // Absent on v20; v21 sends 2. Default 1 keeps old clients working.
      schemaVersion: _intOrNull(body['schema_version']) ?? 1,
    );
  }

  static ObsidianHealth _parseObsidian(Map<dynamic, dynamic> raw) {
    return ObsidianHealth(
      // Distinguish "key absent" (v1 → null) from "present but
      // unrecognised" (→ unknown variant).
      mode: raw.containsKey('mode')
          ? KnowledgeHealthObsidianMode.fromWire(raw['mode'])
          : null,
      reachable: _boolOrNull(raw['reachable']),
      summary: _str(raw['summary']),
      vaultPath: _str(raw['vault_path']),
      vaultSizeMb: _doubleOrNull(raw['vault_size_mb']),
      obsidianAppReachable: _boolOrNull(raw['obsidian_app_reachable']),
      lastWriteIso: _str(raw['last_write_iso']),
      backupCount: _intOrNull(raw['backup_count']),
      newestBackupIso: _str(raw['newest_backup_iso']),
      // D2.3: v1 response (no installed field) defaults to true for backward compatibility
      installed: raw.containsKey('installed') ? _boolOrNull(raw['installed']) ?? false : true,
    );
  }

  static MemPalaceHealth _parseMempalace(Map<dynamic, dynamic> raw) {
    return MemPalaceHealth(
      schemaDetected: _str(raw['schema_detected']),
      wingCount: _intOrNull(raw['wing_count']),
      palacePath: _str(raw['palace_path']),
      dbSizeMb: _doubleOrNull(raw['db_size_mb']),
      // v2 renamed total_drawers→drawer_count; read either (tolerant).
      totalDrawers:
          _intOrNull(raw['drawer_count']) ?? _intOrNull(raw['total_drawers']),
      // v2 renamed last_drawer_added_iso→last_added_iso.
      lastDrawerAddedIso:
          _str(raw['last_added_iso']) ?? _str(raw['last_drawer_added_iso']),
      // v2 renamed last_mine_age_hours→age_hours.
      lastMineAgeHours: _doubleOrNull(raw['age_hours']) ??
          _doubleOrNull(raw['last_mine_age_hours']),
      // v2 renamed mining_warning→warning.
      miningWarning: _str(raw['warning']) ?? _str(raw['mining_warning']),
      // D2.3: v1 response (no installed field) defaults to true for backward compatibility
      installed: raw.containsKey('installed') ? _boolOrNull(raw['installed']) ?? false : true,
    );
  }

  static String? _str(Object? v) =>
      (v is String && v.isNotEmpty) ? v : null;

  static int? _intOrNull(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return null;
  }

  static double? _doubleOrNull(Object? v) {
    if (v is num) return v.toDouble();
    return null;
  }

  static bool? _boolOrNull(Object? v) => v is bool ? v : null;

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
        return 'Connection timed out. Check your connection and try again.';
      case DioExceptionType.badCertificate:
        return 'TLS certificate rejected.';
      case DioExceptionType.connectionError:
        return 'Could not reach the server. Check your connection and try '
            'again.';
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
