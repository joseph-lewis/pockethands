// Agent Config Sync screen — tracker line T-AP-D2, PRD §7 Phase D of
// POCKETHANDS_AGENT_PROVISIONING_PLAN.md.
//
// One-screen settings tile that lets the signed-in user import the
// portable subset of an OpenHands-cloned repo (`.cursor/`, `.claude/`,
// `pockethands/.openhands/microagents/`) into their per-user namespace
// on the server. The actual file walking lives behind
// `AgentConfigSyncService` (T-AP-D1); this screen is just the UI shell:
//
//   - "Last synced: …" subtitle (read from
//     `GET /api/v1/admin/agent-config/last-sync-status` on first build)
//   - Three stat cards (rules / skills / MCP servers synced)
//   - Skipped / errors collapsibles
//   - Repo-path text field (defaults blank; the server treats blank as
//     "use the active conversation's cloned-repo root")
//   - "Dry run" toggle — preview without writing
//   - "Sync now" FilledButton → POSTs and re-fetches the status row
//
// Mounted standalone at `/settings/agent-config-sync`; T-AP-D3 wires
// the route + a sibling ListTile into the Settings drawer.
//
// Per-user isolation is handled by the auth interceptor (PRD §3.6).
// Every list / sync call runs against the active GitHub user's
// namespace; two signed-in accounts never see each other's results.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import 'agent_config_sync_service.dart';

// ─── Screen state + controller ────────────────────────────────────

@immutable
class AgentConfigSyncScreenState {
  const AgentConfigSyncScreenState({
    this.isLoadingStatus = false,
    this.isSyncing = false,
    this.hasNeverSynced = false,
    this.lastResult,
    this.unauthorized = false,
    this.lastError,
  });

  /// True while the initial `GET .../last-sync-status` is in flight.
  final bool isLoadingStatus;

  /// True while a `POST .../sync` is in flight (drives the button
  /// spinner and disables the form).
  final bool isSyncing;

  /// Server reported 404 from `last-sync-status` — the active user
  /// has not yet run a sync. Empty-state copy renders instead of
  /// zero-count stat cards.
  final bool hasNeverSynced;

  /// Most recent successful sync OR last-sync-status payload. Cleared
  /// on a fresh load failure.
  final AgentConfigSyncResult? lastResult;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Most recent error message (null after a successful refresh).
  final String? lastError;

