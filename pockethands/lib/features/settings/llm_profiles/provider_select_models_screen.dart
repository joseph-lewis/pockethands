// Multi-select model-list screen for the "Add LLM provider" flow (PRD
// POCKETHANDS LLM Profiles overhaul, T-LP-8 / AC-4 / AC-6 / §4.1).
//
// Reached after a successful discovery — ProviderCredentialsScreen pushes
// here (route [ProviderCredentialsScreen.selectModelsRouteName]) with the
// chosen provider, credentials, and the discovered models. It renders a
// checkbox-per-model list with a debounced search filter and an optional
// "Select all" toggle (hidden for >50 entries so a user can't accidentally
// create hundreds of profiles, §4.1). "Create profiles" creates one profile
// per selected model via SEQUENTIAL POSTs, auto-deriving each name from the
// model id and resolving collisions with -2/-3 suffixes against a pre-flight
// GET /settings/profiles (AC-6). A "Switch to manual model entry" link swaps
// to a single freeform Model ID field so the user is NEVER blocked (AC-4).
//
// A "Refresh models" AppBar action (PRD T11) re-fetches the endpoint's
// live model list via [RefreshModelsService] and reconciles it against
// the currently-checked selections: still-valid picks stay checked,
// removed ones are surfaced in a dismissible banner (never silently
// dropped), and newly-available models are added to the list. Refresh
// failures leave the current list/selections untouched and show a
// snackbar with the key-free error message.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import '../../conversations/profiles_service.dart';
import 'llm_provider.dart';
import 'model_discovery_service.dart';
import 'refresh_models_service.dart';

class ProviderSelectModelsScreen extends ConsumerStatefulWidget {
  const ProviderSelectModelsScreen({
    super.key,
    required this.provider,
    required this.baseUrl,
    required this.apiKey,
    required this.models,
  });

  /// GoRoute path — registered in app.dart under
  /// [ProviderCredentialsScreen.selectModelsRouteName] (the credentials
  /// screen owns the route NAME; this owns the path).
  static const String routePath = '/settings/profiles/new/select-models';

  /// Lists larger than this drop the "Select all" toggle (§4.1) — otherwise a
  /// user with a 200-model OpenRouter list could create 200 profiles in a tap.
  static const int kSelectAllMaxModels = 50;

  final LlmProvider provider;
  final String baseUrl;
  final String apiKey;
  final List<DiscoveredModel> models;

  @override
  ConsumerState<ProviderSelectModelsScreen> createState() =>
      _ProviderSelectModelsScreenState();
}

