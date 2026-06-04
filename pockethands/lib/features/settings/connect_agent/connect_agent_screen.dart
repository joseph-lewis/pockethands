// "Connect a coding agent" screen — GOCODE_NOTIFY PRD §6.1.
//
// The marketing-funnel entry point: the user taps this from Settings, the
// app mints a short-lived 6-digit pairing code (`POST /notify/pair/start`),
// and shows it alongside a copyable one-liner the user pastes on their dev
// machine (`npx @gocode/notify@latest login --code <code>`). While the code
// is live the screen polls `GET /notify/keys` every few seconds (§6.1 — "is
// acceptable for v1") and flips to a "connected ✓" success state the moment
// the CLI exchanges the code for a scoped API key.
//
// State machine ([_Status]):
//   loading  → minting a code
//   showing  → code visible + countdown + polling for the claim
//   expired  → the 10-minute TTL elapsed before a claim; offer a new code
//   claimed  → an agent connected; show its label + offer "connect another"
//   error    → pair/start failed; offer retry
//
// Claim detection is baseline-relative: the first successful poll records the
// set of pre-existing key ids; any id that appears AFTER that is the freshly
// connected agent. This avoids a false "claimed" when the account already has
// connected agents from a previous pairing.
//
// The dedicated "Connected agents" management screen (list + revoke) is a
// separate tracker line — this screen only reads keys to detect the claim.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import '../../home/notify_home_affordance.dart' show connectedAgentCountProvider;
import 'connect_agent_service.dart';

/// How long a pairing code stays claimable when the server omits/garbles
/// `expires_at` (PRD §3.2 — TTL 10 min).
const Duration _kDefaultCodeTtl = Duration(minutes: 10);

/// How often (in 1-second ticks) the screen polls `/notify/keys` for a claim.
const int _kPollEveryTicks = 3;

enum _Status { loading, showing, expired, claimed, error }

class ConnectAgentScreen extends ConsumerStatefulWidget {
  const ConnectAgentScreen({super.key});

  static const String routePath = '/settings/connect-agent';
  static const String routeName = 'connectAgent';

  @override
  ConsumerState<ConnectAgentScreen> createState() => _ConnectAgentScreenState();
}

class _ConnectAgentScreenState extends ConsumerState<ConnectAgentScreen> {
  _Status _status = _Status.loading;
  PairCode? _code;
  String? _errorMessage;

  /// Set on success; the label of the agent that just connected.
  String? _claimedLabel;

  /// Key ids known to exist before the current code could be claimed. `null`
  /// until the first successful poll establishes it (see file header).
  Set<String>? _baselineKeyIds;

  Duration _remaining = _kDefaultCodeTtl;
  Timer? _ticker;
  int _ticks = 0;
  bool _polling = false;
  CancelToken? _cancelToken;

  @override
  void initState() {
    super.initState();
    // Mint a code immediately so the user lands on a code, not a button.
    WidgetsBinding.instance.addPostFrameCallback((_) => _generate());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _cancelToken?.cancel('screen disposed');
    super.dispose();
  }

  Future<void> _generate() async {
    _ticker?.cancel();
    _cancelToken?.cancel('regenerating');
    _cancelToken = CancelToken();
    setState(() {
      _status = _Status.loading;
      _errorMessage = null;
      _claimedLabel = null;
      _baselineKeyIds = null;
      _ticks = 0;
    });

    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await ref
        .read(connectAgentServiceProvider)
        .startPairing(baseUrl: baseUrl, cancelToken: _cancelToken);
    if (!mounted) return;

    switch (result) {
      case PairStartOk(:final code):
        final expiresAt = code.expiresAt;
        setState(() {
          _code = code;
          _status = _Status.showing;
          _remaining = expiresAt == null
              ? _kDefaultCodeTtl
              : expiresAt.difference(DateTime.now());
          if (_remaining.isNegative) _remaining = Duration.zero;
        });
        _startTicker();
      case PairStartUnauthorized():
        // The AuthInterceptor already redirects to sign-in on a 401; show a
        // message in case it doesn't (e.g. 403 from a misconfigured server).
        setState(() {
          _status = _Status.error;
          _errorMessage = 'Your session has expired. Please sign in again.';
        });
      case PairStartError(:final message):
        setState(() {
          _status = _Status.error;
          _errorMessage = message;
        });
    }
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
  }

