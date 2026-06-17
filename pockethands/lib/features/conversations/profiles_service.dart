// Thin client for the LLM-profiles endpoints used by the chat-screen
// **model badge** (tracker line: "Model badge in chat app bar →
// bottom sheet → `switch_profile`").
//
// Two endpoints, both PRD §4.1 / §4.2:
//
//   - `GET /api/v1/settings/profiles`
//       Lists the saved profiles for the active (signed-in) user.
//       Response shape (PRD §4.1):
//         {
//           "profiles": [
//             { "name": "opus",   "model": "...", "base_url": "...",
//               "api_key_set": true },
//             ...
//           ],
//           "active_profile": "opus"
//         }
//       The auth interceptor scopes the list to the signed-in
//       GitHub user, so two different users on the same server
//       never see each other's profiles (PRD §3.6, §5.3).
//
//   - `POST /api/v1/app-conversations/{id}/switch_profile`
//       Hot-swaps the LLM for a conversation mid-flight without a
//       restart. Body: `{ "profile_name": "haiku" }` (PRD §4.2).
//
// The M6 "LLM Profiles tab" tracker line additionally needs
// create / update / delete / activate-as-default endpoints — those
// are the [getProfile], [saveProfile], [deleteProfile], and
// [activateProfile] methods on this service. Each maps 1:1 to PRD
// §4.1's table:
//
//   - `GET /api/v1/settings/profiles/{name}`
//   - `POST /api/v1/settings/profiles/{name}`   (create OR update)
//   - `DELETE /api/v1/settings/profiles/{name}` (idempotent)
//   - `POST /api/v1/settings/profiles/{name}/activate`
//
// Deliberate scope cuts:
//   - Rename (PRD §4.1's `/rename` endpoint). The M6 tracker line
//     only requires "list/create/edit/delete/activate" — rename is
//     reserved for a later polish pass.
//   - `/v1/models` autocomplete (PRD §7.5 "Profiles tab" Model
//     field). The M6 list spec says "create/edit" but the freeform
//     model field is enough for v1; autocomplete is a follow-up.
//   - "Test connection" button (PRD §7.5). Not in the M6 checklist.
//
// All public functions return typed result wrappers so the widget
// layer can switch on `Ok` / `Unauthorized` / `Error` without
// inspecting `DioException`, matching the sibling services in this
// codebase (send_message_service, pending_messages_service,
// events_service).

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';

/// The lane a profile dispatches through (Offline-Ask PRD §4.3).
///
/// - [server] — the existing, byte-for-byte-unchanged flow: the server
///   Docker sandbox runs the LLM. EVERY profile decoded from the
///   `/settings/profiles` API is `server` (the server has no concept of a
///   local model), so this is the default and absent-field fallback.
/// - [local] — an on-device GGUF model selected from the Model Manager.
///   A profile is `local` iff it carries a [LlmProfile.localModelId]
///   pointing at a downloaded model; routing then bypasses the server
///   sandbox entirely (read-only on-device ASK lane).
enum ProfileKind {
  server,
  local;

  /// Decode the wire value (`'local'` / `'server'`). Anything else —
  /// including `null` from a server profile that predates this field —
  /// maps to [server] so the existing flow is never accidentally rerouted.
  static ProfileKind fromWire(Object? v) =>
      v == 'local' ? ProfileKind.local : ProfileKind.server;

  /// The string persisted in `toJson` / read back by [fromWire].
  String get wireName => name;
}

/// A single LLM profile entry returned by `GET /settings/profiles`.
/// API key value itself is never returned — only `apiKeySet` (PRD
/// §4.1 "api_key is always null in response; check api_key_set").
@immutable
class LlmProfile {
  const LlmProfile({
    required this.name,
    this.model,
    this.baseUrl,
    this.apiKeySet = false,
    this.kind = ProfileKind.server,
    this.localModelId,
    this.raw,
  });

  /// Profile's stable identifier (also its URL path segment). Used
  /// as the body parameter for `switch_profile`.
  final String name;

  /// LiteLLM-style model id (e.g. `openai/cp/claude-opus-4-7`).
  /// Surfaced in the model badge and the bottom sheet.
  final String? model;

