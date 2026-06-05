// Riverpod StateNotifier driving the Project Settings surface
// (GoCode Project Settings PRD §5.3 / Phase-2 controller). Mirrors the Notify
// controller (T-A2, `notify_settings_controller.dart`) OPTIMISTIC + REVERT
// contract, generalised over the two scopes this screen serves:
//
//   • GLOBAL mode (`scope == global`, no repo): reads the global defaults blob
//     (`GET /api/v1/project-settings/global`) and persists each change as a
//     PARTIAL `PUT …/global`. The server returns the canonical merged blob, so
//     on success we adopt the SERVER's view.
//   • PER-PROJECT mode (`scope == project`, a repo_key): reads the EFFECTIVE
//     (merged `global ← override`) blob plus the set of overridden leaf paths
//     (`GET /api/v1/project-settings?repo_key=…`) and persists each change as a
//     PARTIAL `PUT …/projects/{repo_key}`. Because a per-repo PUT only changes
//     the override delta (global is untouched), the OPTIMISTIC effective blob —
//     prior effective with the changed leaf applied — IS the new effective
//     value, so on success we KEEP the optimistic blob and merely fold the
//     changed leaf paths into [ProjectSettingsState.overridden] + adopt the
//     server's fresh `updated_by/at` from the returned override row.
//
// Every mutating setter follows the same shape as Notify: reflect the new value
// in [state] IMMEDIATELY (so the switch/picker feels instant), PUT only the
// MINIMAL leaf diff (deep-merged server-side, so two editors touching different
// fields don't clobber each other — PRD §4.2 / §5.3), and on failure/unauthorized
// restore the prior blob + metadata so the UI never lies about the stored state.
//
// [revertToGlobal] drops the WHOLE per-repo override (`DELETE …/projects/{key}`)
// and re-reads the now-inherited effective blob — the only server-side revert
// mechanism (there is no per-leaf delete; clearing a single field is a write of
// that leaf, handled by the relevant setter). Reads/writes are keyed by the
// active account's JWT via the service's dio; the client never supplies a
// `user_id` (per-user isolation, PRD §A7 — fail closed).

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/cache_scope.dart';
import '../../../core/server/server_config.dart';
import '../settings_cache_repository.dart';
import 'project_settings_model.dart';
import 'project_settings_service.dart';

/// Which scope the screen is editing: the user's GLOBAL defaults, or a single
/// repo's override (the effective `global ← override` view).
enum ProjectSettingsScope { global, project }

/// Immutable state for the Project Settings screen.
@immutable
class ProjectSettingsState {
  const ProjectSettingsState({
    this.isLoading = true,
    this.scope = ProjectSettingsScope.global,
    this.repoKey,
    this.repoLabel,
    this.settings = const ProjectSettings(),
    this.overridden = const <String>{},
    this.updatedAt,
    this.updatedBy = '',
    this.saving = false,
    this.unauthorized = false,
    this.lastError,
  });

  /// True while the initial load (global blob or effective merge) is in flight.
  final bool isLoading;

  /// Global defaults vs a per-repo override view.
  final ProjectSettingsScope scope;

  /// The repo this screen is scoped to, or `null` in global mode.
  final String? repoKey;
  final String? repoLabel;

  /// The blob the screen renders: the global defaults in global mode, or the
  /// effective (merged) blob in per-project mode. Defaults to the §3.1 posture
  /// (Create-PR OFF, auto-publish OFF) until the first load completes.
  final ProjectSettings settings;

  /// Dotted leaf paths (e.g. `git_publish.mode`) supplied by the per-repo
  /// override — drives the "Inheriting global · Override" affordance per field.
  /// Always empty in global mode.
  final Set<String> overridden;

  /// When the relevant blob (global or override) was last written, or `null`.
  final DateTime? updatedAt;

  /// `'app'` | `'cli:<label>'` — the "changed from … ago" footer source.
  final String updatedBy;

