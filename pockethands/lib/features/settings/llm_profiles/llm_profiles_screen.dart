// LLM Profiles tab (M6 tracker line: "LLM Profiles tab:
// list/create/edit/delete/activate, fully working") — PRD §7.7
// "Profiles tab":
//
//   - List of saved profiles with model badge and `★ active` star.
//   - "+" → Create profile form: Name, Model, Base URL, API Key.
//   - Tap row → edit. Long-press → rename / delete.
//   - Default base URL pre-filled with
//     `https://ai2.jeltechsolutions.com/v1` so adding our AI2
//     profiles is one-tap.
//
// Deliberate scope cuts for this iteration (the tracker line
// scopes this to "list/create/edit/delete/activate"):
//
//   - `/v1/models` autocomplete on the Model field (PRD §7.7).
//     Out of scope; freeform text input is fine for v1.
//   - "Test connection" button (PRD §7.7). Not in the M6
//     checklist; planned for the polish pass.
//   - Rename gesture from long-press. The PRD calls for
//     "Long-press → rename / delete"; rename is reserved for a
//     follow-up. The long-press menu in this screen offers
//     **Delete** + **Activate**; rename happens at the M6+ polish
//     stage.
//   - In-place edit of the existing profile name. The Name field
//     is read-only in edit mode — that's how the server's
//     `POST /settings/profiles/{name}` endpoint is shaped (PRD
//     §4.1 documents a separate `/rename` endpoint for changing
//     the name).
//
// Per-user isolation is handled by the auth interceptor (PRD
// §3.6) — every request carries the active account's JWT, and
// the server namespaces profiles by `user_id`. Two signed-in
// users on the same server never see each other's profiles.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/cache/cache_scope.dart';
import '../../../core/connectivity/connectivity_controller.dart';
import '../../../core/server/server_config.dart';
import '../../conversations/profiles_repository.dart';
import '../../conversations/profiles_service.dart';
import '../../local_models/model_manager_screen.dart';
import '../system_prompt/settings_service.dart';
import 'autopilot_models_screen.dart';
import 'capability_probe_service.dart';
import 'provider_picker_screen.dart';
import 'role_cascade_screen.dart';
import 'sentinel_strings.dart';

// ─── List / state controller ──────────────────────────────────────

@immutable
class ProfilesListState {
  const ProfilesListState({
    this.isLoading = false,
    this.profiles = const <LlmProfile>[],
    this.activeProfile,
    this.unauthorized = false,
    this.lastError,
  });

  /// True while `GET /settings/profiles` is in flight.
  final bool isLoading;

  /// Last-fetched profile list.
  final List<LlmProfile> profiles;

  /// User's globally-active profile (PRD §4.1 `active_profile`).
  /// Rendered with a ★ in the list.
  final String? activeProfile;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Most recent error message (null after a successful refresh).
  final String? lastError;

