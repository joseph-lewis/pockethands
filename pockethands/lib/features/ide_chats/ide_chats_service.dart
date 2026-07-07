// Thin client for the `/api/v1/ide-chats` endpoints (FUTURE_PRD_IDE_CHAT_LINK).
//
// This is the app side of the optional `@trygocode/sync` companion: a read-only
// viewer over the IDE chat transcripts the companion uploaded from the user's
// computer, plus the universal opt-in gate (`ideChatSync.enabled`) the toggle
// in Notify settings reads/writes.
//
// Endpoints (all JWT-authed for the app; the upload path is CLI-only):
//   - GET  /api/v1/ide-chats            list the caller's synced chats
//   - GET  /api/v1/ide-chats/{id}       read one transcript (read-only)
//   - DELETE /api/v1/ide-chats/{id}     "delete my synced chats" control
//   - GET  /api/v1/ide-chats/settings   read the opt-in gate
//   - PUT  /api/v1/ide-chats/settings   set the opt-in gate (cross-device)
//
// Per-user isolation is enforced server-side: every request carries the active
// account's JWT via the AuthInterceptor on [authenticatedDioProvider]; a
// cross-user read is invisible (404). The client never supplies a user_id.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';

/// One message in a synced IDE transcript (verbatim markdown, read-only).
@immutable
class IdeChatMessage {
  const IdeChatMessage({required this.role, required this.content, this.ts});

  /// `user` | `assistant` | `system` | `tool`.
  final String role;

  /// Verbatim markdown content exactly as the IDE stored it.
  final String content;

  /// Optional ISO timestamp.
  final String? ts;

  factory IdeChatMessage.fromJson(Map<String, dynamic> json) => IdeChatMessage(
        role: (json['role'] as String?) ?? 'assistant',
        content: (json['content'] as String?) ?? '',
        ts: json['ts'] as String?,
      );

  /// Round-trips through [fromJson] — used to persist the transcript in the
  /// on-device [IdeChatCache] (D4.1 offline / instant-resume).
  Map<String, dynamic> toJson() => <String, dynamic>{
        'role': role,
        'content': content,
        if (ts != null) 'ts': ts,
      };
}

/// A summary row in the IDE-chats list.
@immutable
class IdeChatSummary {
  const IdeChatSummary({
    required this.externalChatId,
    required this.source,
    required this.status,
    required this.messageCount,
    this.project,
    this.title,
    this.updatedAt,
    this.autopilot = false,
    this.repoKey,
    this.repoLabel,
    this.branch,
  });

  final String externalChatId;
  final String source;
  final String status;
  final int messageCount;
  final String? project;
  final String? title;
  final DateTime? updatedAt;
  final bool autopilot;
  final String? repoKey;
  final String? repoLabel;
  final String? branch;

  factory IdeChatSummary.fromJson(Map<String, dynamic> json) {
    DateTime? parse(Object? v) =>
        v is String ? DateTime.tryParse(v)?.toLocal() : null;
    return IdeChatSummary(
      externalChatId: (json['external_chat_id'] as String?) ?? '',
      source: (json['source'] as String?) ?? '',
      status: (json['status'] as String?) ?? 'finished',
      messageCount: (json['message_count'] as num?)?.toInt() ?? 0,
      project: json['project'] as String?,
      title: json['title'] as String?,
      updatedAt: parse(json['updated_at']),
      autopilot: (json['autopilot'] as bool?) ?? false,
      repoKey: json['repo_key'] as String?,
      repoLabel: json['repo_label'] as String?,
      branch: json['branch'] as String?,
    );
  }
}

/// The full transcript detail for the read-only viewer.
@immutable
class IdeChatDetail {
  const IdeChatDetail({
    required this.externalChatId,
    required this.source,
    required this.status,
    required this.messages,
    this.project,
    this.title,
    this.workspacePath,
    this.updatedAt,
    this.autopilot = false,
    this.repoKey,
    this.repoLabel,
    this.gitProvider,
    this.branch,
    this.synced,
  });

  final String externalChatId;
  final String source;
  final String status;
  final List<IdeChatMessage> messages;
  final String? project;
  final String? title;
  final String? workspacePath;
  final DateTime? updatedAt;
  final bool autopilot;
  final String? repoKey;
  final String? repoLabel;
  final String? gitProvider;
  final String? branch;
  final bool? synced;

  /// Whether this chat can auto-resolve its repo in the "Continue in GoCode" flow.
  ///
  /// Returns true only when:
  /// - `synced` is true (derived from a real `origin` remote), AND
  /// - `repoLabel` is non-empty (the friendly owner/repo name).
  ///
  /// When true, the Continue flow can skip the repo picker and directly
  /// match against the user's linked repos.
  bool get canAutoResolveRepo =>
      synced == true && (repoLabel?.isNotEmpty ?? false);

