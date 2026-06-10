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

/// POCKETHANDS_RALPH_LEARNED_ORACLE PRD §0.1 / §3.4 (Phase 5) — where a
/// low-confidence in-loop oracle question is routed. Mirrors the server-side
/// `oracle_escalation_mode` enum string (`both`/`chat`/`async`).
enum OracleEscalationMode {
  /// `chat` — always surface a live chat card; answering resumes the loop.
  chat,

  /// `async` — always pause the loop (`awaiting_human`), push, and surface on
  /// the Ralph dashboard for later answering.
  async_,

  /// `both` (DEFAULT) — chat card if the conversation/app is open, else pause
  /// + push + dashboard. The safest "never drop a question" behaviour.
  both;

  /// The wire string sent to / read from the server (`oracle_escalation_mode`).
  String get wire => switch (this) {
        OracleEscalationMode.chat => 'chat',
        OracleEscalationMode.async_ => 'async',
        OracleEscalationMode.both => 'both',
      };

  /// Short human label for the settings UI.
  String get label => switch (this) {
        OracleEscalationMode.chat => 'Chat',
        OracleEscalationMode.async_ => 'Async',
        OracleEscalationMode.both => 'Both (recommended)',
      };

  /// One-line description of the routing behaviour (settings UI, §3.4).
  String get description => switch (this) {
        OracleEscalationMode.chat =>
          'Always ask in the live chat — answering resumes the loop '
              'immediately.',
        OracleEscalationMode.async_ =>
          'Always pause the loop, send a push, and surface the question on the '
              'Autopilot dashboard to answer later.',
        OracleEscalationMode.both =>
          'Ask in chat if the conversation is open, otherwise pause + push + '
              'dashboard. Never drops a question.',
      };

  /// Forgiving parse of the server string. A missing/null/unknown value reads
  /// as [OracleEscalationMode.both] (the never-drop default).
  static OracleEscalationMode fromWire(Object? value) {
    if (value is String) {
      switch (value.trim().toLowerCase()) {
        case 'chat':
          return OracleEscalationMode.chat;
        case 'async':
          return OracleEscalationMode.async_;
        case 'both':
          return OracleEscalationMode.both;
      }
    }
    return OracleEscalationMode.both;
  }
}

/// Slice of `GET /settings` the M6 System-prompt tab cares about.
/// We deliberately do NOT model the whole `GETSettingsModel` — other
/// tabs will add their own slices to this class (or new sibling
/// classes) as they land.
@immutable
class UserSettings {
  const UserSettings({
    this.globalSystemPrompt,
    this.defaultRalphRunnerProfile,
    this.defaultRalphOracleProfile,
    this.defaultRalphOraclePrimeProfile,
    this.defaultRalphRunnerFallbackProfiles = const <String>[],
    this.defaultRalphOracleFallbackProfiles = const <String>[],
    this.defaultRalphOraclePrimeFallbackProfiles = const <String>[],
    this.defaultSentinelReviewProfile,
    this.memoryEnabled = true,
    this.oracleAutoanswerConfidenceThreshold = 0.85,
    this.oracleLearningEnabled = true,
    this.oracleEscalationMode = OracleEscalationMode.both,
  });

  /// Server patch §5.1 — user-defined prompt prefix prepended to every
  /// new conversation. Null/empty means "no global prefix".
  final String? globalSystemPrompt;

  /// MULTI_MODEL_RUNNER PRD §7.1 — name of the user's `LlmProfile` that
  /// Ralph uses as the default model for new loops. Null means "use the
  /// user's active profile" (the runner falls through to it). Surfaced
  /// in the app as the "Default Ralph Wiggums Loop Model" tile (§7.6).
  /// Old settings documents without the field load as null.
  final String? defaultRalphRunnerProfile;

  /// RALPH_ORACLE_WORKER_SPLIT PRD §4.1/§5.2 — name of the user's `LlmProfile`
  /// that the Ralph **oracle** (the overseer answering escalated questions /
  /// deciding when a task is too big) uses. Null means "Same as worker": the
  /// server resolution rule (§4.2) falls back to `default_ralph_runner_profile`
  /// and then to the user's active profile. Parsed with the SAME forgiving
  /// normalization as the worker field (non-empty trimmed string wins; else
  /// null). Surfaced in the app as the "Ralph oracle model (overseer)" tile
  /// (§5.1). Old settings documents without the field load as null.
  final String? defaultRalphOracleProfile;

  /// RALPH_ORACLE_PRIME PRD §4.5/§5.1 — name of the user's `LlmProfile` that
  /// the Ralph **Oracle Prime** (the rescuer that takes over when the Worker
  /// spirals, fixes the blocker, then hands back) uses. Null means "Same as
  /// Oracle": the server resolution rule (§4.5) falls back to
  /// `default_ralph_oracle_profile`, then `default_ralph_runner_profile`, then
  /// the user's active profile. Parsed with the SAME forgiving normalization as
  /// the worker + oracle fields (non-empty trimmed string wins; else null).
  /// Surfaced in the app as the "Oracle Prime model (rescuer)" tile (§5).
  /// Old settings documents without the field load as null.
  final String? defaultRalphOraclePrimeProfile;

