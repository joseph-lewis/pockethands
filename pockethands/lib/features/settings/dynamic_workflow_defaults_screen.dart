// Settings → Dynamic Workflows "Dynamic Workflow defaults" screen —
// T-DW6, Dynamic Workflows PRD §3.4 / §4 (T-DW6).
//
// Reached from the Dynamic Workflows row on the Global MCPs screen via its
// "Dynamic Workflow defaults" action (sibling of the T-DW2 "Set bridge
// credentials" action). Lets the opted-in user tune:
//   - decomposer / worker / synth model overrides (empty = bridge default),
//   - default `concurrency`,
//   - default `maxAgents` a launch suggests, and the per-user **max**
//     `maxAgents` ceiling — the cost guardrail that NO request may exceed
//     (PRD §3.4 "clamped server-side regardless of … the LLM").
//
// The ceiling clamp itself is enforced on the bridge (server-side, out of
// this repo per PRD §6); this screen owns the per-user value and keeps the
// numbers internally consistent via [DynamicWorkflowDefaults.sanitized]
// (default ≤ ceiling, every count in `[1, 110]`). Lane B (the confirm
// sheet) reads the saved ceiling so its suggestion never exceeds the cap.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import '../conversations/manual_dynamic_workflow_action.dart'
    show kDynamicWorkflowMinAgents, kDynamicWorkflowMaxAgentsCeiling;
import 'dynamic_workflow_defaults_service.dart';

// ─── State controller ────────────────────────────────────────────────

@immutable
class DynamicWorkflowDefaultsState {
  const DynamicWorkflowDefaultsState({
    this.isLoading = false,
    this.defaults = const DynamicWorkflowDefaults(),
    this.busy = false,
    this.unauthorized = false,
    this.loadError,
  });

  final bool isLoading;
  final DynamicWorkflowDefaults defaults;
  final bool busy;
  final bool unauthorized;
  final String? loadError;

  DynamicWorkflowDefaultsState copyWith({
    bool? isLoading,
    DynamicWorkflowDefaults? defaults,
    bool? busy,
    bool? unauthorized,
    String? loadError,
    bool clearLoadError = false,
  }) {
    return DynamicWorkflowDefaultsState(
      isLoading: isLoading ?? this.isLoading,
      defaults: defaults ?? this.defaults,
      busy: busy ?? this.busy,
      unauthorized: unauthorized ?? this.unauthorized,
      loadError: clearLoadError ? null : (loadError ?? this.loadError),
    );
  }
}

