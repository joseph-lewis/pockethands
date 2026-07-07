// Model badge for the chat app bar (tracker line: "Model badge in
// chat app bar → bottom sheet → `switch_profile`"). PRD §7.4:
//
//   App bar (compact):
//     - Back arrow
//     - Chat title (tap to rename)
//     - **Model badge** (tap to swap profile mid-conversation —
//       bottom sheet of saved profiles)
//     - Overflow menu: Pause sandbox, Resume sandbox, Export
//       trajectory, Delete  (Pause/Resume live in
//       chat_screen.dart's `ChatOverflowMenu`; Export + Delete are
//       still deferred to later tracker work)
//
// Behaviour:
//   - The badge is a small `ActionChip` showing the currently-bound
//     profile (defaults to "Model" while the list is loading, since
//     we don't know which profile is active on this conversation
//     until `/settings/profiles` returns).
//   - Tapping opens a modal bottom sheet that:
//       1. Lists every saved profile (PRD §4.1).
//       2. Stars the user's globally-active profile (★).
//       3. Highlights the profile the badge is currently showing as
//          "Currently using".
//       4. On tap of a row, POSTs
//          `/app-conversations/{id}/switch_profile` (PRD §4.2),
//          dismisses the sheet, surfaces a SnackBar on
//          success/failure, and updates the badge label
//          optimistically (rolled back if the POST fails).
//   - The sheet's open-fetch is the only place that calls
//     `/settings/profiles` — we don't auto-fetch on screen mount, to
//     keep the chat-screen polling story focused. The list is also
//     refetchable via pull-to-refresh inside the sheet (the M6
//     "LLM Profiles tab" is the long-form editor).
//
// Deliberate scope cuts:
//   - Create / edit / delete / rename profiles → M6 tracker line.
//   - Persisted "last used profile" cache → M6 tracker line.
//   - Mid-conversation switch affecting the *next* user message
//     only vs. retroactively reformatting prior messages — PRD §4.2
//     describes a hot-swap with no restart, so we trust the server
//     to handle the in-flight turn correctly.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';
import '../../core/cache/cache_scope.dart';
import '../../core/connectivity/connectivity_controller.dart';
import '../../core/server/server_config.dart';
import '../local_models/chat_routing.dart';
import '../local_models/local_chat_providers.dart';
import '../local_models/local_model_enabled_provider.dart';
import '../local_models/model_catalog.dart';
import '../local_models/unified_model_picker.dart';
import 'last_used_model_store.dart';
import 'new_chat/sandbox_warmup_controller.dart';
import 'profiles_service.dart';

/// Provider that builds ModelPickerEntry list from server profiles +
/// downloaded local models (D2.1). Keyed by conversation ID so it watches
/// the same controller instance that already loaded profiles.
final unifiedModelEntriesProvider = FutureProvider.autoDispose
    .family<List<ModelPickerEntry>, String>((ref, conversationId) async {
  // Read the already-loaded profiles from the badge controller (avoids
  // a duplicate /settings/profiles fetch).
  final badgeState = ref.watch(modelBadgeControllerProvider(conversationId));
  
  // Build cloud entries from server profiles
  final entries = badgeState.profiles.map(ModelPickerEntry.cloud).toList();
  
  // Add local models when enabled
  final localEnabled = await ref.watch(localModelEnabledProvider.future);
  if (localEnabled) {
    final db = ref.watch(appDatabaseProvider);
    final downloaded = await db.localModelsDao.all();
    final catalog = await ref.watch(modelCatalogProvider.future);
    
    for (final row in downloaded) {
      final info = catalog.byId(row.id);
      if (info != null) {
        entries.add(ModelPickerEntry.local(info));
      }
    }
  }
  
  return entries;
});

/// Family-keyed controller: holds the badge's current label + the
/// last-known active profile name per conversation. Family key is
/// the conversation id so two open chats can show different model
/// badges (only one is on-screen at a time today, but the family
/// keeps autoDispose semantics consistent with the events / composer
/// controllers).
final modelBadgeControllerProvider = AutoDisposeStateNotifierProvider.family<
    ModelBadgeController, ModelBadgeState, String>((ref, conversationId) {
  return ModelBadgeController(ref: ref, conversationId: conversationId);
});

