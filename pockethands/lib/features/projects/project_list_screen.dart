// ProjectListScreen — "Pick a project" surface (PRD §7.2).
//
// What this iteration ships:
//   - App bar: "Projects" title + back arrow.
//   - Search bar that proxies user input to
//     `/api/v1/git/repositories/search?provider=github&query=...`
//     with a debounce so typing doesn't fire a request per keystroke.
//   - List of `Repository` rows: full_name + description, lock icon
//     for private repos. Pull-to-refresh re-runs the query.
//   - Loading / empty / error / unauthorized states each render their
//     own placeholder so the user never sees a half-broken list.
//
// Deliberate scope cuts (NOT in this task):
//   - "Recently-used projects at the top" (PRD §7.2 bullet 2) — needs a
//     local store of last-opened repos; M5 territory.
//   - "Start chat" per-row quick action — depends on NewChatScreen
//     which is M4.
//   - Tapping a row navigates to ProjectDetailScreen, which renders
//     the chats filtered by `selected_repository__eq=<full_name>`
//     against `/api/v1/app-conversations/search` (PRD §7.3, §4.2).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/server/server_config.dart';
import '../settings/linked_providers/linked_providers_controller.dart';
import '../settings/linked_providers/linked_providers_screen.dart';
import 'git_repositories_service.dart';
import 'project_detail_screen.dart';
import 'repository.dart';

/// Debounce applied to the search bar — lets the user type a few
/// characters before we fire a request. Kept short enough that the
/// list still feels responsive on mobile.
const Duration kProjectSearchDebounce = Duration(milliseconds: 300);

/// Provider-scoped, so widget tests can override it (e.g. set it to
/// `Duration.zero` for synchronous tests).
final projectSearchDebounceProvider =
    Provider<Duration>((_) => kProjectSearchDebounce);

/// Current search-bar text, debounced. Widgets that need the raw
/// keystroke value should hold local state — this provider is only
/// the debounced "settled" query used to drive HTTP requests.
final projectSearchQueryProvider = StateProvider<String>((_) => '');

/// Which provider-filter chip is currently selected. `all` fans out
/// across every linked provider when more than one is linked; `github`
/// and `gitlab` pin the search to that single provider. Held at the
/// provider layer (not just screen state) so navigating away and back
/// preserves the user's filter the same way the search query does.
enum ProjectProviderFilter { all, github, gitlab }

final projectProviderFilterProvider =
    StateProvider<ProjectProviderFilter>((_) => ProjectProviderFilter.all);

class ProjectListScreen extends ConsumerStatefulWidget {
  const ProjectListScreen({super.key, this.embeddedInShell = false});

  /// True when this screen is a tab body inside [HomeShell] (the persistent
  /// bottom-nav shell) rather than a standalone pushed route. When embedded,
  /// the AppBar suppresses its auto back-button (there is nothing to pop back
  /// to — it's a root tab). The standalone route (still registered for deep
  /// links) leaves this `false`, so its pushed AppBar keeps the back arrow.
  final bool embeddedInShell;

  /// Route path — registered in `app.dart`.
  static const String routePath = '/projects';
  static const String routeName = 'projects';

  @override
  ConsumerState<ProjectListScreen> createState() => _ProjectListScreenState();
}

