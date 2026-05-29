// Memory settings — the single, clear "Memory" toggle (T-8 / Issue #9b).
//
// Reads/writes the server-side per-user `memory_enabled` preference (stored in
// `agent_settings.memory_enabled`, the same per-user settings document as
// `default_ralph_runner_profile`). Because it lives server-side keyed by the
// canonical user id, the choice survives uninstall / reinstall / re-login.
//
// This ONE toggle is the user's single source of truth for memory (PRD T-8
// item 3): on the server it drives BOTH the managed, non-editable memory rule
// injected into the agent's system prompt AND the auto-provisioning of the
// obsidian + mempalace MCPs. Turning it off removes the rule and deprovisions
// those MCPs; turning it back on restores both. The app therefore exposes a
// single switch here rather than two separate obsidian/mempalace MCP toggles.
//
// Copy is intentionally PocketHands-as-a-service framing (no "OpenHands" /
// "self-hosted" / billing wording — §0.2 branding rule).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import '../system_prompt/settings_service.dart';

/// Immutable state for the Memory toggle screen.
@immutable
class MemorySettingState {
  const MemorySettingState({
    this.isLoading = true,
    this.enabled = true,
    this.saving = false,
    this.unauthorized = false,
    this.lastError,
  });

  /// True while the initial `GET /settings` is in flight.
  final bool isLoading;

  /// The current `memory_enabled` value. Defaults to ON (PRD default-true).
  final bool enabled;

  /// True while a toggle write (`POST /settings`) is in flight.
  final bool saving;

  /// The session expired (401/403) — the screen shows a sign-in hint.
  final bool unauthorized;

  /// Last error to surface (load or save), or null.
  final String? lastError;

  MemorySettingState copyWith({
    bool? isLoading,
    bool? enabled,
    bool? saving,
    bool? unauthorized,
    String? lastError,
    bool clearError = false,
  }) {
    return MemorySettingState(
      isLoading: isLoading ?? this.isLoading,
      enabled: enabled ?? this.enabled,
      saving: saving ?? this.saving,
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Drives the Memory toggle: reads `memory_enabled` off `GET /settings` and
/// persists changes via the generic `updateField` partial-update helper.
class MemorySettingController extends StateNotifier<MemorySettingState> {
  MemorySettingController({required Ref ref})
      : _ref = ref,
        super(const MemorySettingState());

  final Ref _ref;

  /// The server-side settings field this screen reads/writes.
  static const String fieldKey = 'memory_enabled';

  /// (Re)read `memory_enabled` off `GET /settings`.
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
          enabled: settings.memoryEnabled,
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

  /// Persist [value]. Optimistically reflects the new value, reverting on
  /// failure so the switch never lies about the stored state.
  Future<void> setEnabled(bool value) async {
    final previous = state.enabled;
    state = state.copyWith(enabled: value, saving: true, clearError: true);
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.updateField(
      fieldKey,
      value,
      baseUrl: baseUrl,
    );
    if (!mounted) return;
    switch (result) {
      case SaveSettingsOk():
        state = state.copyWith(saving: false, unauthorized: false);
      case SaveSettingsUnauthorized():
        state = state.copyWith(
          saving: false,
          enabled: previous,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case SaveSettingsError(:final message):
        state = state.copyWith(
          saving: false,
          enabled: previous,
          lastError: message,
        );
    }
  }
}

final memorySettingControllerProvider =
    StateNotifierProvider<MemorySettingController, MemorySettingState>((ref) {
  return MemorySettingController(ref: ref)..refresh();
});

/// The Memory settings screen — a single switch with explanatory copy.
class MemoryScreen extends ConsumerWidget {
  const MemoryScreen({super.key});

  static const String routePath = '/settings/memory';
  static const String routeName = 'memorySettings';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(memorySettingControllerProvider);
    final controller = ref.read(memorySettingControllerProvider.notifier);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Memory')),
      body: state.isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                SwitchListTile(
                  key: const Key('memoryEnabledSwitch'),
                  secondary: const Icon(Icons.psychology_outlined),
                  title: const Text('Memory'),
                  subtitle: const Text(
                    'Let the PocketHands agent use your private memory '
                    '(recommended). The agent will recall past work and save '
                    'important notes automatically.',
                  ),
                  value: state.enabled,
                  // Disable while a write is in flight so rapid taps can't race.
                  onChanged: state.saving
                      ? null
                      : (v) => controller.setEnabled(v),
                ),
                if (state.saving)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: LinearProgressIndicator(),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Text(
                    state.enabled
                        ? 'Your private memory stays isolated to your account. '
                            'You can turn it off any time — the agent then '
                            'stops recalling and saving notes.'
                        : 'Memory is off. The agent will not recall past work '
                            'or save notes. Turn it back on to restore your '
                            'private memory.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                if (state.unauthorized)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Text(
                      'Your session expired. Please sign in again.',
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: theme.colorScheme.error),
                    ),
                  )
                else if (state.lastError != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Text(
                      state.lastError!,
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: theme.colorScheme.error),
                    ),
                  ),
              ],
            ),
    );
  }
}
