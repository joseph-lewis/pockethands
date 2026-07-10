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
//
// FREE-TIER WIZARD (Free Cloud Models PRD T-F3): when the provider carries
// `freeTier = true` (Groq, OpenRouter, Gemini, Cerebras, NVIDIA NIM,
// OpenCode Zen) the screen renders a compact "get a free key in ~60s"
// wizard instead of the raw form: an explainer + the provider's caveat, a
// one-tap "get a free key" affordance that surfaces `keyHelpUrl` (copied to
// the clipboard — `url_launcher` is not a dependency here; see the About
// rows in settings_hub_screen.dart for the same convention), a paste field,
// and a single "Validate & save" action that probes the key through the
// existing discovery path and saves a profile with the template's curated
// `defaultModelId` pre-filled. A secondary "pick a specific model instead"
// link drops into the standard discovery flow so the wizard is never a dead
// end. NO server change: the saved payload is the usual
// `{model, base_url, api_key}` triple.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    this.onOpenKeyPage,
    this.onWizardSaved,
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

  /// Test seam for the free-tier wizard's "get a free key" affordance
  /// (T-F3). In production this copies [LlmProviderTemplate.keyHelpUrl] to
  /// the clipboard and confirms with a snackbar (no `url_launcher`
  /// dependency — same convention as the About rows in settings_hub). Tests
  /// inject this to observe the action without touching platform clipboard.
  final void Function(String keyHelpUrl)? onOpenKeyPage;

  /// Test seam for the wizard's successful save (T-F3). When non-null it is
  /// invoked with the derived profile name instead of popping the route +
  /// showing a snackbar (mirrors [onModelsDiscovered]).
  final void Function(String profileName)? onWizardSaved;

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
  bool _insecureHttpAck = false; // T-F5: gates plain http:// (LAN only)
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

  /// True when the user-entered Base URL uses plain `http://` (not `https`).
  /// Plain HTTP is unencrypted, so we only allow it for local-network
  /// endpoints (Ollama / LM Studio / vLLM / a LAN LiteLLM proxy) behind an
  /// explicit insecure acknowledgement (T-F5). Returns false when the field
  /// is empty or the base URL isn't editable (Anthropic/Google fixed hosts).
  bool get _isPlainHttp {
    if (!_needsBaseUrl) return false;
    final u = Uri.tryParse(_baseUrlCtrl.text.trim());
    return u != null && u.scheme == 'http';
  }

  /// The API key is OPTIONAL: many endpoints (local Ollama, LM Studio, a
  /// reverse-proxy that injects auth, or any keyless gateway) accept no key
  /// at all. We therefore do NOT gate "Connect" on a non-empty key — if a
  /// key IS required, discovery returns 401/403 and the snackbar tells the
  /// user; if discovery isn't supported, the manual-model fallback kicks in.
  /// The only hard requirement is a syntactically valid Base URL for the
  /// providers that need one (Anthropic/Google use a fixed host) — and, for a
  /// plain `http://` LAN endpoint, the insecure-acknowledgement check (T-F5).
  bool get _canConnect {
    if (!_needsBaseUrl) return true;
    final u = Uri.tryParse(_baseUrlCtrl.text.trim());
    final validScheme = u != null &&
        u.hasScheme &&
        (u.scheme == 'http' || u.scheme == 'https') &&
        u.host.isNotEmpty;
    if (!validScheme) return false;
    // Plain http:// is allowed only once the user ticks the LAN-only ack.
    if (u.scheme == 'http' && !_insecureHttpAck) return false;
    return true;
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
      case ModelDiscoveryRateLimited(:final message):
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

  // ─── Free-tier "get a free key in ~60s" wizard (T-F3) ──────────────────

  /// True when this provider should render the compact free-key wizard
  /// (T-F3) rather than the raw credentials form. Hidden once the user has
  /// dropped into the manual-model fallback (`_manualMode`) via the
  /// "pick a specific model instead" path.
  bool get _showWizard => _template.freeTier && !_manualMode;

  /// Surface the provider's key-management page. `url_launcher` is not a
  /// dependency of this app (see file header / settings_hub_screen.dart), so
  /// production copies the URL to the clipboard and shows it inline; tests
  /// inject [ProviderCredentialsScreen.onOpenKeyPage] to observe the action.
  Future<void> _openKeyPage() async {
    final url = _template.keyHelpUrl;
    if (url.isEmpty) return;
    final cb = widget.onOpenKeyPage;
    if (cb != null) {
      cb(url);
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    messenger?.showSnackBar(
      SnackBar(content: Text('Link copied — open $url in your browser')),
    );
  }

  /// Wizard primary action: probe the pasted key through the existing
  /// discovery path, then save a profile with the template's curated
  /// [LlmProviderTemplate.defaultModelId] pre-filled. A blank key is
  /// rejected up front (free providers always require one); a rejected key
  /// or a transport failure surfaces a friendly inline error.
  Future<void> _validateAndSave() async {
    final key = _apiKeyCtrl.text.trim();
    if (key.isEmpty) {
      setState(() => _error =
          'Paste your free ${_template.displayName} key first — '
          'tap "Get a free key" above to create one.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await ref.read(modelDiscoveryServiceProvider).discover(
          provider: widget.provider,
          baseUrl: _template.defaultBaseUrl,
          apiKey: key,
        );
    if (!mounted) return;
    switch (result) {
      // Ok = key reached the provider and listed models. Unsupported = the
      // endpoint was reachable but exposed no usable model list; we still
      // save using the curated default rather than dead-ending the user.
      case ModelDiscoveryOk():
      case ModelDiscoveryUnsupported():
        await _saveWizardProfile(key);
      case ModelDiscoveryUnauthorized(:final message):
        setState(() {
          _busy = false;
          _error = message ??
              'That key was rejected. Double-check you copied the whole key.';
        });
      case ModelDiscoveryRateLimited(:final message):
        setState(() {
          _busy = false;
          _error = message ?? "You're being rate-limited. Try again shortly.";
        });
      case ModelDiscoveryError(:final message):
        setState(() {
          _busy = false;
          _error = message;
        });
    }
  }

  /// Save the wizard profile: template base URL + curated default model +
  /// the typed key (the existing `{model, base_url, api_key}` triple — no
  /// server change). Assumes [_busy] is already true.
  Future<void> _saveWizardProfile(String key) async {
    final model = _template.defaultModelId;
    final service = ref.read(profilesServiceProvider);
    final serverBaseUrl = ref.read(serverConfigProvider).baseUrl;
    final name = _deriveName(model.isEmpty ? _template.displayName : model);
    final r = await service.saveProfile(
      baseUrl: serverBaseUrl,
      name: name,
      model: model.isEmpty ? null : model,
      profileBaseUrl: _template.defaultBaseUrl,
      apiKey: key,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    switch (r) {
      case SaveProfileOk():
        final cb = widget.onWizardSaved;
        if (cb != null) {
          cb(name);
        } else {
          final messenger = ScaffoldMessenger.maybeOf(context);
          if (context.canPop()) context.pop();
          messenger?.showSnackBar(
            SnackBar(content: Text('Saved $name — using $model')),
          );
        }
      case SaveProfileUnauthorized():
        setState(() => _error = 'Your session expired. Please sign in again.');
      case SaveProfileError(:final message):
        setState(() => _error = message);
    }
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
          children: _showWizard
              ? _buildWizard(scheme, text)
              : _buildStandardForm(scheme, text),
        ),
      ),
    );
  }

  /// The compact free-tier wizard (T-F3): explainer → caveat → get-a-key →
  /// paste → validate & save, with a secondary "pick a specific model"
  /// escape hatch into the standard discovery flow.
  List<Widget> _buildWizard(ColorScheme scheme, TextTheme text) {
    return [
      Text(
        'Get a free ${_template.displayName} key in about 60 seconds',
        key: const ValueKey('free-key-wizard-explainer'),
        style: text.titleMedium,
      ),
      const SizedBox(height: 8),
      Text(
        '1. Tap below to open ${_template.displayName} and create a free key.\n'
        '2. Copy it, come back, and paste it here.\n'
        '3. Tap "Validate & save" — we pre-fill a sensible default model.',
        style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
      ),
      if (_template.caveat.isNotEmpty) ...[
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _template.caveat,
                key: const ValueKey('free-key-wizard-caveat'),
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ],
      const SizedBox(height: 16),
      OutlinedButton.icon(
        key: const ValueKey('free-key-wizard-open-key-page'),
        onPressed: _busy ? null : _openKeyPage,
        icon: const Icon(Icons.open_in_new),
        label: Text('Get a free ${_template.displayName} key'),
      ),
      if (_template.keyHelpUrl.isNotEmpty) ...[
        const SizedBox(height: 6),
        SelectableText(
          _template.keyHelpUrl,
          style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
      const SizedBox(height: 20),
      TextField(
        key: const ValueKey('provider-credentials-api-key'),
        controller: _apiKeyCtrl,
        enabled: !_busy,
        obscureText: _obscureKey,
        decoration: InputDecoration(
          labelText: '${_template.displayName} API Key',
          helperText: 'Stored server-side, never echoed back.',
          border: const OutlineInputBorder(),
          suffixIcon: IconButton(
            key: const ValueKey('provider-credentials-key-visibility'),
            icon: Icon(_obscureKey ? Icons.visibility : Icons.visibility_off),
            onPressed: () => setState(() => _obscureKey = !_obscureKey),
          ),
        ),
      ),
      if (_error != null) ...[
        const SizedBox(height: 12),
        Text(
          _error!,
          key: const ValueKey('free-key-wizard-error'),
          style: text.bodyMedium?.copyWith(color: scheme.error),
        ),
      ],
      const SizedBox(height: 16),
      FilledButton(
        key: const ValueKey('free-key-wizard-validate'),
        onPressed: _busy ? null : _validateAndSave,
        child: _busy ? const _BtnSpinner() : const Text('Validate & save'),
      ),
      const SizedBox(height: 8),
      TextButton(
        key: const ValueKey('free-key-wizard-advanced'),
        // Drop into the standard discovery flow so the wizard is never a
        // dead end: reuses the template base URL (prefilled in initState).
        onPressed: _busy ? null : _connect,
        child: const Text('Pick a specific model instead'),
      ),
    ];
  }

  /// The original raw credentials form (non-free providers + the manual
  /// fallback). Unchanged behaviour from before T-F3.
  List<Widget> _buildStandardForm(ColorScheme scheme, TextTheme text) {
    return [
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
                decoration: InputDecoration(
                  labelText: 'Base URL',
                  helperMaxLines: 3,
                  helperText: widget.provider == LlmProvider.otherCompatible
                      ? 'OpenAI-compatible endpoint. Point at Ollama / '
                          'LM Studio / vLLM / a LAN LiteLLM proxy. https:// '
                          'expected; http:// allowed for local network only.'
                      : 'OpenAI-compatible endpoint, e.g. '
                          'https://api.openai.com/v1',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              // T-F5: plain http:// is unencrypted — only surface it once an
              // http URL is typed, and gate Connect on this LAN-only ack.
              if (_isPlainHttp && !_manualMode) ...[
                CheckboxListTile(
                  key: const ValueKey('provider-credentials-insecure-http-ack'),
                  value: _insecureHttpAck,
                  onChanged: _busy
                      ? null
                      : (v) => setState(() => _insecureHttpAck = v ?? false),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    'Allow insecure http:// — local network only',
                  ),
                  subtitle: Text(
                    'Plain HTTP is unencrypted. Only use it for a LAN '
                    'endpoint you control (Ollama / LM Studio / vLLM / a '
                    'local LiteLLM proxy).',
                    style:
                        text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
                const SizedBox(height: 16),
              ],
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
    ];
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