  /// Optional base URL — same source the profile would hit when
  /// dispatched as an LLM call. Useful for the M6 "edit profile"
  /// flow; not displayed by the model-badge UI.
  final String? baseUrl;

  /// True when an API key is stored server-side for this profile.
  /// PRD §4.1 documents this as the bool replacement for the
  /// actual key value.
  final bool apiKeySet;

  /// Which lane this profile dispatches through (Offline-Ask PRD §4.3).
  /// Server profiles (everything from the API) are [ProfileKind.server];
  /// a profile bound to a downloaded on-device model is [ProfileKind.local].
  final ProfileKind kind;

  /// For [ProfileKind.local] profiles only — the `id` of the downloaded
  /// model (Model Manager `local_models.id`) that backs this profile.
  /// `null` for server profiles.
  final String? localModelId;

  /// The verbatim JSON map this profile was decoded from (`null` when
  /// built directly via the constructor). [toJson] echoes it unchanged
  /// so unknown/forward-compat server fields survive a cache round-trip
  /// losslessly (offline-cache PRD T-C2). Excluded from `==`/`hashCode`.
  final Map<String, dynamic>? raw;

  static LlmProfile? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    if (name is! String || name.trim().isEmpty) return null;
    Object? str(String key) {
      final v = raw[key];
      return v is String && v.trim().isNotEmpty ? v.trim() : null;
    }

    return LlmProfile(
      name: name.trim(),
      model: str('model') as String?,
      baseUrl: str('base_url') as String?,
      apiKeySet: raw['api_key_set'] == true,
      kind: ProfileKind.fromWire(raw['kind']),
      localModelId: str('local_model_id') as String?,
      raw: Map<String, dynamic>.from(raw),
    );
  }

  /// Serialize back to a JSON map. Lossless + forward-compatible
  /// (offline-cache PRD T-C2): profiles that carry their original
  /// decoded [raw] echo it verbatim so unmodeled server fields survive
  /// the cache round-trip; constructor-built profiles synthesize a
  /// canonical map that [fromJson] decodes back to an equal instance.
  /// Note: the API key value itself is never present (only `api_key_set`),
  /// so nothing secret is ever serialized.
  Map<String, dynamic> toJson() {
    if (raw != null) return Map<String, dynamic>.from(raw!);
    final map = <String, dynamic>{
      'name': name,
      'model': model,
      'base_url': baseUrl,
      'api_key_set': apiKeySet,
    };
    // Only emit the Offline-Ask fields for local profiles so server
    // profiles synthesize the exact same map they always did (server
    // flow unchanged) and `fromWire(null)` keeps defaulting to server.
    if (kind == ProfileKind.local) {
      map['kind'] = kind.wireName;
      if (localModelId != null) map['local_model_id'] = localModelId;
    }
    return map;
  }

  @override
  bool operator ==(Object other) =>
      other is LlmProfile &&
      other.name == name &&
      other.model == model &&
      other.baseUrl == baseUrl &&
      other.apiKeySet == apiKeySet &&
      other.kind == kind &&
      other.localModelId == localModelId;

  @override
  int get hashCode =>
      Object.hash(name, model, baseUrl, apiKeySet, kind, localModelId);

  @override
  String toString() => kind == ProfileKind.local
      ? 'LlmProfile($name, local: $localModelId)'
      : 'LlmProfile($name, model: $model)';
}

/// Outcome of [ProfilesService.list].
sealed class ListProfilesResult {
  const ListProfilesResult();
}

class ListProfilesOk extends ListProfilesResult {
  const ListProfilesOk({required this.profiles, this.activeProfile});
  final List<LlmProfile> profiles;

  /// Name of the user's currently-active profile (the "global
  /// default"), per PRD §4.1. Marked with a ★ in the bottom sheet.
  /// May be null when the user hasn't activated any profile yet.
  final String? activeProfile;
}

class ListProfilesUnauthorized extends ListProfilesResult {
  const ListProfilesUnauthorized();
}

class ListProfilesError extends ListProfilesResult {
  const ListProfilesError(this.message);
  final String message;
}

