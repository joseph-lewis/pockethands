// "Sync from repo" import screen — PRD §7.3 (tracker T21).
//
// The §7.3 counterpart to the phone-side paste import (§7.2 /
// `McpPasteImportScreen`): instead of pasting JSON, the user picks one of
// their *connected* repos and the server reads `.cursor/`, `.claude/`,
// `.openhands/`, `AGENTS.md` from the clone and imports the portable subset
// into the caller's namespace (dedup-never-overwrite; non-portable MCPs are
// BLOCKed + reported per T19/T20).
//
//   1. Connected repos are listed via `GitRepositoriesService` (the same
//      auth-scoped `/git/repositories/search` the Projects screen uses, so
//      the list is already isolated per signed-in user — PRD §8).
//   2. The picked repo's clone path is derived the way the server's
//      `get_project_dir()` does — `[kDefaultSandboxRoot]/<repo-name>` — and
//      sent to `POST /api/v1/admin/agent-config/sync`.
//   3. The result is rendered through the shared T9 `ImportResultSummary`
//      (PRD §7.4) so paste (§7.2) and repo (§7.3) report counts identically.
//
// Per-user isolation: both the repo list and the sync ride the active
// account's JWT and write only to that user's namespace — AGENTS.md rule #3.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import '../../conversations/at_autocomplete_controller.dart'
    show kDefaultSandboxRoot;
import '../../projects/git_repositories_service.dart';
import '../../projects/repository.dart';
import '../agent_config_sync/agent_config_sync_service.dart';
import 'import_result_summary.dart';

// ─── Screen state + controller ────────────────────────────────────

@immutable
class RepoSyncImportScreenState {
  const RepoSyncImportScreenState({
    this.isLoadingRepos = true,
    this.repos = const <Repository>[],
    this.selected,
    this.isSyncing = false,
    this.lastResult,
    this.unauthorized = false,
    this.reposError,
    this.providerNotConnected = false,
    this.syncError,
  });

  /// True while the initial repo-list fetch is in flight.
  final bool isLoadingRepos;

  /// Connected repos returned by `/git/repositories/search`.
  final List<Repository> repos;

  /// The repo the user has chosen to sync from (defaults to the first
  /// returned row once the list loads).
  final Repository? selected;

  /// True while a `POST .../sync` is in flight (drives the button spinner).
  final bool isSyncing;

  /// Most recent sync result — rendered via the shared T9 summary.
  final ImportResult? lastResult;

  /// 401/403 observed on the last call (session expired).
  final bool unauthorized;

  /// Repo-list load failed (non-auth) — message to surface.
  final String? reposError;

  /// 403 from the repo search: JWT fine but the provider OAuth token is
  /// missing — reconnect the provider rather than sign in again.
  final bool providerNotConnected;

  /// Genuine sync failure (real 4xx/5xx from the sync endpoint).
  final String? syncError;

  RepoSyncImportScreenState copyWith({
    bool? isLoadingRepos,
    List<Repository>? repos,
    Repository? selected,
    bool? isSyncing,
    ImportResult? lastResult,
    bool clearLastResult = false,
    bool? unauthorized,
    String? reposError,
    bool clearReposError = false,
    bool? providerNotConnected,
    String? syncError,
    bool clearSyncError = false,
  }) {
    return RepoSyncImportScreenState(
      isLoadingRepos: isLoadingRepos ?? this.isLoadingRepos,
      repos: repos ?? this.repos,
      selected: selected ?? this.selected,
      isSyncing: isSyncing ?? this.isSyncing,
      lastResult: clearLastResult ? null : (lastResult ?? this.lastResult),
      unauthorized: unauthorized ?? this.unauthorized,
      reposError: clearReposError ? null : (reposError ?? this.reposError),
      providerNotConnected: providerNotConnected ?? this.providerNotConnected,
      syncError: clearSyncError ? null : (syncError ?? this.syncError),
    );
  }
}

