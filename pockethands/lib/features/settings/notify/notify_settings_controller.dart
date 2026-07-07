// Riverpod StateNotifier driving the Notify settings surface
// (GOCODE_NOTIFY_ENHANCEMENT PRD §3.6 / T-A2).
//
// Holds the merged [NotifySettings] blob the screen (T-A3+) renders and the
// "last changed from / when" metadata the footer surfaces (PRD §3.6). Every
// mutating setter follows the OPTIMISTIC + REVERT contract from
// `memory_screen.dart`: the new value is reflected in [state] immediately so
// the switch/tile feels instant, a PARTIAL diff is PUT to the server
// (deep-merged server-side — never the whole blob, so two editors touching
// different fields don't clobber each other, PRD §3.6), and on
// failure/unauthorized the previous value is restored so the UI never lies
// about the stored state.
//
// The server is the single source of truth: a successful PUT returns the
// canonical merged blob, so we adopt the SERVER's view (including the freshly
// stamped `updated_by` / `updated_at`) rather than trusting the local
// optimistic guess. Reads are keyed by the active account's JWT via the
// service's [authenticatedDioProvider]; the client never supplies a `user_id`
// (per-user isolation, PRD §0.4 — fail closed).

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/cache_scope.dart';
import '../../../core/server/server_config.dart';
import '../settings_cache_repository.dart';
import 'notify_settings.dart';
import 'notify_settings_service.dart';

/// Immutable state for the Notify settings screen.
@immutable
class NotifySettingsState {
  const NotifySettingsState({
    this.isLoading = true,
    this.settings = const NotifySettings(),
    this.updatedAt,
    this.updatedBy = '',
    this.saving = false,
    this.unauthorized = false,
    this.lastError,
  });

  /// True while the initial `GET /notify/settings` is in flight.
  final bool isLoading;

  /// The current merged Notify settings blob. Defaults to the conservative
  /// §3.4 defaults (auto-push OFF) until the first load completes.
  final NotifySettings settings;

  /// When the blob was last written server-side, or `null` if never written.
  final DateTime? updatedAt;

  /// `'app'` | `'cli:<label>'` — drives the "changed from your MacBook 2m ago"
  /// footer (PRD §3.6).
  final String updatedBy;

  /// True while a setting write (`PUT /notify/settings`) is in flight.
  final bool saving;

  /// The session expired (401/403) — the screen shows a sign-in hint.
  final bool unauthorized;

  /// Last error to surface (load or save), or null.
  final String? lastError;