  factory IdeChatDetail.fromJson(Map<String, dynamic> json) {
    DateTime? parse(Object? v) =>
        v is String ? DateTime.tryParse(v)?.toLocal() : null;
    final rawMessages = json['messages'];
    return IdeChatDetail(
      externalChatId: (json['external_chat_id'] as String?) ?? '',
      source: (json['source'] as String?) ?? '',
      status: (json['status'] as String?) ?? 'finished',
      messages: [
        if (rawMessages is List)
          for (final m in rawMessages)
            if (m is Map<String, dynamic>) IdeChatMessage.fromJson(m),
      ],
      project: json['project'] as String?,
      title: json['title'] as String?,
      workspacePath: json['workspace_path'] as String?,
      updatedAt: parse(json['updated_at']),
      autopilot: (json['autopilot'] as bool?) ?? false,
      repoKey: json['repo_key'] as String?,
      repoLabel: json['repo_label'] as String?,
      gitProvider: json['git_provider'] as String?,
      branch: json['branch'] as String?,
      synced: json['synced'] as bool?,
    );
  }

  /// Round-trips through [fromJson] (same snake_case wire keys the server uses)
  /// — used to persist the full transcript in the on-device [IdeChatCache] so a
  /// previously-opened IDE chat previews instantly and works OFFLINE (D4.1).
  Map<String, dynamic> toJson() => <String, dynamic>{
        'external_chat_id': externalChatId,
        'source': source,
        'status': status,
        'messages': [for (final m in messages) m.toJson()],
        if (project != null) 'project': project,
        if (title != null) 'title': title,
        if (workspacePath != null) 'workspace_path': workspacePath,
        if (updatedAt != null) 'updated_at': updatedAt!.toIso8601String(),
        'autopilot': autopilot,
        if (repoKey != null) 'repo_key': repoKey,
        if (repoLabel != null) 'repo_label': repoLabel,
        if (gitProvider != null) 'git_provider': gitProvider,
        if (branch != null) 'branch': branch,
        if (synced != null) 'synced': synced,
      };
}

/// Result of a list call.
sealed class IdeChatsListResult {
  const IdeChatsListResult();
}

class IdeChatsListOk extends IdeChatsListResult {
  const IdeChatsListOk(this.chats);
  final List<IdeChatSummary> chats;
}

class IdeChatsListUnauthorized extends IdeChatsListResult {
  const IdeChatsListUnauthorized();
}

class IdeChatsListError extends IdeChatsListResult {
  const IdeChatsListError(this.message);
  final String message;
}

/// Result of a detail call.
sealed class IdeChatDetailResult {
  const IdeChatDetailResult();
}

class IdeChatDetailOk extends IdeChatDetailResult {
  const IdeChatDetailOk(this.detail);
  final IdeChatDetail detail;
}

class IdeChatDetailNotFound extends IdeChatDetailResult {
  const IdeChatDetailNotFound();
}

class IdeChatDetailError extends IdeChatDetailResult {
  const IdeChatDetailError(this.message);
  final String message;
}

class IdeChatsService {
  IdeChatsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// `GET /api/v1/ide-chats` — list the caller's synced IDE chats.
  /// Optionally filter by `repo_key` (e.g. to show chats for a specific project).
  Future<IdeChatsListResult> listChats({
    required String baseUrl,
    String? repoKey,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const IdeChatsListError('Server URL is not configured.');
    }
    try {
      final url = repoKey == null || repoKey.isEmpty
          ? '$normalized/api/v1/ide-chats'
          : '$normalized/api/v1/ide-chats?repo_key=$repoKey';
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
      if (code == 401 || code == 403) return const IdeChatsListUnauthorized();
      if (code < 200 || code >= 300) {
        return IdeChatsListError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      final data = response.data;
      final list = data is List ? data : const <dynamic>[];
      return IdeChatsListOk([
        for (final item in list)
          if (item is Map<String, dynamic>) IdeChatSummary.fromJson(item),
      ]);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const IdeChatsListError('Request cancelled.');
      }
      return IdeChatsListError(_humanize(e));
    } catch (e) {
      return IdeChatsListError(e.toString());
    }
  }

