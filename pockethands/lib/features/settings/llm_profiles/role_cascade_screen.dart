// PER_ROLE_CASCADE — dedicated per-role model-cascade page.
//
// Reached by tapping one of the three Autopilot role tiles on the LLM Profiles
// screen (Oracle Prime / Oracle / Worker). Each role gets its OWN page where
// the user can:
//
//   * pick the PRIMARY (default) model for that role — changeable any time;
//   * build an ORDERED cascade of FALLBACK models unique to that role, so if
//     the primary errors / rate-limits / spirals the loop falls through to the
//     next, and the next, down to a model the user trusts — "nothing ever
//     fails";
//   * reorder the fallbacks by drag, add via the profile picker, remove by
//     swipe; and
//   * TEST any model in the cascade with the role-appropriate qualification
//     probe (Worker / Prime → strict agentic tool-call probe; Oracle → the
//     lighter advisor "can it reason in prose" probe).
//
// Persistence (PER_ROLE_CASCADE / decided 2026-06-10):
//   * The PRIMARY stays in the EXISTING scalar key the runner already reads
//     (`default_ralph_runner_profile` / `..._oracle_profile` /
//     `..._oracle_prime_profile`) — null = inherit the sibling role. Existing
//     loops keep working unchanged.
//   * The FALLBACKS go in a NEW ordered-array key per role
//     (`default_ralph_<role>_fallback_profiles`). Empty = no extra fallbacks
//     (today's behaviour exactly). The effective cascade the runner will
//     consume (Phase 2) is `[primary] + fallbacks` with the primary removed
//     from the tail.
//
// This screen is self-contained: it loads `GET /settings` once into its own
// controller and writes the two keys via [SettingsService.updateField], so the
// three legacy tiles on the parent screen are untouched (they just navigate
// here). After a save it invalidates the parent tiles' providers so the
// summary subtitle there refreshes.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import '../../conversations/profiles_service.dart';
import '../system_prompt/settings_service.dart';
import 'capability_probe_service.dart';
import 'llm_profiles_screen.dart' show profilesListControllerProvider;

// ─── role descriptor ──────────────────────────────────────────────────────

/// The three Autopilot roles this screen configures. Carries the per-role
/// copy, the settings keys, and which qualification probe applies.
enum CascadeRole {
  oraclePrime,
  oracle,
  worker;

  /// The qualification role used by the capability probe.
  AutopilotRole get probeRole {
    switch (this) {
      case CascadeRole.worker:
        return AutopilotRole.worker;
      case CascadeRole.oracle:
        return AutopilotRole.oracle;
      case CascadeRole.oraclePrime:
        return AutopilotRole.oraclePrime;
    }
  }

  /// The EXISTING scalar settings key that stores the PRIMARY model. The
  /// runner already reads these — we never rename them.
  String get primaryKey {
    switch (this) {
      case CascadeRole.worker:
        return 'default_ralph_runner_profile';
      case CascadeRole.oracle:
        return 'default_ralph_oracle_profile';
      case CascadeRole.oraclePrime:
        return 'default_ralph_oracle_prime_profile';
    }
  }

  /// The NEW ordered-array settings key that stores the fallback cascade.
  String get fallbackKey {
    switch (this) {
      case CascadeRole.worker:
        return 'default_ralph_runner_fallback_profiles';
      case CascadeRole.oracle:
        return 'default_ralph_oracle_fallback_profiles';
      case CascadeRole.oraclePrime:
        return 'default_ralph_oracle_prime_fallback_profiles';
    }
  }

  /// Screen title.
  String get title {
    switch (this) {
      case CascadeRole.worker:
        return 'Worker model cascade';
      case CascadeRole.oracle:
        return 'Oracle model cascade';
      case CascadeRole.oraclePrime:
        return 'Oracle Prime model cascade';
    }
  }