  /// True while a setting write is in flight.
  final bool saving;

  /// The session expired (401/403) — the screen shows a sign-in hint.
  final bool unauthorized;

  /// Last error to surface (load or save), or null.
  final String? lastError;

  bool get isProjectScope => scope == ProjectSettingsScope.project;

  /// Whether [dottedPath] is overridden at the repo scope (vs inherited from
  /// global). Always false in global mode.
  bool isOverridden(String dottedPath) => overridden.contains(dottedPath);

  ProjectSettingsState copyWith({
    bool? isLoading,
    ProjectSettingsScope? scope,
    String? repoKey,
    bool clearRepoKey = false,
    String? repoLabel,
    bool clearRepoLabel = false,
    ProjectSettings? settings,
    Set<String>? overridden,
    DateTime? updatedAt,
    bool clearUpdatedAt = false,
    String? updatedBy,
    bool? saving,
    bool? unauthorized,
    String? lastError,
    bool clearError = false,
  }) {
    return ProjectSettingsState(
      isLoading: isLoading ?? this.isLoading,
      scope: scope ?? this.scope,
      repoKey: clearRepoKey ? null : (repoKey ?? this.repoKey),
      repoLabel: clearRepoLabel ? null : (repoLabel ?? this.repoLabel),
      settings: settings ?? this.settings,
      overridden: overridden ?? this.overridden,
      updatedAt: clearUpdatedAt ? null : (updatedAt ?? this.updatedAt),
      updatedBy: updatedBy ?? this.updatedBy,
      saving: saving ?? this.saving,
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Drives the Project Settings screen with optimistic + revert semantics over
/// both the global and per-repo scopes (PRD §5.3).
class ProjectSettingsController extends StateNotifier<ProjectSettingsState> {
  ProjectSettingsController({required Ref ref})
      : _ref = ref,
        super(const ProjectSettingsState());

  final Ref _ref;

  /// Remembered scope across [refresh] calls so a pull-to-refresh after a write
  /// keeps the same global/per-repo view. `null` _repoKey → global mode.
  String? _repoKey;
  String? _repoLabel;

  static const String _sessionExpired =
      'Your session expired. Please sign in again.';

  /// (Re)load the blob this screen renders. Pass [repoKey] (+ optional
  /// [repoLabel]) to load the per-repo effective merge; omit them for the global
  /// defaults. Both are remembered for subsequent bare refreshes.
  Future<void> refresh({String? repoKey, String? repoLabel}) async {
    if (repoKey != null) _repoKey = repoKey;
    if (repoLabel != null) _repoLabel = repoLabel;
    final isProject = _repoKey != null && _repoKey!.isNotEmpty;

    state = state.copyWith(
      isLoading: true,
      clearError: true,
      scope:
          isProject ? ProjectSettingsScope.project : ProjectSettingsScope.global,
      repoKey: _repoKey,
      clearRepoKey: !isProject,
      repoLabel: _repoLabel,
    );

    final service = _ref.read(projectSettingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;

    if (isProject) {
      // T-C7b-3 — cache-first (PRD §5 T-C7) for the PER-PROJECT scope: paint the
      // last-known EFFECTIVE blob (merged `global ← override`) + its overridden
      // leaf paths from [SettingsCacheRepository] instantly (offline + perf win),
      // then revalidate against the network. A successful GET persists the fresh
      // effective blob for the next cold/offline launch; an offline/failed GET
      // keeps the cached blob and swallows the error (never wipe a good cache) —
      // the typed error only surfaces when there was nothing cached to fall back
      // to. This is a READ-ONLY hydrate (PRD §5 T-C7 / N1): there is NO offline
      // write path — the screen disables edits with a "reconnect to change"
      // affordance, so the optimistic setters never run while offline.
      final cache = _ref.read(settingsCacheRepositoryProvider);
      final scope = _ref.read(cacheScopeProvider);
      final cacheKey = SettingsCacheKeys.project(_repoKey!);

      // 1. Cache-first paint. `readBlob` never throws (null on cold/unavailable),
      // so it's safe to await on the load path. The per-project blob carries both
      // the effective settings map AND the overridden leaf paths so the offline
      // read-only screen renders the same "Inheriting global · Override"
      // affordance it would online. Cached metadata (updated_by/at) isn't stored,
      // so it stays unknown until the network revalidate resolves it.
      final cached = _decodeCachedEffective(
        await cache.readBlob(scope: scope, key: cacheKey),
      );
      if (!mounted) return;
      final hadCache = cached != null;
      if (hadCache) {
        state = state.copyWith(
          isLoading: false,
          settings: cached.settings,
          overridden: cached.overridden,
          unauthorized: false,
        );
      }

      // 2. Revalidate against the server.
      final result =
          await service.getEffectiveSettings(baseUrl: baseUrl, repoKey: _repoKey);
      if (!mounted) return;
      switch (result) {
        case EffectiveSettingsLoadOk(:final result):
          state = state.copyWith(
            isLoading: false,
            settings: result.settings,
            overridden: result.overridden,
            updatedAt: result.updatedAt,
            clearUpdatedAt: result.updatedAt == null,
            updatedBy: result.updatedBy,
            unauthorized: false,
          );
          // Persist the fresh effective blob + overridden paths for next launch.
          await cache.writeBlob(
            scope: scope,
            key: cacheKey,
            value: <String, dynamic>{
              'settings': result.settings.toJson(),
              'overridden': result.overridden.toList(),
            },
          );
        case EffectiveSettingsLoadUnauthorized():
          state = state.copyWith(
            isLoading: false,
            unauthorized: true,
            lastError: _sessionExpired,
          );
        case EffectiveSettingsLoadError(:final message):
          // Offline / failed fetch: if we already painted a cached blob, keep it
          // and swallow the error; otherwise surface the typed error as before.
          state = hadCache
              ? state.copyWith(isLoading: false)
              : state.copyWith(isLoading: false, lastError: message);
      }
    } else {
      // T-C7b-2d — cache-first (PRD §5 T-C7) for the GLOBAL scope ONLY (the
      // per-project scope hydrates in T-C7b-3): paint the last-known global
      // defaults blob from [SettingsCacheRepository] instantly (offline + perf
      // win), then revalidate against the network. A successful GET persists the
      // fresh blob for the next cold/offline launch; an offline/failed GET keeps
      // the cached blob and swallows the error (never wipe a good cache) — the
      // typed error only surfaces when there was nothing cached to fall back to.
      final cache = _ref.read(settingsCacheRepositoryProvider);
      final scope = _ref.read(cacheScopeProvider);

      // 1. Cache-first paint. `readBlob` never throws (null on cold/unavailable),
      // so it's safe to await on the load path. The global blob is a single
      // ProjectSettings JSON map. Cached metadata (updated_by/at) isn't stored,
      // so it stays unknown until the network revalidate resolves it.
      final cached = _decodeCachedSettings(
        await cache.readBlob(
          scope: scope,
          key: SettingsCacheKeys.globalProjectSettings,
        ),
      );
      if (!mounted) return;
      final hadCache = cached != null;
      if (hadCache) {
        state = state.copyWith(
          isLoading: false,
          settings: cached,
          overridden: const <String>{},
          unauthorized: false,
        );
      }

      // 2. Revalidate against the server.
      final result = await service.getGlobalSettings(baseUrl: baseUrl);
      if (!mounted) return;
      switch (result) {
        case GlobalSettingsLoadOk(:final result):
          state = state.copyWith(
            isLoading: false,
            settings: result.settings,
            overridden: const <String>{},
            updatedAt: result.updatedAt,
            clearUpdatedAt: result.updatedAt == null,
            updatedBy: result.updatedBy,
            unauthorized: false,
          );
          // Persist the fresh global blob for the next cold/offline launch.
          await cache.writeBlob(
            scope: scope,
            key: SettingsCacheKeys.globalProjectSettings,
            value: result.settings.toJson(),
          );
        case GlobalSettingsLoadUnauthorized():
          state = state.copyWith(
            isLoading: false,
            unauthorized: true,
            lastError: _sessionExpired,
          );
        case GlobalSettingsLoadError(:final message):
          // Offline / failed fetch: if we already painted a cached blob, keep it
          // and swallow the error; otherwise surface the typed error as before.
          state = hadCache
              ? state.copyWith(isLoading: false)
              : state.copyWith(isLoading: false, lastError: message);
      }
    }
  }

  /// Decode a cached blob (the global [ProjectSettings] JSON map) back into a
  /// model. Returns `null` for a cold/absent/corrupt cache so the caller can
  /// tell "no cache" apart from a real cached blob.
  static ProjectSettings? _decodeCachedSettings(Object? raw) {
    if (raw is! Map) return null;
    return ProjectSettings.fromJson(raw);
  }

  /// Decode a cached PER-PROJECT effective blob back into a settings model plus
  /// its overridden leaf-path set. The blob is the
  /// `{'settings': <ProjectSettings json>, 'overridden': [<dotted paths>]}`
  /// wrapper written on a successful effective fetch. Tolerates a legacy
  /// bare-settings map (no `settings` key → treat the whole map as the settings
  /// JSON, empty overridden) for forward/back-compat. Returns `null` for a
  /// cold/absent/corrupt cache so the caller can tell "no cache" apart from a
  /// real cached blob.
  static ({ProjectSettings settings, Set<String> overridden})?
      _decodeCachedEffective(Object? raw) {
    if (raw is! Map) return null;
    final inner = raw['settings'];
    final settingsMap = inner is Map ? inner : raw;
    final overriddenRaw = raw['overridden'];
    final overridden = <String>{
      if (overriddenRaw is List)
        for (final p in overriddenRaw)
          if (p is String) p,
    };
    return (
      settings: ProjectSettings.fromJson(settingsMap),
      overridden: overridden,
    );
  }

  // ------------------------------------------------------------------------
  // Git-publish setters (PRD §5.2 "Git publishing" section). Each builds the
  // optimistic next blob + the MINIMAL leaf diff and delegates to [_save].
  // ------------------------------------------------------------------------

  /// Default target branch (PRD §3 `git_publish.default_branch`). A null/blank
  /// [branch] clears the override → fall back to the repo HEAD branch (JSON null).
  Future<void> setDefaultBranch(String? branch) {
    final trimmed = branch?.trim();
    final clear = trimmed == null || trimmed.isEmpty;
    return _save(
      optimistic: state.settings.copyWith(
        gitPublish: state.settings.gitPublish.copyWith(
          defaultBranch: clear ? null : trimmed,
          clearDefaultBranch: clear,
        ),
      ),
      diff: <String, dynamic>{
        'git_publish': <String, dynamic>{'default_branch': clear ? null : trimmed},
      },
      paths: const <String>{'git_publish.default_branch'},
    );
  }

  /// Publish mode (PRD §3.1 `git_publish.mode`): `merge_push` (default) vs
  /// `create_pr`.
  Future<void> setPublishMode(GitPublishMode mode) {
    return _save(
      optimistic: state.settings.copyWith(
        gitPublish: state.settings.gitPublish.copyWith(mode: mode),
      ),
      diff: <String, dynamic>{
        'git_publish': <String, dynamic>{'mode': mode.wire},
      },
      paths: const <String>{'git_publish.mode'},
    );
  }

  /// Auto-publish when an Autopilot loop finishes (PRD §3.1
  /// `git_publish.auto_on_finish`, OFF by default). The first-enable confirm
  /// dialog is the screen's concern — by the time this is called the user has
  /// already confirmed.
  Future<void> setAutoOnFinish(bool value) {
    return _save(
      optimistic: state.settings.copyWith(
        gitPublish: state.settings.gitPublish.copyWith(autoOnFinish: value),
      ),
      diff: <String, dynamic>{
        'git_publish': <String, dynamic>{'auto_on_finish': value},
      },
      paths: const <String>{'git_publish.auto_on_finish'},
    );
  }

  /// Protected-branch guard (PRD §3.1 `git_publish.allow_protected_branch`, OFF
  /// by default). When false, auto/direct publish to main/master is refused.
  Future<void> setAllowProtectedBranch(bool value) {
    return _save(
      optimistic: state.settings.copyWith(
        gitPublish:
            state.settings.gitPublish.copyWith(allowProtectedBranch: value),
      ),
      diff: <String, dynamic>{
        'git_publish': <String, dynamic>{'allow_protected_branch': value},
      },
      paths: const <String>{'git_publish.allow_protected_branch'},
    );
  }

  // ------------------------------------------------------------------------
  // Phone-push setters (PRD §5.2 "Phone notifications" section).
  // ------------------------------------------------------------------------

  Future<void> setPushAutopilotFinished(bool value) {
    return _save(
      optimistic: state.settings.copyWith(
        push: state.settings.push.copyWith(autopilotFinished: value),
      ),
      diff: <String, dynamic>{
        'push': <String, dynamic>{'autopilot_finished': value},
      },
      paths: const <String>{'push.autopilot_finished'},
    );
  }

  Future<void> setPushAutopilotHalted(bool value) {
    return _save(
      optimistic: state.settings.copyWith(
        push: state.settings.push.copyWith(autopilotHalted: value),
      ),
      diff: <String, dynamic>{
        'push': <String, dynamic>{'autopilot_halted': value},
      },
      paths: const <String>{'push.autopilot_halted'},
    );
  }

  Future<void> setPushAutopilotQuestion(bool value) {
    return _save(
      optimistic: state.settings.copyWith(
        push: state.settings.push.copyWith(autopilotQuestion: value),
      ),
      diff: <String, dynamic>{
        'push': <String, dynamic>{'autopilot_question': value},
      },
      paths: const <String>{'push.autopilot_question'},
    );
  }

  Future<void> setPushChatReply(bool value) {
    return _save(
      optimistic: state.settings.copyWith(
        push: state.settings.push.copyWith(chatReply: value),
      ),
      diff: <String, dynamic>{
        'push': <String, dynamic>{'chat_reply': value},
      },
      paths: const <String>{'push.chat_reply'},
    );
  }

  /// Phone-push quiet hours (PRD §3 `push.quiet_hours`). A null [quietHours]
  /// clears the window (JSON null = no quiet hours); otherwise the full
  /// self-contained block is sent so the window is always internally consistent.
  Future<void> setPushQuietHours(PushQuietHours? quietHours) {
    return _save(
      optimistic: state.settings.copyWith(
        push: state.settings.push.copyWith(
          quietHours: quietHours,
          clearQuietHours: quietHours == null,
        ),
      ),
      diff: <String, dynamic>{
        'push': <String, dynamic>{'quiet_hours': quietHours?.toJson()},
      },
      paths: const <String>{'push.quiet_hours'},
    );
  }

  // ------------------------------------------------------------------------
  // Default-LLM-override setters (PRD §5.2 "Models" section). Each slot is an
  // LlmProfile name or null (= inherit the global value). A concrete value is
  // reflected accurately; clearing to null shows the override-cleared state
  // locally — the screen should refresh to surface the inherited global value.
  // ------------------------------------------------------------------------

  Future<void> setDefaultProfile(String? profile) {
    final v = _blankToNull(profile);
    return _save(
      optimistic: state.settings.copyWith(
        llm: state.settings.llm
            .copyWith(defaultProfile: v, clearDefaultProfile: v == null),
      ),
      diff: <String, dynamic>{
        'llm': <String, dynamic>{'default_profile': v},
      },
      paths: const <String>{'llm.default_profile'},
    );
  }

  Future<void> setDefaultAutopilotProfile(String? profile) {
    final v = _blankToNull(profile);
    return _save(
      optimistic: state.settings.copyWith(
        llm: state.settings.llm.copyWith(
            defaultAutopilotProfile: v, clearDefaultAutopilotProfile: v == null),
      ),
      diff: <String, dynamic>{
        'llm': <String, dynamic>{'default_autopilot_profile': v},
      },
      paths: const <String>{'llm.default_autopilot_profile'},
    );
  }

  Future<void> setAutopilotOracleProfile(String? profile) {
    final v = _blankToNull(profile);
    return _save(
      optimistic: state.settings.copyWith(
        llm: state.settings.llm.copyWith(
            autopilotOracleProfile: v, clearAutopilotOracleProfile: v == null),
      ),
      diff: <String, dynamic>{
        'llm': <String, dynamic>{'autopilot_oracle_profile': v},
      },
      paths: const <String>{'llm.autopilot_oracle_profile'},
    );
  }

  Future<void> setAutopilotOraclePrimeProfile(String? profile) {
    final v = _blankToNull(profile);
    return _save(
      optimistic: state.settings.copyWith(
        llm: state.settings.llm.copyWith(
            autopilotOraclePrimeProfile: v,
            clearAutopilotOraclePrimeProfile: v == null),
      ),
      diff: <String, dynamic>{
        'llm': <String, dynamic>{'autopilot_oracle_prime_profile': v},
      },
      paths: const <String>{'llm.autopilot_oracle_prime_profile'},
    );
  }

  /// T20 — the autopilot per-task sub-agent ("worker") profile override.
  Future<void> setAutopilotWorkerProfile(String? profile) {
    final v = _blankToNull(profile);
    return _save(
      optimistic: state.settings.copyWith(
        llm: state.settings.llm.copyWith(
            autopilotWorkerProfile: v,
            clearAutopilotWorkerProfile: v == null),
      ),
      diff: <String, dynamic>{
        'llm': <String, dynamic>{'autopilot_worker_profile': v},
      },
      paths: const <String>{'llm.autopilot_worker_profile'},
    );
  }

  Future<void> setSentinelReviewProfile(String? profile) {
    final v = _blankToNull(profile);
    return _save(
      optimistic: state.settings.copyWith(
        llm: state.settings.llm.copyWith(
            sentinelReviewProfile: v, clearSentinelReviewProfile: v == null),
      ),
      diff: <String, dynamic>{
        'llm': <String, dynamic>{'sentinel_review_profile': v},
      },
      paths: const <String>{'llm.sentinel_review_profile'},
    );
  }

  /// Drop the WHOLE per-repo override (revert this repo to global), then re-read
  /// the now-inherited effective blob (PRD §5.2 "revert clears the override").
  /// No-op in global mode. On failure the prior state is left intact and the
  /// error/unauthorized flag is surfaced.
  Future<void> revertToGlobal() async {
    final key = _repoKey;
    if (state.scope != ProjectSettingsScope.project || key == null) return;

    state = state.copyWith(saving: true, clearError: true);
    final service = _ref.read(projectSettingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result =
        await service.deleteProjectOverride(baseUrl: baseUrl, repoKey: key);
    if (!mounted) return;

    switch (result) {
      case ProjectSettingsOverrideDeleteOk():
        // Re-read the effective blob — now fully inherited from global.
        await refresh();
        if (mounted) state = state.copyWith(saving: false);
      case ProjectSettingsOverrideDeleteUnauthorized():
        state = state.copyWith(
          saving: false,
          unauthorized: true,
          lastError: _sessionExpired,
        );
      case ProjectSettingsOverrideDeleteError(:final message):
        state = state.copyWith(saving: false, lastError: message);
    }
  }

  /// Core OPTIMISTIC + REVERT write. Reflects [optimistic] in [state]
  /// immediately, PUTs the partial [diff] to the active scope (global blob vs
  /// per-repo override), and:
  ///   • GLOBAL success → adopt the server's canonical merged blob + metadata.
  ///   • PROJECT success → KEEP the optimistic blob (it already equals the new
  ///     effective value), fold [paths] into [overridden], adopt the override
  ///     row's fresh metadata.
  ///   • failure/unauthorized → restore the prior blob + overridden + metadata.
  Future<void> _save({
    required ProjectSettings optimistic,
    required Map<String, dynamic> diff,
    required Set<String> paths,
  }) async {
    final prevSettings = state.settings;
    final prevOverridden = state.overridden;
    final prevUpdatedAt = state.updatedAt;
    final prevUpdatedBy = state.updatedBy;

    state = state.copyWith(
      settings: optimistic,
      saving: true,
      clearError: true,
    );

    final service = _ref.read(projectSettingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final key = _repoKey;

    if (state.scope == ProjectSettingsScope.project && key != null) {
      final result = await service.putProjectOverride(
        baseUrl: baseUrl,
        repoKey: key,
        overrides: diff,
        repoLabel: _repoLabel,
      );
      if (!mounted) return;
      switch (result) {
        case ProjectSettingsOverrideWriteOk(:final override):
          state = state.copyWith(
            saving: false,
            overridden: <String>{...prevOverridden, ...paths},
            updatedAt: override.updatedAt,
            clearUpdatedAt: override.updatedAt == null,
            updatedBy: override.updatedBy,
            unauthorized: false,
          );
        case ProjectSettingsOverrideWriteUnauthorized():
          _revert(prevSettings, prevOverridden, prevUpdatedAt, prevUpdatedBy,
              unauthorized: true, error: _sessionExpired);
        case ProjectSettingsOverrideWriteError(:final message):
          _revert(prevSettings, prevOverridden, prevUpdatedAt, prevUpdatedBy,
              error: message);
      }
    } else {
      final result =
          await service.updateGlobalSettings(baseUrl: baseUrl, diff: diff);
      if (!mounted) return;
      switch (result) {
        case GlobalSettingsLoadOk(:final result):
          state = state.copyWith(
            saving: false,
            settings: result.settings,
            updatedAt: result.updatedAt,
            clearUpdatedAt: result.updatedAt == null,
            updatedBy: result.updatedBy,
            unauthorized: false,
          );
        case GlobalSettingsLoadUnauthorized():
          _revert(prevSettings, prevOverridden, prevUpdatedAt, prevUpdatedBy,
              unauthorized: true, error: _sessionExpired);
        case GlobalSettingsLoadError(:final message):
          _revert(prevSettings, prevOverridden, prevUpdatedAt, prevUpdatedBy,
              error: message);
      }
    }
  }

  void _revert(
    ProjectSettings prevSettings,
    Set<String> prevOverridden,
    DateTime? prevUpdatedAt,
    String prevUpdatedBy, {
    bool unauthorized = false,
    required String error,
  }) {
    state = state.copyWith(
      saving: false,
      settings: prevSettings,
      overridden: prevOverridden,
      updatedAt: prevUpdatedAt,
      clearUpdatedAt: prevUpdatedAt == null,
      updatedBy: prevUpdatedBy,
      unauthorized: unauthorized,
      lastError: error,
    );
  }

  static String? _blankToNull(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}

/// Riverpod-injectable controller. Does NOT auto-refresh on construction so the
/// screen can choose its scope (global vs per-repo) before the first load; the
/// screen calls [ProjectSettingsController.refresh] in its `initState`. Tests
/// override [projectSettingsServiceProvider] with a fake service.
final projectSettingsControllerProvider = StateNotifierProvider<
    ProjectSettingsController, ProjectSettingsState>((ref) {
  return ProjectSettingsController(ref: ref);
});