  ProfilesListState copyWith({
    bool? isLoading,
    List<LlmProfile>? profiles,
    String? activeProfile,
    bool clearActiveProfile = false,
    bool? unauthorized,
    String? lastError,
    bool clearError = false,
  }) {
    return ProfilesListState(
      isLoading: isLoading ?? this.isLoading,
      profiles: profiles ?? this.profiles,
      activeProfile: clearActiveProfile
          ? null
          : (activeProfile ?? this.activeProfile),
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

class ProfilesListController extends StateNotifier<ProfilesListState> {
  ProfilesListController({required Ref ref})
      : _ref = ref,
        super(const ProfilesListState());

  final Ref _ref;

  /// (Re)fetch `/settings/profiles`. Used on screen mount and after
  /// each mutating action (create / edit / delete / activate).
  ///
  /// T-C7b-1: reads through [ProfilesRepository] so the list hydrates
  /// CACHE-FIRST — a warm cache paints the last-known profiles instantly
  /// (the offline + perf win) while a background revalidate refreshes the
  /// cache for the next mount. A cold cache awaits the network exactly as
  /// before. The repository is account-namespaced + degrades to
  /// network-only when nobody's signed in or the DB is unavailable, so the
  /// switch below is unchanged.
  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearError: true);
    final service = _ref.read(profilesServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final scope = _ref.read(cacheScopeProvider);
    final repository = _ref.read(profilesRepositoryProvider);
    final result = await repository.read(
      scope: scope,
      fetch: () => service.list(baseUrl: baseUrl),
      isOffline: _ref.read(connectivityControllerProvider).isOffline,
    );
    if (!mounted) return;
    switch (result) {
      case ListProfilesOk(:final profiles, :final activeProfile):
        state = state.copyWith(
          isLoading: false,
          profiles: profiles,
          activeProfile: activeProfile,
          clearActiveProfile: activeProfile == null,
          unauthorized: false,
        );
      case ListProfilesUnauthorized():
        state = state.copyWith(
          isLoading: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case ListProfilesError(:final message):
        state = state.copyWith(isLoading: false, lastError: message);
    }
  }

  /// Delete a profile, then refresh the list. Returns a typed
  /// result so the calling widget can drive its SnackBar.
  Future<DeleteProfileResult> delete(String name) async {
    final service = _ref.read(profilesServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result =
        await service.deleteProfile(baseUrl: baseUrl, name: name);
    // Always refresh — even on failure, the server state might
    // have moved (e.g. concurrent delete from another device).
    await refresh();
    return result;
  }

  /// Set a profile as the user's global default, then refresh the
  /// list so the ★ moves.
  Future<ActivateProfileResult> activate(String name) async {
    final service = _ref.read(profilesServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result =
        await service.activateProfile(baseUrl: baseUrl, name: name);
    await refresh();
    return result;
  }
}

final profilesListControllerProvider = StateNotifierProvider.autoDispose<
    ProfilesListController, ProfilesListState>((ref) {
  final c = ProfilesListController(ref: ref);
  // Kick off the initial fetch on mount. Discarded future is fine —
  // any error will surface via `state.lastError`.
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── "Default Ralph Wiggums Loop Model" tile (MULTI_MODEL_RUNNER §7.6)
//
// A single per-user setting that picks which LlmProfile new Ralph loops
// default to. Reads/writes the `default_ralph_runner_profile` field via
// [SettingsService] (the data layer landed in an earlier iter). Null =
// "use the user's active profile" — the runner falls through to it.

@immutable
class RalphRunnerProfileState {
  const RalphRunnerProfileState({
    this.isLoading = false,
    this.selectedProfile,
    this.unauthorized = false,
    this.lastError,
  });

  /// True while `GET /settings` is in flight.
  final bool isLoading;

  /// The user's chosen default Ralph profile name, or null = "use the
  /// active profile" (§7.6).
  final String? selectedProfile;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Most recent error message (null after a successful read/write).
  final String? lastError;

  RalphRunnerProfileState copyWith({
    bool? isLoading,
    String? selectedProfile,
    bool clearSelectedProfile = false,
    bool? unauthorized,
    String? lastError,
    bool clearError = false,
  }) {
    return RalphRunnerProfileState(
      isLoading: isLoading ?? this.isLoading,
      selectedProfile: clearSelectedProfile
          ? null
          : (selectedProfile ?? this.selectedProfile),
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

class RalphRunnerProfileController
    extends StateNotifier<RalphRunnerProfileState> {
  RalphRunnerProfileController({required Ref ref})
      : _ref = ref,
        super(const RalphRunnerProfileState(isLoading: true));

  final Ref _ref;

  /// (Re)read `default_ralph_runner_profile` off `GET /settings`.
  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearError: true);
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.getSettings(baseUrl: baseUrl);
    if (!mounted) return;
    switch (result) {
      case GetSettingsOk(:final settings):
        state = state.copyWith(
          isLoading: false,
          selectedProfile: settings.defaultRalphRunnerProfile,
          clearSelectedProfile: settings.defaultRalphRunnerProfile == null,
          unauthorized: false,
        );
      case GetSettingsUnauthorized():
        state = state.copyWith(
          isLoading: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case GetSettingsError(:final message):
        state = state.copyWith(isLoading: false, lastError: message);
    }
  }

  /// Persist the picked profile (null = "use the active profile", §7.6).
  /// Returns the typed result so the tile can drive its SnackBar.
  Future<SaveSettingsResult> pick(String? profileName) async {
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.updateField(
      'default_ralph_runner_profile',
      profileName,
      baseUrl: baseUrl,
    );
    if (!mounted) return result;
    switch (result) {
      case SaveSettingsOk():
        // Optimistic local update — the server merged the single field.
        state = state.copyWith(
          selectedProfile: profileName,
          clearSelectedProfile: profileName == null,
          unauthorized: false,
          clearError: true,
        );
      case SaveSettingsUnauthorized():
        state = state.copyWith(unauthorized: true);
      case SaveSettingsError(:final message):
        state = state.copyWith(lastError: message);
    }
    return result;
  }
}

final ralphRunnerProfileControllerProvider = StateNotifierProvider.autoDispose<
    RalphRunnerProfileController, RalphRunnerProfileState>((ref) {
  final c = RalphRunnerProfileController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── "Ralph oracle model (overseer)" tile (oracle-split PRD §5.1) ──────
//
// Sibling of the worker tile. Picks which LlmProfile the Ralph loop's ORACLE
// uses — the (typically stronger) model that answers escalated questions and
// decides when a task is too big. Reads/writes the new
// `default_ralph_oracle_profile` field via [SettingsService]. Null = "Same as
// worker" — the runner falls back to the worker profile per §4.2 (today's
// behaviour exactly).

@immutable
class RalphOracleProfileState {
  const RalphOracleProfileState({
    this.isLoading = false,
    this.selectedProfile,
    this.unauthorized = false,
    this.lastError,
  });

  /// True while `GET /settings` is in flight.
  final bool isLoading;

  /// The user's chosen oracle profile name, or null = "Same as worker"
  /// (§5.1 / §4.2 fallback).
  final String? selectedProfile;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Most recent error message (null after a successful read/write).
  final String? lastError;

  RalphOracleProfileState copyWith({
    bool? isLoading,
    String? selectedProfile,
    bool clearSelectedProfile = false,
    bool? unauthorized,
    String? lastError,
    bool clearError = false,
  }) {
    return RalphOracleProfileState(
      isLoading: isLoading ?? this.isLoading,
      selectedProfile: clearSelectedProfile
          ? null
          : (selectedProfile ?? this.selectedProfile),
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

class RalphOracleProfileController
    extends StateNotifier<RalphOracleProfileState> {
  RalphOracleProfileController({required Ref ref})
      : _ref = ref,
        super(const RalphOracleProfileState(isLoading: true));

  final Ref _ref;

  /// (Re)read `default_ralph_oracle_profile` off `GET /settings`.
  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearError: true);
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.getSettings(baseUrl: baseUrl);
    if (!mounted) return;
    switch (result) {
      case GetSettingsOk(:final settings):
        state = state.copyWith(
          isLoading: false,
          selectedProfile: settings.defaultRalphOracleProfile,
          clearSelectedProfile: settings.defaultRalphOracleProfile == null,
          unauthorized: false,
        );
      case GetSettingsUnauthorized():
        state = state.copyWith(
          isLoading: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case GetSettingsError(:final message):
        state = state.copyWith(isLoading: false, lastError: message);
    }
  }

  /// Persist the picked profile (null = "Same as worker", §5.1).
  /// Returns the typed result so the tile can drive its SnackBar.
  Future<SaveSettingsResult> pick(String? profileName) async {
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.updateField(
      'default_ralph_oracle_profile',
      profileName,
      baseUrl: baseUrl,
    );
    if (!mounted) return result;
    switch (result) {
      case SaveSettingsOk():
        // Optimistic local update — the server merged the single field.
        state = state.copyWith(
          selectedProfile: profileName,
          clearSelectedProfile: profileName == null,
          unauthorized: false,
          clearError: true,
        );
      case SaveSettingsUnauthorized():
        state = state.copyWith(unauthorized: true);
      case SaveSettingsError(:final message):
        state = state.copyWith(lastError: message);
    }
    return result;
  }
}

final ralphOracleProfileControllerProvider = StateNotifierProvider.autoDispose<
    RalphOracleProfileController, RalphOracleProfileState>((ref) {
  final c = RalphOracleProfileController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── "Oracle Prime model (rescuer)" tile (Oracle-Prime PRD §5) ────────
//
// Third sibling in the "Ralph loop models" group. Picks which LlmProfile the
// loop's ORACLE PRIME uses — the last-resort rescuer that takes over when the
// worker gets stuck repeating itself, fixes the blocker, then hands back.
// Reads/writes the new `default_ralph_oracle_prime_profile` field via
// [SettingsService]. Null = "Same as Oracle" — the runner falls back to the
// oracle profile (which itself falls back to the worker) per §4.5.

@immutable
class RalphOraclePrimeProfileState {
  const RalphOraclePrimeProfileState({
    this.isLoading = false,
    this.selectedProfile,
    this.unauthorized = false,
    this.lastError,
  });

  /// True while `GET /settings` is in flight.
  final bool isLoading;

  /// The user's chosen oracle-prime profile name, or null = "Same as Oracle"
  /// (§5 / §4.5 fallback chain).
  final String? selectedProfile;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Most recent error message (null after a successful read/write).
  final String? lastError;

  RalphOraclePrimeProfileState copyWith({
    bool? isLoading,
    String? selectedProfile,
    bool clearSelectedProfile = false,
    bool? unauthorized,
    String? lastError,
    bool clearError = false,
  }) {
    return RalphOraclePrimeProfileState(
      isLoading: isLoading ?? this.isLoading,
      selectedProfile: clearSelectedProfile
          ? null
          : (selectedProfile ?? this.selectedProfile),
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

class RalphOraclePrimeProfileController
    extends StateNotifier<RalphOraclePrimeProfileState> {
  RalphOraclePrimeProfileController({required Ref ref})
      : _ref = ref,
        super(const RalphOraclePrimeProfileState(isLoading: true));

  final Ref _ref;

  /// (Re)read `default_ralph_oracle_prime_profile` off `GET /settings`.
  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearError: true);
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.getSettings(baseUrl: baseUrl);
    if (!mounted) return;
    switch (result) {
      case GetSettingsOk(:final settings):
        state = state.copyWith(
          isLoading: false,
          selectedProfile: settings.defaultRalphOraclePrimeProfile,
          clearSelectedProfile:
              settings.defaultRalphOraclePrimeProfile == null,
          unauthorized: false,
        );
      case GetSettingsUnauthorized():
        state = state.copyWith(
          isLoading: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case GetSettingsError(:final message):
        state = state.copyWith(isLoading: false, lastError: message);
    }
  }

  /// Persist the picked profile (null = "Same as Oracle", §5).
  /// Returns the typed result so the tile can drive its SnackBar.
  Future<SaveSettingsResult> pick(String? profileName) async {
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.updateField(
      'default_ralph_oracle_prime_profile',
      profileName,
      baseUrl: baseUrl,
    );
    if (!mounted) return result;
    switch (result) {
      case SaveSettingsOk():
        // Optimistic local update — the server merged the single field.
        state = state.copyWith(
          selectedProfile: profileName,
          clearSelectedProfile: profileName == null,
          unauthorized: false,
          clearError: true,
        );
      case SaveSettingsUnauthorized():
        state = state.copyWith(unauthorized: true);
      case SaveSettingsError(:final message):
        state = state.copyWith(lastError: message);
    }
    return result;
  }
}

final ralphOraclePrimeProfileControllerProvider = StateNotifierProvider
    .autoDispose<RalphOraclePrimeProfileController,
        RalphOraclePrimeProfileState>((ref) {
  final c = RalphOraclePrimeProfileController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

/// What [_showLlmProfilePicker] returns when the user taps a row. Shared by
/// the "Default Ralph Wiggums Loop Model" and "Default Sentinel Review Model"
/// tiles — both converge on the same picker (SENTINEL_MULTI_TENANT §7.1).
class _LlmProfilePick {
  const _LlmProfilePick(this.name) : useActive = false;
  const _LlmProfilePick.active()
      : name = null,
        useActive = true;

  /// Profile name to set, or null when [useActive] is true.
  final String? name;

  /// True for the "Use my active profile" row (sets the setting to null).
  final bool useActive;
}

/// Shared profile-picker bottom sheet. The Ralph-worker, Ralph-oracle, and
/// Sentinel-review tiles all open this (SENTINEL_MULTI_TENANT §7.1 / oracle
/// split §5.1 — "all tiles converge on the same picker widget"). [keyPrefix]
/// namespaces the row `ValueKey`s (e.g. `ralph-profile-pick-*` vs
/// `oracle-profile-pick-*` vs `sentinel-profile-pick-*`) so each tile's widget
/// tests can target its own rows; [label]/[helperText] supply the per-tile
/// header copy. [activeRowLabel] is the text of the top "use the fallback" row
/// (default "Use my active profile"; the oracle tile passes "Same as worker"
/// per §5.1). Returns null if the sheet is dismissed.
Future<_LlmProfilePick?> _showLlmProfilePicker(
  BuildContext context, {
  required List<LlmProfile> profiles,
  required String? current,
  required String label,
  required String helperText,
  required String keyPrefix,
  String activeRowLabel = 'Use my active profile',
}) {
  return showModalBottomSheet<_LlmProfilePick>(
    context: context,
    isScrollControlled: true,
    builder: (sheetCtx) {
      final text = Theme.of(sheetCtx).textTheme;
      return SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const SizedBox(height: 8),
            ListTile(
              title: Text(label, style: text.titleMedium),
              subtitle: Text(helperText),
            ),
            const Divider(height: 1),
            ListTile(
              key: ValueKey('$keyPrefix-active'),
              leading: Icon(
                current == null
                    ? Icons.check
                    : Icons.radio_button_unchecked,
              ),
              title: Text(activeRowLabel),
              onTap: () =>
                  Navigator.of(sheetCtx).pop(const _LlmProfilePick.active()),
            ),
            for (final p in profiles)
              ListTile(
                key: ValueKey('$keyPrefix-${p.name}'),
                leading: Icon(
                  current == p.name
                      ? Icons.check
                      : Icons.radio_button_unchecked,
                ),
                title: Text(p.name),
                subtitle: p.model == null ? null : Text(p.model!),
                onTap: () =>
                    Navigator.of(sheetCtx).pop(_LlmProfilePick(p.name)),
              ),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
}

// ─── Capability gate (Agentic-Capability Gate PRD §3.5/§3.6, T3) ──────────
//
// Shared between the Worker + Oracle Prime tiles (BLOCK on a probe hard-fail)
// and the Oracle tile (WARN only). Keeps the per-tile pick handlers thin and
// the copy/keys in one place so the widget tests can target them.

/// Human-readable body explaining WHY a model failed the agentic probe. The
/// `unauthorized` reason gets the "fix your key" copy (§3.5); the other
/// deterministic reasons get the "can't tool-call → would stall silently" copy
/// (§3.6). [roleNoun] is the role the model was being assigned to, e.g.
/// "a Worker" / "Oracle Prime".
String _capabilityFailureBody(
  CapabilityProbeVerdict verdict,
  String roleNoun,
) {
  final model = verdict.model ?? 'This model';
  if (verdict.reason == CapabilityProbeReason.unauthorized) {
    return "$model couldn't be verified because the API key was rejected. "
        'Fix the key on this profile, then try again.';
  }
  if (verdict.reason == CapabilityProbeReason.contextTooSmall) {
    return "$model can't even hold the agent's system prompt — its context "
        "window is too small to run agentic work as $roleNoun. Autopilot "
        'would stall. Pick a model with a larger context window.';
  }
  // model_returned_no_tool_call / model_refused_prompt.
  return "$model can't run agentic work — it didn't make a tool call, so it "
      "can't reliably edit, create, or delete files as $roleNoun. Autopilot "
      'would stall silently. Pick a tool-calling model, or use it anyway.';
}

/// Outcome of a background capability probe for an AGENTIC role.
enum _BgProbeAction {
  /// Probe passed (or was inconclusive / unreachable) — nothing to do.
  none,

  /// Probe deterministically said "can't tool-call" — caller should offer the
  /// user a deferred "keep anyway / revert" choice.
  hardFail,
}

/// Runs the capability probe AFTER the save has already landed, so the UI never
/// blocks on it (snappy-save fix). Reasoning models behind the AI2 `cp/` bridge
/// (opus / sonnet) can take 8–28 s to answer even a trivial probe — blocking the
/// save on that is the bug. Instead we save instantly, then verify in the
/// background and surface a non-blocking warning only if the model genuinely
/// can't tool-call.
///
/// Returns [_BgProbeAction.hardFail] only on a deterministic block reason; every
/// other outcome (capable / provider_error / unreachable / timeout) returns
/// [_BgProbeAction.none] — an unreachable probe must NEVER nag (§3.5).
Future<({_BgProbeAction action, CapabilityProbeVerdict? verdict})>
    _runBackgroundCapabilityProbe(
  WidgetRef ref, {
  required String profileName,
}) async {
  final baseUrl = ref.read(serverConfigProvider).baseUrl;
  final sw = Stopwatch()..start();
  final outcome = await ref
      .read(capabilityProbeServiceProvider)
      .probe(profileName: profileName, baseUrl: baseUrl);
  sw.stop();
  // Light observability so a future timeout/latency regression isn't invisible
  // (an unreachable probe maps to `none` and otherwise looks like a clean pass).
  final outcomeLabel = switch (outcome) {
    CapabilityProbeOk(:final verdict) =>
      'ok(capable=${verdict.agenticCapable},reason=${verdict.reason})',
    CapabilityProbeUnreachable() => 'unreachable',
  };
  debugPrint(
    '[capability-probe] profile=$profileName took=${sw.elapsedMilliseconds}ms '
    'outcome=$outcomeLabel',
  );
  if (outcome is CapabilityProbeOk &&
      !outcome.verdict.agenticCapable &&
      outcome.verdict.reason.blocksAgenticAssignment) {
    return (action: _BgProbeAction.hardFail, verdict: outcome.verdict);
  }
  return (action: _BgProbeAction.none, verdict: null);
}

/// Reverts an agentic role's profile back to [previous] after the user taps
/// "Switch back" on the deferred capability dialog. Unlike the original optimistic
/// save, this DOES inspect the result so a failed rollback is surfaced rather than
/// silently leaving the app on the probe-failing model (Sentinel: error-path
/// regression). On a successful revert it also restores the force flag:
///   - `previous == null` ("use active") → clear the force flag.
///   - `previous != null` → set the force flag `true`. The previous model was
///     one the user had explicitly selected; re-asserting force is safe (the
///     runtime only consults it when a probe fails, so it's a no-op for a
///     capable model) and avoids losing a prior "kept a hard-fail model"
///     acknowledgement that the optimistic clear-to-false had wiped.
/// Returns `true` if the revert write succeeded.
Future<bool> _revertAgenticProfile(
  WidgetRef ref, {
  required Future<SaveSettingsResult> Function(String?) pickPrevious,
  required String forceField,
  required String? previous,
}) async {
  final r = await pickPrevious(previous);
  if (r is! SaveSettingsOk) return false;
  // ignore: discarded_futures
  unawaited(ref.read(settingsServiceProvider).updateField(
        forceField,
        previous != null,
        baseUrl: ref.read(serverConfigProvider).baseUrl,
      ));
  return true;
}

/// Deferred warning shown AFTER a snappy save when the background probe found
/// the just-saved model can't tool-call. Lets the user keep it (it's already
/// saved) or revert to [previous]. Returns `true` if the user chose to revert.
Future<bool> _showDeferredCapabilityWarning(
  BuildContext context, {
  required CapabilityProbeVerdict verdict,
  required String roleNoun,
}) async {
  final revert = await showDialog<bool>(
    context: context,
    builder: (dialogCtx) {
      return AlertDialog(
        key: const ValueKey('capability-deferred-dialog'),
        title: const Text("Heads up: this model may not run agentic work"),
        content: Text(
          '${_capabilityFailureBody(verdict, roleNoun)}\n\n'
          "It's already saved. Keep it, or switch back to your previous "
          'model?',
        ),
        actions: [
          TextButton(
            key: const ValueKey('capability-deferred-keep'),
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('Keep it'),
          ),
          TextButton(
            key: const ValueKey('capability-deferred-revert'),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('Switch back'),
          ),
        ],
      );
    },
  );
  return revert == true;
}

/// The "Ralph worker model" tile (oracle-split PRD §5.1). This is the existing
/// `default_ralph_runner_profile` setting — relabelled + regrouped from the old
/// "Default Ralph Wiggums Loop Model" tile (the field/wire shape is unchanged;
/// only the label moved). It picks the model each Ralph iteration uses to do
/// the bulk coding work; the sibling oracle tile picks the overseer model.
class DefaultRalphRunnerProfileTile extends ConsumerStatefulWidget {
  const DefaultRalphRunnerProfileTile({super.key});

  /// Sibling settings flag written when the user picks a probe-failing model
  /// via "Use anyway (advanced)" (§3.6) — suppresses the runtime re-nag.
  static const String forceField = 'default_ralph_runner_profile_force';

  /// The worker tile label (oracle-split PRD §5.1).
  static const String label = 'Default Autopilot Model';

  /// Helper text shown under the picker header (§5.1).
  static const String helperText =
      'The model each Autopilot loop iteration uses to do the bulk coding work.';

  @override
  ConsumerState<DefaultRalphRunnerProfileTile> createState() =>
      _DefaultRalphRunnerProfileTileState();
}

class _DefaultRalphRunnerProfileTileState
    extends ConsumerState<DefaultRalphRunnerProfileTile> {
  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ralphRunnerProfileControllerProvider);
    final selected = state.selectedProfile;
    return ListTile(
      key: const ValueKey('default-ralph-runner-profile'),
      leading: const Icon(Icons.smart_toy_outlined),
      title: const Text(DefaultRalphRunnerProfileTile.label),
      subtitle: Text(
        selected == null
            ? 'Not set — Autopilot will use your active profile'
            : 'Currently: $selected',
      ),
      // PER_ROLE_CASCADE: tapping the tile opens the dedicated Worker cascade
      // page (primary + ordered fallbacks + role test). Long-press keeps the
      // fast in-place picker (with its snappy-save + background verify) for
      // users who just want to swap the primary without leaving the list.
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.pushNamed(
        RoleCascadeScreen.routeName,
        pathParameters: {'role': CascadeRole.worker.slug},
      ),
      onLongPress: () => _pickRalphProfile(context),
    );
  }

  Future<void> _pickRalphProfile(BuildContext context) async {
    final profiles = ref.read(profilesListControllerProvider).profiles;
    final current =
        ref.read(ralphRunnerProfileControllerProvider).selectedProfile;
    final pick = await _showLlmProfilePicker(
      context,
      profiles: profiles,
      current: current,
      label: DefaultRalphRunnerProfileTile.label,
      helperText: DefaultRalphRunnerProfileTile.helperText,
      keyPrefix: 'ralph-profile-pick',
    );
    if (pick == null || !context.mounted) return;
    final profileName = pick.useActive ? null : pick.name;
    final previous = current; // for a deferred "switch back" revert

    // SNAPPY SAVE (capability-probe-blocking-fix): save FIRST, verify AFTER.
    // Reasoning models behind the AI2 `cp/` bridge take 8–28 s to answer even a
    // trivial probe; blocking the save on that made the picker feel frozen for
    // ~8 s and often failed (ReadTimeout → inconclusive). We now persist the
    // pick immediately, then probe in the background and offer a deferred
    // "switch back" only on a deterministic hard-fail.
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await ref
        .read(ralphRunnerProfileControllerProvider.notifier)
        .pick(profileName);
    if (!context.mounted) return;
    switch (r) {
      case SaveSettingsOk():
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              profileName == null
                  ? 'Autopilot will use your active profile'
                  : 'Autopilot will use $profileName',
            ),
          ),
        );
        // Clear the force flag on a clean save; a hard-fail below re-sets it.
        if (profileName != null) {
          // ignore: discarded_futures
          unawaited(ref.read(settingsServiceProvider).updateField(
                DefaultRalphRunnerProfileTile.forceField,
                false,
                baseUrl: ref.read(serverConfigProvider).baseUrl,
              ));
          // Background verify (non-blocking) — Worker is agentic, so a
          // deterministic hard-fail offers a deferred "switch back".
          unawaited(_verifyRalphWorkerInBackground(profileName, previous));
        }
      case SaveSettingsUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case SaveSettingsError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// Background capability check for the just-saved Worker model. Runs AFTER the
  /// save lands (snappy-save fix) so the picker never blocks on the 8–28 s
  /// reasoning-model probe. On a deterministic hard-fail it offers the user a
  /// deferred "switch back" to [previous]; if they keep it, we set the force
  /// flag so the runtime doesn't re-nag.
  Future<void> _verifyRalphWorkerInBackground(
    String profileName,
    String? previous,
  ) async {
    final result =
        await _runBackgroundCapabilityProbe(ref, profileName: profileName);
    if (!mounted || result.action != _BgProbeAction.hardFail) return;
    final revert = await _showDeferredCapabilityWarning(
      context,
      verdict: result.verdict!,
      roleNoun: 'a Worker',
    );
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (revert) {
      // Switch back to what they had before the (probe-failing) pick — and
      // surface a failure so the user isn't left on the bad model thinking it
      // reverted (Sentinel: error-path regression).
      final ok = await _revertAgenticProfile(
        ref,
        pickPrevious: (p) =>
            ref.read(ralphRunnerProfileControllerProvider.notifier).pick(p),
        forceField: DefaultRalphRunnerProfileTile.forceField,
        previous: previous,
      );
      if (mounted && !ok) {
        messenger?.showSnackBar(
          const SnackBar(
            content: Text(
              "Couldn't switch back — still on the new model. Try again.",
            ),
          ),
        );
      }
    } else {
      // Kept it → set the force flag so the runtime suppresses the re-nag.
      // ignore: discarded_futures
      unawaited(ref.read(settingsServiceProvider).updateField(
            DefaultRalphRunnerProfileTile.forceField,
            true,
            baseUrl: ref.read(serverConfigProvider).baseUrl,
          ));
    }
  }
}

/// The "Ralph oracle model (overseer)" tile (oracle-split PRD §5.1). Sibling of
/// the worker tile; binds the new `default_ralph_oracle_profile` field. The
/// picker's top row is "Same as worker" (writes null), not "Use my active
/// profile" — null means the oracle reuses the worker model per §4.2.
class DefaultRalphOracleProfileTile extends ConsumerStatefulWidget {
  const DefaultRalphOracleProfileTile({super.key});

  /// The oracle tile label (oracle-split PRD §5.1).
  static const String label = 'Autopilot oracle model (overseer)';

  /// Helper text shown under the picker header (§5.1).
  static const String helperText =
      "Answers the loop's escalated questions and decides when a task is too "
      "big. Leave as 'Same as worker' to reuse the worker model.";

  /// The top picker row that clears the setting back to null (§5.1).
  static const String sameAsWorkerLabel = 'Same as worker';

  @override
  ConsumerState<DefaultRalphOracleProfileTile> createState() =>
      _DefaultRalphOracleProfileTileState();
}

class _DefaultRalphOracleProfileTileState
    extends ConsumerState<DefaultRalphOracleProfileTile> {
  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ralphOracleProfileControllerProvider);
    final selected = state.selectedProfile;
    return ListTile(
      key: const ValueKey('default-ralph-oracle-profile'),
      leading: const Icon(Icons.psychology_outlined),
      title: const Text(DefaultRalphOracleProfileTile.label),
      subtitle: Text(
        selected == null
            ? 'Same as worker — the oracle reuses your worker model'
            : 'Currently: $selected',
      ),
      // PER_ROLE_CASCADE: tap → dedicated Oracle cascade page; long-press →
      // fast in-place primary picker.
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.pushNamed(
        RoleCascadeScreen.routeName,
        pathParameters: {'role': CascadeRole.oracle.slug},
      ),
      onLongPress: () => _pickOracleProfile(context),
    );
  }

  Future<void> _pickOracleProfile(BuildContext context) async {
    final profiles = ref.read(profilesListControllerProvider).profiles;
    final current =
        ref.read(ralphOracleProfileControllerProvider).selectedProfile;
    final pick = await _showLlmProfilePicker(
      context,
      profiles: profiles,
      current: current,
      label: DefaultRalphOracleProfileTile.label,
      helperText: DefaultRalphOracleProfileTile.helperText,
      keyPrefix: 'oracle-profile-pick',
      activeRowLabel: DefaultRalphOracleProfileTile.sameAsWorkerLabel,
    );
    if (pick == null || !context.mounted) return;
    final profileName = pick.useActive ? null : pick.name;

    // SNAPPY SAVE (capability-probe-blocking-fix): the Oracle only reasons, so
    // a probe hard-fail WARNS but never blocks. Save FIRST (instant), then
    // verify in the background and surface a non-blocking warning snackbar if
    // the model can't tool-call. No more ~8 s freeze on a reasoning model.
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await ref
        .read(ralphOracleProfileControllerProvider.notifier)
        .pick(profileName);
    if (!context.mounted) return;
    switch (r) {
      case SaveSettingsOk():
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              profileName == null
                  ? 'Oracle will use the same model as the worker'
                  : 'Oracle will use $profileName',
            ),
          ),
        );
        if (profileName != null) {
          unawaited(_warnOracleInBackground(profileName));
        }
      case SaveSettingsUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case SaveSettingsError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// Background capability check for the just-saved Oracle model. The Oracle
  /// only reasons, so a hard-fail is a non-blocking warning (never reverts) —
  /// it just can't double as a rescuer. Runs after the save lands so the
  /// picker stays snappy.
  Future<void> _warnOracleInBackground(String profileName) async {
    final result =
        await _runBackgroundCapabilityProbe(ref, profileName: profileName);
    if (!mounted || result.action != _BgProbeAction.hardFail) return;
    final model = result.verdict?.model ?? profileName;
    final messenger = ScaffoldMessenger.maybeOf(context);
    // Clear the "saved" confirmation that's currently on screen so the warning
    // surfaces immediately instead of queueing behind it.
    messenger
      ?..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          key: const ValueKey('oracle-capability-warning'),
          content: Text(
            "$model didn't make a tool call in the probe. That's usually fine "
            "for the oracle (it only reasons), but it can't act as a rescuer.",
          ),
        ),
      );
  }
}

/// The "Oracle Prime model (rescuer)" tile (Oracle-Prime PRD §5). Third sibling
/// in the "Ralph loop models" group; binds the new
/// `default_ralph_oracle_prime_profile` field. The picker's top row is "Same as
/// Oracle" (writes null), not "Use my active profile" — null means Oracle Prime
/// reuses the oracle model per the §4.5 fallback chain.
class DefaultRalphOraclePrimeProfileTile extends ConsumerStatefulWidget {
  const DefaultRalphOraclePrimeProfileTile({super.key});

  /// The oracle-prime tile label (Oracle-Prime PRD §5).
  static const String label = 'Oracle Prime model (rescuer)';

  /// Helper text shown under the picker header (§5 subtitle).
  static const String helperText =
      'Steps in only when the Worker gets stuck repeating itself — takes over, '
      "fixes the blocker, then hands back. Rare but powerful; pick your "
      "strongest model. 'Same as Oracle' to reuse it.";

  /// The top picker row that clears the setting back to null (§5).
  static const String sameAsOracleLabel = 'Same as Oracle';

  /// Sibling settings flag written when the user picks a probe-failing model
  /// via "Use anyway (advanced)" (§3.6) — suppresses the runtime re-nag.
  static const String forceField = 'default_ralph_oracle_prime_profile_force';

  @override
  ConsumerState<DefaultRalphOraclePrimeProfileTile> createState() =>
      _DefaultRalphOraclePrimeProfileTileState();
}

class _DefaultRalphOraclePrimeProfileTileState
    extends ConsumerState<DefaultRalphOraclePrimeProfileTile> {
  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ralphOraclePrimeProfileControllerProvider);
    final selected = state.selectedProfile;
    return ListTile(
      key: const ValueKey('default-ralph-oracle-prime-profile'),
      leading: const Icon(Icons.shield_moon_outlined),
      title: const Text(DefaultRalphOraclePrimeProfileTile.label),
      subtitle: Text(
        selected == null
            ? 'Same as Oracle — Oracle Prime reuses your oracle model'
            : 'Currently: $selected',
      ),
      // PER_ROLE_CASCADE: tap → dedicated Oracle Prime cascade page;
      // long-press → fast in-place primary picker.
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.pushNamed(
        RoleCascadeScreen.routeName,
        pathParameters: {'role': CascadeRole.oraclePrime.slug},
      ),
      onLongPress: () => _pickOraclePrimeProfile(context),
    );
  }

  Future<void> _pickOraclePrimeProfile(BuildContext context) async {
    final profiles = ref.read(profilesListControllerProvider).profiles;
    final current =
        ref.read(ralphOraclePrimeProfileControllerProvider).selectedProfile;
    final pick = await _showLlmProfilePicker(
      context,
      profiles: profiles,
      current: current,
      label: DefaultRalphOraclePrimeProfileTile.label,
      helperText: DefaultRalphOraclePrimeProfileTile.helperText,
      keyPrefix: 'oracle-prime-profile-pick',
      activeRowLabel: DefaultRalphOraclePrimeProfileTile.sameAsOracleLabel,
    );
    if (pick == null || !context.mounted) return;
    final profileName = pick.useActive ? null : pick.name;
    final previous = current; // for a deferred "switch back" revert

    // SNAPPY SAVE (capability-probe-blocking-fix): Oracle Prime temporarily
    // ACTS as a Worker, so it is agentic and a hard-fail offers a deferred
    // "switch back". Save FIRST (instant), then verify in the background —
    // no more ~8 s freeze on a reasoning model.
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await ref
        .read(ralphOraclePrimeProfileControllerProvider.notifier)
        .pick(profileName);
    if (!context.mounted) return;
    switch (r) {
      case SaveSettingsOk():
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              profileName == null
                  ? 'Oracle Prime will use the same model as the oracle'
                  : 'Oracle Prime will use $profileName',
            ),
          ),
        );
        if (profileName != null) {
          // Clear the force flag on a clean save; a hard-fail re-sets it.
          // ignore: discarded_futures
          unawaited(ref.read(settingsServiceProvider).updateField(
                DefaultRalphOraclePrimeProfileTile.forceField,
                false,
                baseUrl: ref.read(serverConfigProvider).baseUrl,
              ));
          unawaited(_verifyOraclePrimeInBackground(profileName, previous));
        }
      case SaveSettingsUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case SaveSettingsError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// Background capability check for the just-saved Oracle Prime model. Mirrors
  /// the Worker flow (Oracle Prime is agentic): a deterministic hard-fail
  /// offers a deferred "switch back" to [previous]; keeping it sets the force
  /// flag to suppress the runtime re-nag.
  Future<void> _verifyOraclePrimeInBackground(
    String profileName,
    String? previous,
  ) async {
    final result =
        await _runBackgroundCapabilityProbe(ref, profileName: profileName);
    if (!mounted || result.action != _BgProbeAction.hardFail) return;
    final revert = await _showDeferredCapabilityWarning(
      context,
      verdict: result.verdict!,
      roleNoun: 'Oracle Prime',
    );
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (revert) {
      final ok = await _revertAgenticProfile(
        ref,
        pickPrevious: (p) => ref
            .read(ralphOraclePrimeProfileControllerProvider.notifier)
            .pick(p),
        forceField: DefaultRalphOraclePrimeProfileTile.forceField,
        previous: previous,
      );
      if (mounted && !ok) {
        messenger?.showSnackBar(
          const SnackBar(
            content: Text(
              "Couldn't switch back — still on the new model. Try again.",
            ),
          ),
        );
      }
    } else {
      // ignore: discarded_futures
      unawaited(ref.read(settingsServiceProvider).updateField(
            DefaultRalphOraclePrimeProfileTile.forceField,
            true,
            baseUrl: ref.read(serverConfigProvider).baseUrl,
          ));
    }
  }
}

// ─── "Default Sentinel Review Model" tile (SENTINEL_MULTI_TENANT §7.1) ──
//
// Sibling of the Ralph tile. Picks which `LlmProfile` Sentinel uses when it
// reviews the signed-in user's code. Reads/writes the
// `default_sentinel_review_profile` field via [SettingsService]. Null = "use
// the user's active profile" — Sentinel falls back to the operator default
// server-side (PRD §3.3). The tile is hidden behind the
// `feature.sentinel_review_profile_picker` flag (PRD §9.1) until the
// server-side sync + Sentinel core are verified.

/// Feature flag for the "Default Sentinel Review Model" tile
/// (`feature.sentinel_review_profile_picker`, PRD §9.1). Now defaults to
/// `true` (T-10): the v22 deploy shipped the Sentinel mode-1 core plus the
/// `sentinel_sync` overlay, and `default_sentinel_review_profile` round-trips
/// through `GET/PATCH /settings`, so the tile is verified and visible by
/// default. The tile degrades gracefully if the server lacks the field (the
/// `GET /settings` slice reads it as null → "Not configured"). Still
/// overridable in widget tests (e.g.
/// `featureSentinelReviewProfilePickerProvider.overrideWithValue(false)`).
final featureSentinelReviewProfilePickerProvider =
    Provider<bool>((ref) => true);

@immutable
class SentinelReviewProfileState {
  const SentinelReviewProfileState({
    this.isLoading = false,
    this.selectedProfile,
    this.unauthorized = false,
    this.lastError,
  });

  /// True while `GET /settings` is in flight.
  final bool isLoading;

  /// The user's chosen Sentinel-review profile name, or null = "use the
  /// active profile" (§7.1).
  final String? selectedProfile;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Most recent error message (null after a successful read/write).
  final String? lastError;

  SentinelReviewProfileState copyWith({
    bool? isLoading,
    String? selectedProfile,
    bool clearSelectedProfile = false,
    bool? unauthorized,
    String? lastError,
    bool clearError = false,
  }) {
    return SentinelReviewProfileState(
      isLoading: isLoading ?? this.isLoading,
      selectedProfile: clearSelectedProfile
          ? null
          : (selectedProfile ?? this.selectedProfile),
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

class SentinelReviewProfileController
    extends StateNotifier<SentinelReviewProfileState> {
  SentinelReviewProfileController({required Ref ref})
      : _ref = ref,
        super(const SentinelReviewProfileState(isLoading: true));

  final Ref _ref;

  /// (Re)read `default_sentinel_review_profile` off `GET /settings`.
  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearError: true);
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.getSettings(baseUrl: baseUrl);
    if (!mounted) return;
    switch (result) {
      case GetSettingsOk(:final settings):
        state = state.copyWith(
          isLoading: false,
          selectedProfile: settings.defaultSentinelReviewProfile,
          clearSelectedProfile:
              settings.defaultSentinelReviewProfile == null,
          unauthorized: false,
        );
      case GetSettingsUnauthorized():
        state = state.copyWith(
          isLoading: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case GetSettingsError(:final message):
        state = state.copyWith(isLoading: false, lastError: message);
    }
  }

  /// Persist the picked profile (null = "use the active profile", §7.1).
  /// Returns the typed result so the tile can drive its SnackBar.
  Future<SaveSettingsResult> pick(String? profileName) async {
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.updateField(
      'default_sentinel_review_profile',
      profileName,
      baseUrl: baseUrl,
    );
    if (!mounted) return result;
    switch (result) {
      case SaveSettingsOk():
        // Optimistic local update — the server merged the single field.
        state = state.copyWith(
          selectedProfile: profileName,
          clearSelectedProfile: profileName == null,
          unauthorized: false,
          clearError: true,
        );
      case SaveSettingsUnauthorized():
        state = state.copyWith(unauthorized: true);
      case SaveSettingsError(:final message):
        state = state.copyWith(lastError: message);
    }
    return result;
  }
}

final sentinelReviewProfileControllerProvider = StateNotifierProvider
    .autoDispose<SentinelReviewProfileController, SentinelReviewProfileState>(
        (ref) {
  final c = SentinelReviewProfileController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

/// The "Default Sentinel Review Model" tile (§7.1). The label string is
/// exact — the user named the feature and case + wording matter.
class DefaultSentinelReviewProfileTile extends ConsumerWidget {
  const DefaultSentinelReviewProfileTile({super.key});

  /// The exact, user-specified label (SENTINEL_MULTI_TENANT §2.1, §7.1).
  static const String label = 'Default Sentinel Review Model';

  /// Helper text shown under the picker header (PRD §7.1).
  static const String helperText =
      'Sentinel will use this model when reviewing your code. '
      'Defaults to your active profile.';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(sentinelReviewProfileControllerProvider);
    final selected = state.selectedProfile;
    return ListTile(
      key: const ValueKey('default_sentinel_review_profile_tile'),
      leading: const Icon(Icons.policy_outlined),
      title: const Text(label),
      subtitle: Text(
        selected == null
            ? 'Not configured — Sentinel will fall back to the operator '
                'default.'
            : 'Currently: $selected',
      ),
      // AC-1: a compact info button sits before the chevron. It has its own
      // `onPressed`, so tapping it opens the explainer dialog WITHOUT triggering
      // the model picker (the ListTile.onTap below). The IconButton is a
      // separate hit target inside `trailing`, so it swallows the tap.
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: const ValueKey('default_sentinel_review_profile_info'),
            tooltip: SentinelStrings.infoIconTooltip,
            icon: const Icon(Icons.info_outline, size: 18),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            onPressed: () => _showSentinelInfoDialog(context),
          ),
          const Icon(Icons.chevron_right),
        ],
      ),
      onTap: () => _pickSentinelProfile(context, ref),
    );
  }

  Future<void> _pickSentinelProfile(
      BuildContext context, WidgetRef ref) async {
    final profiles = ref.read(profilesListControllerProvider).profiles;
    final current =
        ref.read(sentinelReviewProfileControllerProvider).selectedProfile;
    final pick = await _showLlmProfilePicker(
      context,
      profiles: profiles,
      current: current,
      label: label,
      helperText: helperText,
      keyPrefix: 'sentinel-profile-pick',
    );
    if (pick == null || !context.mounted) return;
    final profileName = pick.useActive ? null : pick.name;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await ref
        .read(sentinelReviewProfileControllerProvider.notifier)
        .pick(profileName);
    if (!context.mounted) return;
    switch (r) {
      case SaveSettingsOk():
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              profileName == null
                  ? 'Sentinel will use your active profile'
                  : 'Sentinel will review with $profileName',
            ),
          ),
        );
      case SaveSettingsUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case SaveSettingsError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

/// Opens the 2-paragraph "About Sentinel" [SimpleDialog] (AC-1/AC-2). Mirrors
/// the shape of `_showInfoDialog` in `knowledge_health_screen.dart` so the
/// explainer matches the app's established info-dialog pattern.
void _showSentinelInfoDialog(BuildContext context) {
  final theme = Theme.of(context);
  showDialog<void>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text(SentinelStrings.infoTitle),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
      children: [
        Text(SentinelStrings.infoParagraph1, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 12),
        Text(SentinelStrings.infoParagraph2, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(SentinelStrings.infoDismiss),
          ),
        ),
      ],
    ),
  );
}

// ─── List screen ──────────────────────────────────────────────────

class LlmProfilesScreen extends ConsumerWidget {
  const LlmProfilesScreen({super.key});

  /// Route path — registered in `app.dart`.
  static const String routePath = '/settings/profiles';
  static const String routeName = 'llm-profiles';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(profilesListControllerProvider);
    final notifier = ref.read(profilesListControllerProvider.notifier);

    Widget body;
    if (state.isLoading && state.profiles.isEmpty) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 120),
          Center(child: CircularProgressIndicator()),
          SizedBox(height: 16),
          Center(child: Text('Loading profiles…')),
        ],
      );
    } else if (state.unauthorized) {
      body = const _ProfilesUnauthorized();
    } else if (state.profiles.isEmpty) {
      body = _ProfilesEmpty(
        error: state.lastError,
        onConnect: () => _openPicker(context, ref),
      );
    } else {
      body = _ProfilesList(
        state: state,
        onTap: (p) => _openEdit(context, ref, name: p.name),
        onLongPress: (p) => _openRowMenu(context, ref, p),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('LLM Profiles'),
      ),
      body: Column(
        children: [
          // Five-Bug Fix PRD §2.3 T1.4 — LLM-Profiles menu restructure.
          // The three Ralph-loop model tiles (Worker, Oracle, Oracle Prime)
          // are grouped into a single "Autopilot models" menu item that
          // pushes a sub-screen (AutopilotModelsScreen). "On-device (local)
          // models" follows as another menu item. Then Sentinel, then the
          // cloud profile list.
          //
          // MERGE NOTE (2026-06-10, homer/20260609-234147 ← main): main's
          // PER_ROLE_CASCADE feature previously rendered the three role tiles
          // (DefaultRalphOraclePrime/Oracle/Runner ProfileTile) INLINE here.
          // Per the resolved design, those tiles now live INSIDE
          // AutopilotModelsScreen (reached via the grouped menu item below),
          // and main's per-role cascade pages (RoleCascadeScreen) remain the
          // deeper layer that the sub-screen's tiles push into. So the inline
          // tiles are intentionally NOT duplicated on this top-level screen.
          ListTile(
            key: const ValueKey('llm-profiles-autopilot-models'),
            leading: const Icon(Icons.smart_toy_outlined),
            title: const Text('Autopilot models'),
            subtitle: const Text(
              'Worker, oracle & prime model setup',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const AutopilotModelsScreen(),
              ),
            ),
          ),
          const Divider(height: 1),
          ListTile(
            key: const ValueKey('llm-profiles-on-device-models'),
            leading: const Icon(Icons.phone_android_outlined),
            title: const Text('On-device (local) models'),
            subtitle: const Text(
              'Download a local model for read-only Offline Ask',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const ModelManagerScreen(),
              ),
            ),
          ),
          const Divider(height: 1),
          // SENTINEL_MULTI_TENANT §7.1 — the Sentinel review-model picker
          // sits below the On-device item. Gated on
          // feature.sentinel_review_profile_picker (PRD §9.1), which now
          // defaults true (T-10) since the v22 deploy verified the
          // server-side sync + Sentinel core.
          if (ref.watch(featureSentinelReviewProfilePickerProvider)) ...[
            const DefaultSentinelReviewProfileTile(),
            const Divider(height: 1),
          ],
          Expanded(
            child: RefreshIndicator(
              onRefresh: notifier.refresh,
              child: body,
            ),
          ),
        ],
      ),
      floatingActionButton: state.unauthorized
          ? null
          : FloatingActionButton(
              key: const ValueKey('llm-profiles-fab-create'),
              tooltip: 'Add LLM provider',
              onPressed: () => _openPicker(context, ref),
              child: const Icon(Icons.add),
            ),
    );
  }