/// Outcome of [ProfilesService.getProfile] — used by the M6
/// "LLM Profiles tab" edit screen to populate its form.
sealed class GetProfileResult {
  const GetProfileResult();
}

class GetProfileOk extends GetProfileResult {
  const GetProfileOk(this.profile);
  final LlmProfile profile;
}

class GetProfileUnauthorized extends GetProfileResult {
  const GetProfileUnauthorized();
}

class GetProfileNotFound extends GetProfileResult {
  const GetProfileNotFound(this.message);
  final String message;
}

class GetProfileError extends GetProfileResult {
  const GetProfileError(this.message);
  final String message;
}

/// Outcome of [ProfilesService.saveProfile] — covers BOTH create
/// (profile didn't exist) and update (profile existed) since PRD
/// §4.1 documents the same `POST /settings/profiles/{name}`
/// endpoint for both.
sealed class SaveProfileResult {
  const SaveProfileResult();
}

class SaveProfileOk extends SaveProfileResult {
  const SaveProfileOk();
}

class SaveProfileUnauthorized extends SaveProfileResult {
  const SaveProfileUnauthorized();
}

class SaveProfileError extends SaveProfileResult {
  const SaveProfileError(this.message);
  final String message;
}

/// Outcome of [ProfilesService.deleteProfile] — PRD §4.1 calls the
/// endpoint "idempotent" so 404 maps to Ok, not NotFound.
sealed class DeleteProfileResult {
  const DeleteProfileResult();
}

class DeleteProfileOk extends DeleteProfileResult {
  const DeleteProfileOk();
}

class DeleteProfileUnauthorized extends DeleteProfileResult {
  const DeleteProfileUnauthorized();
}

class DeleteProfileError extends DeleteProfileResult {
  const DeleteProfileError(this.message);
  final String message;
}

/// Outcome of [ProfilesService.activateProfile] — sets a profile
/// as the user's GLOBAL default (PRD §4.1
/// `/settings/profiles/{name}/activate`). This is NOT the
/// conversation-scoped switch (use [switchProfile] for that).
sealed class ActivateProfileResult {
  const ActivateProfileResult();
}

class ActivateProfileOk extends ActivateProfileResult {
  const ActivateProfileOk();
}

class ActivateProfileUnauthorized extends ActivateProfileResult {
  const ActivateProfileUnauthorized();
}

class ActivateProfileNotFound extends ActivateProfileResult {
  const ActivateProfileNotFound(this.message);
  final String message;
}

class ActivateProfileError extends ActivateProfileResult {
  const ActivateProfileError(this.message);
  final String message;
}

/// Outcome of [ProfilesService.switchProfile].
sealed class SwitchProfileResult {
  const SwitchProfileResult();
}

class SwitchProfileOk extends SwitchProfileResult {
  const SwitchProfileOk();
}

class SwitchProfileUnauthorized extends SwitchProfileResult {
  const SwitchProfileUnauthorized();
}

/// 404 — typically "profile not found" (renamed/deleted from
/// another device between the list and the switch).
class SwitchProfileNotFound extends SwitchProfileResult {
  const SwitchProfileNotFound(this.message);
  final String message;
}

class SwitchProfileError extends SwitchProfileResult {
  const SwitchProfileError(this.message);
  final String message;
}