class DynamicWorkflowDefaultsController
    extends StateNotifier<DynamicWorkflowDefaultsState> {
  DynamicWorkflowDefaultsController({required Ref ref})
      : _ref = ref,
        super(const DynamicWorkflowDefaultsState());

  final Ref _ref;

  Future<void> refresh() async {
    state = state.copyWith(
      isLoading: true,
      unauthorized: false,
      clearLoadError: true,
    );
    final service = _ref.read(dynamicWorkflowDefaultsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.getDefaults(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case GetDynamicWorkflowDefaultsOk(:final defaults):
        state = state.copyWith(
          isLoading: false,
          unauthorized: false,
          defaults: defaults,
        );
      case GetDynamicWorkflowDefaultsUnauthorized():
        state = state.copyWith(isLoading: false, unauthorized: true);
      case GetDynamicWorkflowDefaultsError(:final message):
        state = state.copyWith(isLoading: false, loadError: message);
    }
  }

  /// Persist [defaults]. On success the in-memory state holds the sanitized
  /// value so the chat-side ceiling read picks it up immediately.
  Future<SaveDynamicWorkflowDefaultsResult> save(
      DynamicWorkflowDefaults defaults) async {
    if (state.busy) {
      return const SaveDynamicWorkflowDefaultsError(
          'A change is already in progress.');
    }
    final safe = DynamicWorkflowDefaults.sanitized(
      decomposerModel: defaults.decomposerModel,
      workerModel: defaults.workerModel,
      synthModel: defaults.synthModel,
      concurrency: defaults.concurrency,
      defaultMaxAgents: defaults.defaultMaxAgents,
      maxMaxAgents: defaults.maxMaxAgents,
    );
    state = state.copyWith(busy: true);
    final service = _ref.read(dynamicWorkflowDefaultsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.saveDefaults(baseUrl: baseUrl, defaults: safe);
    if (!mounted) return r;
    switch (r) {
      case SaveDynamicWorkflowDefaultsOk():
        state = state.copyWith(busy: false, defaults: safe);
      case SaveDynamicWorkflowDefaultsUnauthorized():
        state = state.copyWith(busy: false, unauthorized: true);
      case SaveDynamicWorkflowDefaultsError():
        state = state.copyWith(busy: false);
    }
    return r;
  }
}

final dynamicWorkflowDefaultsControllerProvider =
    StateNotifierProvider.autoDispose<DynamicWorkflowDefaultsController,
        DynamicWorkflowDefaultsState>((ref) {
  final c = DynamicWorkflowDefaultsController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── Screen ──────────────────────────────────────────────────────────

class DynamicWorkflowDefaultsScreen extends ConsumerStatefulWidget {
  const DynamicWorkflowDefaultsScreen({super.key});

  /// Route path — the Dynamic Workflows row on the Global MCPs screen links
  /// its "Dynamic Workflow defaults" action here.
  static const String routePath = '/settings/mcp/claude-workflows/defaults';
  static const String routeName = 'claude-workflows-defaults';

  @override
  ConsumerState<DynamicWorkflowDefaultsScreen> createState() =>
      _DynamicWorkflowDefaultsScreenState();
}

class _DynamicWorkflowDefaultsScreenState
    extends ConsumerState<DynamicWorkflowDefaultsScreen> {
  final _formKey = GlobalKey<FormState>();
  final _decomposerCtrl = TextEditingController();
  final _workerCtrl = TextEditingController();
  final _synthCtrl = TextEditingController();
  final _concurrencyCtrl = TextEditingController();
  final _defaultMaxCtrl = TextEditingController();
  final _maxMaxCtrl = TextEditingController();

  bool _seeded = false;
  String? _submitError;

  @override
  void dispose() {
    _decomposerCtrl.dispose();
    _workerCtrl.dispose();
    _synthCtrl.dispose();
    _concurrencyCtrl.dispose();
    _defaultMaxCtrl.dispose();
    _maxMaxCtrl.dispose();
    super.dispose();
  }

  void _seedFrom(DynamicWorkflowDefaults d) {
    _decomposerCtrl.text = d.decomposerModel;
    _workerCtrl.text = d.workerModel;
    _synthCtrl.text = d.synthModel;
    _concurrencyCtrl.text = d.concurrency.toString();
    _defaultMaxCtrl.text = d.defaultMaxAgents.toString();
    _maxMaxCtrl.text = d.maxMaxAgents.toString();
  }

  String? _validateCount(String? value, {required int min, required int max}) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return 'Required';
    final n = int.tryParse(v);
    if (n == null) return 'Enter a whole number';
    if (n < min || n > max) return 'Must be between $min and $max';
    return null;
  }

  Future<void> _save() async {
    setState(() => _submitError = null);
    final form = _formKey.currentState;
    if (form == null || !form.validate()) return;

    // Build from the form, then sanitize so a default above the ceiling (or
    // a concurrency above it) is folded back into range before saving.
    final candidate = DynamicWorkflowDefaults.sanitized(
      decomposerModel: _decomposerCtrl.text,
      workerModel: _workerCtrl.text,
      synthModel: _synthCtrl.text,
      concurrency: int.tryParse(_concurrencyCtrl.text.trim()) ??
          kDynamicWorkflowDefaultConcurrency,
      defaultMaxAgents: int.tryParse(_defaultMaxCtrl.text.trim()) ??
          kDynamicWorkflowMaxAgentsCeiling,
      maxMaxAgents: int.tryParse(_maxMaxCtrl.text.trim()) ??
          kDynamicWorkflowMaxAgentsCeiling,
    );

    final r = await ref
        .read(dynamicWorkflowDefaultsControllerProvider.notifier)
        .save(candidate);
    if (!mounted) return;
    switch (r) {
      case SaveDynamicWorkflowDefaultsOk():
        // Re-seed from the (possibly clamped) saved value so the user sees
        // exactly what was stored.
        _seedFrom(
            ref.read(dynamicWorkflowDefaultsControllerProvider).defaults);
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('Dynamic Workflow defaults saved')),
        );
      case SaveDynamicWorkflowDefaultsUnauthorized():
        setState(() =>
            _submitError = 'Your session expired. Please sign in again.');
      case SaveDynamicWorkflowDefaultsError(:final message):
        setState(() => _submitError = message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dynamicWorkflowDefaultsControllerProvider);
    final theme = Theme.of(context);

    if (!_seeded && !state.isLoading && !state.unauthorized) {
      _seedFrom(state.defaults);
      _seeded = true;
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
      body = AbsorbPointer(
        absorbing: state.busy,
        child: Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              Text(
                'Tune how Dynamic Workflows fan out on your bridge. Leave a '
                'model field empty to inherit the bridge default '
                '(decomposer & synth: Sonnet, workers: Haiku). The max '
                'workers ceiling is a hard cost guardrail — no request, '
                'whether you ask for it or the agent does, can exceed it.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),
              Text('Model overrides', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              _ModelField(
                fieldKey: const ValueKey('dwf-field-decomposer'),
                controller: _decomposerCtrl,
                label: 'Decomposer model',
                hint: 'e.g. claude-sonnet-4-6 (empty = bridge default)',
              ),
              const SizedBox(height: 12),
              _ModelField(
                fieldKey: const ValueKey('dwf-field-worker'),
                controller: _workerCtrl,
                label: 'Worker model',
                hint: 'e.g. claude-haiku-4-5 (empty = bridge default)',
              ),
              const SizedBox(height: 12),
              _ModelField(
                fieldKey: const ValueKey('dwf-field-synth'),
                controller: _synthCtrl,
                label: 'Synthesizer model',
                hint: 'e.g. claude-sonnet-4-6 (empty = bridge default)',
              ),
              const SizedBox(height: 24),
              Text('Fan-out & cost guardrail',
                  style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              _CountField(
                fieldKey: const ValueKey('dwf-field-concurrency'),
                controller: _concurrencyCtrl,
                label: 'Default concurrency',
                helper: 'Workers running at once (1–'
                    '$kDynamicWorkflowMaxAgentsCeiling)',
                validator: (v) => _validateCount(v,
                    min: kDynamicWorkflowMinAgents,
                    max: kDynamicWorkflowMaxAgentsCeiling),
              ),
              const SizedBox(height: 12),
              _CountField(
                fieldKey: const ValueKey('dwf-field-default-max'),
                controller: _defaultMaxCtrl,
                label: 'Default max workers',
                helper: 'Suggested cap for a new run (1–'
                    '$kDynamicWorkflowMaxAgentsCeiling)',
                validator: (v) => _validateCount(v,
                    min: kDynamicWorkflowMinAgents,
                    max: kDynamicWorkflowMaxAgentsCeiling),
              ),
              const SizedBox(height: 12),
              _CountField(
                fieldKey: const ValueKey('dwf-field-max-max'),
                controller: _maxMaxCtrl,
                label: 'Max workers ceiling',
                helper: 'Hard cap no run may exceed (1–'
                    '$kDynamicWorkflowMaxAgentsCeiling)',
                validator: (v) => _validateCount(v,
                    min: kDynamicWorkflowMinAgents,
                    max: kDynamicWorkflowMaxAgentsCeiling),
              ),
              if (_submitError != null) ...[
                const SizedBox(height: 16),
                _SubmitError(message: _submitError!),
              ],
              const SizedBox(height: 24),
              FilledButton.icon(
                key: const ValueKey('dwf-save-button'),
                onPressed: state.busy ? null : _save,
                icon: state.busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined),
                label: Text(state.busy ? 'Saving…' : 'Save defaults'),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Dynamic Workflow defaults'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: state.isLoading
                ? null
                : () {
                    _seeded = false;
                    ref
                        .read(dynamicWorkflowDefaultsControllerProvider
                            .notifier)
                        .refresh();
                  },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: body,
    );
  }
}

// ─── Field widgets ───────────────────────────────────────────────────

class _ModelField extends StatelessWidget {
  const _ModelField({
    required this.fieldKey,
    required this.controller,
    required this.label,
    required this.hint,
  });

  final Key fieldKey;
  final TextEditingController controller;
  final String label;
  final String hint;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      key: fieldKey,
      controller: controller,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: const OutlineInputBorder(),
      ),
    );
  }
}

class _CountField extends StatelessWidget {
  const _CountField({
    required this.fieldKey,
    required this.controller,
    required this.label,
    required this.helper,
    required this.validator,
  });

  final Key fieldKey;
  final TextEditingController controller;
  final String label;
  final String helper;
  final FormFieldValidator<String> validator;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      key: fieldKey,
      controller: controller,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        border: const OutlineInputBorder(),
      ),
      validator: validator,
    );
  }
}

// ─── Shared error / unauthorized pieces ──────────────────────────────

class _SubmitError extends StatelessWidget {
  const _SubmitError({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('dwf-submit-error'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, color: scheme.onErrorContainer),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: scheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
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
              style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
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
            Text("Couldn't load your defaults", style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              message,
              style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
