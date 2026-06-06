// Thin client for the Dynamic Workflows per-user bridge-credentials
// wiring — T-DW2, Dynamic Workflows PRD §T-DW2 / §5.
//
// `@bigsms/claude-workflows` is a transport-first **stdio** MCP (T-DW1):
// opting in on the Global MCPs screen registers the npx bridge client in
// the user's mcp_config, but the client only works once it can reach the
// user's own bridge with the user's own key. Per PRD §3.1 / §5, the key
// lives in the per-user creds path `~/.claude-workflows/credentials`
// (0600) — or `CLAUDE_WORKFLOWS_HOME` per-user — on the GoCode server,
// NEVER in GoCode's repo, catalog, or logs. This service is the client
// half: it lets the opted-in user provision those creds and reflects
// their redacted status, exactly as `dbmcp_projects_service.dart`
// provisions per-user DB credentials.
//
// Per-user isolation (PRD §5, non-negotiable AGENTS.md rule 3) falls out
// of the auth interceptor: this service is built on [authenticatedDioProvider],
// so every call carries the active account's JWT and the server writes the
// key to THAT user's creds path. Two users with different keys each reach
// their own bridge endpoint; user A's key is never written to user B's
// path and is never returned to any client (the GET below exposes only a
// redacted indicator + the non-secret endpoint).
//
// Routes (server side is T-DW2's WSL counterpart, out of this repo —
// mirrors the `mcp_opt_ins/{name}/...` namespace dbmcp already uses):
//   POST   /api/users/me/mcp_opt_ins/claude-workflows/credentials  — save
//   DELETE /api/users/me/mcp_opt_ins/claude-workflows/credentials  — clear
// The configured status is read straight out of `GET /api/v1/settings`
// under `mcp_resources.claude-workflows` (same tolerant dual-shape parse
// dbmcp uses for its project list).
//
// Endpoint-override safety (PRD §T-DW2 verify "MCP strips endpoint-ish
// tool args"): the bridge endpoint is set ONCE here, in the creds file —
// it is never passed per-`run_workflow`-call. The MCP package itself
// strips endpoint-ish fields from tool args (verified in
// `claude-pty-bridge/packages/workflow-mcp/src/client.js`, out of this
// repo per PRD §6). This client never offers a per-call endpoint
// override, so a prompt-injected task cannot redirect the key.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';

// ─── Model ───────────────────────────────────────────────────────────

/// The masked stand-in shown for a configured key. The real key never
/// leaves the server (PRD §5) — the GET never returns it, so the UI only
/// ever paints this. Mirrors the MCP `status` command's `••••(redacted)`.
const String kClaudeWorkflowsKeyRedacted = '••••(redacted)';

/// The opted-in user's Dynamic Workflows bridge-creds status, as read
/// out of `mcp_resources.claude-workflows` in `GET /api/v1/settings`.
@immutable
class ClaudeWorkflowsCredsStatus {
  const ClaudeWorkflowsCredsStatus({
    required this.configured,
    required this.endpoint,
  });

  /// True once the per-user creds file holds a key (server sets
  /// `configured: true`). When false the MCP returns its clean "run
  /// config" error instead of crashing (T-DW1 verify).
  final bool configured;

  /// The bridge endpoint the key targets (non-secret — display only).
  /// Empty when never configured.
  final String endpoint;

  /// What the UI paints for the key field — always the redacted mask
  /// when configured (the real key is never returned), empty otherwise.
  String get keyPreview =>
      configured ? kClaudeWorkflowsKeyRedacted : '';
}

// ─── Result types ────────────────────────────────────────────────────

/// Outcome of [ClaudeWorkflowsCredsService.getStatus].
sealed class GetClaudeWorkflowsCredsResult {
  const GetClaudeWorkflowsCredsResult();
}

class GetClaudeWorkflowsCredsOk extends GetClaudeWorkflowsCredsResult {
  const GetClaudeWorkflowsCredsOk(this.status);
  final ClaudeWorkflowsCredsStatus status;
}

class GetClaudeWorkflowsCredsUnauthorized
    extends GetClaudeWorkflowsCredsResult {
  const GetClaudeWorkflowsCredsUnauthorized();
}

class GetClaudeWorkflowsCredsError extends GetClaudeWorkflowsCredsResult {
  const GetClaudeWorkflowsCredsError(this.message);
  final String message;
}

/// Outcome of [ClaudeWorkflowsCredsService.saveCredentials] /
/// [ClaudeWorkflowsCredsService.clearCredentials].
sealed class ClaudeWorkflowsCredsMutationResult {
  const ClaudeWorkflowsCredsMutationResult();
}

class ClaudeWorkflowsCredsMutationOk
    extends ClaudeWorkflowsCredsMutationResult {
  const ClaudeWorkflowsCredsMutationOk();
}

class ClaudeWorkflowsCredsMutationUnauthorized
    extends ClaudeWorkflowsCredsMutationResult {
  const ClaudeWorkflowsCredsMutationUnauthorized();
}

class ClaudeWorkflowsCredsMutationError
    extends ClaudeWorkflowsCredsMutationResult {
  const ClaudeWorkflowsCredsMutationError(this.message);

  /// Human-readable reason. For a bad endpoint/key the server's 400
  /// `detail` is surfaced verbatim so the form can show it inline.
  final String message;
}

// ─── Service ─────────────────────────────────────────────────────────

class ClaudeWorkflowsCredsService {
  ClaudeWorkflowsCredsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Catalog key — matches the [GlobalMcpCatalogEntry.name] for Dynamic
  /// Workflows and the `mcp_resources` / route segment the server uses.
  static const String catalogName = 'claude-workflows';

