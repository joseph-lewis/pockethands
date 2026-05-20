// Thin read-only client for `GET /api/v1/app-conversations/{id}/skills`
// — the M6 "Rules tab — Project side (read-only via
// `/app-conversations/{id}/skills`)" tracker line, and PRD §4.7 +
// §7.7 "Rules tab (skills)":
//
//   > GET /app-conversations/{id}/skills
//   > List ALL skills active for a specific conversation
//   > (global + user + repo + sub-repo).
//
// The endpoint returns every skill that the agent has loaded for a
// particular conversation. The PRD's "Project tab" is a read-only
// viewer of this list, scoped to the repo-loaded entries
// (`.openhands/microagents/*.md` inside the cloned repo). We keep
// the parse tolerant — the server's response shape has evolved a
// few times in OpenHands main — and we tag each row with a
// best-guess [SkillScope] so the screen can group them.
//
// Per-user isolation is the auth interceptor's job (PRD §3.6): the
// conversation id is opaque, but `user_id` namespacing on the server
// guarantees that asking for someone else's conversation will return
// 404 / 403, never another user's skills.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

/// Where a skill lives on disk. The PRD calls these out by name
/// (PRD §4.7):
///
///   - `~/.openhands/microagents/`       → [global]
///   - `<repo>/.openhands/microagents/`  → [repo]
///   - sub-repo / org-level entries      → [other]
///
/// The server uses a handful of vocabulary words for the same idea
/// (`type`, `source`, `kind`, `scope`, …). We normalize all of them
/// into this enum and fall back to [SkillScope.other] when the field
/// is missing or unrecognized so the UI never throws.
enum SkillScope {
  /// User-global rule (`~/.openhands/microagents/*.md`). Editable
  /// via the Global Rules tab; here it's listed for context only.
  global,

  /// Repo-loaded rule (`<repo>/.openhands/microagents/*.md`). This
  /// is what the Project tab actually wants to render.
  repo,

  /// Anything else the server reports — org-level skills, hard-coded
  /// system skills, etc. Surfaced under a small "Other" group so the
  /// user can still see "everything the agent is following right now".
  other,
}

/// One row of `GET /app-conversations/{id}/skills`.
@immutable
class ConversationSkill {
  const ConversationSkill({
    required this.name,
    required this.content,
    required this.scope,
    this.triggers = const <String>[],
    this.sourcePath,
  });

  /// Display name — the basename of the markdown file, without
  /// `.md`. We strip the extension defensively in case the server
  /// keeps it on the wire.
  final String name;

  /// Raw markdown body, including any YAML frontmatter. May be
  /// empty if the server elected to omit content for size reasons.
  final String content;

  /// Best-guess scope (global / repo / other) — see [SkillScope].
  final SkillScope scope;

  /// Trigger keywords parsed by the server. Empty for "always-on"
  /// rules.
  final List<String> triggers;

  /// Optional source path the server reports (e.g.
  /// `/workspace/.openhands/microagents/style.md`). Surfaced in the
  /// detail row when present so the user can SSH to edit if needed.
  final String? sourcePath;

  /// Tolerant parse — the server returns JSON shapes that vary by
  /// version. Returns `null` for entries we can't make any sense of
  /// (missing name) so the caller can drop them silently.
  static ConversationSkill? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final nameRaw = raw['name'] ?? raw['filename'] ?? raw['file'];
    if (nameRaw is! String || nameRaw.trim().isEmpty) return null;
    var name = nameRaw.trim();
    if (name.toLowerCase().endsWith('.md')) {
      name = name.substring(0, name.length - 3);
    }

    final contentRaw = raw['content'] ?? raw['body'] ?? raw['markdown'];
    final content = contentRaw is String ? contentRaw : '';

    final triggers = <String>[];
    final t = raw['triggers'];
    if (t is List) {
      for (final item in t) {
        if (item is String && item.trim().isNotEmpty) {
          triggers.add(item.trim());
        }
      }
    }

    final pathRaw =
        raw['source_path'] ?? raw['path'] ?? raw['source'] ?? raw['file_path'];
    final sourcePath = pathRaw is String && pathRaw.trim().isNotEmpty
        ? pathRaw.trim()
        : null;