/// Concrete [ServerSessionDisposer] over the sandbox-warmup controller: when a
/// chat becomes local, invalidate its warmup controller so any in-flight server
/// boot is cancelled (the controller's `dispose()` sets `_abandoned` + cancels
/// the current boot). Idempotent — invalidating an absent/idle family entry is
/// a safe no-op.
class _WarmupSessionDisposer implements ServerSessionDisposer {
  const _WarmupSessionDisposer(this._ref);

  final Ref _ref;

  @override
  Future<void> disposeServerSession(String conversationId) async {
    _ref.invalidate(sandboxWarmupControllerProvider(conversationId));
  }
}

class ModelBadgeController extends StateNotifier<ModelBadgeState> {
  ModelBadgeController({
    required Ref ref,
    required this.conversationId,
  })  : _ref = ref,
        super(const ModelBadgeState()) {
    // Seed the badge with the user's last-used model (T13a) so a fresh chat
    // shows the previously-picked model instead of a generic "Model" label —
    // no server round-trip needed for the display. Validated against the real
    // profiles list when the sheet opens (see [loadProfiles]).
    // ignore: discarded_futures
    _loadPersistedDefault();
  }

  final Ref _ref;
  final String conversationId;

  /// Remembered last-used profile name (T13a). Drives the badge default until
  /// the user explicitly switches in THIS conversation ([_userSwitched]).
  String? _persistedDefault;

  /// True once the user has switched the model for this conversation — after
  /// that we never overwrite their choice with the persisted/server default.
  bool _userSwitched = false;

  Future<void> _loadPersistedDefault() async {
    // FIRST: try to REBIND a remembered on-device model (2026-06-20 bug fix).
    // The previous behaviour only seeded the badge LABEL from the last-used
    // name — it never bound a `local` profile, so a brand-new chat showed e.g.
    // "Gemma 3 4B (it)" on the badge while `selectedModelProfileProvider` stayed
    // null. `resolveChatLane(null, …)` then routed the send to the SERVER (the
    // "Warming up your sandbox…" banner + "Connection timed out / Check
    // Tailscale" error) instead of running on-device. Binding the local profile
    // here is what actually makes the first send route to the local lane.
    final boundLocal = await _maybeRebindLastLocalModel();

    String? name;
    try {
      name = await _ref.read(lastUsedModelStoreProvider).read();
    } catch (_) {
      // Persistence unavailable (e.g. no shared_preferences in a test env) —
      // the badge just falls back to the server's active profile.
      return;
    }
    if (!mounted || name == null || name.isEmpty) return;
    _persistedDefault = name;
    // Only seed the display NAME when nothing more specific is set yet. If we
    // already rebound a local profile above, its label is already on the badge.
    if (!boundLocal && state.currentProfileName == null && !_userSwitched) {
      state = state.copyWith(currentProfileName: name);
    }
  }

