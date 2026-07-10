// ProjectDetailScreen — "Project home" surface (PRD §7.3).
//
// What this iteration ships:
//   - App bar: `owner/repo` title + back arrow.
//   - "Chats" body: list of conversations filtered by
//     `selected_repository__eq=<full_name>` against
//     `GET /api/v1/app-conversations/search` (PRD §4.2).
//   - Each row shows the title, status pill (Idle / Running /
//     Awaiting input / Paused / Error / Done), model badge if present,
//     and a relative "last update" timestamp.
//   - Loading / empty / error / unauthorized placeholders so the user
//     never sees a half-broken list — matches the ProjectListScreen's
//     placeholder model.
//   - Pull-to-refresh re-runs the query.
//
// Deliberate scope cuts (NOT in this task — explicit per PRD §7.3 and
// the tracker order):
//   - Tabs (Files / Rules / MCP) — separate tracker items.
//   - Branch dropdown — depends on `/git/branches/search`, later task.
//   - FAB "New chat in this project" — depends on NewChatScreen, M4.
//   - Tapping a row opens ChatScreen — ChatScreen is the NEXT tracker
//     item. Until it lands, tapping a row pops a SnackBar with the
//     conversation id so the wiring is testable today.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/cache/app_database.dart';
import '../../core/cache/cache_scope.dart';
import '../../core/server/server_config.dart';
import '../apk_install/apk_build_sheet.dart';
import '../apk_install/install_app_bar_action.dart';
import '../conversations/chat_screen.dart';
import '../conversations/new_chat/open_fresh_chat.dart';
import '../conversations/repo_identity.dart';
import '../ide_chats/external_ide_chat_screen.dart';
import '../ide_chats/ide_chats_service.dart';
import '../local_models/offline_toggle_tile.dart';
import '../settings/project_settings/project_settings_screen.dart';
import '../web_install/background_jobs_provider.dart';
import '../web_install/web_build_sheet.dart';
import 'app_conversation.dart';
import 'app_conversations_service.dart';

/// Source of "now" used to render relative timestamps. Provider-scoped
/// so widget tests can pin it to a fixed value rather than wall-clock.
final projectDetailNowProvider = Provider<DateTime Function()>(
  (_) => DateTime.now,
);

class BackgroundJobIndicator extends ConsumerWidget {
  const BackgroundJobIndicator({
    super.key,
    required this.repoFullName,
    required this.gitProvider,
    this.reopenJob,
  });

  final String repoFullName;
  final String gitProvider;
  final Future<void> Function(BuildContext context, BackgroundJob job)? reopenJob;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountId = ref.watch(activeAccountIdProvider);
    final jobsAsync = ref.watch(
      runningBackgroundJobsForRepoProvider(
        (accountId: accountId, repoFullName: repoFullName),
      ),
    );
    final jobs = jobsAsync.valueOrNull ?? const <BackgroundJob>[];
    if (jobs.isEmpty) return const SizedBox.shrink();

    final job = jobs.first;
    final count = jobs.length;
    final label = count == 1
        ? _jobLabel(job)
        : '$count background jobs running';
    return IconButton(
      key: const ValueKey('background-job-indicator'),
      tooltip: '$label — tap to reopen',
      icon: Badge.count(
        isLabelVisible: count > 1,
        count: count,
        child: const Icon(Icons.cloud_sync_outlined),
      ),
      onPressed: () => (reopenJob ?? _reopen)(context, job),
    );
  }

  String _jobLabel(BackgroundJob job) {
    return switch (job.kind) {
      'apk_build' => 'APK build running in background',
      'web_deploy' => 'Web deploy running in background',
      _ => 'Background job running',
    };
  }

  Future<void> _reopen(BuildContext context, BackgroundJob job) {
    if (job.kind == 'apk_build') {
      return ApkBuildSheet.show(
        context,
        repo: job.repoFullName,
        gitProvider: job.gitProvider,
        ref: job.ref,
        moduleDir: job.moduleDir,
        resumeBuildId: job.jobId,
      );
    }
    return WebBuildSheet.show(
      context,
      repo: job.repoFullName,
      gitProvider: job.gitProvider,
      ref: job.ref,
      moduleDir: job.moduleDir,
      resumeDeployId: job.jobId,
    );
  }
}

