// Settings → Dynamic Workflows "Bridge credentials" screen — T-DW2,
// Dynamic Workflows PRD §T-DW2 / §5 / §8.
//
// Reached from the Dynamic Workflows row on the Global MCPs screen
// (T-DW1) via its "Set bridge credentials" action. `@bigsms/claude-
// workflows` is a transport-first stdio MCP that needs the user's own
// bridge endpoint + key to do anything; per PRD §8 the chosen
// provisioning UX is "a settings screen, key written to the per-user
// creds path server-side, never in the repo." This is that screen.
//
// What it does:
//   - Reads the current creds status (configured? + non-secret endpoint)
//     from `GET /api/v1/settings` via [ClaudeWorkflowsCredsService].
//   - Lets the user enter their bridge endpoint + key and Save —
//     [ClaudeWorkflowsCredsService.saveCredentials] POSTs them to the
//     per-user route; the server writes `~/.claude-workflows/credentials`.
//   - Lets the user Clear the stored creds.
//
// Key safety (PRD §5, non-negotiable):
//   - The key field is obscured by default and is NEVER pre-filled from
//     the server — the GET does not return the key. When creds are
//     already configured the status row paints the masked
//     `kClaudeWorkflowsKeyRedacted` (`••••(redacted)`), the same mask the
//     MCP `status` command prints. The raw key only ever exists in the
//     field while the user is typing it to Save.
//   - Per-user isolation is the auth interceptor's job (the service rides
//     [authenticatedDioProvider]); user A can never see or overwrite user
//     B's key.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import 'claude_workflows_creds_service.dart';

// ─── State controller ────────────────────────────────────────────────

@immutable
class ClaudeWorkflowsCredsState {
  const ClaudeWorkflowsCredsState({
    this.isLoading = false,
    this.status = const ClaudeWorkflowsCredsStatus(
      configured: false,
      endpoint: '',
    ),
    this.busy = false,
    this.unauthorized = false,
    this.loadError,
  });

  /// True while the initial `GET /api/v1/settings` is in flight.
  final bool isLoading;

  /// Current creds status (configured? + non-secret endpoint).
  final ClaudeWorkflowsCredsStatus status;

  /// True while a save / clear mutation is in flight (disables the form).
  final bool busy;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Error from the initial status load (null on success). Mutation
  /// errors surface inline / as a snackbar, not here.
  final String? loadError;

  ClaudeWorkflowsCredsState copyWith({
    bool? isLoading,
    ClaudeWorkflowsCredsStatus? status,
    bool? busy,
    bool? unauthorized,
    String? loadError,
    bool clearLoadError = false,
  }) {
    return ClaudeWorkflowsCredsState(
      isLoading: isLoading ?? this.isLoading,
      status: status ?? this.status,
      busy: busy ?? this.busy,
      unauthorized: unauthorized ?? this.unauthorized,
      loadError: clearLoadError ? null : (loadError ?? this.loadError),
    );
  }
}