  void _onTick() {
    if (!mounted) return;
    final expiresAt = _code?.expiresAt;
    final remaining = expiresAt == null
        ? (_remaining - const Duration(seconds: 1))
        : expiresAt.difference(DateTime.now());
    if (remaining.isNegative || remaining == Duration.zero) {
      _ticker?.cancel();
      setState(() {
        _remaining = Duration.zero;
        _status = _Status.expired;
      });
      return;
    }
    setState(() => _remaining = remaining);

    _ticks++;
    if (_ticks % _kPollEveryTicks == 0) {
      unawaited(_pollForClaim());
    }
  }

  Future<void> _pollForClaim() async {
    if (_polling || !mounted) return;
    _polling = true;
    try {
      final baseUrl = ref.read(serverConfigProvider).baseUrl;
      final result = await ref
          .read(connectAgentServiceProvider)
          .listKeys(baseUrl: baseUrl, cancelToken: _cancelToken);
      if (!mounted || _status != _Status.showing) return;
      if (result is ListKeysOk) {
        final ids = result.agents.map((a) => a.id).toSet();
        final baseline = _baselineKeyIds;
        if (baseline == null) {
          // First successful poll → establish the baseline, detect nothing.
          _baselineKeyIds = ids;
          return;
        }
        final newIds = ids.difference(baseline);
        if (newIds.isNotEmpty) {
          final claimed = result.agents.firstWhere(
            (a) => newIds.contains(a.id),
            orElse: () => result.agents.last,
          );
          _ticker?.cancel();
          // A device just connected → the cached connected-agent count is now
          // stale. Invalidate it so the home "Connect my IDE" funnel card
          // disappears (and the app-bar "Notify" chip appears) the moment the
          // user returns, instead of only after a full app restart. UX fix
          // 2026-06-04: previously the FutureProvider held its initial 0 and
          // the card lingered post-pairing until relaunch.
          ref.invalidate(connectedAgentCountProvider);
          setState(() {
            _status = _Status.claimed;
            _claimedLabel = claimed.label;
          });
        }
      }
      // Unauthorized / error during polling is non-fatal: keep the code on
      // screen and retry on the next tick. A 401 is handled by the interceptor.
    } finally {
      _polling = false;
    }
  }

  Future<void> _copyInstallCommand() async {
    final command = _installCommand;
    if (command == null) return;
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: command));
    messenger.showSnackBar(
      const SnackBar(content: Text('Install command copied to clipboard')),
    );
  }

  /// The copyable one-liner shown on screen (PRD §6.1). Built client-side so
  /// it always uses the `npx` install funnel form regardless of the server's
  /// `cli_hint`.
  ///
  /// Package name fix 2026-06-04: the published npm package is
  /// `@trygocode/notify` (the bare `@gocode` scope was unavailable), so the
  /// previous `@gocode/notify` here 404'd on `npx`. Use the real scope.
  String? get _installCommand {
    final code = _code?.code;
    if (code == null || code.isEmpty) return null;
    return 'npx @trygocode/notify@latest login --code $code';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connect a device')),
      body: SafeArea(
        child: switch (_status) {
          _Status.loading => const _LoadingBody(),
          _Status.error => _ErrorBody(
              message: _errorMessage ?? 'Something went wrong.',
              onRetry: _generate,
            ),
          _Status.claimed => _ClaimedBody(
              label: _claimedLabel ?? 'Connected device',
              onConnectAnother: _generate,
              onDone: () => Navigator.of(context).maybePop(),
            ),
          _Status.showing || _Status.expired => _CodeBody(
              code: _code?.code ?? '',
              installCommand: _installCommand ?? '',
              remaining: _remaining,
              expired: _status == _Status.expired,
              onCopy: _copyInstallCommand,
              onRegenerate: _generate,
            ),
        },
      ),
    );
  }
}

class _LoadingBody extends StatelessWidget {
  const _LoadingBody();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(),
          SizedBox(height: 16),
          Text('Generating a pairing code…'),
        ],
      ),
    );
  }
}