class ProjectDetailScreen extends ConsumerWidget {
  const ProjectDetailScreen({
    super.key,
    required this.fullName,
    this.gitProvider = 'github',
  });

  /// `owner/repo` identifier — passed in via the route parameter.
  final String fullName;

  /// Provider hosting [fullName]. Threaded through so the "New chat"
  /// FAB can pass the right `git_provider` to `StartConversationRequest`
  /// (PRD §3.6 / §4.6). Defaults to `'github'` so existing deep links
  /// without the param keep working.
  final String gitProvider;

  /// Route path with the `fullName` parameter. Registered in `app.dart`.
  /// We use a glob (`*` capture) because GitHub repo names contain a
  /// `/` which go_router otherwise treats as a path separator. See
  /// `app.dart` for the matching registration.
  static const String routePath = '/projects/repo';
  static const String routeName = 'project-detail';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final baseUrl = ref.watch(serverConfigProvider).baseUrl;
    final async = ref.watch(
      appConversationsSearchProvider(
        AppConversationsQuery(
          baseUrl: baseUrl,
          selectedRepository: fullName,
        ),
      ),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(
          fullName,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          // GoCode Build & Install APK §3.2/§3.5 (T-IA6) — the Replit-style
          // Install/Open action. Renders nothing unless the server's SOLID
          // detect gate says this repo produces an installable Android APK.
          InstallAppBarAction(fullName: fullName, gitProvider: gitProvider),
          BackgroundJobIndicator(
            repoFullName: fullName,
            gitProvider: gitProvider,
          ),
          // GoCode Project Settings PRD §5.1 — per-project entry point. Opens
          // the Project Settings surface scoped to THIS repo (effective merged
          // view + per-field override affordance). `repo`/`repoLabel` go as
          // query params (the repo name contains a `/`); the screen resolves
          // them to its `repoKey`/`repoLabel`.
          IconButton(
            key: const ValueKey('project-detail-settings-button'),
            icon: const Icon(Icons.tune_outlined),
            tooltip: 'Project settings',
            onPressed: () => GoRouter.of(context).pushNamed(
              ProjectSettingsScreen.routeName,
              queryParameters: {
                'repo': fullName,
                'repoLabel': fullName,
              },
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('project-detail-new-chat-fab'),
        onPressed: () {
          // No middle-man "Start new chat" launcher — drop straight into the
          // live ChatScreen (full composer: voice / photos / docs / send) with
          // the sandbox warming in the background on the repo DEFAULT branch.
          unawaited(openFreshChat(
            ref: ref,
            router: GoRouter.of(context),
            fullName: fullName,
            gitProvider: gitProvider,
          ));
        },
        icon: const Icon(Icons.add),
        label: const Text('New chat'),
      ),
      body: Column(
        children: [
          // Offline-Ask T-L7c — per-project "Make available offline" toggle.
          // Renders nothing when signed out (see OfflineToggleTile).
          OfflineToggleTile(fullName: fullName, gitProvider: gitProvider),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async {
                final query = AppConversationsQuery(
                  baseUrl: baseUrl,
                  selectedRepository: fullName,
                );
                ref.invalidate(appConversationsSearchProvider(query));
                // Wait on the new future so the spinner doesn't disappear
                // instantly.
                await ref.read(appConversationsSearchProvider(query).future);
              },
              child: async.when(
                loading: () => const _ChatsLoading(),
                error: (e, _) => _ChatsError(message: e.toString()),
                data: (result) => _renderResult(context, result),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _renderResult(BuildContext context, AppConversationsResult result) {
    return switch (result) {
      AppConversationsUnauthorized() => const _ChatsUnauthorized(),
      AppConversationsError(:final message) => _ChatsError(message: message),
      AppConversationsOk(:final items) =>
        _renderOk(filterChatsForProject(items, fullName)),
    };
  }

  Widget _renderOk(List<AppConversation> items) {
    // Compute the repo_key for filtering IDE chats.
    final repoIdentity = deriveRepoIdentityFromSelected(
      selectedRepository: fullName,
      gitProvider: gitProvider,
    );
    final repoKey = repoIdentity?.repoKey;

    if (items.isEmpty && repoKey == null) return const _ChatsEmpty();
    return _ChatsAndSyncedIdeChats(
      items: items,
      fullName: fullName,
      repoKey: repoKey,
    );
  }
}

/// Client-side scoping of a project's chat list to ONLY the conversations
/// that actually belong to [fullName].
///
/// Why this exists: the app asks the server for
/// `app-conversations/search?selected_repository__eq=<owner/repo>`, but the
/// OpenHands `search_app_conversation_info` service does NOT implement a
/// `selected_repository__eq` filter (it only honours `title__contains`,
/// `sandbox_id__eq`, and the date filters). So the server silently ignores
/// the param and returns ALL of the user's conversations — which is why the
/// same chats appeared under every project. We keep sending the param (it's
/// the right contract and becomes a server-side optimization once the
/// backend learns to honour it) but defensively re-apply the filter here so
/// the list is correct regardless of server behaviour.
///
/// Rows whose `selectedRepository` is null/blank are EXCLUDED — a chat with
/// no repo association does not belong to any project surface (those are the
/// repo-less Homer/Ralph test conversations the user saw leaking everywhere).
@visibleForTesting
List<AppConversation> filterChatsForProject(
  List<AppConversation> items,
  String fullName,
) {
  final target = fullName.trim();
  if (target.isEmpty) return items;
  return [
    for (final c in items)
      if ((c.selectedRepository?.trim() ?? '') == target) c,
  ];
}

class _ChatsAndSyncedIdeChats extends ConsumerWidget {
  const _ChatsAndSyncedIdeChats({
    required this.items,
    required this.fullName,
    this.repoKey,
  });
  final List<AppConversation> items;

  /// `owner/repo` — threaded through so the per-row "Delete chat" menu
  /// can rebuild the exact [AppConversationsQuery] this screen watches
  /// and invalidate it after a successful delete.
  final String fullName;

  /// Repo key for filtering synced IDE chats. null when repo not resolvable.
  final String? repoKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(projectDetailNowProvider).call();
    final baseUrl = ref.watch(serverConfigProvider).baseUrl;

    // D2.3 — when there are no app conversations for this project, we only
    // want to show the "No chats yet" empty state once we also know the
    // synced IDE chats section is empty (otherwise a project with ONLY
    // synced IDE chats would show a misleading "No chats yet" message right
    // above its synced chats list). Loading/error states are treated as
    // "empty" so the placeholder still renders rather than staying blank.
    final syncedChatsAsync = repoKey == null
        ? const AsyncValue<List<IdeChatSummary>>.data(<IdeChatSummary>[])
        : ref.watch(
            projectSyncedIdeChatsProvider(
              (baseUrl: baseUrl, repoKey: repoKey!),
            ),
          );
    final syncedChatsEmpty = syncedChatsAsync.maybeWhen(
      data: (chats) => chats.isEmpty,
      orElse: () => true,
    );

    // Build the app conversations list.
    final appChatsList = items.isNotEmpty
        ? ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemBuilder: (context, i) {
              final conv = items[i];
              return ListTile(
                key: ValueKey('chat-row-${conv.id}'),
                leading: _StatusDot(status: conv.status),
                title: Text(
                  conv.title,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: _ChatRowSubtitle(conv: conv, now: now),
                trailing: _ProjectChatRowMenu(conv: conv, fullName: fullName),
                onTap: () {
                  GoRouter.of(context).pushNamed(
                    ChatScreen.routeName,
                    pathParameters: {'id': conv.id},
                  );
                },
              );
            },
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemCount: items.length,
          )
        : const SizedBox.shrink();

    // Build synced IDE chats section if repo_key is available.
    final syncedChatsSection = repoKey == null
        ? const SizedBox.shrink()
        : _SyncedIdeChatsList(
            baseUrl: baseUrl,
            repoKey: repoKey!,
          );

    // D2.3 — only fall back to the "No chats yet" empty state once we know
    // BOTH the app conversations list and the synced IDE chats list are
    // empty; otherwise a project with only synced IDE chats would render a
    // misleading empty-state message above its (non-empty) synced section.
    if (items.isEmpty && syncedChatsEmpty) {
      return const _ChatsEmpty();
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        appChatsList,
        syncedChatsSection,
      ],
    );
  }
}

/// Overflow menu on each project-detail chat row. Offers the same
/// user-scoped "Delete chat" action as the Active Runs screen (T-2) so
/// the user can clean up their own conversations from the project home.
/// Deletes are confirmed via a dialog, routed through the auth-gated
/// `DELETE /api/v1/app-conversations/{id}` endpoint (user-scoped
/// server-side — no cross-user delete surface), then the project's
/// conversation query is invalidated so the list reflects server truth.
class _ProjectChatRowMenu extends ConsumerWidget {
  const _ProjectChatRowMenu({required this.conv, required this.fullName});
  final AppConversation conv;
  final String fullName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<String>(
      key: ValueKey('chat-row-menu-${conv.id}'),
      icon: const Icon(Icons.more_vert),
      tooltip: 'Chat actions',
      onSelected: (value) {
        if (value == 'delete') {
          unawaited(_confirmAndDelete(context, ref));
        }
      },
      itemBuilder: (context) => const [
        PopupMenuItem<String>(
          value: 'delete',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.delete_outline),
            title: Text('Delete chat'),
          ),
        ),
      ],
    );
  }

  Future<void> _confirmAndDelete(BuildContext context, WidgetRef ref) async {
    // Capture the messenger before any await so we never touch
    // `context` across an async gap (use_build_context_synchronously).
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete chat?'),
        content: Text(
          '"${conv.title}" will be permanently removed. '
          'This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(appConversationsServiceProvider);
    final result = await service.delete(baseUrl: baseUrl, id: conv.id);
    // Re-fetch the project's chat list regardless of outcome so the row
    // disappears on success and a transient failure still re-syncs the
    // visible list. The query MUST match the one ProjectDetailScreen
    // watches so the invalidate hits the same provider instance.
    ref.invalidate(
      appConversationsSearchProvider(
        AppConversationsQuery(baseUrl: baseUrl, selectedRepository: fullName),
      ),
    );
    final message = switch (result) {
      AppConversationDeleteOk() => 'Chat deleted.',
      AppConversationDeleteUnauthorized() =>
        'Your session expired. Sign in again.',
      AppConversationDeleteError(:final message) => message,
    };
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }
}

class _ChatRowSubtitle extends StatelessWidget {
  const _ChatRowSubtitle({required this.conv, required this.now});
  final AppConversation conv;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    // Build the status + model + time as a single ellipsised text so a long
    // model name (e.g. `openai/cp/claude-opus-4-7`) can never push the row
    // past the right edge and trip Flutter's RenderFlex overflow stripe
    // (the red/yellow diagonal bars seen on the project chat rows). The
    // queued badge, when present, sits AFTER the flexible text and keeps its
    // intrinsic width.
    final buf = StringBuffer(_statusLabel(conv.status));
    if (conv.model != null) buf.write(' · ${conv.model}');
    if (conv.lastUpdatedAt != null) {
      buf.write(' · ${_relativeTime(conv.lastUpdatedAt!, now)}');
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            buf.toString(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.bodySmall?.copyWith(
              color: _statusColor(conv.status, scheme),
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (conv.pendingMessageCount > 0)
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: _QueuedBadge(count: conv.pendingMessageCount),
          ),
      ],
    );
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.status});
  final AppConversationStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = _statusColor(status, scheme);
    return Semantics(
      label: 'Status: ${_statusLabel(status)}',
      child: Container(
        width: 12,
        height: 12,
        margin: const EdgeInsets.only(top: 6),
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
    );
  }
}

