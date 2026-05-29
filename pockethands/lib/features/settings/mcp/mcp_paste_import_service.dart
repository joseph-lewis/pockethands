// Thin client for the phone-side "Paste MCP JSON" import (PRD §7.2, tracker T7).
//
// The phone-side import flow (`mcp_paste_import_screen.dart`) parses a pasted
// blob with the shared T2 parser (`parseMcpPasteJson`), classifies every entry
// with the shared T3/§4.2 classifier (`classifyMcpEntry`), and previews each as
// ✅ portable / ⛔ blocked. When the user confirms, the PORTABLE entries are sent
// through the server-authoritative validated add path (PRD §4.4 / §7.2):
//
//   1. each portable entry is re-checked by the server via
//      `POST /api/users/me/mcp_servers/validate` (the T3 endpoint — "never trust
//      the client"); a 422 means the server disagrees and the entry is skipped;
//   2. the surviving entries are persisted with the existing whole-list re-POST
//      to `POST /api/v1/settings` (PRD §4.4 "keep the whole-list re-POST as the
//      persistence mechanism, no schema migration"). The current
//      `mcp_config.servers` collection is read first and merged into, so sibling
//      entries (catalog opt-ins, the user's other servers) are preserved
//      byte-for-byte (mirrors the server-side `add_remote_mcp_server`, T5).
//
// The persisted `servers` collection is the §4.3 name-keyed map shape
// (`{ "<name>": {url, headers} | {command, args, env} }`). A legacy list-shaped
// `servers` is folded to that map on read so no existing entry is lost.
//
// Per-user isolation: every call rides the active account's JWT via
// `authenticatedDioProvider`, so an import only ever touches the caller's own
// settings file (AGENTS.md rule #3 / PRD §8).

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

/// One portable entry queued for import: its server [name] and its normalised
/// classifier-shaped [entry] map (`{url, headers}` or `{command, args, env}`).
typedef PortableMcpEntry = ({String name, Map<String, Object?> entry});

/// Outcome of [McpPasteImportService.validateEntry] — the single-entry §4.4
/// server-authoritative portability check.
sealed class ValidateMcpResult {
  const ValidateMcpResult();
}

/// The server agrees the entry is portable (HTTP 200).
class ValidateMcpOk extends ValidateMcpResult {
  const ValidateMcpOk();
}

/// The server rejected the entry as non-portable (HTTP 422) with [reason].
class ValidateMcpBlocked extends ValidateMcpResult {
  const ValidateMcpBlocked(this.reason);
  final String reason;
}

/// 401/403 — the session is no longer valid.
class ValidateMcpUnauthorized extends ValidateMcpResult {
  const ValidateMcpUnauthorized();
}

/// Any other failure (network, unexpected status) carrying a human message.
class ValidateMcpError extends ValidateMcpResult {
  const ValidateMcpError(this.message);
  final String message;
}

/// Outcome of [McpPasteImportService.importPortableEntries].
sealed class ImportMcpResult {
  const ImportMcpResult();
}

/// The import completed: [imported] portable entries landed in the settings
/// file; [skippedBlocked] portable-looking entries were refused server-side by
/// the §4.4 validator (client/server classification disagreed).
class ImportMcpOk extends ImportMcpResult {
  const ImportMcpOk({required this.imported, required this.skippedBlocked});
  final int imported;
  final int skippedBlocked;
}

/// 401/403 during read or write.
class ImportMcpUnauthorized extends ImportMcpResult {
  const ImportMcpUnauthorized();
}

/// Any other failure (network, unexpected status) carrying a human message.
class ImportMcpError extends ImportMcpResult {
  const ImportMcpError(this.message);
  final String message;
}

