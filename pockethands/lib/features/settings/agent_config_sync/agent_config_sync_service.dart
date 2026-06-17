// Thin client for the agent-config sync endpoints — Phase D + E of
// POCKETHANDS_AGENT_PROVISIONING_PLAN.md.
//
// Two endpoints, both behind the auth interceptor (JWT-bearer scoped
// to the active GitHub user, per PRD §3.6):
//
//   - POST /api/v1/admin/agent-config/sync
//       Body: { "repo_path": "/path/to/cloned/repo",
//               "conversation_id": "<uuid, optional>",
//               "dry_run": false }
//       `repo_path` stays REQUIRED for back-compat with old server
//       images. When `conversation_id` is present, a new server stages
//       the files out of that conversation's sandbox (the repo is cloned
//       INSIDE the per-conversation sandbox container — a server-local
//       path can never see it); old pydantic servers simply ignore the
//       unknown key and fall back to the legacy repo_path transport.
//       Reads .cursor/, .claude/, pockethands/.openhands/microagents/ from
//       the repo and imports the portable subset into the user's
//       OpenHands per-user namespace. Dedup by filename. Returns:
//         {
//           "synced": { "rules": N, "skills": N, "mcp_servers": N },
//           "skipped": { "duplicate": N, "non_portable": N },
//           "errors": [ ... ],
//           "portability_warnings": [ ... ]   // newer servers only
//         }
//
//   - GET /api/v1/admin/agent-config/last-sync-status
//       Returns the same shape as the last sync's response, plus
//       timestamp. Used to render the "Last synced: ..." subtitle.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import '../import/import_result_summary.dart';

@immutable
class AgentConfigSyncResult {
  const AgentConfigSyncResult({
    required this.syncedRules,
    required this.syncedSkills,
    required this.syncedMcpServers,
    required this.skippedDuplicates,
    required this.skippedNonPortable,
    required this.errors,
    this.portabilityWarnings = const [],
    this.timestampIso,
  });
  final int syncedRules;
  final int syncedSkills;
  final int syncedMcpServers;
  final int skippedDuplicates;
  final int skippedNonPortable;
  final List<String> errors;

  /// Informational `portability_warnings` from newer servers — e.g.
  /// "skills detected (N): … not yet supported here; they still
  /// auto-load inside chats started from this repo." These are NOT
  /// failures: they explain why a count reads lower than the user
  /// expects (the "Skills: 0 but my repo has a skill" confusion).
  /// Old servers omit the key entirely → empty list.
  final List<String> portabilityWarnings;
  final String? timestampIso;

  bool get hasErrors => errors.isNotEmpty;
  bool get hasWarnings => portabilityWarnings.isNotEmpty;
  int get totalSynced => syncedRules + syncedSkills + syncedMcpServers;
}

sealed class SyncAgentConfigResult {
  const SyncAgentConfigResult();
}

class SyncAgentConfigOk extends SyncAgentConfigResult {
  const SyncAgentConfigOk(this.result);
  final AgentConfigSyncResult result;
}

class SyncAgentConfigUnauthorized extends SyncAgentConfigResult {
  const SyncAgentConfigUnauthorized();
}

class SyncAgentConfigError extends SyncAgentConfigResult {
  const SyncAgentConfigError(this.message);
  final String message;
}

sealed class LastSyncStatusResult {
  const LastSyncStatusResult();
}

class LastSyncStatusOk extends LastSyncStatusResult {
  const LastSyncStatusOk(this.result);
  final AgentConfigSyncResult result;
}

class LastSyncStatusNever extends LastSyncStatusResult {
  const LastSyncStatusNever();
}

class LastSyncStatusUnauthorized extends LastSyncStatusResult {
  const LastSyncStatusUnauthorized();
}

class LastSyncStatusError extends LastSyncStatusResult {
  const LastSyncStatusError(this.message);
  final String message;
}

