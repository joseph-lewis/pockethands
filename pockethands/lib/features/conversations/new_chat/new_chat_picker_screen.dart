// New-chat picker page (GOCODE_CHAT_HOME_UX §2.5 / deliverable 5).
//
// Reached by tapping the Home "New chat" button (HomeNewChatButton, §2.4).
// Starting a chat today forces the user to drill into a project first; this
// page is the dedicated surface for "what do I start a chat under?".
//
// Layout (top → bottom, §2.5):
//   1. A search bar at the top that filters the project list below.
//   2. A "New Project" row that ALWAYS stays visible — even when the search
//      filter matches no project (it is never filtered out).
//   3. The user's projects, sorted MOST-RECENTLY-CHANGED, reusing the exact
//      same recency logic as the home projects section (`sortReposByRecency`
//      in home_body.dart) so the two surfaces always agree on order.
//
// Scope note: project rows TAP → "open a new chat under that project" via the
// existing [NewChatScreen] (carrying `repo` + `gitProvider`), which owns the
// branch picker (`showNewChatBranchPicker`) — so "branch picker works" comes
// for free by reusing that flow rather than duplicating it (§2.5 / §3 rule:
// reuse existing new-chat path). The always-visible "New Project" row TAP enters
// the LOCAL-FIRST flow (§2.6) by going STRAIGHT to a working [ChatScreen] with
// a no-repo handoff — the sandbox warms in the background and is `git init`-ed
// once READY; no intermediate landing page.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/server/server_config.dart';
import '../../home/home_body.dart'
    show homeLinkedProviderKinds, kHomeRecentChatsLimit, sortReposByRecency;
import '../../projects/app_conversation.dart';
import '../../projects/app_conversations_service.dart';
import '../../projects/git_repositories_service.dart';
import '../../projects/repository.dart';
import '../../settings/linked_providers/linked_providers_controller.dart';
import '../chat_screen.dart';
import 'new_chat_screen.dart' show NewChatHandoff;
import 'sandbox_warmup_controller.dart';

/// The page opened from the Home "New chat" button. A pushed go_router
/// route (registered in `app.dart`) so the device/app back button returns
/// to Home.
class NewChatPickerScreen extends ConsumerWidget {
  const NewChatPickerScreen({super.key});

  /// go_router route name (used by `context.pushNamed`).
  static const String routeName = 'new-chat-picker';

  /// go_router route path. Sits under the top-level routes in `app.dart`.
  static const String routePath = '/new-chat-picker';

  /// Stable key for widget tests / navigation assertions.
  static const screenKey = ValueKey('new-chat-picker-screen');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final baseUrl = ref.watch(serverConfigProvider).baseUrl;

    // Recent chats across ALL projects — needed only to drive the recency
    // sort (a repo with a recent chat floats to the top). Same query the home
    // body uses so the timelines match.
    final chatsAsync = ref.watch(appConversationsSearchProvider(
      AppConversationsQuery(baseUrl: baseUrl, limit: kHomeRecentChatsLimit),
    ));

    // Projects: fan out across every linked provider (GitHub + GitLab). Gate
    // the repo fetch on the linked-providers list having resolved, exactly as
    // the home body does, so GitLab repos don't get dropped on first paint.
    final linkedAsync = ref.watch(linkedProvidersControllerProvider);
    final reposQuery = GitRepositoriesAllProvidersQuery(
      baseUrl: baseUrl,
      providers: homeLinkedProviderKinds(ref),
    );
    final AsyncValue<GitRepositoriesResult> reposAsync =
        linkedAsync.isLoading && !linkedAsync.hasValue
            ? const AsyncValue<GitRepositoriesResult>.loading()
            : ref.watch(gitRepositoriesAllProvidersSearchProvider(reposQuery));

    final repos = _reposFrom(reposAsync);
    final chats = _chatsFrom(chatsAsync);
    // Reuse the home recency sort (§2.5 acceptance: "Project sort matches the
    // home page's recency ordering").
    final orderedRepos = sortReposByRecency(repos, chats);
    final reposLoading = reposAsync.isLoading && !reposAsync.hasValue;