class ProfilesService {
  ProfilesService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Hits `GET /api/v1/settings/profiles` (PRD §4.1).
  Future<ListProfilesResult> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ListProfilesError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/settings/profiles';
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
        return const ListProfilesUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return ListProfilesError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return _parseList(response.data);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ListProfilesError('Request cancelled.');
      }
      return ListProfilesError(_humanize(e));
    } catch (e) {
      return ListProfilesError(e.toString());
    }
  }

  /// Hits `GET /api/v1/settings/profiles/{name}` (PRD §4.1).
  /// Used by the M6 edit screen to populate its form. The API key
  /// itself is never returned (only `api_key_set: bool`).
  Future<GetProfileResult> getProfile({
    required String baseUrl,
    required String name,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GetProfileError('Server URL is not configured.');
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return const GetProfileError('Profile name is empty.');
    }
    final encoded = Uri.encodeComponent(trimmed);
    final url = '$normalized/api/v1/settings/profiles/$encoded';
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
        return const GetProfileUnauthorized();
      }
      if (code == 404) {
        return GetProfileNotFound(
          _extractServerMessage(response.data) ??
              'Profile "$trimmed" was not found.',
        );
      }
      if (code < 200 || code >= 300) {
        return GetProfileError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      // The server's single-profile DETAIL endpoint
      // (`GET /settings/profiles/{name}`) wraps the LLM config in a
      // `config` envelope, NOT at the top level like the LIST endpoint:
      //
      //   { "name": "opus",
      //     "config": { "model": "...", "base_url": "...", "api_key": null },
      //     "api_key_set": true }
      //
      // [LlmProfile.fromJson] reads `model` / `base_url` at the TOP level
      // (that's the LIST shape), so without flattening the envelope the
      // edit screen got a profile with null model/base_url → the form
      // rendered EMPTY. We therefore normalize the body here: lift the
      // `config` fields up to the top level while preserving the
      // top-level `name` and `api_key_set`. We also still tolerate the
      // legacy `{ "profile": {...} }` wrapper and a bare profile object.
      Object? body = response.data;
      if (body is Map && body['profile'] is Map) {
        body = body['profile'];
      }
      if (body is Map && body['config'] is Map) {
        final flattened = <String, Object?>{
          // Config fields (model, base_url, api_key, kind, …) first…
          ...Map<String, Object?>.from(body['config'] as Map),
          // …then top-level fields win (name, api_key_set, kind override).
          ...Map<String, Object?>.from(body)..remove('config'),
        };
        body = flattened;
      }
      final p = LlmProfile.fromJson(body) ??
          // Fall back: the server might have echoed the name only in
          // the URL — at minimum we know the profile exists.
          LlmProfile(name: trimmed);
      return GetProfileOk(p);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const GetProfileError('Request cancelled.');
      }
      return GetProfileError(_humanize(e));
    } catch (e) {
      return GetProfileError(e.toString());
    }
  }

  /// Hits `POST /api/v1/settings/profiles/{name}` (PRD §4.1).
  /// Body: `{ "llm": { "model": "...", "base_url": "...",
  /// "api_key": "..." } }`. PRD §4.1 says "omit `api_key` to
  /// preserve existing" — so [apiKey] is genuinely optional and we
  /// only include it in the JSON when non-null.
  ///
  /// This single endpoint covers BOTH create (PUT-equivalent) and
  /// update — the server distinguishes by whether `<name>` exists.
  Future<SaveProfileResult> saveProfile({
    required String baseUrl,
    required String name,
    String? model,
    String? profileBaseUrl,
    String? apiKey,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SaveProfileError('Server URL is not configured.');
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return const SaveProfileError('Profile name is empty.');
    }
    final encoded = Uri.encodeComponent(trimmed);
    final url = '$normalized/api/v1/settings/profiles/$encoded';
    final llm = <String, Object>{};
    final m = model?.trim();
    if (m != null && m.isNotEmpty) llm['model'] = m;
    final b = profileBaseUrl?.trim();
    if (b != null && b.isNotEmpty) llm['base_url'] = b;
    // PRD §4.1: omit `api_key` to preserve the existing key. An
    // EMPTY-string `apiKey` is explicit clear-intent — we still
    // send it through so the user can blank out a key from the
    // edit screen if they want to. The widget enforces "leave
    // blank to keep" UX.
    if (apiKey != null) llm['api_key'] = apiKey;
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: <String, Object>{'llm': llm},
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
        return const SaveProfileUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return SaveProfileError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const SaveProfileOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const SaveProfileError('Request cancelled.');
      }
      return SaveProfileError(_humanize(e));
    } catch (e) {
      return SaveProfileError(e.toString());
    }
  }

  /// Hits `DELETE /api/v1/settings/profiles/{name}` (PRD §4.1).
  /// PRD calls this idempotent so 404 is still success.
  Future<DeleteProfileResult> deleteProfile({
    required String baseUrl,
    required String name,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const DeleteProfileError('Server URL is not configured.');
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return const DeleteProfileError('Profile name is empty.');
    }
    final encoded = Uri.encodeComponent(trimmed);
    final url = '$normalized/api/v1/settings/profiles/$encoded';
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
        return const DeleteProfileUnauthorized();
      }
      // PRD §4.1: "Idempotent." → treat 404 as success.
      if (code == 404 || (code >= 200 && code < 300)) {
        return const DeleteProfileOk();
      }
      return DeleteProfileError(
        _extractServerMessage(response.data) ??
            'Server replied with HTTP $code.',
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const DeleteProfileError('Request cancelled.');
      }
      return DeleteProfileError(_humanize(e));
    } catch (e) {
      return DeleteProfileError(e.toString());
    }
  }

  /// Hits `POST /api/v1/settings/profiles/{name}/activate` (PRD
  /// §4.1). Sets the profile as the user's global default.
  Future<ActivateProfileResult> activateProfile({
    required String baseUrl,
    required String name,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ActivateProfileError('Server URL is not configured.');
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return const ActivateProfileError('Profile name is empty.');
    }
    final encoded = Uri.encodeComponent(trimmed);
    final url = '$normalized/api/v1/settings/profiles/$encoded/activate';
    try {
      final response = await _dio.post<dynamic>(
        url,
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
        return const ActivateProfileUnauthorized();
      }
      if (code == 404) {
        return ActivateProfileNotFound(
          _extractServerMessage(response.data) ??
              'Profile "$trimmed" was not found.',
        );
      }
      if (code < 200 || code >= 300) {
        return ActivateProfileError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const ActivateProfileOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ActivateProfileError('Request cancelled.');
      }
      return ActivateProfileError(_humanize(e));
    } catch (e) {
      return ActivateProfileError(e.toString());
    }
  }

  /// Hits `POST /api/v1/app-conversations/{id}/switch_profile`
  /// (PRD §4.2). Body: `{ "profile_name": "<name>" }`.
  Future<SwitchProfileResult> switchProfile({
    required String baseUrl,
    required String conversationId,
    required String profileName,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SwitchProfileError('Server URL is not configured.');
    }
    final id = conversationId.trim();
    if (id.isEmpty) {
      return const SwitchProfileError('Conversation id is empty.');
    }
    final name = profileName.trim();
    if (name.isEmpty) {
      return const SwitchProfileError('Profile name is empty.');
    }
    final url = '$normalized/api/v1/app-conversations/$id/switch_profile';
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: <String, Object>{'profile_name': name},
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
        return const SwitchProfileUnauthorized();
      }
      if (code == 404) {
        return SwitchProfileNotFound(
          _extractServerMessage(response.data) ??
              'Profile "$name" was not found.',
        );
      }
      if (code < 200 || code >= 300) {
        return SwitchProfileError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const SwitchProfileOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const SwitchProfileError('Request cancelled.');
      }
      return SwitchProfileError(_humanize(e));
    } catch (e) {
      return SwitchProfileError(e.toString());
    }
  }

  /// Parse the `GET /settings/profiles` response. PRD §4.1 documents
  /// the shape as `{ profiles: [...], active_profile: "name" }`. We
  /// also tolerate a bare list-of-profiles response (some early
  /// OpenHands builds returned just the array) for resilience —
  /// `activeProfile` is null in that case.
  static ListProfilesResult _parseList(Object? raw) {
    List<dynamic>? rows;
    String? active;
    if (raw is List) {
      rows = raw;
    } else if (raw is Map) {
      final p = raw['profiles'];
      if (p is List) rows = p;
      final a = raw['active_profile'];
      if (a is String && a.trim().isNotEmpty) active = a.trim();
    }
    if (rows == null) {
      return const ListProfilesOk(profiles: <LlmProfile>[]);
    }
    final parsed = <LlmProfile>[];
    for (final r in rows) {
      final p = LlmProfile.fromJson(r);
      if (p != null) parsed.add(p);
    }
    return ListProfilesOk(profiles: parsed, activeProfile: active);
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
final profilesServiceProvider = Provider<ProfilesService>((ref) {
  return ProfilesService(dio: ref.watch(authenticatedDioProvider));
});
