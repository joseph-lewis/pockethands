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

import '../../core/server/server_config.dart';
import 'last_used_model_store.dart';
import 'profiles_service.dart';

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
    // Only seed the display when nothing more specific is set yet.
    if (state.currentProfileName == null && !_userSwitched) {
      state = state.copyWith(currentProfileName: name);
    }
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
    final scheme = Theme.of(context).colorScheme;
    final label = s.currentProfileName ?? 'Model';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: ActionChip(
        key: const ValueKey('chat-model-badge'),
        avatar: Icon(
          Icons.tune,
          size: 16,
          color: scheme.onSecondaryContainer,
        ),
        label: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: scheme.onSecondaryContainer),
        ),
        backgroundColor: scheme.secondaryContainer,
        tooltip: 'Switch model for this chat',
        onPressed: () => _openSheet(context, ref),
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
      body = ListView.builder(
        key: const ValueKey('chat-model-sheet-list'),
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemBuilder: (context, i) {
          final p = s.profiles[i];
          final isActive = p.name == s.activeProfile;
          final isCurrent = p.name == s.currentProfileName;
          return ListTile(
            key: ValueKey('chat-model-sheet-row-${p.name}'),
            leading: Icon(
              isCurrent ? Icons.check_circle : Icons.tune,
              color: isCurrent ? scheme.primary : scheme.onSurfaceVariant,
            ),
            title: Row(
              children: [
                Flexible(
                  child: Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (isActive)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Icon(
                      Icons.star,
                      size: 16,
                      color: scheme.primary,
                    ),
                  ),
              ],
            ),
            subtitle: p.model == null
                ? null
                : Text(
                    p.model!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
            trailing: isCurrent
                ? Text(
                    'Currently using',
                    style: textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                : null,
            enabled: !s.isSwitching,
            onTap: () async {
              if (isCurrent) {
                Navigator.of(context).pop();
                return;
              }
              final messenger = ScaffoldMessenger.maybeOf(context);
              final result = await notifier.switchTo(p.name);
              if (!context.mounted) return;
              Navigator.of(context).pop();
              messenger?.hideCurrentSnackBar();
              switch (result) {
                case SwitchProfileOk():
                  messenger?.showSnackBar(
                    SnackBar(content: Text('Switched to ${p.name}')),
                  );
                case SwitchProfileUnauthorized():
                  messenger?.showSnackBar(
                    const SnackBar(
                      content:
                          Text('Your session expired. Please sign in again.'),
                    ),
                  );
                case SwitchProfileNotFound(:final message):
                case SwitchProfileError(:final message):
                  messenger?.showSnackBar(SnackBar(content: Text(message)));
              }
            },
          );
        },
        itemCount: s.profiles.length,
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