  NotifySettingsState copyWith({
    bool? isLoading,
    NotifySettings? settings,
    DateTime? updatedAt,
    bool clearUpdatedAt = false,
    String? updatedBy,
    bool? saving,
    bool? unauthorized,
    String? lastError,
    bool clearError = false,
  }) {
    return NotifySettingsState(
      isLoading: isLoading ?? this.isLoading,
      settings: settings ?? this.settings,
      updatedAt: clearUpdatedAt ? null : (updatedAt ?? this.updatedAt),
      updatedBy: updatedBy ?? this.updatedBy,
      saving: saving ?? this.saving,
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Drives the Notify settings screen: loads the merged blob off
/// `GET /notify/settings` and persists each change as a partial PUT with
/// optimistic + revert semantics (PRD §3.6).
class NotifySettingsController extends StateNotifier<NotifySettingsState> {
  NotifySettingsController({required Ref ref})
      : _ref = ref,
        super(const NotifySettingsState());

  final Ref _ref;

  /// The repo this screen is scoped to (for the merged read), if any. Remembered
  /// across [refresh] calls so a pull-to-refresh after a write keeps the same
  /// per-repo merge view. `null` → the global settings screen.
  String? _repoKey;
  String? _repoLabel;

  /// (Re)load the merged settings off `GET /notify/settings`. Pass [repoKey] /
  /// [repoLabel] to fetch the per-repo merged view (global ← override); both are
  /// remembered for subsequent refreshes. Omit them for the global screen.
  Future<void> refresh({String? repoKey, String? repoLabel}) async {
    if (repoKey != null) _repoKey = repoKey;
    if (repoLabel != null) _repoLabel = repoLabel;
    state = state.copyWith(isLoading: true, clearError: true);

    // T-C7b-3 — cache-first hydrate (PRD §5 T-C7): paint the last-known Notify
    // blob from [SettingsCacheRepository] instantly (offline + perf win), keyed
    // by the active scope (`notify:<repo>` per-project / `notify:global`), then
    // revalidate against the network. A successful GET persists the fresh blob;
    // an offline/failed GET keeps the cached blob and swallows the error (never
    // wipe a good cache) — the typed error only surfaces when there was nothing
    // cached to fall back to. READ-ONLY hydrate (PRD §5 T-C7 / N1): there is NO
    // offline write path — the screen disables edits with a "reconnect to
    // change" affordance, so the optimistic setters never run while offline.
    final cache = _ref.read(settingsCacheRepositoryProvider);
    final scope = _ref.read(cacheScopeProvider);
    final cacheKey = SettingsCacheKeys.notify(
      (_repoKey != null && _repoKey!.isNotEmpty) ? _repoKey! : 'global',
    );

    // 1. Cache-first paint. `readBlob` never throws (null on cold/unavailable).
    // The cached metadata (updated_by/at) isn't stored, so it stays unknown
    // until the network revalidate resolves it.
    final cachedRaw = await cache.readBlob(scope: scope, key: cacheKey);
    if (!mounted) return;
    final hadCache = cachedRaw is Map;
    if (hadCache) {
      state = state.copyWith(
        isLoading: false,
        settings: NotifySettings.fromJson(cachedRaw),
        unauthorized: false,
      );
    }

    // 2. Revalidate against the server.
    final service = _ref.read(notifySettingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.getSettings(
      baseUrl: baseUrl,
      repoKey: _repoKey,
      repoLabel: _repoLabel,
    );
    if (!mounted) return;
    switch (result) {
      case NotifySettingsLoadOk(:final result):
        state = state.copyWith(
          isLoading: false,
          settings: result.settings,
          updatedAt: result.updatedAt,
          clearUpdatedAt: result.updatedAt == null,
          updatedBy: result.updatedBy,
          unauthorized: false,
        );
        // Persist the fresh blob for the next cold/offline launch.
        await cache.writeBlob(
          scope: scope,
          key: cacheKey,
          value: result.settings.toJson(),
        );
      case NotifySettingsLoadUnauthorized():
        state = state.copyWith(
          isLoading: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case NotifySettingsLoadError(:final message):
        // Offline / failed fetch: keep the cached blob if we painted one and
        // swallow the error; otherwise surface the typed error as before.
        state = hadCache
            ? state.copyWith(isLoading: false)
            : state.copyWith(isLoading: false, lastError: message);
    }
  }

  // ------------------------------------------------------------------------
  // Typed setters — each builds the OPTIMISTIC next blob + the MINIMAL partial
  // diff to PUT, then delegates to [_save]. Keeping the diff minimal (only the
  // changed leaf) is what lets two editors touch different fields without
  // clobbering each other (PRD §3.6).
  // ------------------------------------------------------------------------

  /// Auto-push master toggle (PRD §0.5 / §3.4 `auto_push.enabled`). OFF by
  /// default; the first-enable confirmation dialog is the screen's concern
  /// (T-A3) — by the time this is called the user has already confirmed.
  Future<void> setAutoPushEnabled(bool value) {
    return _save(
      optimistic: state.settings.copyWith(
        autoPush: state.settings.autoPush.copyWith(enabled: value),
      ),
      diff: <String, dynamic>{
        'auto_push': <String, dynamic>{'enabled': value},
      },
    );
  }

  /// Branch guard (PRD §0.5 / §3.4 `auto_push.allow_protected`). When false,
  /// auto-push refuses main/master.
  Future<void> setAllowProtected(bool value) {
    return _save(
      optimistic: state.settings.copyWith(
        autoPush: state.settings.autoPush.copyWith(allowProtected: value),
      ),
      diff: <String, dynamic>{
        'auto_push': <String, dynamic>{'allow_protected': value},
      },
    );
  }

  /// Default push branch (PRD §3.4 `auto_push.default_branch`). A null/blank
  /// [branch] clears the override → fall back to the current checked-out branch
  /// (§2.4), persisted as JSON `null`.
  Future<void> setDefaultBranch(String? branch) {
    final trimmed = branch?.trim();
    final clear = trimmed == null || trimmed.isEmpty;
    return _save(
      optimistic: state.settings.copyWith(
        autoPush: state.settings.autoPush.copyWith(
          defaultBranch: clear ? null : trimmed,
          clearDefaultBranch: clear,
        ),
      ),
      diff: <String, dynamic>{
        'auto_push': <String, dynamic>{'default_branch': clear ? null : trimmed},
      },
    );
  }

  /// Commit-message generation mode (PRD §2.3 / §3.4 `commit_message.mode`).
  Future<void> setCommitMessageMode(CommitMessageMode mode) {
    return _save(
      optimistic: state.settings.copyWith(
        commitMessage: state.settings.commitMessage.copyWith(mode: mode),
      ),
      diff: <String, dynamic>{
        'commit_message': <String, dynamic>{'mode': mode.name},
      },
    );
  }

  /// Per-kind notification toggles (PRD §3.4 `kinds`, D5). Persists the full
  /// `kinds` block (always all five flags) — a single self-contained group, so
  /// there's no intra-group leaf to clobber.
  Future<void> setKinds(NotifyKindToggles kinds) {
    return _save(
      optimistic: state.settings.copyWith(kinds: kinds),
      diff: <String, dynamic>{'kinds': kinds.toJson()},
    );
  }

  /// Minimum turn duration before notifying (PRD §3.4 `min_duration_seconds`,
  /// D5). 0 = always notify. Negative values are clamped to 0.
  Future<void> setMinDurationSeconds(int seconds) {
    final clamped = seconds < 0 ? 0 : seconds;
    return _save(
      optimistic: state.settings.copyWith(minDurationSeconds: clamped),
      diff: <String, dynamic>{'min_duration_seconds': clamped},
    );
  }

  /// Quiet-hours master toggle (PRD §3.4 `quiet_hours.enabled`, D5). The
  /// window/tz are edited via [setQuietHours].
  Future<void> setQuietHoursEnabled(bool value) {
    return _save(
      optimistic: state.settings.copyWith(
        quietHours: state.settings.quietHours.copyWith(enabled: value),
      ),
      diff: <String, dynamic>{
        'quiet_hours': <String, dynamic>{'enabled': value},
      },
    );
  }

  /// Replace the full quiet-hours block (PRD §3.4 `quiet_hours`) — used when the
  /// start/end time pickers or tz change. Persists the whole self-contained
  /// group at once so the window is always internally consistent.
  Future<void> setQuietHours(QuietHours quietHours) {
    return _save(
      optimistic: state.settings.copyWith(quietHours: quietHours),
      diff: <String, dynamic>{'quiet_hours': quietHours.toJson()},
    );
  }

  /// Branded desktop-banner master toggle (GOCODE_NOTIFY_DESKTOP PRD §3,
  /// `desktop.enabled`). ON by default — flips the local computer banner that
  /// the @trygocode/notify CLI raises alongside the phone push. Server-synced,
  /// so toggling here propagates to every linked machine on its next turn.
  Future<void> setDesktopEnabled(bool value) {
    return _save(
      optimistic: state.settings.copyWith(
        desktop: state.settings.desktop.copyWith(enabled: value),
      ),
      diff: <String, dynamic>{
        'desktop': <String, dynamic>{'enabled': value},
      },
    );
  }

  /// Whether the desktop banner plays the system notification sound
  /// (PRD §3 `desktop.sound`). ON by default.
  Future<void> setDesktopSound(bool value) {
    return _save(
      optimistic: state.settings.copyWith(
        desktop: state.settings.desktop.copyWith(sound: value),
      ),
      diff: <String, dynamic>{
        'desktop': <String, dynamic>{'sound': value},
      },
    );
  }

  /// Core OPTIMISTIC + REVERT write (PRD §3.6). Reflects [optimistic] in [state]
  /// immediately, PUTs the partial [diff], adopts the server's canonical merged
  /// blob on success, and restores the prior blob + metadata on failure so the
  /// UI never shows a value the server didn't accept.
  Future<void> _save({
    required NotifySettings optimistic,
    required Map<String, dynamic> diff,
  }) async {
    final prevSettings = state.settings;
    final prevUpdatedAt = state.updatedAt;
    final prevUpdatedBy = state.updatedBy;

    state = state.copyWith(
      settings: optimistic,
      saving: true,
      clearError: true,
    );

    final service = _ref.read(notifySettingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.updateSettings(baseUrl: baseUrl, diff: diff);
    if (!mounted) return;

    switch (result) {
      case NotifySettingsLoadOk(:final result):
        state = state.copyWith(
          saving: false,
          settings: result.settings,
          updatedAt: result.updatedAt,
          clearUpdatedAt: result.updatedAt == null,
          updatedBy: result.updatedBy,
          unauthorized: false,
        );
      case NotifySettingsLoadUnauthorized():
        state = state.copyWith(
          saving: false,
          settings: prevSettings,
          updatedAt: prevUpdatedAt,
          clearUpdatedAt: prevUpdatedAt == null,
          updatedBy: prevUpdatedBy,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case NotifySettingsLoadError(:final message):
        state = state.copyWith(
          saving: false,
          settings: prevSettings,
          updatedAt: prevUpdatedAt,
          clearUpdatedAt: prevUpdatedAt == null,
          updatedBy: prevUpdatedBy,
          lastError: message,
        );
    }
  }
}

/// Riverpod-injectable controller. Does NOT auto-refresh on construction so the
/// screen can choose its repo scope (global vs per-repo) before the first load;
/// the screen calls [NotifySettingsController.refresh] in its `initState`.
/// Tests override [notifySettingsServiceProvider] with a fake service.
final notifySettingsControllerProvider =
    StateNotifierProvider<NotifySettingsController, NotifySettingsState>((ref) {
  return NotifySettingsController(ref: ref);
});
