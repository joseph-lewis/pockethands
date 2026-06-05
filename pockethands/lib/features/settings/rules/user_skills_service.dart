// Thin client for the `/api/v1/user-skills/` endpoint family — the
// M6 "Rules tab — Global side" tracker line (PRD §7.7 Rules tab) and
// the server patch §5.2.
//
// Three endpoints, all PRD §5.2:
//
//   - `GET /api/v1/user-skills`
//       Returns `[{ name, content, triggers }]` — one entry per
//       markdown file in the active user's `~/.openhands/microagents/`
//       directory. `triggers` is the YAML-frontmatter trigger list
//       parsed by the server (PRD §4.7 — "Skills live in markdown
//       files with YAML frontmatter").
//
//   - `PUT /api/v1/user-skills/{name}`
//       Body: `{ "content": "..." }`. The server sanitizes the name
//       and appends `.md`. Create OR update — there's no separate
//       POST. We use this for both forms.
//
//   - `DELETE /api/v1/user-skills/{name}`
//       Remove the file. Idempotent.
//
// Per-user isolation is handled by the auth interceptor: every
// request carries the active account's JWT, and the server scopes
// the user-skills directory by `user_id` (PRD §3.6, §5.3). Two
// signed-in users on the same server never see or overwrite each
// other's rules.
//
// Why a dedicated service rather than folding into [SettingsService]:
//   - SettingsService models the `/settings` family (system prompt,
//     MCP config, …) and exposes its own typed `UserSettings` slice.
//     User-skills are a separate endpoint family at `/user-skills/`
//     with its own model — keeping them apart leaves room for the
//     M6 "MCP tab — Global side" follow-up to add yet another sibling
//     service without bloating any single file.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

/// One row of `GET /user-skills` (PRD §5.2).
@immutable
class UserSkill {
  const UserSkill({
    required this.name,
    required this.content,
    this.triggers = const <String>[],
  });

  /// Sanitized file name without the `.md` extension. The server
  /// uses this as the path parameter on PUT / DELETE.
  final String name;

  /// Raw markdown body, including any YAML frontmatter.
  final String content;

  /// Trigger keywords parsed out of the YAML frontmatter by the
  /// server. May be empty for "always-on" rules (PRD §4.7).
  final List<String> triggers;

  /// Tolerant parse — the server can return a missing `triggers`
  /// list for rules without frontmatter, and we want the client to
  /// still render those rather than throw.
  static UserSkill? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    final content = raw['content'];
    if (name is! String || name.isEmpty) return null;
    final triggers = <String>[];
    final t = raw['triggers'];
    if (t is List) {
      for (final item in t) {
        if (item is String && item.trim().isNotEmpty) {
          triggers.add(item.trim());
        }
      }
    }
    return UserSkill(
      name: name,
      content: content is String ? content : '',
      triggers: List<String>.unmodifiable(triggers),
    );
  }

  /// Lossless JSON for the offline cache (T-C7b-2b, PRD §5 T-C7). The shape
  /// mirrors `GET /user-skills` so `fromJson(toJson(x)) == x`, letting
  /// [SettingsCacheRepository] persist the global-rules list as a blob and the
  /// controller re-hydrate it offline.
  Map<String, Object?> toJson() => <String, Object?>{
        'name': name,
        'content': content,
        'triggers': List<String>.from(triggers),
      };
}

/// Result of [UserSkillsService.list].
sealed class ListUserSkillsResult {
  const ListUserSkillsResult();
}

class ListUserSkillsOk extends ListUserSkillsResult {
  const ListUserSkillsOk(this.skills);
  final List<UserSkill> skills;
}

class ListUserSkillsUnauthorized extends ListUserSkillsResult {
  const ListUserSkillsUnauthorized();
}

class ListUserSkillsError extends ListUserSkillsResult {
  const ListUserSkillsError(this.message);
  final String message;
}

/// Result of [UserSkillsService.save].
sealed class SaveUserSkillResult {
  const SaveUserSkillResult();
}

class SaveUserSkillOk extends SaveUserSkillResult {
  const SaveUserSkillOk();
}

class SaveUserSkillUnauthorized extends SaveUserSkillResult {
  const SaveUserSkillUnauthorized();
}