  /// PER_ROLE_CASCADE — ordered list of `LlmProfile` names the Autopilot
  /// **Worker** falls through to, in priority order, when the primary
  /// ([defaultRalphRunnerProfile]) errors / rate-limits / spirals. The
  /// effective worker cascade is `[primary] + defaultRalphRunnerFallbackProfiles`
  /// with the primary de-duplicated out of the tail. Stored under
  /// `default_ralph_runner_fallback_profiles`. Empty (the default / a
  /// missing key) means "no extra fallbacks — behave exactly as before".
  final List<String> defaultRalphRunnerFallbackProfiles;

  /// PER_ROLE_CASCADE — ordered fallback list for the Autopilot **Oracle**
  /// (overseer). Stored under `default_ralph_oracle_fallback_profiles`.
  /// Empty = no extra fallbacks.
  final List<String> defaultRalphOracleFallbackProfiles;

  /// PER_ROLE_CASCADE — ordered fallback list for the Autopilot **Oracle
  /// Prime** (rescuer). Stored under
  /// `default_ralph_oracle_prime_fallback_profiles`. Empty = no extra
  /// fallbacks.
  final List<String> defaultRalphOraclePrimeFallbackProfiles;

  /// SENTINEL_MULTI_TENANT PRD §5.1/§7.1 — name of the user's `LlmProfile`
  /// that Sentinel uses when reviewing their code. Null means "use the
  /// user's active profile" (Sentinel falls back to the operator default
  /// server-side, PRD §3.3). Surfaced in the app as the "Default Sentinel
  /// Review Model" tile (§7.1). Old settings documents without the field
  /// load as null.
  final String? defaultSentinelReviewProfile;

  /// T-8 (Issue #9b) — whether the GoCode agent may use this user's
  /// private memory (the obsidian + mempalace MCPs + a managed, non-editable
  /// system-prompt rule). Server-side per-user (`agent_settings.memory_enabled`)
  /// so it survives uninstall/reinstall. DEFAULT **true**: a missing/null key
  /// (new users + legacy docs) reads as ON — only an explicit `false` disables
  /// it. Mirrors the server-side `normalize_memory_enabled` rule.
  final bool memoryEnabled;

  /// POCKETHANDS_RALPH_LEARNED_ORACLE PRD §0.1 —
  /// `oracle_autoanswer_confidence_threshold`. Min blended confidence (0–1) for
  /// the Learned Oracle to auto-answer instead of escalating to the human.
  /// DEFAULT **0.85**: a missing/null/invalid key (new users + legacy docs)
  /// reads as 0.85. Clamped to the [0, 1] range. Mirrors the server-side
  /// `oracle_autoanswer_confidence_threshold` field.
  final double oracleAutoanswerConfidenceThreshold;

  /// POCKETHANDS_RALPH_LEARNED_ORACLE PRD §0.1 — `oracle_learning_enabled`.
  /// Master switch for recording + using learned decisions. DEFAULT **true**:
  /// a missing/null key reads as ON — only an explicit `false` disables it.
  /// Mirrors the server-side `oracle_learning_enabled` field.
  final bool oracleLearningEnabled;

  /// POCKETHANDS_RALPH_LEARNED_ORACLE PRD §0.1 / §3.4 (Phase 5) —
  /// `oracle_escalation_mode`. Where a low-confidence in-loop oracle question
  /// is routed. DEFAULT **both**: a missing/null/unknown key (new users +
  /// legacy docs) reads as `both` (the never-drop behaviour). Mirrors the
  /// server-side `oracle_escalation_mode` field.
  final OracleEscalationMode oracleEscalationMode;

