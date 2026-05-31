// Provider credentials (BYOK) screen for the "Add LLM provider" flow
// (PRD POCKETHANDS LLM Profiles overhaul, T-LP-7 / AC-2 / AC-4 / AC-5).
//
// Collects Base URL + API Key, runs discovery on "Connect", then branches:
//   - Ok      → hands models to the multi-select screen (T-LP-8); the
//               [onModelsDiscovered] seam lets us test before that route
//               exists (mirrors the picker's seam to us).
//   - 401/403 → snackbar, keep the form (the only non-fallback branch).
//   - else    → auto-fall-back to a manual model-id field so the user is
//               NEVER blocked (AC-5); "Create profile" saves one + pops.
// Anthropic/Google hide the Base URL field — their hosts are fixed.
//
// The Anthropic tile additionally offers a "Sign in with Anthropic Console"
// sub-option above the paste form (T-LP-10 / AC-3), gated behind
// `kAnthropicConsoleOauthEnabled`. Flag-off (the shipping default) leaves
// only the "Paste API key" form. On a successful OAuth mint the key flows
// straight into discovery; any failure falls back to paste with a snackbar.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/server/server_config.dart';
import '../../conversations/profiles_service.dart';
import 'anthropic_oauth_flag.dart';
import 'anthropic_oauth_service.dart';
import 'llm_provider.dart';
import 'model_discovery_service.dart';

class ProviderCredentialsScreen extends ConsumerStatefulWidget {
  const ProviderCredentialsScreen({
    super.key,
    required this.provider,
    this.onModelsDiscovered,
  });

  /// GoRoute path — registered in app.dart under
  /// `ProviderPickerScreen.credentialsRouteName`. `:providerId` is the
  /// chosen [LlmProvider.routeId].
  static const String routePath = '/settings/profiles/new/byok/:providerId';

  /// Multi-select route (T-LP-8). Single source of truth shared with that
  /// screen, mirroring how the picker shares its credentials route with us.
  static const String selectModelsRouteName = 'add-llm-provider-select-models';

  final LlmProvider provider;

  /// Test seam: on a successful discovery, invoke this with the models +
  /// credentials instead of pushing [selectModelsRouteName] (which T-LP-8
  /// registers). Null in production.
  final void Function(
    List<DiscoveredModel> models,
    String baseUrl,
    String apiKey,
  )? onModelsDiscovered;

  @override
  ConsumerState<ProviderCredentialsScreen> createState() =>
      _ProviderCredentialsScreenState();
}