class McpPasteImportService {
  McpPasteImportService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Validate a single entry against the §4.4 server endpoint
  /// (`POST /api/users/me/mcp_servers/validate`, tracker T3). The body carries
  /// the entry's name plus its transport fields; the server re-runs the same
  /// §4.2 classification and returns 200 (portable) or 422 (blocked + reason).
  Future<ValidateMcpResult> validateEntry({
    required String baseUrl,
    required String name,
    required Map<String, Object?> entry,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ValidateMcpError('Server URL is not configured.');
    }
    final url = '$normalized/api/users/me/mcp_servers/validate';
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: <String, Object?>{'name': name, ...entry},
        options: Options(
          contentType: 'application/json',
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const ValidateMcpUnauthorized();
      if (code == 422) {
        return ValidateMcpBlocked(
          _extractReason(response.data) ??
              'The server refused this entry as non-portable.',
        );
      }
      if (code < 200 || code >= 300) {
        return ValidateMcpError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const ValidateMcpOk();
    } on DioException catch (e) {
      return ValidateMcpError(_humanize(e));
    } catch (e) {
      return ValidateMcpError(e.toString());
    }
  }

  /// Validate then persist the [entries] (already classified portable on the
  /// client). Reads the current `mcp_config.servers`, folds it to the §4.3
  /// name-keyed map, merges in every entry the server also accepts, and
  /// re-POSTs the whole map — leaving sibling entries untouched.
  Future<ImportMcpResult> importPortableEntries({
    required String baseUrl,
    required List<PortableMcpEntry> entries,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ImportMcpError('Server URL is not configured.');
    }
    if (entries.isEmpty) {
      return const ImportMcpOk(imported: 0, skippedBlocked: 0);
    }

    // 1. Read current settings so we merge into (never clobber) siblings.
    final Map<String, Object?> servers;
    try {
      final response = await _dio.get<dynamic>(
        '$normalized/api/v1/settings',
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const ImportMcpUnauthorized();
      if (code < 200 || code >= 300) {
        return ImportMcpError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      servers = _foldServers(_serversNode(response.data));
    } on DioException catch (e) {
      return ImportMcpError(_humanize(e));
    } catch (e) {
      return ImportMcpError(e.toString());
    }

    // 2. Server-authoritative re-validation + merge.
    var imported = 0;
    var skippedBlocked = 0;
    for (final e in entries) {
      final v = await validateEntry(
        baseUrl: baseUrl,
        name: e.name,
        entry: e.entry,
      );
      switch (v) {
        case ValidateMcpOk():
          servers[e.name] = e.entry;
          imported++;
        case ValidateMcpBlocked():
          skippedBlocked++;
        case ValidateMcpUnauthorized():
          return const ImportMcpUnauthorized();
        case ValidateMcpError(:final message):
          return ImportMcpError(message);
      }
    }

    if (imported == 0) {
      // Nothing survived validation — skip the write entirely.
      return ImportMcpOk(imported: 0, skippedBlocked: skippedBlocked);
    }

    // 3. Persist the merged map (whole-list re-POST, no migration — §4.4).
    try {
      final response = await _dio.post<dynamic>(
        '$normalized/api/v1/settings',
        data: <String, Object?>{
          'agent_settings_diff': <String, Object?>{
            'mcp_config': <String, Object?>{'servers': servers},
          },
        },
        options: Options(
          contentType: 'application/json',
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const ImportMcpUnauthorized();
      if (code < 200 || code >= 300) {
        return ImportMcpError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return ImportMcpOk(imported: imported, skippedBlocked: skippedBlocked);
    } on DioException catch (e) {
      return ImportMcpError(_humanize(e));
    } catch (e) {
      return ImportMcpError(e.toString());
    }
  }

  /// Locate the `mcp_config.servers` node in a GET-settings body, tolerating
  /// both `agent_settings.mcp_config` and a flatter top-level `mcp_config`.
  static Object? _serversNode(Object? body) {
    if (body is! Map) return null;
    Object? mcp = body['mcp_config'];
    if (mcp is! Map) {
      final agent = body['agent_settings'];
      if (agent is Map) mcp = agent['mcp_config'];
    }
    if (mcp is! Map) return null;
    return mcp['servers'];
  }

  /// Fold a `servers` node into the §4.3 name-keyed map. A map is copied as-is;
  /// a legacy list of `{name, ...}` entries is folded to `{name: {...}}` (the
  /// `name` key drops into the map key, matching the server-side fold in T5).
  static Map<String, Object?> _foldServers(Object? raw) {
    final out = <String, Object?>{};
    if (raw is Map) {
      raw.forEach((k, v) {
        if (v is Map) out['$k'] = _asStringKeyedMap(v);
      });
    } else if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        final m = _asStringKeyedMap(item);
        final name = m.remove('name');
        if (name is String && name.isNotEmpty) out[name] = m;
      }
    }
    return out;
  }

  static Map<String, Object?> _asStringKeyedMap(Map<Object?, Object?> m) {
    final out = <String, Object?>{};
    m.forEach((k, v) => out['$k'] = v);
    return out;
  }

  /// Pull the §4.2 reason out of a 422 body. The T3 endpoint returns either a
  /// structured `{"detail": {"reason": ...}}` or a plain `{"detail": "..."}`.
  static String? _extractReason(Object? body) {
    if (body is Map) {
      final detail = body['detail'];
      if (detail is Map) {
        final reason = detail['reason'];
        if (reason is String && reason.trim().isNotEmpty) return reason.trim();
      }
      if (detail is String && detail.trim().isNotEmpty) return detail.trim();
    }
    return _extractServerMessage(body);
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
/// a fake to exercise the import action without a live server.
final mcpPasteImportServiceProvider = Provider<McpPasteImportService>((ref) {
  return McpPasteImportService(dio: ref.watch(authenticatedDioProvider));
});
