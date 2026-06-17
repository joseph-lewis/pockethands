// Project Configs — per-project agent-config view (replaces the old
// single-repo "Agent Config Sync" screen as the Settings entry point).
//
// WHY THIS EXISTS (UX ask 2026-06-17): the old "Agent Config Sync" screen did
// ONE thing — import config from the single repo cloned into an active chat —
// and showed counts + "Notes" that users misread as errors. What the user
// actually expected was a list of THEIR projects, each showing the MCP tools /
// skills / rules that project declares in git. This screen is that:
//
//   • Lists the user's connected repos (the same auth-scoped
//     `/git/repositories/search` the Projects screen uses, so it's already
//     isolated per signed-in user).
//   • Each repo is an ExpansionTile; expanding it LAZILY fetches that repo's
//     config live from git via `GET /admin/agent-config/repo-preview` (server
//     downloads the default-branch tarball + classifies it with the SAME
//     loaders the importer uses — so what you see is exactly what a sync would
//     import).
//   • Shows Rules / Skills / MCP servers (portable + non-portable) + notes,
//     read-only. "Notes" are clearly informational, never styled as errors.
//
// Read-only by design (user picked "read live from git"): this screen reflects
// what's COMMITTED in each repo right now. Actually importing into the user's
// namespace still happens through the existing sync flow (a chat cloned the
// repo) — a link to that is offered at the bottom.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import '../../projects/git_repositories_service.dart';
import '../../projects/repository.dart';
import 'agent_config_sync_service.dart';

// ─── Controller ───────────────────────────────────────────────────

@immutable
class ProjectConfigsState {
  const ProjectConfigsState({
    this.isLoadingRepos = true,
    this.repos = const <Repository>[],
    this.unauthorized = false,
    this.providerNotConnected = false,
    this.reposError,
    this.previews = const <String, RepoConfigPreviewResult>{},
    this.loading = const <String>{},
  });

  final bool isLoadingRepos;
  final List<Repository> repos;
  final bool unauthorized;
  final bool providerNotConnected;
  final String? reposError;

  /// Per-repo preview result, keyed by `fullName`. Absent = not fetched yet.
  final Map<String, RepoConfigPreviewResult> previews;

  /// Repos whose preview fetch is currently in flight (keyed by `fullName`).
  final Set<String> loading;

  ProjectConfigsState copyWith({
    bool? isLoadingRepos,
    List<Repository>? repos,
    bool? unauthorized,
    bool? providerNotConnected,
    String? reposError,
    bool clearReposError = false,
    Map<String, RepoConfigPreviewResult>? previews,
    Set<String>? loading,
  }) {
    return ProjectConfigsState(
      isLoadingRepos: isLoadingRepos ?? this.isLoadingRepos,
      repos: repos ?? this.repos,
      unauthorized: unauthorized ?? this.unauthorized,
      providerNotConnected: providerNotConnected ?? this.providerNotConnected,
      reposError: clearReposError ? null : (reposError ?? this.reposError),
      previews: previews ?? this.previews,
      loading: loading ?? this.loading,
    );
  }
}

class ProjectConfigsController extends StateNotifier<ProjectConfigsState> {
  ProjectConfigsController({required Ref ref})
      : _ref = ref,
        super(const ProjectConfigsState());

  final Ref _ref;