class _ProviderCredentialsScreenState
    extends ConsumerState<ProviderCredentialsScreen> {
  final _baseUrlCtrl = TextEditingController();
  final _apiKeyCtrl = TextEditingController();
  final _manualModelCtrl = TextEditingController();

  bool _obscureKey = true;
  bool _busy = false;
  bool _manualMode = false; // AC-5 fallback
  String? _fallbackMessage;
  String? _error;

  LlmProviderTemplate get _template =>
      kBuiltInProviders.firstWhere((t) => t.provider == widget.provider);

  /// Anthropic + Google hit fixed hosts; the form omits the Base URL field
  /// for them (AC-2) and the discovery service hardcodes the host anyway.
  bool get _needsBaseUrl =>
      widget.provider != LlmProvider.anthropic &&
      widget.provider != LlmProvider.google;

  String get _effectiveBaseUrl =>
      _needsBaseUrl ? _baseUrlCtrl.text.trim() : _template.defaultBaseUrl;

  /// AC-3 / AC-9: the Anthropic tile shows a "Sign in with Anthropic Console"
  /// sub-option above the paste form — but ONLY once the human owner has
  /// registered an OAuth client and flipped [kAnthropicConsoleOauthEnabled].
  /// Flag-off (default) leaves just the "Paste API key" path. Hidden in the
  /// manual-fallback view since there's nothing to OAuth into at that point.
  bool get _showOAuthOption =>
      widget.provider == LlmProvider.anthropic &&
      kAnthropicConsoleOauthEnabled &&
      !_manualMode;

  /// The API key is OPTIONAL: many endpoints (local Ollama, LM Studio, a
  /// reverse-proxy that injects auth, or any keyless gateway) accept no key
  /// at all. We therefore do NOT gate "Connect" on a non-empty key — if a
  /// key IS required, discovery returns 401/403 and the snackbar tells the
  /// user; if discovery isn't supported, the manual-model fallback kicks in.
  /// The only hard requirement is a syntactically valid Base URL for the
  /// providers that need one (Anthropic/Google use a fixed host).
  bool get _canConnect {
    if (!_needsBaseUrl) return true;
    final u = Uri.tryParse(_baseUrlCtrl.text.trim());
    return u != null &&
        u.hasScheme &&
        (u.scheme == 'http' || u.scheme == 'https') &&
        u.host.isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    _baseUrlCtrl.text = _template.defaultBaseUrl;
    _baseUrlCtrl.addListener(_onChanged);
    _apiKeyCtrl.addListener(_onChanged);
  }

  @override
  void dispose() {
    _baseUrlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _manualModelCtrl.dispose();
    super.dispose();
  }

  void _onChanged() => setState(() {});

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await ref.read(modelDiscoveryServiceProvider).discover(
          provider: widget.provider,
          baseUrl: _effectiveBaseUrl,
          apiKey: _apiKeyCtrl.text.trim(),
        );
    if (!mounted) return;
    setState(() => _busy = false);
    switch (result) {
      case ModelDiscoveryOk(:final models):
        final cb = widget.onModelsDiscovered;
        if (cb != null) {
          cb(models, _effectiveBaseUrl, _apiKeyCtrl.text.trim());
        } else {
          context.pushNamed(
            ProviderCredentialsScreen.selectModelsRouteName,
            extra: (
              widget.provider,
              _effectiveBaseUrl,
              _apiKeyCtrl.text.trim(),
              models,
            ),
          );
        }
      case ModelDiscoveryUnauthorized(:final message):
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(message ??
                'API key rejected. Check that you pasted it correctly.'),
          ),
        );
      case ModelDiscoveryUnsupported(:final message):
        _enterManual(message);
      case ModelDiscoveryError(:final message):
        _enterManual(message);
    }
  }

  /// Console OAuth sub-option (AC-3 / AC-8). Drives the PKCE flow; on success
  /// the freshly minted key flows straight into discovery (OAuth → mint →
  /// discovery, identical to a pasted key from there on). Any non-success
  /// outcome falls back to the paste form with a credential-free snackbar —
  /// the user is never stranded (PRD §4.2).
  Future<void> _signInWithConsole() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final outcome = await ref.read(anthropicOAuthServiceProvider).signIn();
    if (!mounted) return;
    if (outcome.kind == AnthropicOAuthOutcomeKind.success &&
        (outcome.apiKey?.isNotEmpty ?? false)) {
      _apiKeyCtrl.text = outcome.apiKey!;
      await _connect(); // _connect manages _busy from here.
      return;
    }
    setState(() => _busy = false);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(outcome.message ??
            'Anthropic sign-in did not complete. Paste an API key instead.'),
      ),
    );
  }

  void _enterManual(String? message) {
    setState(() {
      _manualMode = true;
      _fallbackMessage = message;
    });
  }

  Future<void> _createManual() async {
    final model = _manualModelCtrl.text.trim();
    if (model.isEmpty) {
      setState(() => _error = 'Enter a model id.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final service = ref.read(profilesServiceProvider);
    final serverBaseUrl = ref.read(serverConfigProvider).baseUrl;
    final key = _apiKeyCtrl.text.trim();
    final name = _deriveName(model);
    final r = await service.saveProfile(
      baseUrl: serverBaseUrl,
      name: name,
      model: model,
      profileBaseUrl: _effectiveBaseUrl,
      apiKey: key.isEmpty ? null : key,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    switch (r) {
      case SaveProfileOk():
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (context.canPop()) context.pop();
        messenger?.showSnackBar(SnackBar(content: Text('Created $name')));
      case SaveProfileUnauthorized():
        setState(() => _error = 'Your session expired. Please sign in again.');
      case SaveProfileError(:final message):
        setState(() => _error = message);
    }
  }

  /// Auto-derive the profile name from the model id (AC-6): last path
  /// segment, slashes stripped. The server upserts on the same path, so a
  /// collision overwrites — matching the existing edit-screen behaviour
  /// (per-model collision suffixes are the multi-select screen's job, T-LP-8).
  static String _deriveName(String model) {
    final last = model.trim().split('/').last.trim();
    final cleaned = last.replaceAll(RegExp(r'[\\/]'), '-');
    return cleaned.isEmpty ? 'profile' : cleaned;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: Text('Add ${_template.displayName} key')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_showOAuthOption) ...[
              FilledButton.icon(
                key: const ValueKey('provider-credentials-anthropic-oauth'),
                onPressed: _busy ? null : _signInWithConsole,
                icon: const Icon(Icons.login),
                label: const Text('Sign in with Anthropic Console'),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  const Expanded(child: Divider()),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Text(
                      'or paste a key',
                      style: text.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  const Expanded(child: Divider()),
                ],
              ),
              const SizedBox(height: 16),
            ],
            if (_needsBaseUrl) ...[
              TextField(
                key: const ValueKey('provider-credentials-base-url'),
                controller: _baseUrlCtrl,
                enabled: !_manualMode && !_busy,
                decoration: const InputDecoration(
                  labelText: 'Base URL',
                  helperText: 'OpenAI-compatible endpoint, e.g. '
                      'https://api.openai.com/v1',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
            ],
            TextField(
              key: const ValueKey('provider-credentials-api-key'),
              controller: _apiKeyCtrl,
              enabled: !_manualMode && !_busy,
              obscureText: _obscureKey,
              decoration: InputDecoration(
                labelText: 'API Key (optional)',
                helperText: _template.keyHelpUrl.isEmpty
                    ? 'Optional — leave blank for keyless endpoints. '
                        'Stored server-side, never echoed back.'
                    : 'Optional for keyless endpoints. '
                        'Find your key at ${_template.keyHelpUrl}',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  key: const ValueKey('provider-credentials-key-visibility'),
                  icon: Icon(
                    _obscureKey ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () => setState(() => _obscureKey = !_obscureKey),
                ),
              ),
            ),
            const SizedBox(height: 24),
            if (_manualMode) ...[
              Text(
                "We couldn't auto-detect models from this endpoint. "
                'Type the model id manually:',
                key: const ValueKey('provider-credentials-fallback-banner'),
                style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
              if (_fallbackMessage != null) ...[
                const SizedBox(height: 4),
                Text(
                  _fallbackMessage!,
                  style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('provider-credentials-manual-model'),
                controller: _manualModelCtrl,
                enabled: !_busy,
                decoration: const InputDecoration(
                  labelText: 'Model ID',
                  helperText: 'e.g. gpt-4o, claude-opus-4-7. Passed unchanged '
                      'to your endpoint.',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (_error != null) ...[
              Text(_error!, style: text.bodyMedium?.copyWith(color: scheme.error)),
              const SizedBox(height: 12),
            ],
            FilledButton(
              key: ValueKey(_manualMode
                  ? 'provider-credentials-create'
                  : 'provider-credentials-connect'),
              onPressed: (_busy || (!_manualMode && !_canConnect))
                  ? null
                  : (_manualMode ? _createManual : _connect),
              child: _busy
                  ? const _BtnSpinner()
                  : Text(_manualMode ? 'Create profile' : 'Connect'),
            ),
          ],
        ),
      ),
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