  static const Duration _sendTimeout = Duration(seconds: 5);
  static const Duration _getReceiveTimeout = Duration(seconds: 15);
  static const Duration _saveReceiveTimeout = Duration(seconds: 30);
  static const Duration _clearReceiveTimeout = Duration(seconds: 30);

  static String get _credsPath =>
      '/api/users/me/mcp_opt_ins/$catalogName/credentials';

  /// Reads the caller's Dynamic Workflows creds status out of
  /// `GET /api/v1/settings`. The key itself is never in this payload
  /// (PRD §5) — only `configured` + the non-secret `endpoint`.
  Future<GetClaudeWorkflowsCredsResult> getStatus({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GetClaudeWorkflowsCredsError('Server URL is not configured.');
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
        return const GetClaudeWorkflowsCredsUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return GetClaudeWorkflowsCredsError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return GetClaudeWorkflowsCredsOk(_parseStatus(response.data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const GetClaudeWorkflowsCredsError('Request cancelled.');
      }
      return GetClaudeWorkflowsCredsError(_humanize(e));
    } catch (e) {
      return GetClaudeWorkflowsCredsError(e.toString());
    }
  }

  /// `POST /api/users/me/mcp_opt_ins/claude-workflows/credentials` —
  /// provision the per-user creds file with [endpoint] + [key]. The
  /// server writes them to THIS user's `~/.claude-workflows/credentials`
  /// (0600); the key is never persisted client-side and never logged
  /// here (no interceptor logs the body — same posture as dbmcp's
  /// password POST).
  Future<ClaudeWorkflowsCredsMutationResult> saveCredentials({
    required String baseUrl,
    required String endpoint,
    required String key,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ClaudeWorkflowsCredsMutationError(
          'Server URL is not configured.');
    }
    final url = '$normalized$_credsPath';
    try {
      final response = await _dio.post<dynamic>(
        url,
        cancelToken: cancelToken,
        data: <String, Object?>{
          'endpoint': endpoint,
          'key': key,
        },
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _saveReceiveTimeout,
        ),
      );
      return _mutationOutcome(response);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ClaudeWorkflowsCredsMutationError('Request cancelled.');
      }
      return ClaudeWorkflowsCredsMutationError(_humanize(e));
    } catch (e) {
      return ClaudeWorkflowsCredsMutationError(e.toString());
    }
  }

  /// `DELETE /api/users/me/mcp_opt_ins/claude-workflows/credentials` —
  /// wipe the per-user creds file. The MCP then falls back to its clean
  /// "run config" error until creds are set again (T-DW1 verify).
  Future<ClaudeWorkflowsCredsMutationResult> clearCredentials({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ClaudeWorkflowsCredsMutationError(
          'Server URL is not configured.');
    }
    final url = '$normalized$_credsPath';
    try {
      final response = await _dio.delete<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _clearReceiveTimeout,
        ),
      );
      return _mutationOutcome(response);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ClaudeWorkflowsCredsMutationError('Request cancelled.');
      }
      return ClaudeWorkflowsCredsMutationError(_humanize(e));
    } catch (e) {
      return ClaudeWorkflowsCredsMutationError(e.toString());
    }
  }

  // ─── Parse helpers ─────────────────────────────────────────────────

  static ClaudeWorkflowsCredsMutationResult _mutationOutcome(
      Response<dynamic> r) {
    final code = r.statusCode ?? 0;
    if (code == 401 || code == 403) {
      return const ClaudeWorkflowsCredsMutationUnauthorized();
    }
    if (code < 200 || code >= 300) {
      return ClaudeWorkflowsCredsMutationError(
        _extractServerMessage(r.data) ?? 'Server replied with HTTP $code.',
      );
    }
    return const ClaudeWorkflowsCredsMutationOk();
  }

  /// Pulls `mcp_resources.claude-workflows` out of the GET-settings body.
  /// Looks under `agent_settings` first (the canonical location) then a
  /// flat top-level `mcp_resources`, mirroring the tolerant dual-shape
  /// parse dbmcp uses. `configured` is honoured if the server sends it;
  /// otherwise a non-empty `endpoint` is treated as configured so a
  /// legacy payload without the flag still renders correctly. The key is
  /// NEVER read from this payload (PRD §5 — it isn't there).
  static ClaudeWorkflowsCredsStatus _parseStatus(Object? body) {
    const empty =
        ClaudeWorkflowsCredsStatus(configured: false, endpoint: '');
    if (body is! Map) return empty;
    Object? resources = body['mcp_resources'];
    if (resources is! Map) {
      final agent = body['agent_settings'];
      if (agent is Map) resources = agent['mcp_resources'];
    }
    if (resources is! Map) return empty;
    final cw = resources[catalogName];
    if (cw is! Map) return empty;

    final endpoint = _str(cw['endpoint']);
    final flag = cw['configured'] ?? cw['key_set'];
    final configured = flag is bool ? flag : endpoint.isNotEmpty;
    return ClaudeWorkflowsCredsStatus(
      configured: configured,
      endpoint: endpoint,
    );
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

/// Riverpod-injectable singleton — built on [authenticatedDioProvider]
/// so requests carry the active account's JWT (per-user isolation).
final claudeWorkflowsCredsServiceProvider =
    Provider<ClaudeWorkflowsCredsService>((ref) {
  return ClaudeWorkflowsCredsService(dio: ref.watch(authenticatedDioProvider));
});