class RepoSyncImportController
    extends StateNotifier<RepoSyncImportScreenState> {
  RepoSyncImportController({required Ref ref})
      : _ref = ref,
        super(const RepoSyncImportScreenState());

  final Ref _ref;

  /// Fetch the caller's connected repos. Auth-scoped server-side, so the
  /// list never contains another user's repos (PRD §8).
  Future<void> loadRepos() async {
    state = state.copyWith(
      isLoadingRepos: true,
      clearReposError: true,
      providerNotConnected: false,
    );
    final service = _ref.read(gitRepositoriesServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.search(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case GitRepositoriesOk(:final items):
        state = state.copyWith(
          isLoadingRepos: false,
          repos: items,
          selected: items.isNotEmpty ? items.first : null,
        );
      case GitRepositoriesUnauthorized():
        state = state.copyWith(isLoadingRepos: false, unauthorized: true);
      case GitRepositoriesProviderNotConnected():
        state =
            state.copyWith(isLoadingRepos: false, providerNotConnected: true);
      case GitRepositoriesError(:final message):
        state = state.copyWith(isLoadingRepos: false, reposError: message);
    }
  }

  void select(Repository repo) {
    state = state.copyWith(selected: repo, clearSyncError: true);
  }

  /// Derive the server-side clone path the same way `get_project_dir()`
  /// does — `[kDefaultSandboxRoot]/<repo-name>` — so the path lands under
  /// the `/workspace` allow-list the server enforces.
  static String repoPathFor(Repository repo) =>
      '$kDefaultSandboxRoot/${repo.name}';

  /// POST a sync for the selected repo and surface the §7.4 [ImportResult]
  /// through the shared T9 summary.
  Future<RepoImportResult?> sync() async {
    final repo = state.selected;
    if (repo == null) return null;
    state = state.copyWith(
      isSyncing: true,
      clearSyncError: true,
      clearLastResult: true,
    );
    final service = _ref.read(agentConfigSyncServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.syncImport(
      baseUrl: baseUrl,
      repoPath: repoPathFor(repo),
    );
    if (!mounted) return r;
    switch (r) {
      case RepoImportOk(:final result):
        state = state.copyWith(
          isSyncing: false,
          unauthorized: false,
          lastResult: result,
        );
      case RepoImportUnauthorized():
        state = state.copyWith(isSyncing: false, unauthorized: true);
      case RepoImportError(:final message):
        state = state.copyWith(isSyncing: false, syncError: message);
    }
    return r;
  }
}

final repoSyncImportControllerProvider = StateNotifierProvider.autoDispose<
    RepoSyncImportController, RepoSyncImportScreenState>((ref) {
  final c = RepoSyncImportController(ref: ref);
  // ignore: discarded_futures
  c.loadRepos();
  return c;
});

// ─── Screen ───────────────────────────────────────────────────────

/// "Sync from repo" — pick a connected repo and import its portable
/// rules/skills/MCP (PRD §7.3 / tracker T21).
class RepoSyncImportScreen extends ConsumerWidget {
  const RepoSyncImportScreen({super.key});

  /// Route path — registered in `app.dart`, mounted standalone like its
  /// sibling import screens (`McpPasteImportScreen`, `AgentConfigSyncScreen`).
  static const String routePath = '/settings/import/repo-sync';
  static const String routeName = 'repo-sync-import';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final state = ref.watch(repoSyncImportControllerProvider);
    final ctrl = ref.read(repoSyncImportControllerProvider.notifier);

    return Scaffold(
      appBar: AppBar(title: const Text('Sync from repo')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Pick one of your connected repos. PocketHands reads its '
              '.cursor/, .claude/, .openhands/ and AGENTS.md and imports the '
              'portable rules, skills, and MCP servers into your account. '
              "Dedup by filename — never overwrites. Local-only tools can't "
              'run on the server and are skipped + reported.',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            if (state.unauthorized)
              const _Banner(
                keyValue: 'repo-sync-import-unauthorized',
                icon: Icons.lock_person_outlined,
                message: 'Your session expired. Please sign in again.',
                kind: _BannerKind.error,
              )
            else if (state.providerNotConnected)
              const _Banner(
                keyValue: 'repo-sync-import-provider-not-connected',
                icon: Icons.link_off,
                message: "We couldn't read your repos — reconnect your Git "
                    'provider in Linked providers, then try again.',
                kind: _BannerKind.error,
              )
            else if (state.isLoadingRepos)
              const Padding(
                key: ValueKey('repo-sync-import-loading'),
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (state.reposError != null)
              _Banner(
                keyValue: 'repo-sync-import-repos-error',
                icon: Icons.error_outline,
                message: state.reposError!,
                kind: _BannerKind.error,
              )
            else if (state.repos.isEmpty)
              _Banner(
                keyValue: 'repo-sync-import-no-repos',
                icon: Icons.folder_off_outlined,
                message: 'No connected repos found. Connect a Git provider '
                    'and try again.',
                kind: _BannerKind.info,
              )
            else ...[
              _RepoPicker(
                repos: state.repos,
                selected: state.selected,
                enabled: !state.isSyncing,
                onChanged: (r) {
                  if (r != null) ctrl.select(r);
                },
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                key: const ValueKey('repo-sync-import-run'),
                onPressed: (state.selected == null || state.isSyncing)
                    ? null
                    : () => _onSync(context, ctrl),
                icon: state.isSyncing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync),
                label: Text(state.isSyncing ? 'Syncing…' : 'Sync from repo'),
              ),
            ],
            if (state.syncError != null) ...[
              const SizedBox(height: 16),
              _Banner(
                keyValue: 'repo-sync-import-sync-error',
                icon: Icons.error_outline,
                message: state.syncError!,
                kind: _BannerKind.error,
              ),
            ],
            if (state.lastResult != null) ...[
              const SizedBox(height: 24),
              Container(
                key: const ValueKey('repo-sync-import-summary'),
                child: ImportResultSummary(result: state.lastResult!),
              ),
            ],
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Future<void> _onSync(
    BuildContext context,
    RepoSyncImportController ctrl,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await ctrl.sync();
    if (!context.mounted || r == null) return;
    switch (r) {
      case RepoImportOk(:final result):
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              'Sync complete — ${result.totalSynced} item'
              '${result.totalSynced == 1 ? '' : 's'} imported.',
            ),
          ),
        );
      case RepoImportUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case RepoImportError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

// ─── Sub-widgets ──────────────────────────────────────────────────

class _RepoPicker extends StatelessWidget {
  const _RepoPicker({
    required this.repos,
    required this.selected,
    required this.enabled,
    required this.onChanged,
  });

  final List<Repository> repos;
  final Repository? selected;
  final bool enabled;
  final ValueChanged<Repository?> onChanged;

  @override
  Widget build(BuildContext context) {
    return DropdownButtonFormField<Repository>(
      key: const ValueKey('repo-sync-import-repo-picker'),
      initialValue: selected,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Repo to sync from',
        border: OutlineInputBorder(),
        prefixIcon: Icon(Icons.source_outlined),
      ),
      items: [
        for (final r in repos)
          DropdownMenuItem<Repository>(
            value: r,
            child: Text(r.fullName, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: enabled ? onChanged : null,
    );
  }
}

enum _BannerKind { info, error }

class _Banner extends StatelessWidget {
  const _Banner({
    required this.keyValue,
    required this.icon,
    required this.message,
    required this.kind,
  });

  final String keyValue;
  final IconData icon;
  final String message;
  final _BannerKind kind;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = kind == _BannerKind.error
        ? scheme.errorContainer
        : scheme.secondaryContainer;
    final fg = kind == _BannerKind.error
        ? scheme.onErrorContainer
        : scheme.onSecondaryContainer;
    return Material(
      key: ValueKey(keyValue),
      color: bg,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(icon, color: fg),
            const SizedBox(width: 12),
            Expanded(
              child: Text(message, style: TextStyle(color: fg)),
            ),
          ],
        ),
      ),
    );
  }
}