  /// Short role noun used in body copy.
  String get roleNoun {
    switch (this) {
      case CascadeRole.worker:
        return 'the Worker';
      case CascadeRole.oracle:
        return 'the Oracle';
      case CascadeRole.oraclePrime:
        return 'Oracle Prime';
    }
  }

  /// One-paragraph explainer shown at the top of the page.
  String get blurb {
    switch (this) {
      case CascadeRole.worker:
        return 'The Worker does the bulk of the coding in each Autopilot '
            'iteration. Put a cheap/fast model first; add stronger fallbacks '
            'below so the loop never stalls if the primary errors, '
            'rate-limits, or spirals.';
      case CascadeRole.oracle:
        return 'The Oracle is an ASK-style overseer — it answers escalated '
            'questions and decides when a task is too big. It reasons in '
            'prose and does NOT run tools, so its qualification test only '
            'checks that it returns usable text.';
      case CascadeRole.oraclePrime:
        return 'Oracle Prime is the strongest role: it intercepts wedges / '
            'spirals mid-loop and does the final end-of-run review, making '
            'code changes itself when it disagrees or spots missing logic. '
            'Use a strong, reliable model here (or on par with the Oracle).';
    }
  }

  /// Label for the "inherit sibling" choice when no primary is set.
  String get inheritLabel {
    switch (this) {
      case CascadeRole.worker:
        return 'Use my active profile';
      case CascadeRole.oracle:
        return 'Same as Worker';
      case CascadeRole.oraclePrime:
        return 'Same as Oracle';
    }
  }

  /// route path suffix → `/settings/profiles/cascade/<slug>`
  String get slug {
    switch (this) {
      case CascadeRole.worker:
        return 'worker';
      case CascadeRole.oracle:
        return 'oracle';
      case CascadeRole.oraclePrime:
        return 'oracle-prime';
    }
  }

  static CascadeRole? fromSlug(String? slug) {
    switch (slug) {
      case 'worker':
        return CascadeRole.worker;
      case 'oracle':
        return CascadeRole.oracle;
      case 'oracle-prime':
        return CascadeRole.oraclePrime;
    }
    return null;
  }
}

// ─── controller ────────────────────────────────────────────────────────────

@immutable
class RoleCascadeState {
  const RoleCascadeState({
    this.isLoading = true,
    this.primary,
    this.fallbacks = const <String>[],
    this.unauthorized = false,
    this.lastError,
  });

  final bool isLoading;

  /// The PRIMARY profile name, or null = inherit sibling role.
  final String? primary;

  /// Ordered fallback profile names (cascade tail).
  final List<String> fallbacks;

  final bool unauthorized;
  final String? lastError;