  Future<void> loadRepos() async {
    state = state.copyWith(
      isLoadingRepos: true,
      clearReposError: true,
      providerNotConnected: false,
      unauthorized: false,
    );
    final service = _ref.read(gitRepositoriesServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.search(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case GitRepositoriesOk(:final items):
        state = state.copyWith(isLoadingRepos: false, repos: items);
      case GitRepositoriesUnauthorized():
        state = state.copyWith(isLoadingRepos: false, unauthorized: true);
      case GitRepositoriesProviderNotConnected():
        state = state.copyWith(
          isLoadingRepos: false,
          providerNotConnected: true,
        );
      case GitRepositoriesError(:final message):
        state = state.copyWith(isLoadingRepos: false, reposError: message);
    }
  }

  /// Fetch ONE repo's config preview the first time its tile is expanded.
  /// Idempotent: a repo already fetched (or in flight) is a no-op so
  /// re-expanding doesn't re-hit the network.
  Future<void> previewIfNeeded(Repository repo) async {
    final key = repo.fullName;
    if (state.previews.containsKey(key) || state.loading.contains(key)) {
      return;
    }
    state = state.copyWith(loading: {...state.loading, key});
    final service = _ref.read(agentConfigSyncServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.previewRepoConfig(
      baseUrl: baseUrl,
      repo: repo.fullName,
      provider: repo.gitProvider,
    );
    if (!mounted) return;
    state = state.copyWith(
      previews: {...state.previews, key: r},
      loading: {...state.loading}..remove(key),
    );
  }

  /// Force a re-fetch of one repo (the per-row refresh affordance).
  Future<void> refreshPreview(Repository repo) async {
    final key = repo.fullName;
    state = state.copyWith(
      previews: {...state.previews}..remove(key),
    );
    await previewIfNeeded(repo);
  }
}

final projectConfigsControllerProvider = StateNotifierProvider.autoDispose<
    ProjectConfigsController, ProjectConfigsState>((ref) {
  final c = ProjectConfigsController(ref: ref);
  // ignore: discarded_futures
  c.loadRepos();
  return c;
});

// ─── Screen ───────────────────────────────────────────────────────

/// Per-project agent-config view. Lists the user's repos; each expands to
/// show its rules / skills / MCP servers read live from git.
class ProjectConfigsScreen extends ConsumerWidget {
  const ProjectConfigsScreen({super.key});

  static const String routePath = '/settings/project-configs';
  static const String routeName = 'project-configs';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(projectConfigsControllerProvider);
    final ctrl = ref.read(projectConfigsControllerProvider.notifier);

    Widget body;
    if (state.isLoadingRepos) {
      body = const Center(
        key: ValueKey('project-configs-loading'),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 48),
          child: CircularProgressIndicator(),
        ),
      );
    } else if (state.unauthorized) {
      body = const _Banner(
        keyValue: 'project-configs-unauthorized',
        icon: Icons.lock_person_outlined,
        message: 'Your session expired. Please sign in again.',
        kind: _BannerKind.error,
      );
    } else if (state.providerNotConnected) {
      body = const _Banner(
        keyValue: 'project-configs-provider-not-connected',
        icon: Icons.link_off,
        message: "We couldn't read your repos — reconnect your Git provider "
            'in Linked providers, then try again.',
        kind: _BannerKind.error,
      );
    } else if (state.reposError != null) {
      body = _Banner(
        keyValue: 'project-configs-repos-error',
        icon: Icons.error_outline,
        message: state.reposError!,
        kind: _BannerKind.error,
      );
    } else if (state.repos.isEmpty) {
      body = const _Banner(
        keyValue: 'project-configs-no-repos',
        icon: Icons.folder_off_outlined,
        message: 'No connected repos found. Connect a Git provider and try '
            'again.',
        kind: _BannerKind.info,
      );
    } else {
      body = ListView.separated(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: state.repos.length + 1,
        separatorBuilder: (context, index) => const Divider(height: 1),
        itemBuilder: (context, i) {
          if (i == 0) {
            return const Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: _HeaderBlurb(),
            );
          }
          final repo = state.repos[i - 1];
          return _ProjectTile(
            repo: repo,
            result: state.previews[repo.fullName],
            isLoading: state.loading.contains(repo.fullName),
            onExpand: () => ctrl.previewIfNeeded(repo),
            onRefresh: () => ctrl.refreshPreview(repo),
          );
        },
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Project Configs'),
        actions: [
          IconButton(
            tooltip: 'Reload projects',
            onPressed: state.isLoadingRepos ? null : ctrl.loadRepos,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: ctrl.loadRepos,
          child: body,
        ),
      ),
    );
  }
}

class _HeaderBlurb extends StatelessWidget {
  const _HeaderBlurb();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      "Each project below is one of your connected repos. Tap one to see the "
      'rules, skills, and MCP servers it declares in git '
      '(.cursor/, .claude/, .openhands/, AGENTS.md) — read live from the '
      "repo's default branch. This is what GoCode would import for that "
      'project.',
      style: theme.textTheme.bodyMedium
          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
  }
}

class _ProjectTile extends StatelessWidget {
  const _ProjectTile({
    required this.repo,
    required this.result,
    required this.isLoading,
    required this.onExpand,
    required this.onRefresh,
  });

  final Repository repo;
  final RepoConfigPreviewResult? result;
  final bool isLoading;
  final VoidCallback onExpand;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ExpansionTile(
      key: ValueKey('project-configs-tile-${repo.fullName}'),
      leading: Icon(
        repo.gitProvider == 'gitlab' ? Icons.merge_type : Icons.source_outlined,
        color: scheme.primary,
      ),
      title: Text(repo.fullName, overflow: TextOverflow.ellipsis),
      subtitle: _SummaryLine(result: result, isLoading: isLoading),
      onExpansionChanged: (expanded) {
        if (expanded) onExpand();
      },
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(child: CircularProgressIndicator()),
          )
        else
          _PreviewBody(result: result, onRefresh: onRefresh),
      ],
    );
  }
}

