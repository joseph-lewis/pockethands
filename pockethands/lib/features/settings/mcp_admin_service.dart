// Thin client for the Part-2 admin "Server resources" view — T-AP2-FL3,
// PRD §6.6 / §8 point 6.
//
// PRD §6.6 gives the admin (joseph-lewis) a read-only "Server
// resources" section: one row per catalog MCP with the opted-in user
// count, the DBMCP project total, and a per-user MCP disk-usage meter.
// The server surface for it is the single endpoint T-AP2-API6 ships:
//
//   GET /api/admin/mcp_state.json
//
// There is no separate `is_admin` field on any user-info response —
// admin-ness is defined entirely by that endpoint's gate (PRD §3.5
// "you are the server admin"; the API6 handler checks the
// `OH_ADMIN_USER_SAFE_IDS` allowlist, default `joseph-lewis`). So the
// endpoint's own status code IS the "is_admin field in the user
// response" the FL3 exit criterion refers to:
//
//   200 → caller is an admin            → render the section
//   403 → caller is authenticated, not  → hide the section
//          an admin  (is_admin == false)
//   401 → caller is not signed in       → hide the section
//
// Distinguishing 403 (a real, deterministic "not admin" answer) from
// 401 (no session) is the whole point: the screen treats 403 as the
// definitive `is_admin == false` and hides the admin view, exactly as
// the PRD requires.
//
// Per-user isolation is handled by the auth interceptor (PRD §3.6):
// the request carries the active account's JWT, so the server scopes
// the admin check to whoever is signed in.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/server/server_config.dart';

// ─── Model ───────────────────────────────────────────────────────────

/// One per-MCP row of the admin state view (PRD §6.6 mockup).
@immutable
class McpAdminMcpRow {
  const McpAdminMcpRow({
    required this.name,
    required this.usersOptedIn,
    required this.userIds,
    this.totalProjects,
  });

  /// Catalog MCP name (e.g. `sentinel`) — the `mcps` map key.
  final String name;

  /// How many users have opted into this MCP.
  final int usersOptedIn;

  /// The opted-in users' `user_safe_id`s — identity only, never their
  /// data (PRD §6.6 "counts only, NOT his data").
  final List<String> userIds;

  /// Total DBMCP projects across all users — present only on the
  /// `dbmcp` row (PRD §6.6 — "DBMCP  1 user, 2 projects"). Null on
  /// every other MCP.
  final int? totalProjects;
}

/// The whole admin "Server resources" snapshot returned by
/// `GET /api/admin/mcp_state.json` (T-AP2-API6).
@immutable
class McpAdminState {
  const McpAdminState({
    required this.totalUsers,
    required this.mcps,
    required this.diskUsageBytes,
    required this.diskUsageHuman,
    this.generatedAt,
  });

  /// Total number of users with a settings file on the server.
  final int totalUsers;

  /// One row per catalog MCP, sorted by name.
  final List<McpAdminMcpRow> mcps;

  /// Per-user MCP data disk usage, raw bytes.
  final int diskUsageBytes;

  /// Human-readable rendering of [diskUsageBytes] — the server formats
  /// it (e.g. `1.62 GB`); the UI shows it verbatim.
  final String diskUsageHuman;

  /// ISO-8601 timestamp the snapshot was generated, if the server sent
  /// one.
  final String? generatedAt;
}

// ─── Result types ────────────────────────────────────────────────────

/// Outcome of [McpAdminService.getAdminState].
sealed class AdminStateResult {
  const AdminStateResult();
}

class AdminStateOk extends AdminStateResult {
  const AdminStateOk(this.state);
  final McpAdminState state;
}

/// HTTP 403 — the caller is authenticated but is NOT an admin. This is
/// the definitive `is_admin == false` answer; the screen hides the
/// admin view on it.
class AdminStateForbidden extends AdminStateResult {
  const AdminStateForbidden();
}

/// HTTP 401 — no (valid) session. Distinct from [AdminStateForbidden]:
/// it is not a "not admin" verdict, just an absent sign-in.
class AdminStateUnauthorized extends AdminStateResult {
  const AdminStateUnauthorized();
}

class AdminStateError extends AdminStateResult {
  const AdminStateError(this.message);
  final String message;
}

// ─── Service ─────────────────────────────────────────────────────────

class McpAdminService {
  McpAdminService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  static const Duration _sendTimeout = Duration(seconds: 5);

  /// `_collect_mcp_state` scans every per-user settings file server-side
  /// (T-AP2-API6) — a modest budget covers the largest realistic user
  /// count without leaving the screen hanging.
  static const Duration _receiveTimeout = Duration(seconds: 15);