    return Scaffold(
      key: screenKey,
      appBar: AppBar(title: const Text('New chat')),
      body: NewChatPickerView(
        projects: orderedRepos,
        loading: reposLoading,
        onSelectProject: (repo) => _openNewChatUnder(context, ref, repo),
        onNewProject: () => _enterLocalFirstFlow(context, ref),
      ),
    );
  }

  /// Enter the LOCAL-FIRST new-project flow (§2.6) — straight into the chat, no
  /// intermediate landing page.
  ///
  /// Pre-mints the conversation id, kicks the BACKGROUND sandbox warmup with NO
  /// repository (the sandbox boots empty), then `pushReplacement`s to the real
  /// [ChatScreen] carrying a local-first [NewChatHandoff] (`repository == null`).
  /// The chat `git init`s the sandbox once it reports READY (PRD §2.6). The
  /// composer (text / voice / attachments) is usable immediately; a top "warming
  /// up" pill shows while the empty sandbox boots, and the first send is held +
  /// flushed on READY. `pushReplacement` so the device back button returns to
  /// the picker, not a transient launcher.
  static void _enterLocalFirstFlow(BuildContext context, WidgetRef ref) {
    final conversationId = generateConversationUuidV4();
    ref
        .read(sandboxWarmupControllerProvider(conversationId).notifier)
        .warmUp(
          conversationId: conversationId,
          // No repository → local-first; the sandbox boots empty.
          selectedRepository: null,
          gitProvider: 'github',
        );
    GoRouter.of(context).pushReplacementNamed(
      ChatScreen.routeName,
      pathParameters: {'id': conversationId},
      extra: const NewChatHandoff(
        // Null repository is the local-first signal (see NewChatHandoff).
        repository: null,
        gitProvider: 'github',
      ),
    );
  }

  /// Open a new chat under [repo] — straight into the chat, skipping the
  /// per-repo launcher form.
  ///
  /// Mirrors the local-first path: pre-mint the id, kick background warmup for
  /// [repo] (default branch — the chat's own branch chip lets the user change
  /// it), then `pushReplacement` to the real [ChatScreen] with a repo-carrying
  /// [NewChatHandoff]. The chat surfaces the warmup pill until READY and holds
  /// the first send. `pushReplacement` so back returns to the picker.
  static void _openNewChatUnder(
      BuildContext context, WidgetRef ref, Repository repo) {
    final conversationId = generateConversationUuidV4();
    ref.read(sandboxWarmupControllerProvider(conversationId).notifier).warmUp(
          conversationId: conversationId,
          selectedRepository: repo.fullName,
          gitProvider: repo.gitProvider,
        );
    GoRouter.of(context).pushReplacementNamed(
      ChatScreen.routeName,
      pathParameters: {'id': conversationId},
      extra: NewChatHandoff(
        repository: repo.fullName,
        gitProvider: repo.gitProvider,
      ),
    );
  }

  static List<Repository> _reposFrom(AsyncValue<GitRepositoriesResult> async) {
    final r = async.valueOrNull;
    if (r is GitRepositoriesOk) return r.items;
    return const <Repository>[];
  }

  static List<AppConversation> _chatsFrom(
      AsyncValue<AppConversationsResult> async) {
    final r = async.valueOrNull;
    if (r is AppConversationsOk) return r.items;
    return const <AppConversation>[];
  }
}

/// Presentational body of the picker (GOCODE_CHAT_HOME_UX §2.5).
///
/// Pure with respect to data: given the already-recency-sorted [projects], it
/// renders the search bar, the always-visible "New Project" row, and the
/// filtered project list. It owns only the local search text. Split out from
/// [NewChatPickerScreen] so the layout can be widget-tested without a
/// `ProviderScope`.
class NewChatPickerView extends StatefulWidget {
  const NewChatPickerView({
    super.key,
    required this.projects,
    this.loading = false,
    this.onSelectProject,
    this.onNewProject,
  });

  /// Projects already sorted most-recently-changed (see [sortReposByRecency]).
  final List<Repository> projects;

  /// True while the first projects fetch is in flight (nothing cached yet).
  final bool loading;