  /// `GET /api/v1/ide-chats/{id}` — read one transcript.
  Future<IdeChatDetailResult> getChat({
    required String baseUrl,
    required String externalChatId,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const IdeChatDetailError('Server URL is not configured.');
    }
    if (externalChatId.isEmpty) {
      return const IdeChatDetailError('Missing chat id.');
    }
    try {
      final response = await _dio.get<dynamic>(
        '$normalized/api/v1/ide-chats/$externalChatId',
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 404) return const IdeChatDetailNotFound();
      if (code < 200 || code >= 300) {
        return IdeChatDetailError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      final data = response.data;
      if (data is! Map<String, dynamic>) {
        return const IdeChatDetailError('Unexpected response from server.');
      }
      return IdeChatDetailOk(IdeChatDetail.fromJson(data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const IdeChatDetailError('Request cancelled.');
      }
      return IdeChatDetailError(_humanize(e));
    } catch (e) {
      return IdeChatDetailError(e.toString());
    }
  }

  /// `DELETE /api/v1/ide-chats/{id}` — "delete my synced chats" control.
  /// A 404 is treated as success (already gone — desired end-state holds).
  Future<bool> deleteChat({
    required String baseUrl,
    required String externalChatId,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null || externalChatId.isEmpty) return false;
    try {
      final response = await _dio.delete<dynamic>(
        '$normalized/api/v1/ide-chats/$externalChatId',
        cancelToken: cancelToken,
        options: Options(validateStatus: (_) => true),
      );
      final code = response.statusCode ?? 0;
      return code == 404 || (code >= 200 && code < 300);
    } catch (_) {
      return false;
    }
  }

  /// `GET /api/v1/ide-chats/settings` — read the opt-in gate (default false).
  Future<bool> getSyncEnabled({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) return false;
    try {
      final response = await _dio.get<dynamic>(
        '$normalized/api/v1/ide-chats/settings',
        cancelToken: cancelToken,
        options: Options(validateStatus: (_) => true),
      );
      final data = response.data;
      if (data is Map && data['enabled'] == true) return true;
      return false;
    } catch (_) {
      return false;
    }
  }

  /// `PUT /api/v1/ide-chats/settings` — set the opt-in gate (cross-device).
  /// Returns the new value the server confirmed, or the requested value on a
  /// best-effort failure (the caller re-reads on next load).
  Future<bool> setSyncEnabled({
    required String baseUrl,
    required bool enabled,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) return enabled;
    try {
      final response = await _dio.put<dynamic>(
        '$normalized/api/v1/ide-chats/settings',
        data: {'enabled': enabled},
        cancelToken: cancelToken,
        options: Options(
          contentType: 'application/json',
          validateStatus: (_) => true,
        ),
      );
      final data = response.data;
      if (data is Map && data['enabled'] is bool) return data['enabled'] as bool;
      return enabled;
    } catch (_) {
      return enabled;
    }
  }

  static String? _extractServerMessage(Object? data) {
    if (data is Map) {
      final detail = data['detail'] ?? data['message'] ?? data['error'];
      if (detail is String && detail.trim().isNotEmpty) return detail.trim();
    }
    return null;
  }

  static String _humanize(DioException e) {
    return switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout =>
        'The server took too long to respond.',
      DioExceptionType.connectionError =>
        'Could not reach the server. Check your connection.',
      _ => _extractServerMessage(e.response?.data) ??
          'Network error: ${e.message ?? e.type.name}.',
    };
  }
}

final ideChatsServiceProvider = Provider<IdeChatsService>((ref) {
  return IdeChatsService(dio: ref.watch(authenticatedDioProvider));
});

/// Home-surface provider (T-N4 / FUTURE_PRD_IDE_CHAT_LINK): the signed-in
/// account's synced IDE chats, for inclusion in the home "Recent chats" list.
///
/// Fails SAFE — any unauthorized / error / network hiccup resolves to an EMPTY
/// list rather than throwing, so a synced-fetch problem can NEVER break the home
/// screen (the synced rows are purely additive, badged read-only). Keyed by
/// `baseUrl`; per-user isolation is enforced server-side via the active
/// account's JWT on [authenticatedDioProvider] (a cross-user read is invisible).
final homeSyncedIdeChatsProvider =
    FutureProvider.autoDispose.family<List<IdeChatSummary>, String>(
  (ref, baseUrl) async {
    final result =
        await ref.watch(ideChatsServiceProvider).listChats(baseUrl: baseUrl);
    return switch (result) {
      IdeChatsListOk(:final chats) => chats,
      _ => const <IdeChatSummary>[],
    };
  },
);

/// Project-detail provider: synced IDE chats filtered by repo_key.
/// Used by ProjectDetailScreen to show "Synced IDE chats" section.
///
/// Keyed by `(baseUrl, repoKey)`. Fails safe (empty list) on any error.
/// Per-user isolation enforced server-side via JWT.
final projectSyncedIdeChatsProvider = FutureProvider.autoDispose
    .family<List<IdeChatSummary>, ({String baseUrl, String repoKey})>(
  (ref, params) async {
    final result = await ref.watch(ideChatsServiceProvider).listChats(
          baseUrl: params.baseUrl,
          repoKey: params.repoKey,
        );
    return switch (result) {
      IdeChatsListOk(:final chats) => chats,
      _ => const <IdeChatSummary>[],
    };
  },
);