  /// If the user's last-used model was a LOCAL (on-device) model that is still
  /// downloaded, rebuild its `local` [LlmProfile] and BIND it into this chat's
  /// [selectedModelProfileProvider] + the badge state, so a brand-new chat runs
  /// on-device by default (matching the badge label) instead of falling through
  /// to the server lane. Returns true when a local profile was bound.
  ///
  /// Skipped entirely when the user already switched in THIS chat, when local
  /// models are unavailable on this platform, or when the remembered id is no
  /// longer downloaded (graceful fallback to the server/cloud default).
  Future<bool> _maybeRebindLastLocalModel() async {
    if (_userSwitched) return false;
    String? localId;
    try {
      localId = await _ref.read(lastUsedModelStoreProvider).readLocalModelId();
    } catch (_) {
      return false; // persistence unavailable — fall back to cloud default
    }
    if (!mounted || localId == null || localId.isEmpty) return false;

    // Capability gate: never bind local on web/desktop/test.
    final bool localEnabled;
    try {
      localEnabled = await _ref.read(localModelEnabledProvider.future);
    } catch (_) {
      return false;
    }
    if (!mounted || !localEnabled) return false;

    // Validate the remembered model is STILL downloaded AND in the catalog —
    // a deleted model must not silently bind a dead profile.
    final LocalModelInfo? info;
    try {
      final db = _ref.read(appDatabaseProvider);
      final downloaded = await db.localModelsDao.all();
      if (!downloaded.any((r) => r.id == localId)) return false;
      final catalog = await _ref.read(modelCatalogProvider.future);
      info = catalog.byId(localId);
    } catch (_) {
      return false;
    }
    if (!mounted || info == null) return false;
    // Don't clobber a selection that landed while we were awaiting.
    if (_userSwitched ||
        _ref.read(selectedModelProfileProvider(conversationId)) != null) {
      return false;
    }

    final profile = localProfileFromEntry(ModelPickerEntry.local(info));
    // Bind via applyProfileSelection so the SAME server-session teardown that an
    // explicit pick triggers also runs here: dispose any server sandbox warmup
    // that openFreshChat/_maybeWarmExistingChat kicked, so a default-local chat
    // doesn't leave a "Warming up your sandbox…" pill (and never POSTs to the
    // server). Then mirror the selection into the per-conversation provider.
    await applyProfileSelection(
      conversationId: conversationId,
      profile: profile,
      localModelEnabled: true,
      disposer: _WarmupSessionDisposer(_ref),
    );
    if (!mounted) return false;
    _ref.read(selectedModelProfileProvider(conversationId).notifier).state =
        profile;
    // Persist the per-conversation choice too, so a reopen restores it without
    // depending on the global last-used pointer. Fire-and-forget.
    // ignore: discarded_futures
    persistLocalModelId(
      _ref,
      _ref.read(cacheScopeProvider),
      conversationId,
      localId,
    ).catchError((_) {});
    state = state.copyWith(
      currentProfileName: info.displayName,
      currentProfile: profile,
    );
    return true;
  }