class _ErrorBody extends StatelessWidget {
  const _ErrorBody({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 48, color: theme.colorScheme.error),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              key: const ValueKey('connect-agent-generate'),
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ClaimedBody extends StatelessWidget {
  const _ClaimedBody({
    required this.label,
    required this.onConnectAnother,
    required this.onDone,
  });

  final String label;
  final VoidCallback onConnectAnother;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.check_circle,
              size: 64,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text(
              'Connected ✓',
              style: theme.textTheme.headlineSmall,
              key: const ValueKey('connect-agent-claimed'),
            ),
            const SizedBox(height: 8),
            Text(
              label,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge,
            ),
            const SizedBox(height: 8),
            Text(
              "You'll now get a phone notification when a run on this device "
              'finishes, needs you, or errors out.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: onDone,
              child: const Text('Done'),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              key: const ValueKey('connect-agent-generate'),
              onPressed: onConnectAnother,
              icon: const Icon(Icons.add),
              label: const Text('Connect another device'),
            ),
          ],
        ),
      ),
    );
  }
}

class _CodeBody extends StatelessWidget {
  const _CodeBody({
    required this.code,
    required this.installCommand,
    required this.remaining,
    required this.expired,
    required this.onCopy,
    required this.onRegenerate,
  });

  final String code;
  final String installCommand;
  final Duration remaining;
  final bool expired;
  final VoidCallback onCopy;
  final VoidCallback onRegenerate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text(
          'Get notified on your phone when a coding run on your computer '
          'finishes — free.',
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        Text(
          'Works with Cursor, Claude Code, OpenCode, and Autopilot/Homer loops.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 24),

        // Step 1 — run the one-liner.
        Text('1. On your dev machine, run:', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        _CommandBox(command: installCommand, onCopy: onCopy),
        const SizedBox(height: 24),

        // Step 2 — enter the code (the CLI also reads it from the flag above).
        Text(
          '2. Or enter this pairing code when prompted:',
          style: theme.textTheme.titleSmall,
        ),
        const SizedBox(height: 12),
        _CodeChip(code: code, dimmed: expired),
        const SizedBox(height: 16),
        Center(
          child: expired
              ? Text(
                  'Code expired',
                  key: const ValueKey('connect-agent-countdown'),
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: theme.colorScheme.error),
                )
              : Text(
                  'Expires in ${_format(remaining)}',
                  key: const ValueKey('connect-agent-countdown'),
                  style: theme.textTheme.bodyMedium,
                ),
        ),
        const SizedBox(height: 24),

        if (!expired)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 12),
              Text(
                'Waiting for your device to connect…',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        const SizedBox(height: 16),
        Center(
          child: OutlinedButton.icon(
            key: const ValueKey('connect-agent-generate'),
            onPressed: onRegenerate,
            icon: const Icon(Icons.refresh),
            label: Text(expired ? 'Generate new code' : 'Generate a new code'),
          ),
        ),
      ],
    );
  }

  /// `MM:SS` from a non-negative [Duration].
  static String _format(Duration d) {
    final clamped = d.isNegative ? Duration.zero : d;
    final minutes = clamped.inMinutes;
    final seconds = clamped.inSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}

/// The copyable install one-liner in a monospace box with a copy button.
class _CommandBox extends StatelessWidget {
  const _CommandBox({required this.command, required this.onCopy});

  final String command;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              command,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFamily: 'monospace',
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('connect-agent-copy'),
            tooltip: 'Copy install command',
            icon: const Icon(Icons.copy, size: 20),
            onPressed: onCopy,
          ),
        ],
      ),
    );
  }
}

/// The 6-digit code rendered large, with generous letter spacing so it's easy
/// to read off the phone. Dimmed when the code has expired.
class _CodeChip extends StatelessWidget {
  const _CodeChip({required this.code, required this.dimmed});

  final String code;
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = dimmed
        ? theme.disabledColor
        : theme.colorScheme.onSurface;
    return Center(
      child: Text(
        code,
        key: const ValueKey('connect-agent-code'),
        style: theme.textTheme.displaySmall?.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
          letterSpacing: 8,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
    );
  }
}
