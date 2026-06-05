// System prompt tab (M6 tracker line: "System prompt tab (after
// applying server patch §5.1)") — PRD §7.7 "System prompt tab":
//
//   - Single big textarea, monospace, line-numbered.
//   - "Empty by default — leave blank to skip" subtitle.
//   - Save button (calls `POST /settings` with `global_system_prompt`
//     field). Auto-saves on blur after 1s debounce.
//
// Deliberate scope cuts for this iteration:
//   - "Line-numbered" gutter. PRD §7.7 calls for one; the Flutter
//     SDK has no first-class line-number widget and a hand-rolled
//     gutter is a polish concern, not part of the working save flow.
//     The textarea uses a monospace font and shows the line count in
//     the helper text so the basic affordance is there. Line numbers
//     are a follow-up polish task.
//
// Per-user isolation is handled by the auth interceptor (PRD §3.6):
// every save lands against the active account's settings, so two
// signed-in users never overwrite each other's prompt.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/cache_scope.dart';
import '../../../core/server/server_config.dart';
import '../settings_cache_repository.dart';
import 'settings_service.dart';

// ─── State controller ────────────────────────────────────────────

@immutable
class SystemPromptState {
  const SystemPromptState({
    this.isLoading = false,
    this.isSaving = false,
    this.unauthorized = false,
    this.loadError,
    this.saveError,
    this.savedValue = '',
    this.lastSavedAt,
  });

  /// True while the initial `GET /settings` is in flight.
  final bool isLoading;

  /// True while a `POST /settings` save is in flight.
  final bool isSaving;

  /// True after a 401/403 — the screen renders a "sign-in required"
  /// state and hides the editor.
  final bool unauthorized;

  /// Most recent load error (null after a successful refresh).
  final String? loadError;

  /// Most recent save error (null after a successful save).
  final String? saveError;

  /// The value last confirmed-saved against the server. The screen
  /// uses this to compute "dirty" state vs. the live editor text.
  final String savedValue;

  /// Wall-clock time of the most recent successful save. Drives the
  /// "Saved just now" footer.
  final DateTime? lastSavedAt;

  SystemPromptState copyWith({
    bool? isLoading,
    bool? isSaving,
    bool? unauthorized,
    String? loadError,
    bool clearLoadError = false,
    String? saveError,
    bool clearSaveError = false,
    String? savedValue,
    DateTime? lastSavedAt,
    bool clearLastSavedAt = false,
  }) {
    return SystemPromptState(
      isLoading: isLoading ?? this.isLoading,
      isSaving: isSaving ?? this.isSaving,
      unauthorized: unauthorized ?? this.unauthorized,
      loadError: clearLoadError ? null : (loadError ?? this.loadError),
      saveError: clearSaveError ? null : (saveError ?? this.saveError),
      savedValue: savedValue ?? this.savedValue,
      lastSavedAt:
          clearLastSavedAt ? null : (lastSavedAt ?? this.lastSavedAt),
    );
  }
}

class SystemPromptController extends StateNotifier<SystemPromptState> {
  SystemPromptController({required Ref ref})
      : _ref = ref,
        super(const SystemPromptState());

  final Ref _ref;

  /// (Re)fetch `/settings` and seed [SystemPromptState.savedValue].
  ///
  /// T-C7b-2a — cache-first (PRD §5 T-C7): paint the last-known global system
  /// prompt from [SettingsCacheRepository] instantly (offline + perf win), then
  /// revalidate against the network. A successful GET persists the fresh value
  /// for the next cold/offline launch; an offline/failed GET keeps the cached
  /// value and swallows the error (never wipe a good cache) — the typed error
  /// only surfaces when there was nothing cached to fall back to.
  Future<void> refresh() async {
    state = state.copyWith(
      isLoading: true,
      clearLoadError: true,
      clearSaveError: true,
    );

    final cache = _ref.read(settingsCacheRepositoryProvider);
    final scope = _ref.read(cacheScopeProvider);

    // 1. Cache-first paint. `readBlob` never throws (null on cold/unavailable),
    // so it's safe to await on the load path. The system prompt is stored as a
    // bare JSON string blob (an empty string is a real "no prompt" value).
    final cached = await cache.readBlob(
      scope: scope,
      key: SettingsCacheKeys.systemPrompt,
    );
    if (!mounted) return;
    final hadCache = cached is String;
    if (hadCache) {
      state = state.copyWith(
        isLoading: false,
        unauthorized: false,
        savedValue: cached,
      );
    }

    // 2. Revalidate against the server.
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.getSettings(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case GetSettingsOk(:final settings):
        final value = settings.globalSystemPrompt ?? '';
        state = state.copyWith(
          isLoading: false,
          unauthorized: false,
          savedValue: value,
        );
        // Persist the fresh value for the next cold/offline launch.
        await cache.writeBlob(
          scope: scope,
          key: SettingsCacheKeys.systemPrompt,
          value: value,
        );
      case GetSettingsUnauthorized():
        state = state.copyWith(
          isLoading: false,
          unauthorized: true,
          loadError: 'Your session expired. Please sign in again.',
        );
      case GetSettingsError(:final message):
        // Offline / failed fetch: if we already painted a cached value, keep it
        // and swallow the error; otherwise surface the typed error as before.
        state = hadCache
            ? state.copyWith(isLoading: false)
            : state.copyWith(isLoading: false, loadError: message);
    }
  }