/// The server returned HTTP 405 from DELETE, meaning the old server image
/// doesn't have the DELETE endpoint yet. The client clears state locally
/// so the user isn't stuck; they'll see a "will fully clear after update"
/// message. A proper server-side clear will happen after the overlay is
/// redeployed (T3.5).
class LastSyncStatus405LocalClear extends LastSyncStatusResult {
  const LastSyncStatus405LocalClear();
}

// ─── Repo-import (§7.3 / tracker T21) result types ────────────────
//
// The "Sync from repo" picker flow (`RepoSyncImportScreen`) renders the
// shared T9 [ImportResultSummary], which consumes the §7.4/§7.5
// [ImportResult] shape. [syncImport] therefore returns [ImportResult]
// rather than [AgentConfigSyncResult], reusing the SAME endpoint + auth
// + detail-extraction as [sync]. (Both shapes now carry
// `portability_warnings`.)

sealed class RepoImportResult {
  const RepoImportResult();
}

class RepoImportOk extends RepoImportResult {
  const RepoImportOk(this.result);
  final ImportResult result;
}

class RepoImportUnauthorized extends RepoImportResult {
  const RepoImportUnauthorized();
}

class RepoImportError extends RepoImportResult {
  const RepoImportError(this.message);
  final String message;
}

// ─── Per-project "read config live from git" (Project Configs view) ───
//
// The per-project screen calls `GET /api/v1/admin/agent-config/repo-preview`
// once PER repo. The server fetches that repo's default-branch config from git
// (no clone) and classifies it with the SAME loaders the importer uses, so the
// preview lists exactly what a sync WOULD import. Each repo is independent: a
// repo the user's token can't read returns a 200 with a per-repo `error`
// string rather than failing the whole list.

@immutable
class RepoConfigPreview {
  const RepoConfigPreview({
    required this.repo,
    required this.provider,
    this.rules = const [],
    this.skills = const [],
    this.mcpServers = const [],
    this.nonPortableMcp = const [],
    this.systemPromptFragments = const [],
    this.notes = const [],
    this.error,
  });

  final String repo;
  final String provider;

  /// Rule files that WOULD import (portable), by name (filename stem).
  final List<String> rules;

  /// Skill names detected under `.claude/skills/` — detected-only (never
  /// imported server-side, but auto-load inside chats from this repo).
  final List<String> skills;

  /// MCP server names that WOULD import (portable).
  final List<String> mcpServers;

  /// MCP server names that are NON-portable (host-path / localhost / local
  /// launcher) — surfaced so the user sees why they won't import.
  final List<String> nonPortableMcp;

  /// AGENTS.md / CLAUDE.md sources seen (fold into the agent prompt in chats).
  final List<String> systemPromptFragments;

  /// Informational notes (the same shape as `portability_warnings`): why a
  /// count reads lower than expected, skills explainer, etc.
  final List<String> notes;

  /// Per-repo failure (token can't read, unsupported provider, network).
  /// Non-null means this ONE repo couldn't be previewed; others still render.
  final String? error;

  bool get isEmpty =>
      rules.isEmpty &&
      skills.isEmpty &&
      mcpServers.isEmpty &&
      nonPortableMcp.isEmpty &&
      systemPromptFragments.isEmpty;

  int get portableCount => rules.length + mcpServers.length;

  static RepoConfigPreview fromJson(
    Map<dynamic, dynamic> body, {
    required String fallbackRepo,
    required String fallbackProvider,
  }) {
    List<String> strs(Object? raw) {
      final out = <String>[];
      if (raw is List) {
        for (final e in raw) {
          if (e is String) out.add(e);
        }
      }
      return List<String>.unmodifiable(out);
    }

    final repo = body['repo'];
    final provider = body['provider'];
    final err = body['error'];
    return RepoConfigPreview(
      repo: repo is String && repo.isNotEmpty ? repo : fallbackRepo,
      provider: provider is String && provider.isNotEmpty
          ? provider
          : fallbackProvider,
      rules: strs(body['rules']),
      skills: strs(body['skills']),
      mcpServers: strs(body['mcp_servers']),
      nonPortableMcp: strs(body['non_portable_mcp']),
      systemPromptFragments: strs(body['system_prompt_fragments']),
      notes: strs(body['notes']),
      error: err is String && err.isNotEmpty ? err : null,
    );
  }
}