  /// T-LP-6 (PRD §2) — the FAB and the empty-state CTA both land here.
  /// The create flow now starts on the provider picker
  /// ([ProviderPickerScreen]) instead of dropping straight into the
  /// editor dialog; the editor stays reachable for EDIT only (row tap /
  /// row-menu "Edit"). Refresh on return so a profile created downstream
  /// (picker → credentials → multi-select, T-LP-7+) shows up immediately.
  Future<void> _openPicker(BuildContext context, WidgetRef ref) async {
    await context.pushNamed(ProviderPickerScreen.routeName);
    if (!context.mounted) return;
    // ignore: discarded_futures
    ref.read(profilesListControllerProvider.notifier).refresh();
  }

  Future<void> _openEdit(
    BuildContext context,
    WidgetRef ref, {
    required String? name,
  }) async {
    // Push the edit screen. On return, refresh the list so the
    // new row (or edited model/base_url) shows up.
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => LlmProfileEditScreen(name: name),
      ),
    );
    if (!context.mounted) return;
    // ignore: discarded_futures
    ref.read(profilesListControllerProvider.notifier).refresh();
  }

  Future<void> _openRowMenu(
    BuildContext context,
    WidgetRef ref,
    LlmProfile p,
  ) async {
    final isActive = p.name == ref.read(profilesListControllerProvider).activeProfile;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetCtx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              ListTile(
                title: Text(
                  p.name,
                  style: Theme.of(sheetCtx).textTheme.titleMedium,
                ),
                subtitle: p.model == null ? null : Text(p.model!),
              ),
              const Divider(height: 1),
              if (!isActive)
                ListTile(
                  key: const ValueKey('llm-profiles-row-menu-activate'),
                  leading: const Icon(Icons.star_outline),
                  title: const Text('Set as default'),
                  onTap: () => Navigator.of(sheetCtx).pop('activate'),
                ),
              ListTile(
                key: const ValueKey('llm-profiles-row-menu-edit'),
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Edit'),
                onTap: () => Navigator.of(sheetCtx).pop('edit'),
              ),
              ListTile(
                key: const ValueKey('llm-profiles-row-menu-delete'),
                leading: Icon(Icons.delete_outline,
                    color: Theme.of(sheetCtx).colorScheme.error),
                title: Text(
                  'Delete',
                  style: TextStyle(
                      color: Theme.of(sheetCtx).colorScheme.error),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('delete'),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (!context.mounted || action == null) return;
    switch (action) {
      case 'activate':
        final messenger = ScaffoldMessenger.maybeOf(context);
        final r = await ref
            .read(profilesListControllerProvider.notifier)
            .activate(p.name);
        if (!context.mounted) return;
        switch (r) {
          case ActivateProfileOk():
            messenger?.showSnackBar(
              SnackBar(content: Text('Activated ${p.name}')),
            );
          case ActivateProfileUnauthorized():
            messenger?.showSnackBar(
              const SnackBar(
                content:
                    Text('Your session expired. Please sign in again.'),
              ),
            );
          case ActivateProfileNotFound(:final message):
          case ActivateProfileError(:final message):
            messenger?.showSnackBar(SnackBar(content: Text(message)));
        }
      case 'edit':
        await _openEdit(context, ref, name: p.name);
      case 'delete':
        await _confirmAndDelete(context, ref, p);
    }
  }

  Future<void> _confirmAndDelete(
    BuildContext context,
    WidgetRef ref,
    LlmProfile p,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Delete profile?'),
        content: Text(
          'This will remove "${p.name}" from your saved profiles. '
          'You can recreate it later if you need to.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            key: const ValueKey('llm-profiles-delete-confirm'),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            style: FilledButton.styleFrom(
              foregroundColor: Theme.of(dialogCtx).colorScheme.error,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (!context.mounted || confirmed != true) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r =
        await ref.read(profilesListControllerProvider.notifier).delete(p.name);
    if (!context.mounted) return;
    switch (r) {
      case DeleteProfileOk():
        messenger?.showSnackBar(
          SnackBar(content: Text('Deleted ${p.name}')),
        );
      case DeleteProfileUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case DeleteProfileError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

/// The §5.3 cost-education tip shown directly under the "Ralph loop models"
/// group (worker + oracle tiles). Mirrors the Homer doc rationale.
class RalphLoopModelsHelper extends StatelessWidget {
  const RalphLoopModelsHelper({super.key});

  /// The exact §5.3 helper copy.
  static const String tip =
      'Tip: pick a cheap/fast worker and a stronger oracle. The oracle only '
      'runs when the loop gets stuck, so it costs little but improves '
      'decisions a lot.';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      key: const ValueKey('ralph-loop-models-helper'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Text(
        tip,
        style: theme.textTheme.bodySmall
            ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      ),
    );
  }
}

class _ProfilesList extends StatelessWidget {
  const _ProfilesList({
    required this.state,
    required this.onTap,
    required this.onLongPress,
  });
  final ProfilesListState state;
  final void Function(LlmProfile) onTap;
  final void Function(LlmProfile) onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: state.profiles.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final p = state.profiles[i];
        final isActive = p.name == state.activeProfile;
        return ListTile(
          key: ValueKey('llm-profiles-row-${p.name}'),
          leading: Icon(
            Icons.tune,
            color: isActive ? scheme.primary : scheme.onSurfaceVariant,
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  p.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (isActive)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Icon(Icons.star, size: 16, color: scheme.primary),
                ),
            ],
          ),
          subtitle: p.model == null
              ? null
              : Text(p.model!,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => onTap(p),
          onLongPress: () => onLongPress(p),
        );
      },
    );
  }
}

