// Thin client for the M6 "MCP tab — Global side" tracker line — PRD
// §7.7 "MCP tab" and PRD §4.8 "MCP (tools the agent can call)".
//
// PRD §4.8 says:
//
//   "Global / user-wide: POST /api/v1/settings with
//    agent_settings_diff.mcp_config = { servers: [{ name, command,
//    args, env }, ...] }."
//
// So MCP global config is a slice of the `/api/v1/settings` payload,
// not a dedicated endpoint family. We model it as its own service so
// future iters can add a per-server "Test" affordance (PRD §7.7 —
// "Test button (calls the MCP server's `tools/list` and shows the
// result)") without bloating [SettingsService].
//
// Read path: `GET /api/v1/settings` returns a `GETSettingsModel`.
// PRD §4.1 says API keys come back as `*_set: bool` but doesn't pin
// the on-disk shape of `mcp_config`; we accept both
//   `{ "agent_settings": { "mcp_config": { "servers": [ ... ] } } }`
// and the flatter
//   `{ "mcp_config": { "servers": [ ... ] } }`
// so the screen survives a server that exposes the field at either
// level. Each server entry tolerates missing `args` (defaults to
// `[]`) and missing `env` (defaults to `{}`).
//
// Write path: POST `/api/v1/settings` with the deep-merge body
//   `{ "agent_settings_diff": { "mcp_config": { "servers": [...] } } }`
// per PRD §4.8.
//
// Per-user isolation is handled by the auth interceptor (PRD §3.6,
// §5.3): every list / save lands against the active account's
// `~/.openhands-state/users/<user_id>/settings.json`, namespaced
// server-side by the GitHub user id.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

/// One row of `mcp_config.servers` (PRD §4.8).
@immutable
class McpServerConfig {
  const McpServerConfig({
    required this.name,
    required this.command,
    this.args = const <String>[],
    this.env = const <String, String>{},
  });

  /// Sanitized identifier. The screen treats this as the primary key
  /// when editing / deleting locally and as the user-visible label.
  /// Server-side, MCP server identity is the position-in-list plus
  /// the name; we use the name as the "did the user edit this entry
  /// or add a new one?" tiebreaker.
  final String name;

  /// Command to launch the MCP server process (e.g. `npx`).
  final String command;

  /// Argv tail. May be empty.
  final List<String> args;

  /// Process environment overrides. May be empty.
  final Map<String, String> env;

  McpServerConfig copyWith({
    String? name,
    String? command,
    List<String>? args,
    Map<String, String>? env,
  }) {
    return McpServerConfig(
      name: name ?? this.name,
      command: command ?? this.command,
      args: args ?? this.args,
      env: env ?? this.env,
    );
  }

  /// Tolerant parse — the server may omit `args` or `env` entirely
  /// for trivial servers; missing/invalid entries become empty
  /// defaults rather than parse failures so the list survives a
  /// partially-populated config.
  static McpServerConfig? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    final command = raw['command'];
    if (name is! String || name.trim().isEmpty) return null;
    if (command is! String || command.trim().isEmpty) return null;
    final args = <String>[];
    final rawArgs = raw['args'];
    if (rawArgs is List) {
      for (final a in rawArgs) {
        if (a is String) args.add(a);
      }
    }
    final env = <String, String>{};
    final rawEnv = raw['env'];
    if (rawEnv is Map) {
      for (final entry in rawEnv.entries) {
        final k = entry.key;
        final v = entry.value;
        if (k is String && v is String) env[k] = v;
      }
    }
    return McpServerConfig(
      name: name.trim(),
      command: command.trim(),
      args: List<String>.unmodifiable(args),
      env: Map<String, String>.unmodifiable(env),
    );
  }

  /// Shape we send back to the server. Always includes `args` and
  /// `env` keys (possibly empty) so the deep-merge doesn't leave
  /// stale values from a previous version of the entry.
  Map<String, Object> toJson() => <String, Object>{
        'name': name,
        'command': command,
        'args': args,
        'env': env,
      };
}

/// Outcome of [McpService.getServers].
sealed class GetMcpServersResult {
  const GetMcpServersResult();
}

class GetMcpServersOk extends GetMcpServersResult {
  const GetMcpServersOk(this.servers);
  final List<McpServerConfig> servers;
}

class GetMcpServersUnauthorized extends GetMcpServersResult {
  const GetMcpServersUnauthorized();
}

class GetMcpServersError extends GetMcpServersResult {
  const GetMcpServersError(this.message);
  final String message;
}

/// Outcome of [McpService.saveServers].
sealed class SaveMcpServersResult {
  const SaveMcpServersResult();
}

class SaveMcpServersOk extends SaveMcpServersResult {
  const SaveMcpServersOk();
}

class SaveMcpServersUnauthorized extends SaveMcpServersResult {
  const SaveMcpServersUnauthorized();
}