class _QueuedBadge extends StatelessWidget {
  const _QueuedBadge({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        '$count queued',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: scheme.onSecondaryContainer,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }
}

String _statusLabel(AppConversationStatus status) {
  switch (status) {
    case AppConversationStatus.idle:
      return 'Idle';
    case AppConversationStatus.running:
      return 'Running';
    case AppConversationStatus.awaitingInput:
      return 'Awaiting input';
    case AppConversationStatus.paused:
      return 'Paused';
    case AppConversationStatus.error:
      return 'Error';
    case AppConversationStatus.done:
      return 'Done';
    case AppConversationStatus.unknown:
      return 'Unknown';
  }
}

Color _statusColor(AppConversationStatus status, ColorScheme scheme) {
  switch (status) {
    case AppConversationStatus.running:
      return Colors.green;
    case AppConversationStatus.awaitingInput:
      return Colors.amber;
    case AppConversationStatus.error:
      return scheme.error;
    case AppConversationStatus.paused:
    case AppConversationStatus.idle:
    case AppConversationStatus.done:
      return scheme.outline;
    case AppConversationStatus.unknown:
      return scheme.outlineVariant;
  }
}

/// Render a coarse "Xm ago" / "Xh ago" / "Xd ago" / `yyyy-MM-dd`
/// timestamp relative to [now]. Deliberately approximate — exact
/// timestamps live on the chat screen.
String _relativeTime(DateTime when, DateTime now) {
  final diff = now.difference(when);
  if (diff.isNegative) return 'just now';
  if (diff.inSeconds < 60) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  final y = when.year.toString().padLeft(4, '0');
  final m = when.month.toString().padLeft(2, '0');
  final d = when.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

/// Synced IDE chats section for a project (filtered by repo_key).
/// Renders nothing (empty) when there are no synced chats for this repo,
/// or when the fetch fails/is unauthorized (fail-safe, non-blocking).
class _SyncedIdeChatsList extends ConsumerWidget {
  const _SyncedIdeChatsList({
    required this.baseUrl,
    required this.repoKey,
  });

  final String baseUrl;
  final String repoKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(
      projectSyncedIdeChatsProvider((baseUrl: baseUrl, repoKey: repoKey)),
    );

    return async.when(
      loading: () => const SizedBox.shrink(),
      error: (_, _) => const SizedBox.shrink(),
      data: (chats) {
        if (chats.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                'Synced IDE chats',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemBuilder: (context, i) {
                final chat = chats[i];
                return ListTile(
                  key: Key('synced-ide-chat-row-${chat.externalChatId}'),
                  leading: const Icon(Icons.forum_outlined),
                  title: Text(
                    chat.title?.trim().isNotEmpty == true
                        ? chat.title!
                        : 'IDE chat',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    chat.messageCount > 0
                        ? '${chat.messageCount} message${chat.messageCount == 1 ? '' : 's'}'
                        : 'No messages',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    GoRouter.of(context).pushNamed(
                      ExternalIdeChatScreen.routeName,
                      pathParameters: {'id': chat.externalChatId},
                    );
                  },
                );
              },
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemCount: chats.length,
            ),
          ],
        );
      },
    );
  }
}

class _ChatsLoading extends StatelessWidget {
  const _ChatsLoading();
  @override
  Widget build(BuildContext context) {
    return ListView(
      // Inside RefreshIndicator we need *some* scrollable child so the
      // user can pull-to-refresh even while loading. Centered spinner
      // so it isn't pinned to the top.
      physics: const AlwaysScrollableScrollPhysics(),
      children: const [
        SizedBox(height: 120),
        Center(child: CircularProgressIndicator()),
        SizedBox(height: 16),
        Center(child: Text('Loading chats…')),
      ],
    );
  }
}

class _ChatsEmpty extends StatelessWidget {
  const _ChatsEmpty();
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(Icons.chat_bubble_outline,
            size: 64, color: scheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Center(child: Text('No chats yet', style: text.titleMedium)),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            'Start your first conversation in this project. '
            'Pull down to refresh once you have.',
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}

class _ChatsUnauthorized extends StatelessWidget {
  const _ChatsUnauthorized();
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

class _ChatsError extends StatelessWidget {
  const _ChatsError({required this.message});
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
        Center(child: Text("Couldn't load chats", style: text.titleMedium)),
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