  AgentConfigSyncScreenState copyWith({
    bool? isLoadingStatus,
    bool? isSyncing,
    bool? hasNeverSynced,
    AgentConfigSyncResult? lastResult,
    bool clearLastResult = false,
    bool? unauthorized,
    String? lastError,
    bool clearLastError = false,
  }) {
    return AgentConfigSyncScreenState(
      isLoadingStatus: isLoadingStatus ?? this.isLoadingStatus,
      isSyncing: isSyncing ?? this.isSyncing,
      hasNeverSynced: hasNeverSynced ?? this.hasNeverSynced,
      lastResult: clearLastResult ? null : (lastResult ?? this.lastResult),
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }
}

class AgentConfigSyncController
    extends StateNotifier<AgentConfigSyncScreenState> {
  AgentConfigSyncController({required Ref ref})
      : _ref = ref,
        super(const AgentConfigSyncScreenState());

  final Ref _ref;

  /// Fetch the "last sync status" row to render the header. 404 from
  /// the server means the active user has never synced — surface as
  /// [AgentConfigSyncScreenState.hasNeverSynced] so the UI shows
  /// empty-state copy instead of zero-filled stat cards.
  Future<void> refreshStatus() async {
    state = state.copyWith(isLoadingStatus: true, clearLastError: true);
    final service = _ref.read(agentConfigSyncServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.getLastSyncStatus(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case LastSyncStatusOk(:final result):
        state = state.copyWith(
          isLoadingStatus: false,
          unauthorized: false,
          hasNeverSynced: false,
          lastResult: result,
        );
      case LastSyncStatusNever():
        state = state.copyWith(
          isLoadingStatus: false,
          unauthorized: false,
          hasNeverSynced: true,
          clearLastResult: true,
        );
      case LastSyncStatusUnauthorized():
        state = state.copyWith(
          isLoadingStatus: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case LastSyncStatusError(:final message):
        state = state.copyWith(
          isLoadingStatus: false,
          lastError: message,
        );
    }
  }

  /// POST a sync. On success, replaces [state.lastResult] with the
  /// fresh response (no need for a follow-up GET — the POST returns
  /// the same shape).
  Future<SyncAgentConfigResult> sync({
    required String repoPath,
    required bool dryRun,
  }) async {
    state = state.copyWith(isSyncing: true, clearLastError: true);
    final service = _ref.read(agentConfigSyncServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.sync(
      baseUrl: baseUrl,
      repoPath: repoPath,
      dryRun: dryRun,
    );
    if (!mounted) return r;
    switch (r) {
      case SyncAgentConfigOk(:final result):
        state = state.copyWith(
          isSyncing: false,
          unauthorized: false,
          hasNeverSynced: false,
          lastResult: result,
        );
      case SyncAgentConfigUnauthorized():
        state = state.copyWith(
          isSyncing: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case SyncAgentConfigError(:final message):
        state = state.copyWith(isSyncing: false, lastError: message);
    }
    return r;
  }
}

final agentConfigSyncControllerProvider = StateNotifierProvider.autoDispose<
    AgentConfigSyncController, AgentConfigSyncScreenState>((ref) {
  final c = AgentConfigSyncController(ref: ref);
  // ignore: discarded_futures
  c.refreshStatus();
  return c;
});

// ─── Screen ───────────────────────────────────────────────────────

class AgentConfigSyncScreen extends ConsumerStatefulWidget {
  const AgentConfigSyncScreen({super.key});

  /// Route path — registered by T-AP-D3 in `app.dart`. Stable so deep
  /// links survive a future parent Settings tab refactor.
  static const String routePath = '/settings/agent-config-sync';
  static const String routeName = 'agent-config-sync';

  @override
  ConsumerState<AgentConfigSyncScreen> createState() =>
      _AgentConfigSyncScreenState();
}

class _AgentConfigSyncScreenState extends ConsumerState<AgentConfigSyncScreen> {
  late final TextEditingController _repoPath;
  bool _dryRun = false;

  @override
  void initState() {
    super.initState();
    _repoPath = TextEditingController();
  }

  @override
  void dispose() {
    _repoPath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(agentConfigSyncControllerProvider);
    final ctrl = ref.read(agentConfigSyncControllerProvider.notifier);

    Widget body;
    if (state.isLoadingStatus && state.lastResult == null) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 120),
          Center(child: CircularProgressIndicator()),
          SizedBox(height: 16),
          Center(child: Text('Loading sync status…')),
        ],
      );
    } else if (state.unauthorized) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 96), _Unauthorized()],
      );
    } else {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          const _HeaderBlurb(),
          const SizedBox(height: 16),
          _LastSyncedRow(
            result: state.lastResult,
            hasNeverSynced: state.hasNeverSynced,
          ),
          const SizedBox(height: 16),
          _StatRow(result: state.lastResult),
          const SizedBox(height: 16),
          if (state.lastResult != null)
            _SkippedAndErrors(result: state.lastResult!),
          const Divider(height: 32),
          _SyncForm(
            repoPath: _repoPath,
            dryRun: _dryRun,
            onDryRunChanged: (v) => setState(() => _dryRun = v),
            isSyncing: state.isSyncing,
            onSyncPressed: () => _onSync(ctrl, context),
          ),
          if (state.lastError != null && !state.unauthorized) ...[
            const SizedBox(height: 16),
            _ErrorBanner(message: state.lastError!),
          ],
          const SizedBox(height: 24),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Agent Config Sync'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: state.isLoadingStatus ? null : ctrl.refreshStatus,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: ctrl.refreshStatus,
        child: body,
      ),
    );
  }

  Future<void> _onSync(
    AgentConfigSyncController ctrl,
    BuildContext context,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await ctrl.sync(
      repoPath: _repoPath.text.trim(),
      dryRun: _dryRun,
    );
    if (!context.mounted) return;
    switch (r) {
      case SyncAgentConfigOk(:final result):
        final label = _dryRun ? 'Dry run complete' : 'Sync complete';
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              '$label — ${result.totalSynced} item'
              '${result.totalSynced == 1 ? '' : 's'}'
              '${_dryRun ? ' would be imported' : ' imported'}.',
            ),
          ),
        );
      case SyncAgentConfigUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case SyncAgentConfigError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

// ─── Sub-widgets ──────────────────────────────────────────────────

class _HeaderBlurb extends StatelessWidget {
  const _HeaderBlurb();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      'Imports portable rules/skills/MCP from the cloned repo\'s '
      '.cursor/, .claude/, and .openhands/microagents/ into your '
      'OpenHands per-user namespace. Dedup by filename — never '
      'overwrites.',
      style: theme.textTheme.bodyMedium
          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
  }
}