class SaveUserSkillError extends SaveUserSkillResult {
  const SaveUserSkillError(this.message);
  final String message;
}

/// Result of [UserSkillsService.delete].
sealed class DeleteUserSkillResult {
  const DeleteUserSkillResult();
}

class DeleteUserSkillOk extends DeleteUserSkillResult {
  const DeleteUserSkillOk();
}

class DeleteUserSkillUnauthorized extends DeleteUserSkillResult {
  const DeleteUserSkillUnauthorized();
}

class DeleteUserSkillError extends DeleteUserSkillResult {
  const DeleteUserSkillError(this.message);
  final String message;
}

class UserSkillsService {
  UserSkillsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Whitelisted characters for a skill name. The server sanitizes
  /// independently (PRD §5.2 "name is sanitized, `.md` appended"),
  /// but doing the same client-side gives an instant inline error
  /// before the PUT round-trip.
  static final RegExp _validName = RegExp(r'^[A-Za-z0-9_\-]+$');

  /// True when [name] is a valid skill name (alphanumeric, `_`, `-`).
  /// Used by the create/edit form to enable the Save button.
  static bool isValidName(String name) =>
      _validName.hasMatch(name);

  /// Hits `GET /api/v1/user-skills` and returns the parsed list.
  Future<ListUserSkillsResult> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ListUserSkillsError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/user-skills';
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
        return const ListUserSkillsUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return ListUserSkillsError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      final body = response.data;
      final out = <UserSkill>[];
      if (body is List) {
        for (final raw in body) {
          final s = UserSkill.fromJson(raw);
          if (s != null) out.add(s);
        }
      }
      // Stable alphabetical order — the server may return any order
      // depending on filesystem traversal, but the UI wants a
      // predictable list.
      out.sort((a, b) =>
          a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      return ListUserSkillsOk(List<UserSkill>.unmodifiable(out));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ListUserSkillsError('Request cancelled.');
      }
      return ListUserSkillsError(_humanize(e));
    } catch (e) {
      return ListUserSkillsError(e.toString());
    }
  }

  /// PUT `/api/v1/user-skills/{name}` with body `{ "content": "..." }`.
  /// Creates the rule if [name] is new; overwrites otherwise (PRD §5.2).
  Future<SaveUserSkillResult> save({
    required String baseUrl,
    required String name,
    required String content,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SaveUserSkillError('Server URL is not configured.');
    }
    if (!isValidName(name)) {
      return const SaveUserSkillError(
        'Name must use only letters, numbers, underscores, or hyphens.',
      );
    }
    final url = '$normalized/api/v1/user-skills/${Uri.encodeComponent(name)}';
    try {
      final response = await _dio.put<dynamic>(
        url,
        data: <String, Object>{'content': content},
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
        return const SaveUserSkillUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return SaveUserSkillError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const SaveUserSkillOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const SaveUserSkillError('Request cancelled.');
      }
      return SaveUserSkillError(_humanize(e));
    } catch (e) {
      return SaveUserSkillError(e.toString());
    }
  }

  /// DELETE `/api/v1/user-skills/{name}` (PRD §5.2 — idempotent).
  Future<DeleteUserSkillResult> delete({
    required String baseUrl,
    required String name,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const DeleteUserSkillError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/user-skills/${Uri.encodeComponent(name)}';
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
      if (code == 401 || code == 403) {
        return const DeleteUserSkillUnauthorized();
      }
      // 404 = already gone, treat as success (idempotent per PRD §5.2).
      if (code == 404) return const DeleteUserSkillOk();
      if (code < 200 || code >= 300) {
        return DeleteUserSkillError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const DeleteUserSkillOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const DeleteUserSkillError('Request cancelled.');
      }
      return DeleteUserSkillError(_humanize(e));
    } catch (e) {
      return DeleteUserSkillError(e.toString());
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

/// Riverpod-injectable singleton — built on top of
/// [authenticatedDioProvider] so requests automatically carry the
/// active account's JWT (PRD §3.6).
final userSkillsServiceProvider = Provider<UserSkillsService>((ref) {
  return UserSkillsService(dio: ref.watch(authenticatedDioProvider));
});