sealed class RepoConfigPreviewResult {
  const RepoConfigPreviewResult();
}

class RepoConfigPreviewOk extends RepoConfigPreviewResult {
  const RepoConfigPreviewOk(this.preview);
  final RepoConfigPreview preview;
}

class RepoConfigPreviewUnauthorized extends RepoConfigPreviewResult {
  const RepoConfigPreviewUnauthorized();
}

/// 403 with a connected-provider problem (JWT fine, provider token missing).
class RepoConfigPreviewProviderNotConnected extends RepoConfigPreviewResult {
  const RepoConfigPreviewProviderNotConnected(this.message);
  final String message;
}

class RepoConfigPreviewError extends RepoConfigPreviewResult {
  const RepoConfigPreviewError(this.message);
  final String message;
}

class AgentConfigSyncService {
  AgentConfigSyncService({required Dio dio}) : _dio = dio;
  final Dio _dio;

  /// `GET /api/v1/admin/agent-config/repo-preview?repo=<full>&provider=<p>` —
  /// read ONE repo's portable config live from git. Read-only; per-user
  /// isolated server-side (rides the active user's provider token).
  Future<RepoConfigPreviewResult> previewRepoConfig({
    required String baseUrl,
    required String repo,
    required String provider,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const RepoConfigPreviewError('Server URL is not configured.');
    }
    final trimmed = repo.trim();
    if (trimmed.isEmpty) {
      return const RepoConfigPreviewError('Repo name is empty.');
    }
    final url = '$normalized/api/v1/admin/agent-config/repo-preview';
    try {
      final response = await _dio.get<dynamic>(
        url,
        queryParameters: <String, Object>{
          'repo': trimmed,
          'provider': provider.trim().isEmpty ? 'github' : provider.trim(),
        },
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          // The server may stream a tarball + classify, so allow headroom.
          receiveTimeout: const Duration(seconds: 40),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401) return const RepoConfigPreviewUnauthorized();
      if (code == 403) {
        return RepoConfigPreviewProviderNotConnected(
          _extractDetail(response.data) ??
              'Reconnect your Git provider, then try again.',
        );
      }
      if (code < 200 || code >= 300) {
        return RepoConfigPreviewError(
          _extractDetail(response.data) ?? 'Server replied HTTP $code.',
        );
      }
      final body = response.data;
      if (body is! Map) {
        return const RepoConfigPreviewError('Bad response shape.');
      }
      return RepoConfigPreviewOk(
        RepoConfigPreview.fromJson(
          body,
          fallbackRepo: trimmed,
          fallbackProvider: provider,
        ),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const RepoConfigPreviewError('Request cancelled.');
      }
      return RepoConfigPreviewError(e.message ?? 'Network error.');
    }
  }