  RoleCascadeState copyWith({
    bool? isLoading,
    String? primary,
    bool clearPrimary = false,
    List<String>? fallbacks,
    bool? unauthorized,
    String? lastError,
    bool clearError = false,
  }) {
    return RoleCascadeState(
      isLoading: isLoading ?? this.isLoading,
      primary: clearPrimary ? null : (primary ?? this.primary),
      fallbacks: fallbacks ?? this.fallbacks,
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

class RoleCascadeController extends StateNotifier<RoleCascadeState> {
  RoleCascadeController({required Ref ref, required CascadeRole role})
      : _ref = ref,
        _role = role,
        super(const RoleCascadeState());

  final Ref _ref;
  final CascadeRole _role;

  /// (Re)load the primary + fallback list from `GET /settings`.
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
          primary: _primaryOf(settings),
          clearPrimary: _primaryOf(settings) == null,
          fallbacks: List<String>.from(_fallbacksOf(settings)),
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

  String? _primaryOf(UserSettings s) {
    switch (_role) {
      case CascadeRole.worker:
        return s.defaultRalphRunnerProfile;
      case CascadeRole.oracle:
        return s.defaultRalphOracleProfile;
      case CascadeRole.oraclePrime:
        return s.defaultRalphOraclePrimeProfile;
    }
  }

  List<String> _fallbacksOf(UserSettings s) {
    switch (_role) {
      case CascadeRole.worker:
        return s.defaultRalphRunnerFallbackProfiles;
      case CascadeRole.oracle:
        return s.defaultRalphOracleFallbackProfiles;
      case CascadeRole.oraclePrime:
        return s.defaultRalphOraclePrimeFallbackProfiles;
    }
  }

  /// Persist the PRIMARY (null = inherit sibling). Also drops the chosen
  /// primary out of the fallback tail so it can't appear twice.
  Future<SaveSettingsResult> setPrimary(String? name) async {
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.updateField(
      _role.primaryKey,
      name,
      baseUrl: baseUrl,
    );
    if (!mounted) return result;
    switch (result) {
      case SaveSettingsOk():
        final tail = state.fallbacks.where((f) => f != name).toList();
        final tailChanged = tail.length != state.fallbacks.length;
        state = state.copyWith(
          primary: name,
          clearPrimary: name == null,
          fallbacks: tail,
          unauthorized: false,
          clearError: true,
        );
        if (tailChanged) {
          // The de-dupe changed the tail — persist it too.
          await _persistFallbacks(tail);
        }
      case SaveSettingsUnauthorized():
        state = state.copyWith(unauthorized: true);
      case SaveSettingsError(:final message):
        state = state.copyWith(lastError: message);
    }
    return result;
  }

  /// Add a fallback to the END of the cascade (no-op if it's already the
  /// primary or already present).
  Future<SaveSettingsResult> addFallback(String name) async {
    if (name == state.primary || state.fallbacks.contains(name)) {
      return const SaveSettingsOk();
    }
    final next = <String>[...state.fallbacks, name];
    return _persistFallbacks(next);
  }

  /// Remove the fallback at [index].
  Future<SaveSettingsResult> removeFallbackAt(int index) async {
    if (index < 0 || index >= state.fallbacks.length) {
      return const SaveSettingsOk();
    }
    final next = <String>[...state.fallbacks]..removeAt(index);
    return _persistFallbacks(next);
  }

  /// Reorder the fallback tail (drag-and-drop).
  Future<SaveSettingsResult> reorderFallback(int oldIndex, int newIndex) async {
    final list = <String>[...state.fallbacks];
    if (oldIndex < 0 || oldIndex >= list.length) {
      return const SaveSettingsOk();
    }
    var insertAt = newIndex;
    if (insertAt > oldIndex) insertAt -= 1;
    final item = list.removeAt(oldIndex);
    insertAt = insertAt.clamp(0, list.length);
    list.insert(insertAt, item);
    return _persistFallbacks(list);
  }

  Future<SaveSettingsResult> _persistFallbacks(List<String> next) async {
    // Optimistic local update so the reorder/drag feels instant.
    final prev = state.fallbacks;
    state = state.copyWith(fallbacks: next, clearError: true);
    final service = _ref.read(settingsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.updateField(
      _role.fallbackKey,
      next,
      baseUrl: baseUrl,
    );
    if (!mounted) return result;
    switch (result) {
      case SaveSettingsOk():
        state = state.copyWith(unauthorized: false, clearError: true);
      case SaveSettingsUnauthorized():
        state = state.copyWith(fallbacks: prev, unauthorized: true);
      case SaveSettingsError(:final message):
        // Roll back the optimistic update on a real failure.
        state = state.copyWith(fallbacks: prev, lastError: message);
    }
    return result;
  }
}

/// Family-keyed by role so each page has its own controller instance.
final roleCascadeControllerProvider = StateNotifierProvider.autoDispose
    .family<RoleCascadeController, RoleCascadeState, CascadeRole>((ref, role) {
  final c = RoleCascadeController(ref: ref, role: role);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── screen ─────────────────────────────────────────────────────────────────

/// Per-role cascade configuration page. Pushed with a [CascadeRole] in the
/// route `extra`.
class RoleCascadeScreen extends ConsumerWidget {
  const RoleCascadeScreen({super.key, required this.role});

  /// Route path with a `:role` slug segment.
  static const String routePath = '/settings/profiles/cascade/:role';
  static const String routeName = 'llm-role-cascade';

  final CascadeRole role;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(roleCascadeControllerProvider(role));
    final controller = ref.read(roleCascadeControllerProvider(role).notifier);
    final profiles = ref.watch(profilesListControllerProvider).profiles;

    return Scaffold(
      appBar: AppBar(title: Text(role.title)),
      body: state.isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: controller.refresh,
              child: ListView(
                padding: const EdgeInsets.only(bottom: 96),
                children: [
                  _BlurbCard(role: role),
                  if (state.lastError != null)
                    _ErrorBanner(message: state.lastError!),
                  const _SectionHeader('Primary model'),
                  _PrimaryTile(
                    role: role,
                    state: state,
                    profiles: profiles,
                    onPick: (name) =>
                        _onPickPrimary(context, ref, controller, name),
                    onTest: () => _onTest(context, ref, state.primary),
                  ),
                  const _SectionHeader('Fallback cascade'),
                  _FallbackHelp(role: role),
                  _FallbackList(
                    role: role,
                    state: state,
                    onReorder: controller.reorderFallback,
                    onRemove: (i) => _onRemove(context, controller, i),
                    onTest: (name) => _onTest(context, ref, name),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: OutlinedButton.icon(
                      key: const ValueKey('cascade-add-fallback'),
                      icon: const Icon(Icons.add),
                      label: const Text('Add fallback model'),
                      onPressed: profiles.isEmpty
                          ? null
                          : () => _onAddFallback(
                                context,
                                ref,
                                controller,
                                state,
                                profiles,
                              ),
                    ),
                  ),
                  _EffectiveCascadePreview(role: role, state: state),
                ],
              ),
            ),
    );
  }

  // ── primary ──
  Future<void> _onPickPrimary(
    BuildContext context,
    WidgetRef ref,
    RoleCascadeController controller,
    String? name,
  ) async {
    final result = await controller.setPrimary(name);
    if (!context.mounted) return;
    _afterSave(context, ref, result);
  }

  // ── fallbacks ──
  Future<void> _onAddFallback(
    BuildContext context,
    WidgetRef ref,
    RoleCascadeController controller,
    RoleCascadeState state,
    List<LlmProfile> profiles,
  ) async {
    // Offer only profiles not already in the cascade (primary or a fallback).
    final taken = <String?>{state.primary, ...state.fallbacks};
    final available =
        profiles.where((p) => !taken.contains(p.name)).toList();
    if (available.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Every profile is already in this cascade.'),
        ),
      );
      return;
    }
    final picked = await showModalBottomSheet<String>(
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
                title: Text('Add a fallback', style: text.titleMedium),
                subtitle: const Text(
                  'Picked up after the models above it fail.',
                ),
              ),
              const Divider(height: 1),
              for (final p in available)
                ListTile(
                  key: ValueKey('cascade-add-${p.name}'),
                  leading: const Icon(Icons.add_circle_outline),
                  title: Text(p.name),
                  subtitle: p.model == null ? null : Text(p.model!),
                  onTap: () => Navigator.of(sheetCtx).pop(p.name),
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (picked == null || !context.mounted) return;
    final result = await controller.addFallback(picked);
    if (!context.mounted) return;
    _afterSave(context, ref, result);
  }

  Future<void> _onRemove(
    BuildContext context,
    RoleCascadeController controller,
    int index,
  ) async {
    await controller.removeFallbackAt(index);
  }

  // ── shared save feedback + parent refresh ──
  void _afterSave(BuildContext context, WidgetRef ref, SaveSettingsResult r) {
    switch (r) {
      case SaveSettingsOk():
        // Refresh the parent tiles' summary subtitles.
        _invalidateParentTiles(ref);
      case SaveSettingsUnauthorized():
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case SaveSettingsError(:final message):
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
    }
  }

  void _invalidateParentTiles(WidgetRef ref) {
    // The three legacy tiles each read their own controller off GET /settings;
    // bumping them keeps their subtitle in sync with what we just wrote.
    ref.invalidate(profilesListControllerProvider);
  }

  // ── role-aware test ──
  Future<void> _onTest(
    BuildContext context,
    WidgetRef ref,
    String? profileName,
  ) async {
    if (profileName == null || profileName.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
        key: const ValueKey('cascade-test-running'),
        duration: const Duration(seconds: 30),
        content: Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text('Testing "$profileName" as ${role.roleNoun}…')),
          ],
        ),
      ),
    );
    final service = ref.read(capabilityProbeServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final outcome = await service.probe(
      profileName: profileName,
      baseUrl: baseUrl,
      role: role.probeRole,
    );
    if (!context.mounted) return;
    messenger.hideCurrentSnackBar();
    switch (outcome) {
      case CapabilityProbeOk(:final verdict):
        if (verdict.agenticCapable) {
          messenger.showSnackBar(
            SnackBar(
              key: const ValueKey('cascade-test-pass'),
              backgroundColor: Colors.green.shade700,
              content: Text(
                '"$profileName" passed the ${role.roleNoun} test.',
              ),
            ),
          );
        } else if (verdict.reason.blocksAgenticAssignment) {
          messenger.showSnackBar(
            SnackBar(
              key: const ValueKey('cascade-test-fail'),
              backgroundColor: Colors.red.shade700,
              duration: const Duration(seconds: 6),
              content: Text(
                '"$profileName" failed: ${verdict.detail ?? 'not suitable '
                    'for ${role.roleNoun}'}',
              ),
            ),
          );
        } else {
          messenger.showSnackBar(
            SnackBar(
              key: const ValueKey('cascade-test-inconclusive'),
              content: Text(
                "Couldn't verify \"$profileName\" (${verdict.reason.name}). "
                'Try again.',
              ),
            ),
          );
        }
      case CapabilityProbeUnreachable(:final message):
        messenger.showSnackBar(
          SnackBar(
            key: const ValueKey('cascade-test-unreachable'),
            content: Text(message),
          ),
        );
    }
  }
}