  /// Fetch `/settings/profiles` (PRD §4.1) and stash the result in
  /// state. Called by the bottom sheet when it opens (and on
  /// pull-to-refresh). Cheap, cancellable, idempotent.
  Future<void> loadProfiles() async {
    state = state.copyWith(isLoading: true, clearError: true);
    final service = _ref.read(profilesServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.list(baseUrl: baseUrl);
    if (!mounted) return;
    switch (result) {
      case ListProfilesOk(:final profiles, :final activeProfile):
        // Decide the badge's default label. If the user has explicitly
        // switched in THIS conversation, keep their choice untouched.
        // Otherwise prefer the last-used profile (T13a) when it's still a
        // valid saved profile, falling back to the server's active profile.
        final names = profiles.map((p) => p.name);
        final String? currentName;
        if (_userSwitched) {
          currentName = state.currentProfileName;
        } else {
          currentName = resolveDefaultProfile(
            persisted: _persistedDefault,
            available: names,
            serverDefault: activeProfile,
          );
        }
        state = state.copyWith(
          isLoading: false,
          profiles: profiles,
          activeProfile: activeProfile,
          currentProfileName: currentName,
          clearCurrentProfileName: currentName == null,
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

  /// POST `/app-conversations/{id}/switch_profile` (PRD §4.2). On
  /// success the badge optimistically updates to the new profile
  /// name. On failure we roll back and surface an error. Returns
  /// the typed result so the caller widget can drive its SnackBar.
  Future<SwitchProfileResult> switchTo(String profileName) async {
    final prev = state.currentProfileName;
    state = state.copyWith(
      isSwitching: true,
      currentProfileName: profileName,
      clearError: true,
    );
    final service = _ref.read(profilesServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.switchProfile(
      baseUrl: baseUrl,
      conversationId: conversationId,
      profileName: profileName,
    );
    if (!mounted) return result;
    switch (result) {
      case SwitchProfileOk():
        // Remember this as the last-used model so the NEXT new chat defaults
        // to it (T13a). Fire-and-forget local persistence; swallow failures so
        // a missing shared_preferences plugin never surfaces as a switch error.
        _userSwitched = true;
        // ignore: discarded_futures
        _ref
            .read(lastUsedModelStoreProvider)
            .write(profileName)
            .catchError((_) {});
        // Cloud pick → clear any remembered last-used LOCAL model id, so the
        // NEXT new chat doesn't wrongly rebind a local profile (2026-06-20).
        // ignore: discarded_futures
        _ref
            .read(lastUsedModelStoreProvider)
            .writeLocalModelId(null)
            .catchError((_) {});
        // D2.2: set the per-conversation selected-model provider so _send() routes server.
        final serverProfile = state.profiles.cast<LlmProfile?>().firstWhere(
          (p) => p?.name == profileName,
          orElse: () => null,
        );
        if (serverProfile != null) {
          _ref.read(selectedModelProfileProvider(conversationId).notifier).state = serverProfile;
        }
        state = state.copyWith(isSwitching: false);
      case SwitchProfileUnauthorized():
        state = state.copyWith(
          isSwitching: false,
          unauthorized: true,
          currentProfileName: prev,
          clearCurrentProfileName: prev == null,
          lastError: 'Your session expired. Please sign in again.',
        );
      case SwitchProfileNotFound(:final message):
      case SwitchProfileError(:final message):
        state = state.copyWith(
          isSwitching: false,
          currentProfileName: prev,
          clearCurrentProfileName: prev == null,
          lastError: message,
        );
    }
    return result;
  }

  /// Select a LOCAL model (D2.1). Builds a client-side [LlmProfile]
  /// (kind=local, localModelId set) WITHOUT calling `switch_profile` —
  /// the local lane is fully client-side, no server POST. The chat's
  /// active profile becomes this local profile; `resolveChatLane` then
  /// routes `_send()` on-device (wired in D2.2/D3.1).
  Future<void> selectLocal(ModelPickerEntry entry) async {
    assert(entry.isLocal, 'selectLocal called on a cloud entry');
    final profile = localProfileFromEntry(entry);
    final localOn = await _ref.read(localModelEnabledProvider.future);
    final lane = await applyProfileSelection(
      conversationId: conversationId,
      profile: profile,
      localModelEnabled: localOn,
      disposer: _WarmupSessionDisposer(_ref),
    );
    _userSwitched = true;
    // Remember this as the last-used model (T13a). Fire-and-forget.
    // ignore: discarded_futures
    _ref.read(lastUsedModelStoreProvider).write(entry.label).catchError((_) {});
    // Remember the unambiguous LOCAL model id too (2026-06-20 bug fix) so the
    // NEXT new chat can deterministically REBIND this on-device profile (not
    // just show its label) — otherwise the send falls through to the server.
    // ignore: discarded_futures
    _ref
        .read(lastUsedModelStoreProvider)
        .writeLocalModelId(entry.id)
        .catchError((_) {});
    // D2.2: set the per-conversation selected-model provider so _send() routes local.
    _ref.read(selectedModelProfileProvider(conversationId).notifier).state = profile;
    // D2.2: persist the choice to local_conversations.modelId (fire-and-forget).
    // ignore: discarded_futures
    persistLocalModelId(
      _ref,
      _ref.read(cacheScopeProvider),
      conversationId,
      entry.id,
    ).catchError((_) {});
    state = state.copyWith(
      currentProfileName: entry.label,
      currentProfile: profile,
      clearError: true,
    );
    assert(lane == ChatLane.local,
        'selectLocal should route local entries to the local lane when enabled');
  }

  void clearError() {
    if (state.lastError == null) return;
    state = state.copyWith(clearError: true);
  }
}

@immutable
class ModelBadgeState {
  const ModelBadgeState({
    this.profiles = const <LlmProfile>[],
    this.activeProfile,
    this.currentProfileName,
    this.currentProfile,
    this.isLoading = false,
    this.isSwitching = false,
    this.unauthorized = false,
    this.lastError,
  });

  /// Last-fetched profile list (empty until the sheet opens once).
  final List<LlmProfile> profiles;

  /// Name of the user's GLOBAL default profile (PRD §4.1
  /// `active_profile`). Rendered with a ★ in the bottom sheet.
  final String? activeProfile;

  /// Name of the profile this conversation is currently bound to,
  /// per the local switch history. Drives the badge label. Falls
  /// back to [activeProfile] when we haven't switched yet.
  final String? currentProfileName;

  /// The actual LlmProfile bound to this chat (server or local).
  /// When a local model is selected, this is the client-side profile.
  final LlmProfile? currentProfile;

  /// True while `/settings/profiles` is in flight.
  final bool isLoading;

  /// True while `/switch_profile` is in flight.
  final bool isSwitching;

  /// 401 / 403 observed on the last call.
  final bool unauthorized;

  /// Most recent error message (null after [clearError]).
  final String? lastError;

  ModelBadgeState copyWith({
    List<LlmProfile>? profiles,
    String? activeProfile,
    String? currentProfileName,
    bool clearCurrentProfileName = false,
    LlmProfile? currentProfile,
    bool clearCurrentProfile = false,
    bool? isLoading,
    bool? isSwitching,
    bool? unauthorized,
    String? lastError,
    bool clearError = false,
  }) {
    return ModelBadgeState(
      profiles: profiles ?? this.profiles,
      activeProfile: activeProfile ?? this.activeProfile,
      // [clearCurrentProfileName] is the explicit-null sentinel —
      // [switchTo] uses it to roll back from "foo" → null when the
      // POST fails and the prior state had no bound profile.
      currentProfileName: clearCurrentProfileName
          ? null
          : (currentProfileName ?? this.currentProfileName),
      currentProfile: clearCurrentProfile
          ? null
          : (currentProfile ?? this.currentProfile),
      isLoading: isLoading ?? this.isLoading,
      isSwitching: isSwitching ?? this.isSwitching,
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// AppBar action — the model badge. Tapping opens the profile
/// bottom sheet. Hidden when the chat is unauthorized (the user
/// can't switch profiles after their JWT is gone).
class ModelBadge extends ConsumerWidget {
  const ModelBadge({super.key, required this.conversationId});

  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(modelBadgeControllerProvider(conversationId));
    final connectivity = ref.watch(connectivityControllerProvider);
    final isOnline = connectivity.isOnline;
    final scheme = Theme.of(context).colorScheme;
    final isLocal = s.currentProfile?.kind == ProfileKind.local;
    // D5.2a: when offline and no profile cached, show last-used name or "(offline)".
    final String label;
    if (s.currentProfileName != null) {
      label = s.currentProfileName!;
    } else if (!isOnline) {
      label = '(offline)';
    } else {
      label = 'Model';
    }
    // Disable sheet open when offline and no profiles cached yet.
    final bool canOpenSheet = isOnline || s.profiles.isNotEmpty;
    // Local lane reads with the success-ish tertiary tone + 🟢 glyph so the
    // on-device lane is visually distinct from a ☁️ cloud profile.
    final bg = isLocal ? scheme.tertiaryContainer : scheme.secondaryContainer;
    final fg =
        isLocal ? scheme.onTertiaryContainer : scheme.onSecondaryContainer;
    final glyph = isLocal ? '🟢 ' : '';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Center(
        child: ConstrainedBox(
          // Keep the badge readable but never let a long profile name push
          // the sub-app-bar children off-screen.
          constraints: const BoxConstraints(maxWidth: 180),
          child: ActionChip(
            key: const ValueKey('chat-model-badge'),
            // Compact + shrink-wrapped so the chip fits inside the 44px-tall
            // sub-app-bar row without clipping the label (the default
            // `padded` tap target forces a 48px min height → vertical clip).
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
            labelPadding: const EdgeInsets.symmetric(horizontal: 4),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            avatar: Icon(
              Icons.tune,
              size: 16,
              color: fg,
            ),
            label: Text(
              '$glyph$label',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: fg),
            ),
            backgroundColor: bg,
            tooltip: canOpenSheet ? 'Switch model for this chat' : 'Offline',
            onPressed: canOpenSheet ? () => _openSheet(context, ref) : null,
          ),
        ),
      ),
    );
  }

  Future<void> _openSheet(BuildContext context, WidgetRef ref) async {
    final notifier =
        ref.read(modelBadgeControllerProvider(conversationId).notifier);
    // Kick off the first fetch as the sheet opens (no-op if already
    // loaded — the controller is autoDispose-scoped per chat).
    // ignore: discarded_futures
    notifier.loadProfiles();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => _ProfilesSheet(conversationId: conversationId),
    );
  }
}

class _ProfilesSheet extends ConsumerWidget {
  const _ProfilesSheet({required this.conversationId});

  final String conversationId;

  /// Handle a unified-picker tap. Local entries bind a client-side profile
  /// (no server call); server entries run the existing `switch_profile` POST.
  Future<void> _onPickEntry(
    BuildContext context,
    ModelBadgeController notifier,
    ModelPickerEntry entry,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (entry.isLocal) {
      await notifier.selectLocal(entry);
      if (!context.mounted) return;
      Navigator.of(context).pop();
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(content: Text('Switched to ${entry.label} (on-device)')),
      );
      return;
    }
    final result = await notifier.switchTo(entry.id);
    if (!context.mounted) return;
    Navigator.of(context).pop();
    messenger?.hideCurrentSnackBar();
    switch (result) {
      case SwitchProfileOk():
        messenger?.showSnackBar(
          SnackBar(content: Text('Switched to ${entry.label}')),
        );
      case SwitchProfileUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case SwitchProfileNotFound(:final message):
      case SwitchProfileError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(modelBadgeControllerProvider(conversationId));
    final notifier =
        ref.read(modelBadgeControllerProvider(conversationId).notifier);
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    Widget body;
    if (s.isLoading && s.profiles.isEmpty) {
      body = const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (s.unauthorized) {
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_person_outlined,
                size: 48, color: scheme.onSurfaceVariant),
            const SizedBox(height: 8),
            Text('Sign-in required',
                style: textTheme.titleMedium, textAlign: TextAlign.center),
            const SizedBox(height: 4),
            Text(
              s.lastError ?? 'Your session expired.',
              style: textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    } else if (s.profiles.isEmpty) {
      // The lastError takes precedence over the bare empty-state —
      // a 5xx on first load shouldn't be silently rendered as "no
      // profiles".
      if (s.lastError != null) {
        body = Padding(
          padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 48, color: scheme.error),
              const SizedBox(height: 8),
              Text("Couldn't load profiles",
                  style: textTheme.titleMedium,
                  textAlign: TextAlign.center),
              const SizedBox(height: 4),
              Text(
                s.lastError!,
                style: textTheme.bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton.tonal(
                key: const ValueKey('chat-model-sheet-retry'),
                onPressed: () => notifier.loadProfiles(),
                child: const Text('Retry'),
              ),
            ],
          ),
        );
      } else {
        body = Padding(
          padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.tune, size: 48, color: scheme.onSurfaceVariant),
              const SizedBox(height: 8),
              Text('No profiles yet',
                  style: textTheme.titleMedium,
                  textAlign: TextAlign.center),
              const SizedBox(height: 4),
              Text(
                'Create one in Settings → Profiles.',
                style: textTheme.bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        );
      }
    } else {
      // D2.1: unified picker — server profiles (☁️ Cloud) + downloaded local
      // models (🟢 On-device). Selecting a local entry binds a client-side
      // local profile (no `switch_profile` POST); selecting a server entry
      // keeps the existing `switch_profile` flow.
      final entriesAsync =
          ref.watch(unifiedModelEntriesProvider(conversationId));
      body = entriesAsync.when(
        loading: () => const Padding(
          padding: EdgeInsets.symmetric(vertical: 48),
          child: Center(child: CircularProgressIndicator()),
        ),
        error: (_, _) => ListView(
          key: const ValueKey('chat-model-sheet-list'),
          shrinkWrap: true,
          children: [
            for (final p in s.profiles)
              ListTile(
                key: ValueKey('chat-model-sheet-row-${p.name}'),
                title: Text(p.name),
                onTap: () => _onPickEntry(
                    context, notifier, ModelPickerEntry.cloud(p)),
              ),
          ],
        ),
        data: (entries) {
          final selectedId = s.currentProfile?.kind == ProfileKind.local
              ? s.currentProfile?.localModelId
              : s.currentProfileName;
          return UnifiedModelPicker(
            entries: entries,
            selectedId: selectedId,
            onSelected: (entry) =>
                _onPickEntry(context, notifier, entry),
          );
        },
      );
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: scheme.outlineVariant,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Text('Switch model', style: textTheme.titleMedium),
                  const Spacer(),
                  if (s.isSwitching)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Flexible(child: body),
          ],
        ),
      ),
    );
  }
}