  /// POST the current editor value. Returns the typed result so the
  /// caller can drive its own SnackBar (manual saves) or stay quiet
  /// (debounced auto-saves).
  Future<SaveSettingsResult> save(String value) async {
    state = state.copyWith(isSaving: true, clearSaveError: true);
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.saveGlobalSystemPrompt(
      baseUrl: baseUrl,
      value: value,
    );
    if (!mounted) return r;
    switch (r) {
      case SaveSettingsOk():
        state = state.copyWith(
          isSaving: false,
          savedValue: value,
          lastSavedAt: DateTime.now(),
        );
      case SaveSettingsUnauthorized():
        state = state.copyWith(
          isSaving: false,
          unauthorized: true,
          saveError: 'Your session expired. Please sign in again.',
        );
      case SaveSettingsError(:final message):
        state = state.copyWith(isSaving: false, saveError: message);
    }
    return r;
  }
}

final systemPromptControllerProvider = StateNotifierProvider.autoDispose<
    SystemPromptController, SystemPromptState>((ref) {
  final c = SystemPromptController(ref: ref);
  // Initial fetch on mount. Discarded future is fine — any error
  // surfaces via `state.loadError`.
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── Screen ──────────────────────────────────────────────────────

/// Debounce duration between the editor losing focus (or a manual
/// save being triggered) and the auto-save firing. PRD §7.7 says
/// "Auto-saves on blur after 1s debounce."
const Duration kSystemPromptAutoSaveDebounce = Duration(seconds: 1);

class SystemPromptScreen extends ConsumerStatefulWidget {
  const SystemPromptScreen({super.key});

  /// Route path — registered in `app.dart`.
  static const String routePath = '/settings/system-prompt';
  static const String routeName = 'system-prompt';

  @override
  ConsumerState<SystemPromptScreen> createState() =>
      _SystemPromptScreenState();
}

class _SystemPromptScreenState extends ConsumerState<SystemPromptScreen> {
  final TextEditingController _textCtrl = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  /// Last `savedValue` we mirrored into `_textCtrl`. Tracks whether
  /// we still need to copy a freshly-fetched server value in, so the
  /// user's in-progress edits don't get clobbered every rebuild.
  String? _seededFromServer;

  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocusChange);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _focusNode.removeListener(_handleFocusChange);
    _focusNode.dispose();
    _textCtrl.dispose();
    super.dispose();
  }

  void _handleFocusChange() {
    // PRD §7.7: auto-save on blur after 1s debounce. We only fire
    // when there's actually a pending change — otherwise blurring
    // an unchanged field would pointlessly hit the server.
    if (!_focusNode.hasFocus) {
      _scheduleAutoSave();
    }
  }

  void _scheduleAutoSave() {
    _debounce?.cancel();
    final state = ref.read(systemPromptControllerProvider);
    if (state.unauthorized || state.isLoading) return;
    if (_textCtrl.text == state.savedValue) return;
    _debounce = Timer(kSystemPromptAutoSaveDebounce, () {
      if (!mounted) return;
      // Re-check dirtiness — the user might have typed back to the
      // original between the blur and the timer firing.
      final live = ref.read(systemPromptControllerProvider);
      if (_textCtrl.text == live.savedValue) return;
      // Discarded future is fine — errors surface via state.saveError.
      // ignore: discarded_futures
      ref
          .read(systemPromptControllerProvider.notifier)
          .save(_textCtrl.text);
    });
  }

  Future<void> _manualSave() async {
    _debounce?.cancel();
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await ref
        .read(systemPromptControllerProvider.notifier)
        .save(_textCtrl.text);
    if (!mounted) return;
    switch (r) {
      case SaveSettingsOk():
        messenger?.showSnackBar(
          const SnackBar(content: Text('System prompt saved')),
        );
      case SaveSettingsUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content:
                Text('Your session expired. Please sign in again.'),
          ),
        );
      case SaveSettingsError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(systemPromptControllerProvider);
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;

    // Mirror the latest server value into the editor exactly once
    // per `savedValue` flip — i.e. on first fetch and after each
    // successful save. We compare against `_seededFromServer` so
    // a user mid-edit doesn't see their text replaced when the
    // controller's `savedValue` updates after their own save.
    if (!state.isLoading &&
        !state.unauthorized &&
        _seededFromServer != state.savedValue &&
        // Only seed when the editor matches what we last seeded — if
        // the user has typed something else, the post-save flip will
        // be a no-op for them (the live text already matches the new
        // savedValue) and `_seededFromServer` gets updated below.
        (_seededFromServer == null ||
            _textCtrl.text == _seededFromServer ||
            _textCtrl.text == state.savedValue)) {
      _textCtrl.text = state.savedValue;
      _seededFromServer = state.savedValue;
    }

    Widget body;
    if (state.isLoading) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 120),
          Center(child: CircularProgressIndicator()),
          SizedBox(height: 16),
          Center(child: Text('Loading…')),
        ],
      );
    } else if (state.unauthorized) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 96), _Unauthorized()],
      );
    } else if (state.loadError != null) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 96),
          _LoadFailed(message: state.loadError!),
        ],
      );
    } else {
      final isDirty = _textCtrl.text != state.savedValue;
      body = SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Prepended to every new conversation. Empty by default — '
              'leave blank to skip.',
              style: text.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('system-prompt-editor'),
              controller: _textCtrl,
              focusNode: _focusNode,
              minLines: 12,
              maxLines: 24,
              maxLength: 10000,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontFamilyFallback: <String>[
                  'Menlo',
                  'Consolas',
                  'Courier',
                ],
              ),
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText:
                    'e.g. "Always explain trade-offs. Prefer small, '
                    'reviewable commits."',
                alignLabelWithHint: true,
              ),
              onChanged: (_) {
                // Rebuild so the Save button and footer reflect the
                // new "dirty" state immediately.
                setState(() {});
              },
            ),
            const SizedBox(height: 12),
            if (state.saveError != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  state.saveError!,
                  style: text.bodyMedium?.copyWith(color: scheme.error),
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _footerText(state, isDirty),
                    style: text.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                FilledButton(
                  key: const ValueKey('system-prompt-save'),
                  onPressed: state.isSaving || !isDirty ? null : _manualSave,
                  child: state.isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('System prompt')),
      body: RefreshIndicator(
        onRefresh: ref
            .read(systemPromptControllerProvider.notifier)
            .refresh,
        child: body,
      ),
    );
  }

  /// Footer copy. Three modes:
  ///   - dirty: "Unsaved changes — auto-saves on blur"
  ///   - just saved: "Saved" (or "Empty — no prompt set")
  ///   - clean & never saved during this session: show the line count
  ///     so the user has a sense of size (the PRD line-number gutter
  ///     is reserved as a follow-up; this is the cheap stand-in).
  String _footerText(SystemPromptState state, bool isDirty) {
    if (isDirty) {
      return 'Unsaved changes — auto-saves 1s after you leave the field.';
    }
    final lines = _textCtrl.text.isEmpty
        ? 0
        : '\n'.allMatches(_textCtrl.text).length + 1;
    final chars = _textCtrl.text.length;
    if (state.lastSavedAt != null) {
      return chars == 0
          ? 'Saved — no prompt set (skip).'
          : 'Saved · $lines line${lines == 1 ? '' : 's'} · '
              '$chars character${chars == 1 ? '' : 's'}.';
    }
    return chars == 0
        ? 'Empty — leave blank to skip.'
        : '$lines line${lines == 1 ? '' : 's'} · '
            '$chars character${chars == 1 ? '' : 's'}.';
  }
}

class _Unauthorized extends StatelessWidget {
  const _Unauthorized();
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
            Icon(Icons.lock_person_outlined,
                size: 64, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text('Sign-in required', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              "Your session expired. We'll send you back to sign in.",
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
            Text("Couldn't load settings", style: text.titleMedium),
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