class ClaudeWorkflowsCredsController
    extends StateNotifier<ClaudeWorkflowsCredsState> {
  ClaudeWorkflowsCredsController({required Ref ref})
      : _ref = ref,
        super(const ClaudeWorkflowsCredsState());

  final Ref _ref;

  Future<void> refresh() async {
    state = state.copyWith(
      isLoading: true,
      unauthorized: false,
      clearLoadError: true,
    );
    final service = _ref.read(claudeWorkflowsCredsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.getStatus(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case GetClaudeWorkflowsCredsOk(:final status):
        state = state.copyWith(
          isLoading: false,
          unauthorized: false,
          status: status,
        );
      case GetClaudeWorkflowsCredsUnauthorized():
        state = state.copyWith(isLoading: false, unauthorized: true);
      case GetClaudeWorkflowsCredsError(:final message):
        state = state.copyWith(isLoading: false, loadError: message);
    }
  }

  /// Save [endpoint] + [key]. On success refreshes the status so the row
  /// flips to configured. The result is returned so the caller can show
  /// an inline error / snackbar.
  Future<ClaudeWorkflowsCredsMutationResult> save({
    required String endpoint,
    required String key,
  }) async {
    if (state.busy) {
      return const ClaudeWorkflowsCredsMutationError(
          'A change is already in progress.');
    }
    state = state.copyWith(busy: true);
    final service = _ref.read(claudeWorkflowsCredsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.saveCredentials(
      baseUrl: baseUrl,
      endpoint: endpoint,
      key: key,
    );
    if (!mounted) return r;
    switch (r) {
      case ClaudeWorkflowsCredsMutationOk():
        state = state.copyWith(
          busy: false,
          status: ClaudeWorkflowsCredsStatus(
            configured: true,
            endpoint: endpoint,
          ),
        );
      case ClaudeWorkflowsCredsMutationUnauthorized():
        state = state.copyWith(busy: false, unauthorized: true);
      case ClaudeWorkflowsCredsMutationError():
        state = state.copyWith(busy: false);
    }
    return r;
  }

  /// Clear the stored creds. On success the row flips back to
  /// not-configured (the MCP returns its clean "run config" error again).
  Future<ClaudeWorkflowsCredsMutationResult> clear() async {
    if (state.busy) {
      return const ClaudeWorkflowsCredsMutationError(
          'A change is already in progress.');
    }
    state = state.copyWith(busy: true);
    final service = _ref.read(claudeWorkflowsCredsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.clearCredentials(baseUrl: baseUrl);
    if (!mounted) return r;
    switch (r) {
      case ClaudeWorkflowsCredsMutationOk():
        state = state.copyWith(
          busy: false,
          status: const ClaudeWorkflowsCredsStatus(
            configured: false,
            endpoint: '',
          ),
        );
      case ClaudeWorkflowsCredsMutationUnauthorized():
        state = state.copyWith(busy: false, unauthorized: true);
      case ClaudeWorkflowsCredsMutationError():
        state = state.copyWith(busy: false);
    }
    return r;
  }
}

final claudeWorkflowsCredsControllerProvider = StateNotifierProvider.autoDispose<
    ClaudeWorkflowsCredsController, ClaudeWorkflowsCredsState>((ref) {
  final c = ClaudeWorkflowsCredsController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── Screen ──────────────────────────────────────────────────────────

class ClaudeWorkflowsCredsScreen extends ConsumerStatefulWidget {
  const ClaudeWorkflowsCredsScreen({super.key});

  /// Route path — the Dynamic Workflows row on the Global MCPs screen
  /// links here from its "Set bridge credentials" action.
  static const String routePath = '/settings/mcp/claude-workflows/credentials';
  static const String routeName = 'claude-workflows-creds';

  @override
  ConsumerState<ClaudeWorkflowsCredsScreen> createState() =>
      _ClaudeWorkflowsCredsScreenState();
}

class _ClaudeWorkflowsCredsScreenState
    extends ConsumerState<ClaudeWorkflowsCredsScreen> {
  final _formKey = GlobalKey<FormState>();
  final _endpointCtrl = TextEditingController();
  final _keyCtrl = TextEditingController();

  bool _obscureKey = true;

  /// Server-side failure surfaced inline under the form.
  String? _submitError;

  /// Tracks whether we've seeded the endpoint field from the loaded
  /// status (so a refresh doesn't clobber the user's in-progress edits).
  bool _seededEndpoint = false;

  @override
  void dispose() {
    _endpointCtrl.dispose();
    _keyCtrl.dispose();
    super.dispose();
  }

  String? _validateEndpoint(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return 'Bridge endpoint is required';
    final uri = Uri.tryParse(v);
    if (uri == null || !uri.isAbsolute || !uri.hasScheme) {
      return 'Enter a full URL (https://…)';
    }
    return null;
  }

  String? _validateKey(String? value) {
    if (value == null || value.isEmpty) return 'Bridge key is required';
    return null;
  }

  Future<void> _save() async {
    setState(() => _submitError = null);
    final form = _formKey.currentState;
    if (form == null || !form.validate()) return;

    final r = await ref
        .read(claudeWorkflowsCredsControllerProvider.notifier)
        .save(
          endpoint: _endpointCtrl.text.trim(),
          key: _keyCtrl.text,
        );
    if (!mounted) return;
    switch (r) {
      case ClaudeWorkflowsCredsMutationOk():
        // Clear the key field — the raw key should not linger in memory
        // any longer than the save itself (PRD §5).
        _keyCtrl.clear();
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('Bridge credentials saved')),
        );
      case ClaudeWorkflowsCredsMutationUnauthorized():
        setState(() =>
            _submitError = 'Your session expired. Please sign in again.');
      case ClaudeWorkflowsCredsMutationError(:final message):
        setState(() => _submitError = message);
    }
  }

  Future<void> _clear() async {
    setState(() => _submitError = null);
    final r = await ref
        .read(claudeWorkflowsCredsControllerProvider.notifier)
        .clear();
    if (!mounted) return;
    switch (r) {
      case ClaudeWorkflowsCredsMutationOk():
        _keyCtrl.clear();
        _endpointCtrl.clear();
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('Bridge credentials cleared')),
        );
      case ClaudeWorkflowsCredsMutationUnauthorized():
        setState(() =>
            _submitError = 'Your session expired. Please sign in again.');
      case ClaudeWorkflowsCredsMutationError(:final message):
        setState(() => _submitError = message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(claudeWorkflowsCredsControllerProvider);
    final theme = Theme.of(context);

    // Seed the endpoint field once from the loaded status — never the
    // key (the GET never returns it; PRD §5).
    if (!_seededEndpoint &&
        !state.isLoading &&
        state.status.endpoint.isNotEmpty &&
        _endpointCtrl.text.isEmpty) {
      _endpointCtrl.text = state.status.endpoint;
      _seededEndpoint = true;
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
                'Dynamic Workflows fans a hard task out across many cheap '
                'workers on your own bridge. Enter your bridge endpoint and '
                'key — they are written to your private per-user credentials '
                'on the server and are never stored in the app or shared with '
                'other users.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              _StatusRow(status: state.status),
              const SizedBox(height: 16),
              TextFormField(
                key: const ValueKey('claude-workflows-field-endpoint'),
                controller: _endpointCtrl,
                textInputAction: TextInputAction.next,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'Bridge endpoint',
                  hintText: 'https://ai2.example.com',
                  border: OutlineInputBorder(),
                ),
                validator: _validateEndpoint,
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('claude-workflows-field-key'),
                controller: _keyCtrl,
                obscureText: _obscureKey,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'Bridge key',
                  helperText: state.status.configured
                      ? 'A key is already set — type a new one to replace it'
                      : 'Stored only on your server, never in the app',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: _obscureKey ? 'Show' : 'Hide',
                    icon: Icon(_obscureKey
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined),
                    onPressed: () =>
                        setState(() => _obscureKey = !_obscureKey),
                  ),
                ),
                validator: _validateKey,
              ),
              if (_submitError != null) ...[
                const SizedBox(height: 16),
                _SubmitError(message: _submitError!),
              ],
              const SizedBox(height: 24),
              FilledButton.icon(
                key: const ValueKey('claude-workflows-save-button'),
                onPressed: state.busy ? null : _save,
                icon: state.busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined),
                label: Text(state.busy ? 'Saving…' : 'Save credentials'),
              ),
              if (state.status.configured) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  key: const ValueKey('claude-workflows-clear-button'),
                  onPressed: state.busy ? null : _clear,
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Clear credentials'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Dynamic Workflows — Bridge credentials'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: state.isLoading
                ? null
                : ref
                    .read(claudeWorkflowsCredsControllerProvider.notifier)
                    .refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: body,
    );
  }
}

// ─── Status row ──────────────────────────────────────────────────────

class _StatusRow extends StatelessWidget {
  const _StatusRow({required this.status});

  final ClaudeWorkflowsCredsStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final configured = status.configured;
    return Container(
      key: const ValueKey('claude-workflows-creds-status'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            configured ? Icons.check_circle_outline : Icons.info_outline,
            color: configured ? Colors.green : scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  configured ? 'Credentials configured' : 'Not configured',
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 2),
                Text(
                  configured
                      // The key is NEVER shown — only the redacted mask
                      // (PRD §5), the same `••••(redacted)` the MCP
                      // `status` command prints.
                      ? 'Key: $kClaudeWorkflowsKeyRedacted'
                      : 'Add your bridge endpoint and key to enable '
                          'Dynamic Workflows.',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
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
      key: const ValueKey('claude-workflows-submit-error'),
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
            Text("Couldn't load your settings", style: text.titleMedium),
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