class _ProfilesEmpty extends StatelessWidget {
  const _ProfilesEmpty({this.error, this.onConnect});
  final String? error;

  /// Pushes the provider picker. Null in the error state (we don't show
  /// the connect CTA when the list failed to load — pull-to-refresh is
  /// the recovery affordance there).
  final VoidCallback? onConnect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final isError = error != null;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(
          isError ? Icons.error_outline : Icons.tune,
          size: 64,
          color: isError ? scheme.error : scheme.onSurfaceVariant,
        ),
        const SizedBox(height: 12),
        Center(
          child: Text(
            isError ? "Couldn't load profiles" : 'No profiles yet',
            style: text.titleMedium,
          ),
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            isError
                ? error!
                : 'Add a provider to bring your own key and pick a model.',
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ),
        if (!isError && onConnect != null) ...[
          const SizedBox(height: 20),
          Center(
            child: FilledButton.icon(
              key: const ValueKey('llm-profiles-empty-connect'),
              onPressed: onConnect,
              icon: const Icon(Icons.add),
              label: const Text('Connect your first LLM provider'),
            ),
          ),
        ],
      ],
    );
  }
}

class _ProfilesUnauthorized extends StatelessWidget {
  const _ProfilesUnauthorized();
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(Icons.lock_person_outlined,
            size: 64, color: scheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Center(child: Text('Sign-in required', style: text.titleMedium)),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            "Your session expired. We'll send you back to sign in.",
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}

// ─── Edit / Create screen ─────────────────────────────────────────

/// Form for both "create new" (when [name] is null) and "edit
/// existing" (when [name] is set). The server uses the same
/// `POST /settings/profiles/{name}` endpoint for both (PRD §4.1).
class LlmProfileEditScreen extends ConsumerStatefulWidget {
  const LlmProfileEditScreen({super.key, required this.name});