  /// Reads the admin "Server resources" snapshot from
  /// `GET /api/admin/mcp_state.json`.
  Future<AdminStateResult> getAdminState({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const AdminStateError('Server URL is not configured.');
    }
    final url = '$normalized/api/admin/mcp_state.json';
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
      // 401 and 403 are deliberately NOT collapsed: 403 is the real
      // "you are not an admin" verdict, 401 is just "not signed in".
      if (code == 401) {
        return const AdminStateUnauthorized();
      }
      if (code == 403) {
        return const AdminStateForbidden();
      }
      if (code < 200 || code >= 300) {
        return AdminStateError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return AdminStateOk(_parseState(response.data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const AdminStateError('Request cancelled.');
      }
      return AdminStateError(_humanize(e));
    } catch (e) {
      return AdminStateError(e.toString());
    }
  }

  // ─── Parse helpers ─────────────────────────────────────────────────

  /// Parses the T-AP2-API6 response body into a [McpAdminState].
  ///
  /// Every field is read tolerantly — a missing / wrong-typed field
  /// degrades to a sensible default rather than throwing, so one stray
  /// value cannot blank the whole admin view.
  static McpAdminState _parseState(Object? body) {
    if (body is! Map) {
      return const McpAdminState(
        totalUsers: 0,
        mcps: <McpAdminMcpRow>[],
        diskUsageBytes: 0,
        diskUsageHuman: '0 B',
      );
    }
    final totalUsers = _asInt(body['total_users']) ?? 0;
    final diskBytes = _asInt(body['disk_usage_bytes']) ?? 0;
    final diskHumanRaw = body['disk_usage_human'];
    final diskHuman = (diskHumanRaw is String && diskHumanRaw.trim().isNotEmpty)
        ? diskHumanRaw.trim()
        : '$diskBytes B';

    final rows = <McpAdminMcpRow>[];
    final mcps = body['mcps'];
    if (mcps is Map) {
      final names = mcps.keys.whereType<String>().toList()..sort();
      for (final name in names) {
        final raw = mcps[name];
        if (raw is! Map) continue;
        final ids = <String>[];
        final rawIds = raw['user_ids'];
        if (rawIds is List) {
          for (final id in rawIds) {
            if (id is String && id.trim().isNotEmpty) ids.add(id.trim());
          }
        }
        rows.add(McpAdminMcpRow(
          name: name,
          usersOptedIn: _asInt(raw['users_opted_in']) ?? 0,
          userIds: List<String>.unmodifiable(ids),
          totalProjects: _asInt(raw['total_projects']),
        ));
      }
    }

    final generatedAt = body['generated_at'];
    return McpAdminState(
      totalUsers: totalUsers,
      mcps: List<McpAdminMcpRow>.unmodifiable(rows),
      diskUsageBytes: diskBytes,
      diskUsageHuman: diskHuman,
      generatedAt: generatedAt is String && generatedAt.trim().isNotEmpty
          ? generatedAt.trim()
          : null,
    );
  }

  /// Coerces a JSON number to an `int`, else null. `bool` is rejected
  /// (it is not a count); a `double` with no fractional part is taken.
  static int? _asInt(Object? v) {
    if (v is bool) return null;
    if (v is int) return v;
    if (v is double && v == v.roundToDouble()) return v.toInt();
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
/// [authenticatedDioProvider] so the request carries the active
/// account's JWT (PRD §3.6), which is what the server's admin gate
/// reads.
final mcpAdminServiceProvider = Provider<McpAdminService>((ref) {
  return McpAdminService(dio: ref.watch(authenticatedDioProvider));
});

/// Whether the signed-in caller is the server admin, as a plain `bool`.
///
/// Reuses [mcpAdminServiceProvider]'s `GET /api/admin/mcp_state.json` gate:
/// HTTP 200 ([AdminStateOk]) → admin → `true`; 401 / 403 / any error → not
/// admin → `false`. Consumers gate admin-only UI on `value == true`.
///
/// Replaces the like-named provider that used to live in the Community
/// Catalog feature, removed by
/// POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED.md (T-RC-2). The
/// admin-gating concept survives the deletion; its old home — which leaned
/// on the now-gone community service — did not. Anchoring it to the admin
/// state endpoint keeps the same "200 means admin" contract.
final isAdminProbeProvider = FutureProvider<bool>((ref) async {
  final service = ref.watch(mcpAdminServiceProvider);
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  final result = await service.getAdminState(baseUrl: baseUrl);
  return result is AdminStateOk;
});