  /// POST the same `/sync` endpoint as [sync], but parse the response into
  /// the §7.4/§7.5 [ImportResult] shape so the repo-picker flow (tracker
  /// T21) can render the shared T9 [ImportResultSummary].
  ///
  /// [conversationId] (optional) is the preferred transport: the server
  /// stages files out of that conversation's sandbox instead of reading a
  /// server-local path. Omitted from the body when null so old servers
  /// (and explicit user-typed paths) keep the legacy repo_path behaviour.
  Future<RepoImportResult> syncImport({
    required String baseUrl,
    required String repoPath,
    String? conversationId,
    bool dryRun = false,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const RepoImportError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/admin/agent-config/sync';
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: _syncBody(
          repoPath: repoPath,
          conversationId: conversationId,
          dryRun: dryRun,
        ),
        cancelToken: cancelToken,
        options: Options(
          contentType: 'application/json',
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const RepoImportUnauthorized();
      if (code < 200 || code >= 300) {
        final detail = _extractDetail(response.data);
        if (detail != null && detail.isNotEmpty) {
          return RepoImportError(detail);
        }
        return RepoImportError('Server replied HTTP $code.');
      }
      final body = response.data;
      if (body is! Map) return const RepoImportError('Bad response shape.');
      return RepoImportOk(ImportResult.fromJson(body));
    } on DioException catch (e) {
      return RepoImportError(e.message ?? 'Network error.');
    }
  }

  /// [conversationId] (optional) — see [syncImport]'s doc. When non-null
  /// the body carries `conversation_id` so a new server can stage files
  /// from that conversation's sandbox; when null the key is OMITTED
  /// entirely (legacy repo_path-only body, byte-identical to before).
  Future<SyncAgentConfigResult> sync({
    required String baseUrl,
    required String repoPath,
    String? conversationId,
    bool dryRun = false,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SyncAgentConfigError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/admin/agent-config/sync';
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: _syncBody(
          repoPath: repoPath,
          conversationId: conversationId,
          dryRun: dryRun,
        ),
        cancelToken: cancelToken,
        options: Options(
          contentType: 'application/json',
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const SyncAgentConfigUnauthorized();
      if (code < 200 || code >= 300) {
        // FastAPI wraps every HTTPException as `{"detail": "..."}`. Pull
        // the server's actual message out so the user sees something
        // actionable (e.g. "repo_path must be under one of [...]") instead
        // of a bare "HTTP 400". Falls back to the status-code message when
        // the body has no detail string.
        final detail = _extractDetail(response.data);
        if (detail != null && detail.isNotEmpty) {
          return SyncAgentConfigError(detail);
        }
        return SyncAgentConfigError('Server replied HTTP $code.');
      }
      final body = response.data;
      if (body is! Map) return const SyncAgentConfigError('Bad response shape.');
      return SyncAgentConfigOk(_parse(body));
    } on DioException catch (e) {
      return SyncAgentConfigError(e.message ?? 'Network error.');
    }
  }

  /// Build the POST body shared by [sync] and [syncImport].
  ///
  /// Contract (must match the server router EXACTLY):
  ///   - `repo_path` — string, still REQUIRED for back-compat
  ///   - `conversation_id` — uuid string, or omitted
  ///   - `dry_run` — bool
  ///
  /// `conversation_id` is omitted — not null — when absent, so old
  /// servers see the byte-identical legacy body.
  static Map<String, Object> _syncBody({
    required String repoPath,
    required String? conversationId,
    required bool dryRun,
  }) {
    return <String, Object>{
      'repo_path': repoPath,
      'conversation_id': ?conversationId,
      'dry_run': dryRun,
    };
  }

  /// FastAPI's `HTTPException(status_code, detail)` serialises as
  /// `{"detail": <string-or-list-or-dict>}`. Most GoCode handlers
  /// pass a plain string so we surface that verbatim; if the server
  /// ever escalates to the dict shape (e.g. Pydantic 422 validation
  /// errors with `[{loc:..., msg:...}]`), we render a best-effort
  /// flattening so the user sees something useful.
  static String? _extractDetail(Object? data) {
    if (data is! Map) return null;
    final detail = data['detail'];
    if (detail is String) return detail;
    if (detail is List) {
      final parts = <String>[];
      for (final item in detail) {
        if (item is String) {
          parts.add(item);
        } else if (item is Map) {
          final msg = item['msg'];
          if (msg is String) parts.add(msg);
        }
      }
      if (parts.isNotEmpty) return parts.join('; ');
    }
    return null;
  }

  /// Mirrors [McpService.getServers] — GET against the
  /// `last-sync-status` endpoint, parsing the same shape returned by
  /// the POST. Returns [LastSyncStatusNever] when the server reports
  /// 404 (no sync has ever run for this user).
  Future<LastSyncStatusResult> getLastSyncStatus({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const LastSyncStatusError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/admin/agent-config/last-sync-status';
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
      if (code == 401 || code == 403) return const LastSyncStatusUnauthorized();
      if (code == 404) return const LastSyncStatusNever();
      if (code < 200 || code >= 300) {
        return LastSyncStatusError('Server replied HTTP $code.');
      }
      final body = response.data;
      if (body is! Map) return const LastSyncStatusError('Bad response shape.');
      return LastSyncStatusOk(_parse(body));
    } on DioException catch (e) {
      return LastSyncStatusError(e.message ?? 'Network error.');
    }
  }

  /// Issue `DELETE .../last-sync-status` to clear the per-user persisted
  /// sync status (the stale/failed record that `/last-sync-status` would
  /// otherwise replay forever). Mirrors [getLastSyncStatus] — same auth
  /// interceptor + result sealed types. The server returns the zeroed
  /// "never-synced" shape (all counts 0, empty errors, null timestamp);
  /// rather than parse that into a zero-filled [LastSyncStatusOk] we map
  /// a successful clear straight to [LastSyncStatusNever] so the screen
  /// drops to its empty state instead of rendering zero-count cards. A
  /// 404 (file already gone) is likewise [LastSyncStatusNever] — clearing
  /// an absent status is a no-op success.
  Future<LastSyncStatusResult> clearLastSyncStatus({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const LastSyncStatusError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/admin/agent-config/last-sync-status';
    try {
      final response = await _dio.delete<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const LastSyncStatusUnauthorized();
      if (code == 404) return const LastSyncStatusNever();
      // 405 = old server image without the DELETE endpoint. Fall back to a
      // graceful local-only clear so the user isn't stuck on the "Errors: N"
      // state. The status will be properly cleared server-side once the
      // overlay is redeployed (T3.5 / HUMAN-NEEDED in report).
      if (code == 405) return const LastSyncStatus405LocalClear();
      if (code < 200 || code >= 300) {
        return LastSyncStatusError('Server replied HTTP $code.');
      }
      return const LastSyncStatusNever();
    } on DioException catch (e) {
      return LastSyncStatusError(e.message ?? 'Network error.');
    }
  }

  static AgentConfigSyncResult _parse(Map<dynamic, dynamic> body) {
    int intOr(Object? v, int fallback) => v is int ? v : fallback;
    final synced = body['synced'] is Map ? body['synced'] as Map : const {};
    final skipped = body['skipped'] is Map ? body['skipped'] as Map : const {};
    // Lenient string-list extraction shared by `errors` and
    // `portability_warnings`: non-list → empty, non-string entries
    // dropped. Old servers omit `portability_warnings` entirely.
    List<String> stringsOf(Object? raw) {
      final out = <String>[];
      if (raw is List) {
        for (final e in raw) {
          if (e is String) out.add(e);
        }
      }
      return List<String>.unmodifiable(out);
    }

    return AgentConfigSyncResult(
      syncedRules: intOr(synced['rules'], 0),
      syncedSkills: intOr(synced['skills'], 0),
      syncedMcpServers: intOr(synced['mcp_servers'], 0),
      skippedDuplicates: intOr(skipped['duplicate'], 0),
      skippedNonPortable: intOr(skipped['non_portable'], 0),
      errors: stringsOf(body['errors']),
      portabilityWarnings: stringsOf(body['portability_warnings']),
      timestampIso: body['timestamp'] is String ? body['timestamp'] as String : null,
    );
  }
}

final agentConfigSyncServiceProvider = Provider<AgentConfigSyncService>((ref) {
  return AgentConfigSyncService(dio: ref.watch(authenticatedDioProvider));
});