  /// When null: create-mode (the Name field is editable).
  /// When set: edit-mode (Name is read-only, server doesn't expose
  /// in-place rename on this endpoint).
  final String? name;

  @override
  ConsumerState<LlmProfileEditScreen> createState() =>
      _LlmProfileEditScreenState();
}

class _LlmProfileEditScreenState
    extends ConsumerState<LlmProfileEditScreen> {
  final _formKey = GlobalKey<FormState>();
  final _modelCtrl = TextEditingController();
  // Per user direction (2026-05-27): do NOT pre-fill the Base URL. Many
  // OpenAI-compatible providers have very different endpoints — baking
  // one in nudged users toward AI2 and surprised the rest. The Base URL
  // is still REQUIRED, just no longer hard-coded.
  final _baseUrlCtrl = TextEditingController();
  final _apiKeyCtrl = TextEditingController();

  bool _saving = false;
  bool _loading = false;
  bool _apiKeyAlreadySet = false; // populated from GET in edit mode
  String? _loadError;
  String? _saveError;

  bool get _isEdit => widget.name != null;

  @override
  void initState() {
    super.initState();
    if (_isEdit) {
      // Fetch the existing profile so the form is pre-filled. The name
      // itself is locked (see build → T-LP-12), so no controller is needed.
      // ignore: discarded_futures
      _loadExisting();
    }
  }

  @override
  void dispose() {
    _modelCtrl.dispose();
    _baseUrlCtrl.dispose();
    _apiKeyCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadExisting() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    final service = ref.read(profilesServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final r =
        await service.getProfile(baseUrl: baseUrl, name: widget.name!);
    if (!mounted) return;
    switch (r) {
      case GetProfileOk(:final profile):
        setState(() {
          _modelCtrl.text = profile.model ?? '';
          // No longer fall back to a hard-coded default base URL — if
          // the server returns a null/empty base URL we surface that
          // faithfully so the user can fill it in. Hard-coding AI2
          // here would silently overwrite the user's intent on save.
          _baseUrlCtrl.text = profile.baseUrl ?? '';
          _apiKeyAlreadySet = profile.apiKeySet;
          _loading = false;
        });
      case GetProfileUnauthorized():
        setState(() {
          _loading = false;
          _loadError = 'Your session expired. Please sign in again.';
        });
      case GetProfileNotFound(:final message):
      case GetProfileError(:final message):
        setState(() {
          _loading = false;
          _loadError = message;
        });
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    final service = ref.read(profilesServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final typedKey = _apiKeyCtrl.text;

    // T-LP-11 / AC-6: the Name field is hidden from the create flow, so a
    // created profile's name is ALWAYS auto-derived from its model id. The
    // server's URL path requires a non-empty name, so this is a client-side
    // UX shortcut, not a server change. In edit mode the existing widget.name
    // is reused (the field is read-only — no in-place rename, PRD §4.1).
    final effectiveName =
        _isEdit ? widget.name! : _autoGenerateNameFromModel(_modelCtrl.text);

    final r = await service.saveProfile(
      baseUrl: baseUrl,
      name: effectiveName,
      model: _modelCtrl.text,
      profileBaseUrl: _baseUrlCtrl.text,
      // PRD §4.1: "Omit `api_key` to preserve existing."
      //   - Edit mode  + blank key  → null  (keep existing).
      //   - Edit mode  + typed key  → send  (overwrite).
      //   - Create mode + blank key → null  (don't store anything —
      //     not every OpenAI-compatible endpoint needs a key; per
      //     user direction 2026-05-27).
      //   - Create mode + typed key → send.
      apiKey: typedKey.isEmpty ? null : typedKey,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    switch (r) {
      case SaveProfileOk():
        final messenger = ScaffoldMessenger.maybeOf(context);
        Navigator.of(context).pop();
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              _isEdit
                  ? 'Updated $effectiveName'
                  : 'Created $effectiveName',
            ),
          ),
        );
      case SaveProfileUnauthorized():
        setState(() {
          _saveError = 'Your session expired. Please sign in again.';
        });
      case SaveProfileError(:final message):
        setState(() => _saveError = message);
    }
  }

  /// Best-effort name derivation for the create flow (the Name field is
  /// hidden, so this always runs in create mode — T-LP-11 / AC-6). Examples:
  ///   - `openai/cp/claude-opus-4-7`     → `claude-opus-4-7`
  ///   - `anthropic/claude-3-5-sonnet`   → `claude-3-5-sonnet`
  ///   - `gpt-4o`                        → `gpt-4o`
  ///   - `gemini/gemini-2.5-pro`         → `gemini-2.5-pro`
  ///   - bare/empty                      → `profile` (server will
  ///     accept it and the user can rename via the existing flow).
  ///
  /// We deliberately keep this simple — slashes get stripped, the last
  /// segment wins, leading/trailing whitespace is trimmed. Collisions
  /// with an existing profile are NOT auto-resolved here; the server
  /// upserts on the same path so the user effectively overwrites. If
  /// that becomes painful we can wire a list pre-flight, but the user
  /// explicitly asked for "not mandatory" — overwrite is their problem
  /// to manage via the edit screen.
  static String _autoGenerateNameFromModel(String model) {
    final t = model.trim();
    if (t.isEmpty) return 'profile';
    final last = t.split('/').last.trim();
    if (last.isEmpty) return 'profile';
    // Keep it filesystem-safe — same rule the Name validator enforces
    // for the manual path.
    return last.replaceAll(RegExp(r'[\\/]'), '-');
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(_isEdit ? 'Edit profile' : 'New profile'),
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _loadError != null
                ? _LoadFailed(message: _loadError!)
                : Form(
                    key: _formKey,
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        // T-LP-11 / AC-6 / §0.3: the Name field is HIDDEN
                        // from the create flow — every created profile's name
                        // is auto-derived from its model id (see _save). The
                        // old slash-rejection validator is dropped: create
                        // mode has no field to type into.
                        //
                        // T-LP-12 / AC-6 / AC-7: in edit mode the name is the
                        // server's URL key (POST /settings/profiles/{name}) and
                        // there is no in-place rename endpoint (PRD §4.1), so we
                        // render it as a locked, non-editable Chip rather than a
                        // disabled text field. Legacy profiles (hand-typed names
                        // not derivable from a model id) still render here via
                        // widget.name. The Model field below stays editable so
                        // users can fix a typo'd model id on an old profile.
                        if (_isEdit) ...[
                          Row(
                            children: [
                              Text('Name', style: text.labelLarge),
                              const SizedBox(width: 12),
                              Flexible(
                                child: Tooltip(
                                  message: 'Name is auto-managed; create a '
                                      'new profile to change it.',
                                  child: Chip(
                                    key: const ValueKey(
                                        'llm-profile-edit-name'),
                                    avatar: const Icon(Icons.lock_outline,
                                        size: 18),
                                    label: Text(
                                      widget.name!,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                        ],
                        TextFormField(
                          key: const ValueKey('llm-profile-edit-model'),
                          controller: _modelCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Model',
                            helperText:
                                'e.g. openai/cp/claude-opus-4-7 — the LiteLLM model id.',
                            border: OutlineInputBorder(),
                          ),
                          validator: (v) {
                            final t = v?.trim() ?? '';
                            if (t.isEmpty) return 'Model is required';
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),
                        TextFormField(
                          key: const ValueKey('llm-profile-edit-base-url'),
                          controller: _baseUrlCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Base URL',
                            // Per user direction 2026-05-27: the field
                            // starts empty (no AI2 default). Helper
                            // text gives an example shape so the user
                            // knows what we want.
                            helperText:
                                'OpenAI-compatible endpoint, e.g. '
                                'https://api.openai.com/v1',
                            border: OutlineInputBorder(),
                          ),
                          validator: (v) {
                            final t = v?.trim() ?? '';
                            if (t.isEmpty) return 'Base URL is required';
                            final u = Uri.tryParse(t);
                            if (u == null ||
                                !u.hasScheme ||
                                (u.scheme != 'http' &&
                                    u.scheme != 'https') ||
                                u.host.isEmpty) {
                              return 'Enter a full https:// URL';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),
                        TextFormField(
                          key: const ValueKey('llm-profile-edit-api-key'),
                          controller: _apiKeyCtrl,
                          obscureText: true,
                          decoration: InputDecoration(
                            labelText: 'API Key (optional)',
                            helperText: _isEdit && _apiKeyAlreadySet
                                ? 'A key is already saved. Leave blank to keep it.'
                                : 'Stored server-side, never echoed back. '
                                    'Not all OpenAI-compatible endpoints '
                                    'require one — leave blank if yours '
                                    'doesn\'t.',
                            border: const OutlineInputBorder(),
                          ),
                          // API key is optional per user direction
                          // 2026-05-27 — many self-hosted /
                          // OpenAI-compatible endpoints (Ollama, LM
                          // Studio, AI2 internal) don't require one.
                          validator: (_) => null,
                        ),
                        const SizedBox(height: 24),
                        if (_saveError != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(
                              _saveError!,
                              style: text.bodyMedium
                                  ?.copyWith(color: scheme.error),
                            ),
                          ),
                        FilledButton(
                          key: const ValueKey('llm-profile-edit-save'),
                          onPressed: _saving ? null : _save,
                          child: _saving
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2),
                                )
                              : Text(_isEdit ? 'Save' : 'Create'),
                        ),
                      ],
                    ),
                  ),
      ),
    );
  }
}

class _LoadFailed extends StatelessWidget {
  const _LoadFailed({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 64, color: scheme.error),
            const SizedBox(height: 12),
            Text("Couldn't load profile", style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              message,
              style: text.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