class _ProjectListScreenState extends ConsumerState<ProjectListScreen> {
  final TextEditingController _controller = TextEditingController();
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    // Seed the field from the provider so navigating away and back
    // restores the user's previous search.
    _controller.text = ref.read(projectSearchQueryProvider);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    // Rebuild so the clear (✕) suffix-icon toggles in/out as the field
    // empties or fills.
    setState(() {});
    _debounce?.cancel();
    final delay = ref.read(projectSearchDebounceProvider);
    if (delay == Duration.zero) {
      ref.read(projectSearchQueryProvider.notifier).state = value;
      return;
    }
    _debounce = Timer(delay, () {
      if (!mounted) return;
      ref.read(projectSearchQueryProvider.notifier).state = value;
    });
  }

  @override
  Widget build(BuildContext context) {
    final baseUrl = ref.watch(serverConfigProvider).baseUrl;
    final query = ref.watch(projectSearchQueryProvider);
    final linkedAsync = ref.watch(linkedProvidersControllerProvider);
    final gitlabLinked = linkedAsync.maybeWhen(
      data: (providers) => providers.any((p) => p.kind == 'gitlab'),
      orElse: () => false,
    );

    final selected = ref.watch(projectProviderFilterProvider);
    // If the user previously selected GitLab on this device but it's no
    // longer linked (e.g. they unlinked in Settings since), fall back
    // to "All" so they don't stare at a permanently-empty list.
    final filter =
        (selected == ProjectProviderFilter.gitlab && !gitlabLinked)
            ? ProjectProviderFilter.all
            : selected;

    final target = _resolveTarget(
      baseUrl: baseUrl,
      query: query,
      filter: filter,
      gitlabLinked: gitlabLinked,
    );
    final async = ref.watch(target.provider);

    return Scaffold(
      appBar: AppBar(
        // No back arrow when this is a HomeShell tab root (nothing to pop).
        automaticallyImplyLeading: !widget.embeddedInShell,
        title: const Text('Projects'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: _ProviderFilterChips(
              selected: filter,
              gitlabLinked: gitlabLinked,
              onSelected: (f) {
                ref.read(projectProviderFilterProvider.notifier).state = f;
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _controller,
              onChanged: _onChanged,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search your repositories',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _controller.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _controller.clear();
                          _debounce?.cancel();
                          ref
                              .read(projectSearchQueryProvider.notifier)
                              .state = '';
                        },
                      ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async {
                // Bumping the family-keyed provider forces a refetch.
                target.invalidate(ref);
                // Give the new future a moment to settle so the
                // refresh spinner doesn't disappear instantly.
                await target.read(ref);
              },
              child: async.when(
                loading: () => const _ProjectsLoading(),
                error: (e, _) => _ProjectsError(message: e.toString()),
                data: (result) => _renderResult(context, result),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Picks the right family-keyed provider for the active filter +
  /// linked-provider state, plus the refresh helpers, so the
  /// [RefreshIndicator] and the data watcher stay in sync without
  /// branching twice. Returned as a small value type rather than
  /// inlined so the build method stays linear.
  _RepoSearchTarget _resolveTarget({
    required String baseUrl,
    required String query,
    required ProjectProviderFilter filter,
    required bool gitlabLinked,
  }) {
    switch (filter) {
      case ProjectProviderFilter.github:
        final q = GitRepositoriesQuery(
            baseUrl: baseUrl, query: query, provider: 'github');
        return _RepoSearchTarget.single(q);
      case ProjectProviderFilter.gitlab:
        final q = GitRepositoriesQuery(
            baseUrl: baseUrl, query: query, provider: 'gitlab');
        return _RepoSearchTarget.single(q);
      case ProjectProviderFilter.all:
        if (gitlabLinked) {
          final q = GitRepositoriesAllProvidersQuery(
            baseUrl: baseUrl,
            providers: const ['github', 'gitlab'],
            query: query,
          );
          return _RepoSearchTarget.all(q);
        }
        // Only GitHub linked → pin the search to GitHub explicitly.
        // The OpenHands V1 `/git/repositories/search` endpoint declares
        // `provider: ProviderType` as a REQUIRED query param (no default),
        // so omitting it returns 422 Unprocessable Entity. We must always
        // send `provider=github` even when "All" is selected and only
        // GitHub is linked. See PRD §4.6 + openhands `git_router.py`.
        final q = GitRepositoriesQuery(
          baseUrl: baseUrl,
          query: query,
          provider: 'github',
        );
        return _RepoSearchTarget.single(q);
    }
  }

  Widget _renderResult(BuildContext context, GitRepositoriesResult result) {
    return switch (result) {
      GitRepositoriesUnauthorized() => const _ProjectsUnauthorized(),
      GitRepositoriesProviderNotConnected(:final provider) =>
        _ProjectsProviderNotConnected(provider: provider),
      GitRepositoriesError(:final message) =>
        _ProjectsError(message: message),
      GitRepositoriesOk(:final items) when items.isEmpty =>
        const _ProjectsEmpty(),
      GitRepositoriesOk(:final items) => _ProjectsList(items: items),
    };
  }
}

class _ProjectsList extends StatelessWidget {
  const _ProjectsList({required this.items});
  final List<Repository> items;

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      // Always-scrollable so RefreshIndicator engages even for short lists.
      physics: const AlwaysScrollableScrollPhysics(),
      itemBuilder: (context, i) {
        final repo = items[i];
        return ListTile(
          key: ValueKey('repo-row-${repo.fullName}'),
          leading: Icon(
            repo.isPrivate ? Icons.lock_outline : Icons.folder_outlined,
          ),
          title: Text(
            repo.fullName,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: repo.description == null
              ? null
              : Text(
                  repo.description!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
          trailing: _ProviderBadge(provider: repo.gitProvider),
          onTap: () {
            // Navigate to the project's detail screen. `owner/repo`
            // travels as a query parameter because GitHub repo names
            // contain a `/` that go_router would otherwise treat as
            // a path separator. See `app.dart`. `gitProvider` rides
            // alongside so the New-chat FAB downstream can pass the
            // right `git_provider` to StartConversationRequest
            // (T-GL-F9, PRD §3.6 / §4.6).
            //
            // `pushNamed` (NOT `goNamed`): pushing keeps this project list
            // on the navigation stack so the device back button returns
            // here. `goNamed` replaced the stack, which is why Android back
            // closed the app when drilling into a project.
            context.pushNamed(
              ProjectDetailScreen.routeName,
              queryParameters: {
                'repo': repo.fullName,
                'gitProvider': repo.gitProvider,
              },
            );
          },
        );
      },
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemCount: items.length,
    );
  }
}

/// The `[All] [GitHub] [GitLab]` filter row above the search field.
/// The GitLab chip is conditionally rendered — only when the server
/// reports a linked GitLab account in the linked-providers list.
class _ProviderFilterChips extends StatelessWidget {
  const _ProviderFilterChips({
    required this.selected,
    required this.gitlabLinked,
    required this.onSelected,
  });

  final ProjectProviderFilter selected;
  final bool gitlabLinked;
  final ValueChanged<ProjectProviderFilter> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        FilterChip(
          key: const ValueKey('provider-filter-all'),
          label: const Text('All'),
          selected: selected == ProjectProviderFilter.all,
          onSelected: (_) => onSelected(ProjectProviderFilter.all),
        ),
        FilterChip(
          key: const ValueKey('provider-filter-github'),
          label: const Text('GitHub'),
          selected: selected == ProjectProviderFilter.github,
          onSelected: (_) => onSelected(ProjectProviderFilter.github),
        ),
        if (gitlabLinked)
          FilterChip(
            key: const ValueKey('provider-filter-gitlab'),
            label: const Text('GitLab'),
            selected: selected == ProjectProviderFilter.gitlab,
            onSelected: (_) => onSelected(ProjectProviderFilter.gitlab),
          ),
      ],
    );
  }
}

/// Small monochrome `Chip` shown in each row's trailing slot so a user
/// scanning the list can tell which provider each repo lives on.
/// GitHub → onSurface (dark), GitLab → brand orange — matches the
/// `_ProviderAvatar` palette on the Linked Providers screen so the two
/// surfaces feel coherent.
class _ProviderBadge extends StatelessWidget {
  const _ProviderBadge({required this.provider});
  final String provider;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lower = provider.toLowerCase();
    final bg = switch (lower) {
      'gitlab' => const Color(0xFFFC6D26),
      'github' => scheme.onSurface,
      _ => scheme.outline,
    };
    return Chip(
      key: ValueKey('repo-provider-badge-$provider'),
      label: Text(
        provider,
        style: TextStyle(
          color: scheme.surface,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
      backgroundColor: bg,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      side: BorderSide.none,
      padding: const EdgeInsets.symmetric(horizontal: 6),
    );
  }
}

/// Tagged union that bundles "which family-keyed provider should the
/// screen watch + invalidate". Hides the single-provider vs.
/// all-providers branching from the build method.
class _RepoSearchTarget {
  const _RepoSearchTarget._({
    this.singleQuery,
    this.allQuery,
  });

  factory _RepoSearchTarget.single(GitRepositoriesQuery q) =>
      _RepoSearchTarget._(singleQuery: q);
  factory _RepoSearchTarget.all(GitRepositoriesAllProvidersQuery q) =>
      _RepoSearchTarget._(allQuery: q);

  final GitRepositoriesQuery? singleQuery;
  final GitRepositoriesAllProvidersQuery? allQuery;

  ProviderListenable<AsyncValue<GitRepositoriesResult>> get provider =>
      singleQuery != null
          ? gitRepositoriesSearchProvider(singleQuery!)
          : gitRepositoriesAllProvidersSearchProvider(allQuery!);

  void invalidate(WidgetRef ref) {
    if (singleQuery != null) {
      ref.invalidate(gitRepositoriesSearchProvider(singleQuery!));
    } else {
      ref.invalidate(gitRepositoriesAllProvidersSearchProvider(allQuery!));
    }
  }

  Future<GitRepositoriesResult> read(WidgetRef ref) {
    if (singleQuery != null) {
      return ref.read(gitRepositoriesSearchProvider(singleQuery!).future);
    }
    return ref.read(gitRepositoriesAllProvidersSearchProvider(allQuery!).future);
  }
}

class _ProjectsLoading extends StatelessWidget {
  const _ProjectsLoading();
  @override
  Widget build(BuildContext context) {
    return ListView(
      // Inside RefreshIndicator we need *some* scrollable child so the
      // user can pull-to-refresh even while loading. Keep a Center
      // sentinel in the middle so the spinner isn't pinned to the top.
      physics: const AlwaysScrollableScrollPhysics(),
      children: const [
        SizedBox(height: 120),
        Center(child: CircularProgressIndicator()),
        SizedBox(height: 16),
        Center(child: Text('Loading your repositories…')),
      ],
    );
  }
}

class _ProjectsEmpty extends StatelessWidget {
  const _ProjectsEmpty();
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(Icons.search_off,
            size: 64, color: scheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Center(
          child: Text('No repositories found', style: text.titleMedium),
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            'Try a different search term, or pull down to refresh.',
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}

class _ProjectsUnauthorized extends StatelessWidget {
  const _ProjectsUnauthorized();
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(Icons.lock_person_outlined,
            size: 64, color: scheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Center(child: Text('Sign-in required', style: text.titleMedium)),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            "Your session expired. We'll send you back to sign in.",
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}

/// Shown on a **403** from the repo-search endpoint (T-6): the user is
/// signed in (JWT valid) but the server couldn't read this provider's
/// repositories because the provider OAuth token is missing / not
/// connected. Non-alarming copy + a "Reconnect" action that takes the
/// user to Linked Providers to re-run the provider OAuth link — NOT the
/// misleading "session expired" of [_ProjectsUnauthorized].
class _ProjectsProviderNotConnected extends StatelessWidget {
  const _ProjectsProviderNotConnected({required this.provider});

  /// The provider kind the search was scoped to (`github` / `gitlab`),
  /// or `null` when the request omitted the param.
  final String? provider;

  /// Human-readable provider name for the copy/button. Falls back to a
  /// generic phrasing when the kind is unknown/null.
  String get _label {
    switch (provider?.toLowerCase()) {
      case 'github':
        return 'GitHub';
      case 'gitlab':
        return 'GitLab';
      default:
        return 'your provider';
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(Icons.link_off, size: 64, color: scheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Center(
          child: Text("Couldn't read your repositories",
              style: text.titleMedium),
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            "We couldn't read your $_label repositories. "
            'Reconnect $_label to see your projects.',
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 16),
        Center(
          child: FilledButton.tonalIcon(
            key: const ValueKey('projects-reconnect-provider'),
            icon: const Icon(Icons.link),
            label: Text('Reconnect $_label'),
            onPressed: () =>
                context.goNamed(LinkedProvidersScreen.routeName),
          ),
        ),
      ],
    );
  }
}

class _ProjectsError extends StatelessWidget {
  const _ProjectsError({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(Icons.error_outline, size: 64, color: scheme.error),
        const SizedBox(height: 12),
        Center(
          child: Text("Couldn't load repositories", style: text.titleMedium),
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            message,
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 16),
        const Center(child: Text('Pull down to retry.')),
      ],
    );
  }
}