class _LastSyncedRow extends StatelessWidget {
  const _LastSyncedRow({required this.result, required this.hasNeverSynced});
  final AgentConfigSyncResult? result;
  final bool hasNeverSynced;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    String text;
    if (hasNeverSynced || result == null) {
      text = 'Last synced: never';
    } else {
      final iso = result!.timestampIso;
      final rel = iso == null ? 'unknown' : _formatRelative(iso);
      text = 'Last synced: $rel';
    }
    return Row(
      children: [
        Icon(Icons.history, color: scheme.onSurfaceVariant, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }

  /// Best-effort relative formatter. We deliberately avoid pulling
  /// in `package:intl` for one usage — the server returns ISO-8601
  /// UTC and `DateTime.parse` handles that.
  static String _formatRelative(String iso) {
    final parsed = DateTime.tryParse(iso);
    if (parsed == null) return iso;
    final delta = DateTime.now().toUtc().difference(parsed.toUtc());
    if (delta.inSeconds < 60) return 'just now';
    if (delta.inMinutes < 60) {
      final m = delta.inMinutes;
      return '$m minute${m == 1 ? '' : 's'} ago';
    }
    if (delta.inHours < 24) {
      final h = delta.inHours;
      return '$h hour${h == 1 ? '' : 's'} ago';
    }
    final d = delta.inDays;
    return '$d day${d == 1 ? '' : 's'} ago';
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({required this.result});
  final AgentConfigSyncResult? result;

  @override
  Widget build(BuildContext context) {
    final r = result;
    return Row(
      children: [
        Expanded(
          child: _StatCard(
            label: 'Rules',
            value: r?.syncedRules ?? 0,
            icon: Icons.rule,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _StatCard(
            label: 'Skills',
            value: r?.syncedSkills ?? 0,
            icon: Icons.auto_awesome,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _StatCard(
            label: 'MCP servers',
            value: r?.syncedMcpServers ?? 0,
            icon: Icons.extension_outlined,
          ),
        ),
      ],
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
  });
  final String label;
  final int value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: scheme.primary, size: 20),
            const SizedBox(height: 6),
            Text(
              '$value',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              label,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _SkippedAndErrors extends StatelessWidget {
  const _SkippedAndErrors({required this.result});
  final AgentConfigSyncResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skippedTotal =
        result.skippedDuplicates + result.skippedNonPortable;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (skippedTotal > 0)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              'Skipped: $skippedTotal',
              style: theme.textTheme.bodyMedium,
            ),
            children: [
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Duplicates: ${result.skippedDuplicates}',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Non-portable: ${result.skippedNonPortable}',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
        if (result.hasErrors)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              'Errors: ${result.errors.length}',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.error),
            ),
            children: [
              for (final e in result.errors)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.error_outline,
                    color: scheme.error,
                    size: 18,
                  ),
                  title: Text(
                    e,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

class _SyncForm extends StatelessWidget {
  const _SyncForm({
    required this.repoPath,
    required this.dryRun,
    required this.onDryRunChanged,
    required this.isSyncing,
    required this.onSyncPressed,
  });

  final TextEditingController repoPath;
  final bool dryRun;
  final ValueChanged<bool> onDryRunChanged;
  final bool isSyncing;
  final VoidCallback onSyncPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('agent-config-sync-repo-path'),
          controller: repoPath,
          enabled: !isSyncing,
          decoration: const InputDecoration(
            labelText: 'Repo path on the server',
            hintText: '/workspace/openhandapp',
            helperText: 'Leave blank to use the active conversation\'s '
                'cloned-repo root.',
            border: OutlineInputBorder(),
          ),
          style: const TextStyle(
            fontFamily: 'monospace',
            fontFamilyFallback: <String>['Menlo', 'Consolas', 'Courier'],
          ),
        ),
        const SizedBox(height: 12),
        SwitchListTile(
          key: const ValueKey('agent-config-sync-dry-run'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Dry run'),
          subtitle: Text(
            'Preview the import without writing anything.',
            style: theme.textTheme.bodySmall,
          ),
          value: dryRun,
          onChanged: isSyncing ? null : onDryRunChanged,
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const ValueKey('agent-config-sync-run'),
          onPressed: isSyncing ? null : onSyncPressed,
          icon: isSyncing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.sync),
          label: Text(isSyncing ? 'Syncing…' : 'Sync now'),
        ),
      ],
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
            Icon(
              Icons.lock_person_outlined,
              size: 64,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text('Sign-in required', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              "Your session expired. We'll send you back to sign in.",
              style:
                  text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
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
      ),
    );
  }
}