class _ProviderSelectModelsScreenState
    extends ConsumerState<ProviderSelectModelsScreen> {
  final _searchCtrl = TextEditingController();
  final _manualCtrl = TextEditingController();
  final Set<String> _selected = <String>{};

  Timer? _debounce;
  String _query = '';
  bool _busy = false;
  bool _manualMode = false; // AC-4 freeform fall-back
  String? _error;

  // Mutable copy of the discovered model list — "Refresh models" (T11)
  // replaces this with the live list on success; failures leave it (and
  // [_selected]) untouched.
  late List<DiscoveredModel> _models = widget.models;
  bool _refreshing = false;
  // Model ids that were previously selected but are no longer present
  // in the live list, surfaced by the most recent refresh (never
  // silently dropped — T11).
  List<String> _removedIds = const [];

  @override
  void didUpdateWidget(covariant ProviderSelectModelsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // If the caller pushes a new `models` list (e.g. re-entering this
    // route after a fresh discovery), reset our mutable copy to match —
    // otherwise a stale "Refresh models" result would linger.
    if (!identical(oldWidget.models, widget.models)) {
      _models = widget.models;
      _removedIds = const [];
    }
  }

  bool get _showSelectAll =>
      _models.length <= ProviderSelectModelsScreen.kSelectAllMaxModels;

  List<DiscoveredModel> get _filtered {
    if (_query.isEmpty) return _models;
    return _models
        .where((m) =>
            m.id.toLowerCase().contains(_query) ||
            (m.displayName?.toLowerCase().contains(_query) ?? false))
        .toList();
  }

  /// Refresh the live model list (T11 "Refresh models" action) and
  /// reconcile it against the current selection via [RefreshModelsDiff]:
  /// still-valid picks stay checked, removed ones populate [_removedIds]
  /// for the banner, and the model list itself is replaced with the
  /// live set. On failure, nothing changes except a snackbar.
  Future<void> _refresh() async {
    if (_busy || _refreshing) return;
    setState(() => _refreshing = true);
    final service = ref.read(refreshModelsServiceProvider);
    final outcome = await service.refresh(
      provider: widget.provider,
      baseUrl: widget.baseUrl,
      apiKey: widget.apiKey,
      previouslySelected: _selected.toList(),
    );
    if (!mounted) return;
    setState(() => _refreshing = false);
    switch (outcome) {
      case RefreshModelsSuccess(:final diff, :final liveModels):
        setState(() {
          _models = liveModels;
          _selected
            ..clear()
            ..addAll(diff.preserved);
          _removedIds = diff.removed;
        });
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (diff.removed.isNotEmpty) {
          messenger?.showSnackBar(SnackBar(
            content: Text(
              '${diff.removed.length} previously-selected model'
              '${diff.removed.length == 1 ? '' : 's'} no longer available.',
            ),
          ));
        } else {
          messenger?.showSnackBar(
            const SnackBar(content: Text('Model list refreshed.')),
          );
        }
      case RefreshModelsFailure(:final message):
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    _manualCtrl.dispose();
    super.dispose();
  }

  /// Debounced (§4.1) so a long OpenRouter list isn't re-filtered on every
  /// keystroke. The filter applies on the trailing edge.
  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => _query = value.trim().toLowerCase());
    });
  }

  void _toggle(String id, bool? on) {
    setState(() {
      if (on ?? false) {
        _selected.add(id);
      } else {
        _selected.remove(id);
      }
    });
  }

  void _toggleAll(bool? on) {
    setState(() {
      _selected.clear();
      if (on ?? false) _selected.addAll(_models.map((m) => m.id));
    });
  }

  /// Auto-derive the profile name from a model id (AC-6): last path segment
  /// with slashes stripped. Identical to the credentials screen's rule so
  /// manual + multi-select stay consistent.
  static String _deriveName(String model) {
    final last = model.trim().split('/').last.trim();
    final cleaned = last.replaceAll(RegExp(r'[\\/]'), '-');
    return cleaned.isEmpty ? 'profile' : cleaned;
  }

  /// Resolve a name collision with -2/-3 suffixes against [taken] (AC-6).
  static String _uniqueName(String base, Set<String> taken) {
    if (!taken.contains(base)) return base;
    var n = 2;
    while (taken.contains('$base-$n')) {
      n++;
    }
    return '$base-$n';
  }

  /// Create one profile per id via sequential POSTs (AC-4). Names are
  /// derived + collision-suffixed against a pre-flight profiles list (AC-6).
  Future<void> _create(List<String> modelIds) async {
    final ids =
        modelIds.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (ids.isEmpty) {
      setState(() => _error = 'Enter a model id.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final service = ref.read(profilesServiceProvider);
    final serverBaseUrl = ref.read(serverConfigProvider).baseUrl;
    final key = widget.apiKey.trim();

    // Pre-flight: learn existing names so derived names don't collide
    // (AC-6) AND so we can SKIP re-creating a model the user already has
    // (avoids the duplicate `claude-opus-…-2` variant a returning user
    // reported when re-adding the same model). Best-effort — on a list
    // failure we still de-dup within the batch (the server upserts, so a
    // stale collision merely overwrites).
    final taken = <String>{};
    // Existing model id (LiteLLM-style) for each profile, used to detect
    // an exact-duplicate add (same model + same provider base URL).
    final existingModels = <String>{};
    final listed = await service.list(baseUrl: serverBaseUrl);
    if (listed is ListProfilesOk) {
      taken.addAll(listed.profiles.map((p) => p.name));
      for (final p in listed.profiles) {
        final m = p.model;
        if (m != null && m.trim().isNotEmpty) {
          existingModels.add(_dedupeKey(m, p.baseUrl));
        }
      }
    }

    var created = 0;
    var skipped = 0;
    String? failure;
    for (final id in ids) {
      // Skip models the user already has a profile for (same model id +
      // same provider base URL). Re-adding an identical model should be a
      // no-op, not a new `-2` variant.
      if (existingModels.contains(_dedupeKey(id, widget.baseUrl))) {
        skipped++;
        continue;
      }
      final name = _uniqueName(_deriveName(id), taken);
      taken.add(name);
      existingModels.add(_dedupeKey(id, widget.baseUrl));
      final r = await service.saveProfile(
        baseUrl: serverBaseUrl,
        name: name,
        model: id,
        profileBaseUrl: widget.baseUrl,
        apiKey: key.isEmpty ? null : key,
      );
      switch (r) {
        case SaveProfileOk():
          created++;
        case SaveProfileUnauthorized():
          failure = 'Your session expired. Please sign in again.';
        case SaveProfileError(:final message):
          failure = message;
      }
      if (failure != null) break;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (failure != null && created == 0) {
      setState(() => _error = failure);
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    // Pop both this screen AND the credentials screen above it so the user
    // lands back on the provider picker (or whichever screen pushed the
    // picker — typically the onboarding wizard's step 4 or the LLM
    // Profiles tab). Without this double-pop the user is stranded on the
    // credentials form with no way forward except pressing back twice.
    // See PRD POCKETHANDS LLM Profiles overhaul §4.1.
    final navigator = Navigator.maybeOf(context);
    if (navigator != null) {
      if (navigator.canPop()) navigator.pop(); // select-models
      if (navigator.canPop()) navigator.pop(); // credentials
    }
    final label = created == 1 ? 'profile' : 'profiles';
    final msg = skipped > 0
        ? (created > 0
            ? 'Created $created $label · $skipped already existed'
            : skipped == 1
                ? 'You already have that model'
                : 'You already have those models')
        : 'Created $created $label';
    messenger?.showSnackBar(SnackBar(content: Text(msg)));
  }

  /// Normalised key for "same model + same provider endpoint" used to
  /// detect an exact-duplicate add. Base URL is folded to lower-case and
  /// trailing slashes trimmed so trivial formatting differences don't
  /// defeat the check; a null/empty base URL collapses to ''.
  static String _dedupeKey(String model, String? baseUrl) {
    final m = model.trim();
    final b = (baseUrl ?? '').trim().toLowerCase().replaceAll(
          RegExp(r'/+$'),
          '',
        );
    return '$m|$b';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Select models'),
        actions: [
          if (!_manualMode)
            IconButton(
              key: const ValueKey('refresh-models-action'),
              tooltip: 'Refresh models',
              icon: _refreshing
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
              onPressed: (_busy || _refreshing) ? null : _refresh,
            ),
        ],
      ),
      body: SafeArea(
        child: _manualMode
            ? _buildManual(scheme, text)
            : _buildList(scheme, text),
      ),
    );
  }

  Widget _buildList(ColorScheme scheme, TextTheme text) {
    final filtered = _filtered;
    final allSelected = _models.isNotEmpty &&
        _models.every((m) => _selected.contains(m.id));
    return Column(
      children: [
        if (_removedIds.isNotEmpty)
          MaterialBanner(
            key: const ValueKey('refresh-models-removed-banner'),
            backgroundColor: scheme.errorContainer,
            content: Text(
              'No longer available: ${_removedIds.join(', ')}',
              style: TextStyle(color: scheme.onErrorContainer),
            ),
            actions: [
              TextButton(
                onPressed: () => setState(() => _removedIds = const []),
                child: const Text('Dismiss'),
              ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: TextField(
            key: const ValueKey('select-models-search'),
            controller: _searchCtrl,
            enabled: !_busy,
            onChanged: _onSearchChanged,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Search models',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        if (_showSelectAll)
          CheckboxListTile(
            key: const ValueKey('select-models-select-all'),
            value: allSelected,
            onChanged: _busy ? null : _toggleAll,
            title: const Text('Select all'),
            controlAffinity: ListTileControlAffinity.leading,
          ),
        Expanded(
          child: filtered.isEmpty
              ? Center(
                  child: Text(
                    'No models match your search.',
                    style: text.bodyMedium
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                )
              : ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (context, i) {
                    final m = filtered[i];
                    return CheckboxListTile(
                      key: ValueKey('select-models-tile-${m.id}'),
                      value: _selected.contains(m.id),
                      onChanged: _busy ? null : (on) => _toggle(m.id, on),
                      title: Text(m.id),
                      subtitle:
                          m.displayName != null ? Text(m.displayName!) : null,
                      controlAffinity: ListTileControlAffinity.leading,
                    );
                  },
                ),
        ),
        _footer(scheme, text),
      ],
    );
  }

  Widget _footer(ColorScheme scheme, TextTheme text) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_error != null) ...[
            Text(_error!,
                style: text.bodyMedium?.copyWith(color: scheme.error)),
            const SizedBox(height: 12),
          ],
          FilledButton(
            key: const ValueKey('select-models-create'),
            onPressed: (_busy || _selected.isEmpty)
                ? null
                : () => _create(_selected.toList()),
            child: _busy
                ? const _BtnSpinner()
                : Text('Create profiles (${_selected.length})'),
          ),
          const SizedBox(height: 8),
          TextButton(
            key: const ValueKey('select-models-manual-link'),
            onPressed: _busy
                ? null
                : () => setState(() {
                      _manualMode = true;
                      _error = null;
                    }),
            child: const Text('Switch to manual model entry'),
          ),
        ],
      ),
    );
  }

  Widget _buildManual(ColorScheme scheme, TextTheme text) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Type the model id manually:',
          key: const ValueKey('select-models-manual-banner'),
          style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('select-models-manual-model'),
          controller: _manualCtrl,
          enabled: !_busy,
          decoration: const InputDecoration(
            labelText: 'Model ID',
            helperText: 'e.g. gpt-4o, claude-opus-4-7. Passed unchanged '
                'to your endpoint.',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 16),
        if (_error != null) ...[
          Text(_error!, style: text.bodyMedium?.copyWith(color: scheme.error)),
          const SizedBox(height: 12),
        ],
        FilledButton(
          key: const ValueKey('select-models-manual-create'),
          onPressed: _busy ? null : () => _create([_manualCtrl.text]),
          child: _busy ? const _BtnSpinner() : const Text('Create profile'),
        ),
      ],
    );
  }
}

class _BtnSpinner extends StatelessWidget {
  const _BtnSpinner();
  @override
  Widget build(BuildContext context) => const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
}
