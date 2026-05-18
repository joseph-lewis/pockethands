// Thin client for the `/api/v1/settings` endpoint family — currently
// scoped to the M6 "System prompt tab" tracker line (PRD §7.7) and the
// server patch §5.1 (`global_system_prompt` field on the Settings model).
//
// Two endpoints, both PRD §4.1:
//
//   - `GET /api/v1/settings`
//       Returns the full `GETSettingsModel`. API keys come back as
//       `*_set: bool` so the value itself never leaves the server.
//       For the system-prompt tab we only read `global_system_prompt`
//       (string or null when the user hasn't set one yet).
//
//   - `POST /api/v1/settings`
//       Partial diff update. The PRD §4.1 row says:
//         "Use `agent_settings_diff.llm = { ... }` to change the
//          default LLM."
//       The same deep-merge mechanism is what §5.1 reuses for the
//       global_system_prompt field — we send
//         `{ "agent_settings_diff": { "global_system_prompt": "..." } }`
//       and the server replaces the field. The auth interceptor scopes
//       the write to the signed-in user (PRD §3.6).
//
// Per-user isolation is handled by the auth interceptor: every request
// carries the active account's JWT, and the server namespaces settings
// by the GitHub user_id (PRD §3.6, §5.3).
//
// Why a new service rather than extending [ProfilesService]:
//   - ProfilesService is scoped to `/settings/profiles/...` (the
//     CRUD endpoints), and its name already documents that scope in
//     the chat-screen model badge. The bare `/settings` endpoint
//     covers a different surface (system prompt, MCP config, theme,
//     etc.) so it earns its own file. Future M6 tabs (Rules global,
//     MCP global) will reuse this service.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

/// Slice of `GET /settings` the M6 System-prompt tab cares about.
/// We deliberately do NOT model the whole `GETSettingsModel` — other
/// tabs will add their own slices to this class (or new sibling
/// classes) as they land.
@immutable
class UserSettings {
  const UserSettings({this.globalSystemPrompt});

  /// Server patch §5.1 — user-defined prompt prefix prepended to every
  /// new conversation. Null/empty means "no global prefix".
  final String? globalSystemPrompt;

  /// Parse the body of `GET /api/v1/settings`. The PRD describes the
  /// response as `GETSettingsModel` and §5.1 adds `global_system_prompt`
  /// at the top level of that model. We also tolerate a `null` or
  /// missing field for forwards-compatibility (older OpenHands builds
  /// that don't have the §5.1 patch applied yet — they just return
  /// nothing for the field, and the screen renders as if the user
  /// hasn't typed anything).
  static UserSettings fromJson(Object? raw) {
    if (raw is! Map) return const UserSettings();
    final v = raw['global_system_prompt'];
    if (v is String) {
      return UserSettings(globalSystemPrompt: v);
    }
    return const UserSettings();
  }
}

/// Outcome of [SettingsService.getSettings].
sealed class GetSettingsResult {
  const GetSettingsResult();
}

class GetSettingsOk extends GetSettingsResult {
  const GetSettingsOk(this.settings);
  final UserSettings settings;
}

class GetSettingsUnauthorized extends GetSettingsResult {
  const GetSettingsUnauthorized();
}

class GetSettingsError extends GetSettingsResult {
  const GetSettingsError(this.message);
  final String message;
}

/// Outcome of [SettingsService.saveGlobalSystemPrompt].
sealed class SaveSettingsResult {
  const SaveSettingsResult();
}

class SaveSettingsOk extends SaveSettingsResult {
  const SaveSettingsOk();
}

class SaveSettingsUnauthorized extends SaveSettingsResult {
  const SaveSettingsUnauthorized();
}

class SaveSettingsError extends SaveSettingsResult {
  const SaveSettingsError(this.message);
  final String message;
}

class SettingsService {
  SettingsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Hits `GET /api/v1/settings` and projects the response down to
  /// the slice this codebase cares about today ([UserSettings]).
  Future<GetSettingsResult> getSettings({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GetSettingsError('Server URL is not configured.');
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
        return const GetSettingsUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return GetSettingsError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return GetSettingsOk(UserSettings.fromJson(response.data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const GetSettingsError('Request cancelled.');
      }
      return GetSettingsError(_humanize(e));
    } catch (e) {
      return GetSettingsError(e.toString());
    }
  }

  /// Hits `POST /api/v1/settings` with
  ///   `{ "agent_settings_diff": { "global_system_prompt": "<value>" } }`
  /// per PRD §4.1's deep-merge mechanism + §5.1's added field.
  ///
  /// An empty-string [value] clears the prompt on the server — that's
  /// the "leave blank to skip" behaviour the PRD §7.7 spec describes.
  /// We always send the field (even when empty) so the server knows
  /// the user explicitly cleared it, vs. omitting it which would leave
  /// the existing value intact under deep-merge semantics.
  Future<SaveSettingsResult> saveGlobalSystemPrompt({
    required String baseUrl,
    required String value,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SaveSettingsError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/settings';
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: <String, Object>{
          'agent_settings_diff': <String, Object>{
            'global_system_prompt': value,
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
        return const SaveSettingsUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return SaveSettingsError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const SaveSettingsOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const SaveSettingsError('Request cancelled.');
      }
      return SaveSettingsError(_humanize(e));
    } catch (e) {
      return SaveSettingsError(e.toString());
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
final settingsServiceProvider = Provider<SettingsService>((ref) {
  return SettingsService(dio: ref.watch(authenticatedDioProvider));
});