  /// Invoked with the tapped project when the user picks a project row. The
  /// screen supplies a handler that opens a new chat under that project by going
  /// straight to [ChatScreen] (warmup in the background). Optional so the pure
  /// view can be widget-tested without a router; a null handler makes rows inert.
  final void Function(Repository repo)? onSelectProject;

  /// Invoked when the user taps the always-visible "New Project" row. The screen
  /// supplies a handler that enters the local-first flow (§2.6) by opening a new
  /// [ChatScreen] directly with a no-repo handoff. Optional so the pure view can
  /// be widget-tested without a router; a null handler makes the row inert.
  final VoidCallback? onNewProject;

  /// Stable key for the search field.
  static const searchFieldKey = ValueKey('new-chat-picker-search');

  /// Stable key for the always-visible "New Project" row.
  static const newProjectRowKey = ValueKey('new-chat-picker-new-project');

  @override
  State<NewChatPickerView> createState() => _NewChatPickerViewState();
}

class _NewChatPickerViewState extends State<NewChatPickerView> {
  final TextEditingController _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    setState(() => _query = value);
  }

  /// Case-insensitive substring filter on the repo's full name. The
  /// "New Project" row is rendered separately and is NEVER filtered out.
  List<Repository> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return widget.projects;
    return widget.projects
        .where((r) => r.fullName.toLowerCase().contains(q))
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filtered;
    final showEmptyHint =
        !widget.loading && filtered.isEmpty && _query.trim().isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            key: NewChatPickerView.searchFieldKey,
            controller: _controller,
            onChanged: _onQueryChanged,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Search projects',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            children: [
              // ALWAYS visible — never filtered out by search (§2.5).
              _NewProjectRow(onTap: widget.onNewProject),
              const Divider(height: 1),
              if (widget.loading && widget.projects.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (showEmptyHint)
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 24, 16, 24),
                  child: Text(
                    'No matching projects.',
                    textAlign: TextAlign.center,
                  ),
                )
              else
                for (final repo in filtered)
                  _PickerProjectRow(
                    repo: repo,
                    onTap: widget.onSelectProject == null
                        ? null
                        : () => widget.onSelectProject!(repo),
                  ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The always-visible "New Project" row at the top of the project list. Tapping
/// it enters the local-first flow (§2.6) via [onTap] (the screen opens a new
/// [ChatScreen] directly with a no-repo handoff). A null [onTap] leaves the row
/// inert (used by the pure-view widget tests).
class _NewProjectRow extends StatelessWidget {
  const _NewProjectRow({this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: NewChatPickerView.newProjectRowKey,
      onTap: onTap,
      leading: Icon(Icons.add_circle_outline, color: scheme.primary),
      title: Text(
        'New Project',
        style: TextStyle(
          fontWeight: FontWeight.w600,
          color: scheme.primary,
        ),
      ),
      subtitle: const Text('Start a fresh project with a local repo'),
    );
  }
}

/// A single project row in the picker. Mirrors the home `_ProjectRow` styling
/// (icon + full name + provider) for visual coherence. Tapping it opens a new
/// chat under this project via [onTap] (the screen routes to [NewChatScreen],
/// which owns the branch picker).
class _PickerProjectRow extends StatelessWidget {
  const _PickerProjectRow({required this.repo, this.onTap});
  final Repository repo;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: ValueKey('new-chat-picker-project-${repo.fullName}'),
      onTap: onTap,
      leading: Icon(
        repo.isPrivate ? Icons.lock_outline : Icons.folder_outlined,
        color: scheme.onSurfaceVariant,
      ),
      title: Text(
        repo.fullName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: repo.description == null
          ? null
          : Text(
              repo.description!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
      trailing: _PickerProviderBadge(provider: repo.gitProvider),
    );
  }
}

/// Compact provider badge — mirrors the home `_ProviderBadge` so the picker
/// and home projects feel coherent.
class _PickerProviderBadge extends StatelessWidget {
  const _PickerProviderBadge({required this.provider});
  final String provider;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = switch (provider.toLowerCase()) {
      'gitlab' => const Color(0xFFFC6D26),
      'github' => scheme.onSurface,
      _ => scheme.outline,
    };
    return Chip(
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