class SaveMcpServersError extends SaveMcpServersResult {
  const SaveMcpServersError(this.message);
  final String message;
}

class McpService {
  McpService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Whitelist for the human-friendly server name. Same shape as
  /// [UserSkillsService.isValidName] so the M6 settings tabs feel
  /// consistent and so the name is safe to round-trip through the
  /// `/settings` JSON without surprises.
  static final RegExp _validName = RegExp(r'^[A-Za-z0-9_\-]+$');

  /// True when [name] is a valid MCP server name.
  static bool isValidName(String name) => _validName.hasMatch(name);

  /// Stub "Test connection" probe for the MCP editor's "Test
  /// connection" button (PRD §7.7 "Test button"). It performs NO real
  /// network call yet — it just resolves `true` after a short delay so
  /// the UX shape (tap → brief pause → result snackbar) can be
  /// validated. The real implementation (spawn the MCP server and call
  /// its `tools/list`) is deferred to a follow-up PRD because it needs
  /// a server-side probe endpoint that does not exist yet.
  ///
  /// Static because the stub ignores [server] and needs no [_dio]; the
  /// follow-up will likely turn this into an instance method.
  // TODO(prd: pockethands-mcp-test-connection): wire to /api/users/me/mcp/test once server endpoint lands.
  static Future<bool> testConnection(McpServerConfig server) {
    return Future.delayed(const Duration(seconds: 1), () => true);
  }

  /// Hits `GET /api/v1/settings` and pulls the
  /// `agent_settings.mcp_config.servers` slice out of the response.
  Future<GetMcpServersResult> getServers({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GetMcpServersError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/settings';
    try {
      final response = await _dio.get<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const GetMcpServersUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return GetMcpServersError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return GetMcpServersOk(_parseServers(response.data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const GetMcpServersError('Request cancelled.');
      }
      return GetMcpServersError(_humanize(e));
    } catch (e) {
      return GetMcpServersError(e.toString());
    }
  }

  /// POSTs `/api/v1/settings` with the deep-merge body
  ///   `{ "agent_settings_diff": { "mcp_config": { "servers": [...] } } }`
  /// per PRD §4.8.
  Future<SaveMcpServersResult> saveServers({
    required String baseUrl,
    required List<McpServerConfig> servers,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SaveMcpServersError('Server URL is not configured.');
    }
    // Client-side validation: catch typos before the round trip so
    // the user gets an inline error rather than a 500.
    final seen = <String>{};
    for (final s in servers) {
      if (!isValidName(s.name)) {
        return SaveMcpServersError(
          '"${s.name}" — use only letters, numbers, underscores, '
          'or hyphens.',
        );
      }
      if (s.command.trim().isEmpty) {
        return SaveMcpServersError(
          '"${s.name}" — command is required.',
        );
      }
      if (!seen.add(s.name)) {
        return SaveMcpServersError(
          'Duplicate server name "${s.name}".',
        );
      }
    }
    final url = '$normalized/api/v1/settings';
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: <String, Object>{
          'agent_settings_diff': <String, Object>{
            'mcp_config': <String, Object>{
              'servers': servers.map((s) => s.toJson()).toList(),
            },
          },
        },
        cancelToken: cancelToken,
        options: Options(
          contentType: 'application/json',
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const SaveMcpServersUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return SaveMcpServersError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const SaveMcpServersOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const SaveMcpServersError('Request cancelled.');
      }
      return SaveMcpServersError(_humanize(e));
    } catch (e) {
      return SaveMcpServersError(e.toString());
    }
  }

  /// Walks the GET-settings body to find the MCP servers list,
  /// looking under `agent_settings.mcp_config.servers` first and
  /// then a top-level `mcp_config.servers` to tolerate either shape
  /// (see file header).
  static List<McpServerConfig> _parseServers(Object? body) {
    if (body is! Map) return const <McpServerConfig>[];
    Object? mcp = body['mcp_config'];
    if (mcp is! Map) {
      final agent = body['agent_settings'];
      if (agent is Map) {
        mcp = agent['mcp_config'];
      }
    }
    if (mcp is! Map) return const <McpServerConfig>[];
    final servers = mcp['servers'];
    if (servers is! List) return const <McpServerConfig>[];
    final out = <McpServerConfig>[];
    for (final raw in servers) {
      final parsed = McpServerConfig.fromJson(raw);
      if (parsed != null) out.add(parsed);
    }
    // Stable alphabetical order — the server preserves insertion
    // order but the UI wants a predictable list. We re-emit in
    // alphabetical order on save too so the wire shape matches.
    out.sort((a, b) =>
        a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return List<McpServerConfig>.unmodifiable(out);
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
final mcpServiceProvider = Provider<McpService>((ref) {
  return McpService(dio: ref.watch(authenticatedDioProvider));
});