/// One-line summary under the repo name: "3 rules · 1 MCP · 2 skills" or a
/// terse status while loading / on error / empty.
class _SummaryLine extends StatelessWidget {
  const _SummaryLine({required this.result, required this.isLoading});
  final RepoConfigPreviewResult? result;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    String text;
    Color? color;
    if (isLoading) {
      text = 'Reading config from git…';
    } else if (result == null) {
      text = 'Tap to load this project\'s config';
      color = scheme.onSurfaceVariant;
    } else {
      switch (result!) {
        case RepoConfigPreviewOk(:final preview):
          if (preview.error != null) {
            text = preview.error!;
            color = scheme.error;
          } else if (preview.isEmpty) {
            text = 'No agent config in this repo';
            color = scheme.onSurfaceVariant;
          } else {
            final parts = <String>[];
            if (preview.rules.isNotEmpty) {
              parts.add('${preview.rules.length} '
                  'rule${preview.rules.length == 1 ? '' : 's'}');
            }
            if (preview.mcpServers.isNotEmpty) {
              parts.add('${preview.mcpServers.length} MCP');
            }
            if (preview.skills.isNotEmpty) {
              parts.add('${preview.skills.length} '
                  'skill${preview.skills.length == 1 ? '' : 's'}');
            }
            if (parts.isEmpty) parts.add('notes only');
            text = parts.join(' · ');
          }
        case RepoConfigPreviewProviderNotConnected(:final message):
          text = message;
          color = scheme.error;
        case RepoConfigPreviewUnauthorized():
          text = 'Session expired';
          color = scheme.error;
        case RepoConfigPreviewError(:final message):
          text = message;
          color = scheme.error;
      }
    }
    return Text(
      text,
      style: theme.textTheme.bodySmall?.copyWith(color: color),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// The expanded body of a project tile: the actual rules / skills / MCP /
/// notes lists, or an inline error/empty state.
class _PreviewBody extends StatelessWidget {
  const _PreviewBody({required this.result, required this.onRefresh});
  final RepoConfigPreviewResult? result;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (result == null) {
      return const SizedBox.shrink();
    }

    // The Ok variant carries the full preview (which may itself hold a
    // per-repo `error` — handled inside `_renderPreview`). The failure
    // variants surface a single message via the error row below.
    final String errorMessage;
    switch (result!) {
      case RepoConfigPreviewOk(:final preview):
        return _renderPreview(context, preview);
      case RepoConfigPreviewProviderNotConnected(:final message):
        errorMessage = message;
      case RepoConfigPreviewUnauthorized():
        errorMessage = 'Your session expired. Please sign in again.';
      case RepoConfigPreviewError(:final message):
        errorMessage = message;
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, color: scheme.error, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              errorMessage,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ),
          TextButton(
            onPressed: onRefresh,
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }

  Widget _renderPreview(BuildContext context, RepoConfigPreview preview) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (preview.error != null) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline, color: scheme.error, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                preview.error!,
                style:
                    theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
            TextButton(onPressed: onRefresh, child: const Text('Retry')),
          ],
        ),
      );
    }

    if (preview.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(
          'This repo has no .cursor/, .claude/, .openhands/ or AGENTS.md '
          'config to import.',
          style: theme.textTheme.bodySmall
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (preview.rules.isNotEmpty)
          _Section(
            icon: Icons.rule,
            title: 'Rules (${preview.rules.length})',
            items: preview.rules,
          ),
        if (preview.mcpServers.isNotEmpty)
          _Section(
            icon: Icons.extension_outlined,
            title: 'MCP servers (${preview.mcpServers.length})',
            items: preview.mcpServers,
          ),
        if (preview.nonPortableMcp.isNotEmpty)
          _Section(
            icon: Icons.block,
            title: "MCP — won't import (${preview.nonPortableMcp.length})",
            items: preview.nonPortableMcp,
            muted: true,
          ),
        if (preview.skills.isNotEmpty)
          _Section(
            icon: Icons.auto_awesome,
            title: 'Skills (${preview.skills.length})',
            items: preview.skills,
            muted: true,
          ),
        if (preview.systemPromptFragments.isNotEmpty)
          _Section(
            icon: Icons.notes,
            title:
                'Prompt files (${preview.systemPromptFragments.length})',
            items: preview.systemPromptFragments,
            muted: true,
          ),
        if (preview.notes.isNotEmpty) ...[
          const SizedBox(height: 4),
          for (final n in preview.notes)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline,
                      color: scheme.tertiary, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      n,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
        ],
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh, size: 16),
            label: const Text('Refresh'),
          ),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.icon,
    required this.title,
    required this.items,
    this.muted = false,
  });
  final IconData icon;
  final String title;
  final List<String> items;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final titleColor = muted ? scheme.onSurfaceVariant : scheme.onSurface;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: muted ? scheme.onSurfaceVariant : scheme.primary),
              const SizedBox(width: 8),
              Text(
                title,
                style: theme.textTheme.labelLarge?.copyWith(color: titleColor),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final item in items)
                Chip(
                  label: Text(item),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
            ],
          ),
        ],
      ),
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
    return ListView(
      key: ValueKey(keyValue),
      padding: const EdgeInsets.all(16),
      children: [
        Material(
          color: bg,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(icon, color: fg),
                const SizedBox(width: 12),
                Expanded(child: Text(message, style: TextStyle(color: fg))),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