  /// Parse the body of `GET /api/v1/settings`. The PRD describes the
  /// response as `GETSettingsModel` and §5.1 adds `global_system_prompt`
  /// at the top level of that model. We also tolerate a `null` or
  /// missing field for forwards-compatibility (older OpenHands builds
  /// that don't have the §5.1 patch applied yet — they just return
  /// nothing for the field, and the screen renders as if the user
  /// hasn't typed anything). The MULTI_MODEL_RUNNER PRD §7.1 field
  /// `default_ralph_runner_profile` is parsed the same forgiving way:
  /// a non-empty string wins, anything else (missing, null, blank)
  /// reads as null = "use the active profile".
  static UserSettings fromJson(Object? raw) {
    if (raw is! Map) return const UserSettings();
    final prompt = raw['global_system_prompt'];
    final ralph = raw['default_ralph_runner_profile'];
    final ralphOracle = raw['default_ralph_oracle_profile'];
    final ralphOraclePrime = raw['default_ralph_oracle_prime_profile'];
    final sentinel = raw['default_sentinel_review_profile'];
    return UserSettings(
      globalSystemPrompt: prompt is String ? prompt : null,
      defaultRalphRunnerProfile:
          ralph is String && ralph.trim().isNotEmpty ? ralph.trim() : null,
      defaultRalphOracleProfile:
          ralphOracle is String && ralphOracle.trim().isNotEmpty
              ? ralphOracle.trim()
              : null,
      defaultRalphOraclePrimeProfile:
          ralphOraclePrime is String && ralphOraclePrime.trim().isNotEmpty
              ? ralphOraclePrime.trim()
              : null,
      defaultRalphRunnerFallbackProfiles:
          _parseProfileList(raw['default_ralph_runner_fallback_profiles']),
      defaultRalphOracleFallbackProfiles:
          _parseProfileList(raw['default_ralph_oracle_fallback_profiles']),
      defaultRalphOraclePrimeFallbackProfiles: _parseProfileList(
        raw['default_ralph_oracle_prime_fallback_profiles'],
      ),
      defaultSentinelReviewProfile: sentinel is String &&
              sentinel.trim().isNotEmpty
          ? sentinel.trim()
          : null,
      memoryEnabled: _parseMemoryEnabled(raw['memory_enabled']),
      oracleAutoanswerConfidenceThreshold: _parseConfidenceThreshold(
        raw['oracle_autoanswer_confidence_threshold'],
      ),
      oracleLearningEnabled:
          _parseLearningEnabled(raw['oracle_learning_enabled']),
      oracleEscalationMode:
          OracleEscalationMode.fromWire(raw['oracle_escalation_mode']),
    );
  }

  /// PER_ROLE_CASCADE — forgiving parse for an ordered list of profile-name
  /// strings (the per-role fallback keys). Accepts a JSON array; each element
  /// must be a non-empty trimmed string. Non-string / blank elements are
  /// dropped, order is preserved, and duplicates are removed (first wins).
  /// A missing/null/non-list value reads as the empty list (= "no fallbacks").
  static List<String> _parseProfileList(Object? value) {
    if (value is! List) return const <String>[];
    final out = <String>[];
    final seen = <String>{};
    for (final el in value) {
      if (el is String) {
        final s = el.trim();
        if (s.isNotEmpty && seen.add(s)) out.add(s);
      }
    }
    return List<String>.unmodifiable(out);
  }

  /// Forgiving parse for `oracle_autoanswer_confidence_threshold` (PRD §0.1).
  /// DEFAULT **0.85**; accepts a num or a numeric string. A missing/null/
  /// non-numeric value falls back to 0.85. The result is clamped to [0, 1].
  static double _parseConfidenceThreshold(Object? value) {
    double? parsed;
    if (value is num) {
      parsed = value.toDouble();
    } else if (value is String) {
      parsed = double.tryParse(value.trim());
    }
    if (parsed == null || parsed.isNaN) return 0.85;
    return parsed.clamp(0.0, 1.0).toDouble();
  }

  /// Forgiving parse for `oracle_learning_enabled` (PRD §0.1), mirroring
  /// [_parseMemoryEnabled]: DEFAULT **true**; only an explicit false-y value
  /// disables. A missing/null key (new users + legacy docs) reads as ON.
  static bool _parseLearningEnabled(Object? value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      switch (value.trim().toLowerCase()) {
        case 'false':
        case '0':
        case 'no':
        case 'off':
          return false;
        default:
          return true;
      }
    }
    return true;
  }

  /// Forgiving parse mirroring the server-side `normalize_memory_enabled`:
  /// DEFAULT **true**; only an explicit false-y value disables. A missing/null
  /// key (new users + legacy docs) reads as ON.
  static bool _parseMemoryEnabled(Object? value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      switch (value.trim().toLowerCase()) {
        case 'false':
        case '0':
        case 'no':
        case 'off':
          return false;
        default:
          return true;
      }
    }
    return true;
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

  /// Generic partial-update helper for `POST /api/v1/settings`
  /// (MULTI_MODEL_RUNNER PRD §7.6). Sends
  ///   `{ "agent_settings_diff": { "<field>": <value> } }`
  /// — the same deep-merge mechanism [saveGlobalSystemPrompt] relies on
  /// (PRD §4.1). The server merges the single field onto the user's
  /// settings document; every other field is left untouched, and the
  /// auth interceptor scopes the write to the signed-in user.
  ///
  /// [value] is sent verbatim, including `null`: a null clears the field
  /// (e.g. `default_ralph_runner_profile = null` means "Ralph uses the
  /// user's active profile", §7.6). We always include the key under the
  /// diff so the server can tell "explicitly cleared" from "omitted /
  /// leave intact".
  ///
  /// This is the write counterpart used by the "Default Ralph Wiggums
  /// Loop Model" picker; it is deliberately generic so later settings
  /// tabs can reuse it instead of growing one bespoke `save*` method per
  /// field.
  Future<SaveSettingsResult> updateField(
    String field,
    Object? value, {
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SaveSettingsError('Server URL is not configured.');
    }
    final key = field.trim();
    if (key.isEmpty) {
      return const SaveSettingsError('Settings field name is empty.');
    }
    final url = '$normalized/api/v1/settings';
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: <String, Object?>{
          'agent_settings_diff': <String, Object?>{key: value},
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
