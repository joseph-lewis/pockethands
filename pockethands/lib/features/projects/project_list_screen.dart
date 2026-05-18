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
//   - Tap-through to ProjectDetailScreen — that screen is the next
//     tracker item, not this one. Tapping a row pops a SnackBar with
//     the selected `full_name` so the wiring is testable today.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import 'git_repositories_service.dart';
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

class ProjectListScreen extends ConsumerStatefulWidget {
  const ProjectListScreen({super.key});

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
    final async = ref.watch(
      gitRepositoriesSearchProvider(
        GitRepositoriesQuery(baseUrl: baseUrl, query: query),
      ),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Projects'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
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
                ref.invalidate(gitRepositoriesSearchProvider(
                  GitRepositoriesQuery(baseUrl: baseUrl, query: query),
                ));
                // Give the new future a moment to settle so the
                // refresh spinner doesn't disappear instantly.
                await ref.read(
                  gitRepositoriesSearchProvider(
                    GitRepositoriesQuery(baseUrl: baseUrl, query: query),
                  ).future,
                );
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

  Widget _renderResult(BuildContext context, GitRepositoriesResult result) {
    return switch (result) {
      GitRepositoriesUnauthorized() => const _ProjectsUnauthorized(),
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
          trailing: const Icon(Icons.chevron_right),
          onTap: () {
            // Until ProjectDetailScreen lands (next tracker item) we
            // surface the selection via a SnackBar — keeps the row
            // tappable + testable without committing to a route shape.
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Selected ${repo.fullName}'),
                duration: const Duration(seconds: 2),
              ),
            );
          },
        );
      },
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemCount: items.length,
    );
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