// ─── small presentational widgets ───────────────────────────────────────────

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);
  final String text;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        text.toUpperCase(),
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
            ),
      ),
    );
  }
}

class _BlurbCard extends StatelessWidget {
  const _BlurbCard({required this.role});
  final CascadeRole role;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(role.blurb, style: Theme.of(context).textTheme.bodyMedium),
        ),
      ),
    );
  }
}

class _FallbackHelp extends StatelessWidget {
  const _FallbackHelp({required this.role});
  final CascadeRole role;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Text(
        'Tried in order, top to bottom, after the primary fails. Drag to '
        'reorder, swipe to remove. Keep a reliable model at the bottom so '
        '${role.roleNoun} never gets stuck.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});
  final String message;
  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        message,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onErrorContainer,
        ),
      ),
    );
  }
}

class _PrimaryTile extends StatelessWidget {
  const _PrimaryTile({
    required this.role,
    required this.state,
    required this.profiles,
    required this.onPick,
    required this.onTest,
  });
  final CascadeRole role;
  final RoleCascadeState state;
  final List<LlmProfile> profiles;
  final ValueChanged<String?> onPick;
  final VoidCallback onTest;

  @override
  Widget build(BuildContext context) {
    final primary = state.primary;
    return ListTile(
      key: const ValueKey('cascade-primary-tile'),
      leading: const CircleAvatar(child: Text('1')),
      title: Text(primary ?? role.inheritLabel),
      subtitle: Text(
        primary == null
            ? 'No primary set — inherits per the rule above.'
            : 'Priority #1 — tried first.',
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (primary != null)
            IconButton(
              key: const ValueKey('cascade-primary-test'),
              tooltip: 'Test',
              icon: const Icon(Icons.science_outlined),
              onPressed: onTest,
            ),
          const Icon(Icons.chevron_right),
        ],
      ),
      onTap: () => _pick(context),
    );
  }

  Future<void> _pick(BuildContext context) async {
    final picked = await showModalBottomSheet<_PrimaryPick>(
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
                title: Text('Primary model', style: text.titleMedium),
                subtitle: Text('The first model ${role.roleNoun} uses.'),
              ),
              const Divider(height: 1),
              ListTile(
                key: const ValueKey('cascade-primary-inherit'),
                leading: Icon(
                  state.primary == null
                      ? Icons.check
                      : Icons.radio_button_unchecked,
                ),
                title: Text(role.inheritLabel),
                onTap: () =>
                    Navigator.of(sheetCtx).pop(const _PrimaryPick.inherit()),
              ),
              for (final p in profiles)
                ListTile(
                  key: ValueKey('cascade-primary-${p.name}'),
                  leading: Icon(
                    state.primary == p.name
                        ? Icons.check
                        : Icons.radio_button_unchecked,
                  ),
                  title: Text(p.name),
                  subtitle: p.model == null ? null : Text(p.model!),
                  onTap: () =>
                      Navigator.of(sheetCtx).pop(_PrimaryPick(p.name)),
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (picked == null) return;
    onPick(picked.inherit ? null : picked.name);
  }
}