    return ConversationSkill(
      name: name,
      content: content,
      scope: _scopeFor(raw, sourcePath),
      triggers: List<String>.unmodifiable(triggers),
      sourcePath: sourcePath,
    );
  }

  /// Heuristic scope classifier. Looks at the server's `scope` /
  /// `type` / `source` fields first, then falls back to the
  /// [sourcePath] heuristic ("does it sit under a home dir or under
  /// a workspace?"). Anything we can't classify lands in
  /// [SkillScope.other] so the UI still renders it.
  static SkillScope _scopeFor(Map raw, String? sourcePath) {
    final hints = <String>[];
    for (final key in const ['scope', 'type', 'source', 'kind', 'location']) {
      final v = raw[key];
      if (v is String && v.isNotEmpty) hints.add(v.toLowerCase());
    }
    for (final h in hints) {
      if (h.contains('repo') || h.contains('project') ||
          h.contains('workspace')) {
        return SkillScope.repo;
      }
      if (h.contains('user') || h.contains('global')) {
        return SkillScope.global;
      }
    }
    if (sourcePath != null) {
      final p = sourcePath.toLowerCase();
      // `~/.openhands/microagents/...` or absolute `/home/.../.openhands/...`
      // → user-global. The workspace path (`/workspace/.openhands/...`
      // by OpenHands convention) → repo.
      if (p.contains('/workspace/') || p.startsWith('workspace/')) {
        return SkillScope.repo;
      }
      if (p.contains('/.openhands/microagents/')) {
        // Not in /workspace and inside `.openhands/microagents/` →
        // almost certainly the user-global dir.
        return SkillScope.global;
      }
    }
    return SkillScope.other;
  }
}

/// Result of [ConversationSkillsService.list].
sealed class ListConversationSkillsResult {
  const ListConversationSkillsResult();
}

class ListConversationSkillsOk extends ListConversationSkillsResult {
  const ListConversationSkillsOk(this.skills);
  final List<ConversationSkill> skills;
}

class ListConversationSkillsUnauthorized
    extends ListConversationSkillsResult {
  const ListConversationSkillsUnauthorized();
}

class ListConversationSkillsNotFound extends ListConversationSkillsResult {
  const ListConversationSkillsNotFound();
}

class ListConversationSkillsError extends ListConversationSkillsResult {
  const ListConversationSkillsError(this.message);
  final String message;
}

class ConversationSkillsService {
  ConversationSkillsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Hits `GET /api/v1/app-conversations/{id}/skills` and returns
  /// the parsed list. Stable order: repo skills first (alphabetical
  /// by name), then global, then other.
  Future<ListConversationSkillsResult> list({
    required String baseUrl,
    required String conversationId,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ListConversationSkillsError(
        'Server URL is not configured.',
      );
    }
    if (conversationId.trim().isEmpty) {
      return const ListConversationSkillsError(
        'Conversation id is required.',
      );
    }
    final url =
        '$normalized/api/v1/app-conversations/${Uri.encodeComponent(conversationId)}/skills';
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
        return const ListConversationSkillsUnauthorized();
      }
      if (code == 404) {
        return const ListConversationSkillsNotFound();
      }
      if (code < 200 || code >= 300) {
        return ListConversationSkillsError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }

      final body = response.data;
      // Accept either a bare list or a `{skills: [...]}` envelope.
      List<dynamic> rawList;
      if (body is List) {
        rawList = body;
      } else if (body is Map && body['skills'] is List) {
        rawList = body['skills'] as List;
      } else if (body is Map && body['items'] is List) {
        rawList = body['items'] as List;
      } else {
        rawList = const [];
      }

      final out = <ConversationSkill>[];
      for (final raw in rawList) {
        final s = ConversationSkill.fromJson(raw);
        if (s != null) out.add(s);
      }
      out.sort((a, b) {
        final byScope = _scopeOrder(a.scope).compareTo(_scopeOrder(b.scope));
        if (byScope != 0) return byScope;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      return ListConversationSkillsOk(
        List<ConversationSkill>.unmodifiable(out),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ListConversationSkillsError('Request cancelled.');
      }
      return ListConversationSkillsError(_humanize(e));
    } catch (e) {
      return ListConversationSkillsError(e.toString());
    }
  }

  /// repo (the headliner for the Project tab) → global → other.
  static int _scopeOrder(SkillScope s) {
    switch (s) {
      case SkillScope.repo:
        return 0;
      case SkillScope.global:
        return 1;
      case SkillScope.other:
        return 2;
    }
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

/// Riverpod-injectable singleton built on the authenticated dio so
/// requests automatically carry the active account's JWT (PRD §3.6).
final conversationSkillsServiceProvider =
    Provider<ConversationSkillsService>((ref) {
  return ConversationSkillsService(
    dio: ref.watch(authenticatedDioProvider),
  );
});
