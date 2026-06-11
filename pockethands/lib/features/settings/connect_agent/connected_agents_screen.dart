// "Connected agents" management screen — GOCODE_NOTIFY PRD §6.2.
//
// Lists the account's connected coding agents (`GET /api/v1/notify/keys` —
// label, created/last-used) and lets the user revoke any of them
// (`DELETE /api/v1/notify/keys/{id}`). The companion "Connect a coding agent"
// screen (§6.1) creates these entries; this one manages them.
//
// State machine ([_Status]):
//   loading  → fetching the key list
//   ready    → list rendered (may be empty → an empty-state CTA)
//   error    → the list fetch failed; offer retry
//
// Per-user isolation is enforced server-side: every request carries the active
// account's JWT via the [AuthInterceptor] on [authenticatedDioProvider]
// (PRD §0.4), and a revoke is scoped to the JWT user_id — a key owned by
// another account is invisible here. The client never supplies a user_id.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/server/server_config.dart';
import 'connect_agent_screen.dart';
import 'connect_agent_service.dart';

enum _Status { loading, ready, error }

class ConnectedAgentsScreen extends ConsumerStatefulWidget {
  const ConnectedAgentsScreen({super.key});

  static const String routePath = '/settings/connected-agents';
  static const String routeName = 'connectedAgents';

  @override
  ConsumerState<ConnectedAgentsScreen> createState() =>
      _ConnectedAgentsScreenState();
}

class _ConnectedAgentsScreenState extends ConsumerState<ConnectedAgentsScreen> {
  _Status _status = _Status.loading;
  List<ConnectedAgent> _agents = const [];
  String? _errorMessage;

  /// Ids currently mid-revoke — disables their row's button + shows a spinner
  /// so a double-tap can't fire two DELETEs.
  final Set<String> _revoking = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _status = _Status.loading;
      _errorMessage = null;
    });
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result =
        await ref.read(connectAgentServiceProvider).listKeys(baseUrl: baseUrl);
    if (!mounted) return;
    switch (result) {
      case ListKeysOk(:final agents):
        setState(() {
          _agents = agents;
          _status = _Status.ready;
        });
      case ListKeysUnauthorized():
        // The AuthInterceptor redirects on a 401; surface a message in case it
        // doesn't (e.g. a 403 from a misconfigured server).
        setState(() {
          _status = _Status.error;
          _errorMessage = 'Your session has expired. Please sign in again.';
        });
      case ListKeysError(:final message):
        setState(() {
          _status = _Status.error;
          _errorMessage = message;
        });
    }
  }

  Future<void> _revoke(ConnectedAgent agent) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Disconnect this device?'),
        content: Text(
          '"${agent.label}" will stop being able to send notifications to '
          'your phone. You can reconnect it any time.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _revoking.add(agent.id));
    final messenger = ScaffoldMessenger.of(context);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await ref
        .read(connectAgentServiceProvider)
        .revokeKey(baseUrl: baseUrl, id: agent.id);
    if (!mounted) return;
    setState(() => _revoking.remove(agent.id));

    switch (result) {
      case RevokeKeyOk():
        setState(() {
          _agents = [for (final a in _agents) if (a.id != agent.id) a];
        });
        messenger.showSnackBar(
          SnackBar(content: Text('Revoked "${agent.label}"')),
        );
      case RevokeKeyUnauthorized():
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Your session has expired. Please sign in again.'),
          ),
        );
      case RevokeKeyError(:final message):
        messenger.showSnackBar(
          SnackBar(content: Text('Could not revoke: $message')),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connected devices')),
      body: SafeArea(
        child: switch (_status) {
          _Status.loading => const Center(child: CircularProgressIndicator()),
          _Status.error => _ErrorBody(
              message: _errorMessage ?? 'Something went wrong.',
              onRetry: _load,
            ),
          _Status.ready when _agents.isEmpty => _EmptyBody(
              // go_router screen: use context.pushNamed(routeName), NOT
              // Navigator.pushNamed(routePath) — the latter silently no-ops
              // under go_router (no onGenerateRoute). Reload on return so a
              // freshly-paired device shows up.
              onConnect: () async {
                await context.pushNamed(ConnectAgentScreen.routeName);
                if (context.mounted) _load();
              },
            ),
          _Status.ready => RefreshIndicator(
              onRefresh: _load,
              child: ListView.separated(
                key: const ValueKey('connected-agents-list'),
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: _agents.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final agent = _agents[index];
                  return _AgentRow(
                    agent: agent,
                    revoking: _revoking.contains(agent.id),
                    onRevoke: () => _revoke(agent),
                  );
                },
              ),
            ),
        },
      ),
    );
  }
}

class _AgentRow extends StatelessWidget {
  const _AgentRow({
    required this.agent,
    required this.revoking,
    required this.onRevoke,
  });

  final ConnectedAgent agent;
  final bool revoking;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      key: ValueKey('connected-agent-${agent.id}'),
      leading: const Icon(Icons.smart_toy_outlined),
      title: Text(agent.label),
      subtitle: Text(
        _subtitle(),
        style: theme.textTheme.bodySmall,
      ),
      trailing: revoking
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : TextButton(
              key: ValueKey('connected-agent-revoke-${agent.id}'),
              onPressed: onRevoke,
              style: TextButton.styleFrom(
                foregroundColor: theme.colorScheme.error,
              ),
              child: const Text('Revoke'),
            ),
    );
  }

  /// `Last used … · Added …` — omits parts the server didn't send.
  String _subtitle() {
    final parts = <String>[];
    if (agent.lastUsedAt != null) {
      parts.add('Last used ${_ago(agent.lastUsedAt!)}');
    } else {
      parts.add('Never used');
    }
    if (agent.createdAt != null) {
      parts.add('Added ${_ago(agent.createdAt!)}');
    }
    return parts.join(' · ');
  }

  /// Coarse relative time ("just now", "3h ago", "2d ago"). Kept dependency-free
  /// — this screen does not warrant pulling in an i18n/relative-time package.
  static String _ago(DateTime when) {
    final diff = DateTime.now().difference(when);
    if (diff.isNegative) return 'just now';
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}

class _EmptyBody extends StatelessWidget {
  const _EmptyBody({required this.onConnect});

  final VoidCallback onConnect;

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
              Icons.phonelink_ring_outlined,
              size: 56,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text(
              'No devices connected yet',
              key: const ValueKey('connected-agents-empty'),
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Connect the computer where you run Cursor, Claude Code, OpenCode, '
              'or an Autopilot/Homer loop to get a phone notification when a run '
              'finishes — free.',
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: onConnect,
              icon: const Icon(Icons.add),
              label: const Text('Connect a device'),
            ),
          ],
        ),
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
              key: const ValueKey('connected-agents-retry'),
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