class _PrimaryPick {
  const _PrimaryPick(this.name) : inherit = false;
  const _PrimaryPick.inherit()
      : name = null,
        inherit = true;
  final String? name;
  final bool inherit;
}

class _FallbackList extends StatelessWidget {
  const _FallbackList({
    required this.role,
    required this.state,
    required this.onReorder,
    required this.onRemove,
    required this.onTest,
  });
  final CascadeRole role;
  final RoleCascadeState state;
  final Future<void> Function(int, int) onReorder;
  final ValueChanged<int> onRemove;
  final ValueChanged<String> onTest;

  @override
  Widget build(BuildContext context) {
    if (state.fallbacks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
        child: Text(
          'No fallbacks yet — add one below.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontStyle: FontStyle.italic,
              ),
        ),
      );
    }
    return ReorderableListView.builder(
      key: const ValueKey('cascade-fallback-list'),
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      itemCount: state.fallbacks.length,
      // Keep the stable `onReorder` (the newer `onReorderItem` is bleeding-edge
      // and not available on all supported Flutter channels). Our handler
      // applies the standard newIndex adjustment itself.
      // ignore: deprecated_member_use
      onReorder: (o, n) => onReorder(o, n),
      itemBuilder: (context, i) {
        final name = state.fallbacks[i];
        return Dismissible(
          key: ValueKey('cascade-fallback-$name'),
          direction: DismissDirection.endToStart,
          background: Container(
            color: Colors.red.shade700,
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(right: 20),
            child: const Icon(Icons.delete, color: Colors.white),
          ),
          onDismissed: (_) => onRemove(i),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor:
                  Theme.of(context).colorScheme.surfaceContainerHighest,
              child: Text('${i + 2}'),
            ),
            title: Text(name),
            subtitle: Text('Priority #${i + 2} — fallback'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: ValueKey('cascade-fallback-test-$name'),
                  tooltip: 'Test',
                  icon: const Icon(Icons.science_outlined),
                  onPressed: () => onTest(name),
                ),
                ReorderableDragStartListener(
                  index: i,
                  child: const Icon(Icons.drag_handle),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _EffectiveCascadePreview extends StatelessWidget {
  const _EffectiveCascadePreview({required this.role, required this.state});
  final CascadeRole role;
  final RoleCascadeState state;

  @override
  Widget build(BuildContext context) {
    final chain = <String>[
      if (state.primary != null) state.primary! else '(${role.inheritLabel})',
      ...state.fallbacks,
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Card(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Effective order',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 6),
              Text(
                chain.join('  →  '),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
