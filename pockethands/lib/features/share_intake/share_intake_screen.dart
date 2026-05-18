// ShareIntakeScreen — "Pick a chat or start new" surface for an
// inbound OS share intent that carries one or more images (PRD §7.8
// "share sheet target" + M7 tracker line "Share-sheet target for
// images").
//
// Flow:
//   1. Another app (Photos, screenshot toast, browser, etc.) calls
//      the OS share sheet with an `image/*` MIME. The OS routes the
//      intent to PocketHands (Android manifest intent-filter / iOS
//      Share Extension — see `share_intake_service.dart` for the
//      platform-side wiring story).
//   2. [ShareIntakeService] surfaces the image bytes to Dart, the
//      [ShareIntakeListener] (mounted in `app.dart`) stages them in
//      [pendingShareImagesProvider] and pushes the router to
//      [ShareIntakeScreen.routePath].
//   3. This screen renders the staged images at the top so the user
//      sees what's about to be shared, then offers two destinations:
//         - "Pick an existing chat" — a recent-chats list scoped to
//           the active account via `/app-conversations/search`. Tap
//           a row → router goes to that conversation's chat screen
//           and the [pendingShareImagesProvider] entries are drained
//           into the composer's image-attachment slot via the
//           existing `addAttachment` machinery (no new code paths
//           downstream; this is the whole point of reusing
//           [PickedAttachment]).
//         - "Start a new chat" — routes to [ProjectListScreen] so
//           the user can pick a repo. After the NewChatScreen
//           successfully boots the sandbox and navigates the user
//           into the chat, the same composer-drain machinery
//           attaches the staged images.
//   4. Cancelling (back button / "Discard" action) clears
//      [pendingShareImagesProvider] so a later route change can't
//      accidentally re-stage stale images.
//
// Deliberate scope cuts (NOT in this task):
//   - Multi-target share (send the same image to two chats at once).
//     One destination per share invocation; user can re-share.
//   - Non-image share types (text, URL, video). PRD §7.8 scopes
//     this M7 line to images.
//   - In-line image-edit preview (crop / rotate). Out of M7's
//     attachment-quality scope.
//   - "Recently shared to" shortcut row. A polish iter can add a
//     `shared_preferences`-backed list later.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_client.dart';
import '../../core/server/server_config.dart';
import '../../services/image_attachment_service.dart';
import '../conversations/chat_screen.dart';
import '../projects/app_conversation.dart';
import '../projects/app_conversations_service.dart';
import '../projects/project_list_screen.dart';

/// The images staged by the share-intake listener, waiting for the
/// user to pick a destination chat. Drained by either:
///   - [ShareIntakeScreen._sendToConversation] (existing chat) /
///     the chat screen's first build (see [ChatScreen.routePath]
///     consumer in [_drainPendingSharedImages] below), or
///   - [ShareIntakeScreen._cancel] (user discarded the share).
///
/// Kept as a [StateProvider] so multiple call-sites (the intake
/// screen, the chat screen drain effect, future tests) can
/// override / observe it without a custom Notifier.
final pendingShareImagesProvider =
    StateProvider<List<PickedAttachment>>((_) => const <PickedAttachment>[]);

/// The full-screen "what came in via share" surface. Routed at
/// [routePath] by [ShareIntakeListener] when the share-intake
/// service emits a non-empty batch.
class ShareIntakeScreen extends ConsumerStatefulWidget {
  const ShareIntakeScreen({super.key});

  static const String routePath = '/share-intake';
  static const String routeName = 'share-intake';

  @override
  ConsumerState<ShareIntakeScreen> createState() => _ShareIntakeScreenState();
}

class _ShareIntakeScreenState extends ConsumerState<ShareIntakeScreen> {
  Future<AppConversationsResult>? _recentChatsFuture;

  @override
  void initState() {
    super.initState();
    _recentChatsFuture = _loadRecentChats();
  }

  Future<AppConversationsResult> _loadRecentChats() async {
    // We don't have a dedicated "recent chats" endpoint; the
    // `/app-conversations/search` endpoint with no filters is the
    // canonical "list mine" (PRD §4.2). The server scopes the
    // result to the active account via the auth interceptor.
    final service = AppConversationsService(
      dio: ref.read(authenticatedDioProvider),
    );
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    return service.search(baseUrl: baseUrl, limit: 25);
  }

  void _refreshRecentChats() {
    setState(() {
      _recentChatsFuture = _loadRecentChats();
    });
  }

  /// Route to a specific conversation, carrying the staged images
  /// through [pendingShareImagesProvider] so the chat's composer
  /// drains them on first build. We leave the provider populated
  /// here — the [ChatScreen]-side drain effect is responsible for
  /// clearing it once the attachments are committed to the
  /// composer state, so a router glitch (e.g. a redirect) doesn't
  /// lose the images on the way over.
  void _sendToConversation(BuildContext context, AppConversation conv) {
    if (!mounted) return;
    context.goNamed(
      ChatScreen.routeName,
      pathParameters: {'id': conv.id},
    );
  }

  /// Route to the project list so the user can pick a repo and
  /// start a fresh chat. Same drain rules as
  /// [_sendToConversation] — the staged images stay in the
  /// provider until the eventual chat screen consumes them.
  void _startNewChat(BuildContext context) {
    if (!mounted) return;
    context.goNamed(ProjectListScreen.routeName);
  }

  /// User explicitly bailed — clear the staged images and pop back
  /// to the previous route (or the root `/` if the route stack is
  /// empty, e.g. cold-start share intent). We `go('/')` rather
  /// than `goNamed('home')` so test harnesses that don't register
  /// a home route still have a safe destination — the real router
  /// in `app.dart` has the home route mounted at `/` (see
  /// [kHomeRoute] there), so production behaviour is unchanged.
  void _cancel(BuildContext context) {
    ref.read(pendingShareImagesProvider.notifier).state =
        const <PickedAttachment>[];
    if (!mounted) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  @override
  Widget build(BuildContext context) {
    final staged = ref.watch(pendingShareImagesProvider);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Share to PocketHands'),
        leading: IconButton(
          key: const ValueKey('share-intake-cancel'),
          tooltip: 'Discard share',
          icon: const Icon(Icons.close),
          onPressed: () => _cancel(context),
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (staged.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                key: const ValueKey('share-intake-empty'),
                child: Text(
                  'No image to share. The share-sheet handed PocketHands an '
                  'empty payload — discard and try again from the source app.',
                  style: text.bodyMedium
                      ?.copyWith(color: scheme.onSurfaceVariant),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          else
            _StagedImagesStrip(
              key: const ValueKey('share-intake-staged'),
              attachments: staged,
            ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
            child: Text(
              'Send to…',
              style: text.titleSmall,
            ),
          ),
          // "Start a new chat" CTA — always available even if the
          // recent-chats fetch fails (the user can still pick a
          // repo and bootstrap a fresh conversation).
          ListTile(
            key: const ValueKey('share-intake-new-chat'),
            leading: Icon(Icons.add_circle_outline, color: scheme.primary),
            title: const Text('Start a new chat'),
            subtitle: const Text('Pick a repository to begin'),
            enabled: staged.isNotEmpty,
            onTap: staged.isEmpty ? null : () => _startNewChat(context),
          ),
          const Divider(height: 1),
          Expanded(
            child: FutureBuilder<AppConversationsResult>(
              future: _recentChatsFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(
                    key: ValueKey('share-intake-loading'),
                    child: CircularProgressIndicator(),
                  );
                }
                final result = snapshot.data;
                if (result is AppConversationsUnauthorized) {
                  return _RecentChatsPlaceholder(
                    key: const ValueKey('share-intake-unauthorized'),
                    icon: Icons.lock_outline,
                    message:
                        'Your session expired — sign in again to pick an '
                        'existing chat, or tap "Start a new chat" above.',
                  );
                }
                if (result is AppConversationsError) {
                  return _RecentChatsPlaceholder(
                    key: const ValueKey('share-intake-error'),
                    icon: Icons.error_outline,
                    message: result.message,
                    onRetry: _refreshRecentChats,
                  );
                }
                if (result is AppConversationsOk) {
                  if (result.items.isEmpty) {
                    return _RecentChatsPlaceholder(
                      key: const ValueKey('share-intake-no-chats'),
                      icon: Icons.chat_bubble_outline,
                      message:
                          'No existing chats yet. Tap "Start a new chat" '
                          'above to begin.',
                    );
                  }
                  return RefreshIndicator(
                    onRefresh: () async => _refreshRecentChats(),
                    child: ListView.separated(
                      key: const ValueKey('share-intake-chat-list'),
                      itemCount: result.items.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final conv = result.items[i];
                        return ListTile(
                          key: ValueKey('share-intake-chat-${conv.id}'),
                          leading: Icon(Icons.chat_outlined,
                              color: scheme.onSurfaceVariant),
                          title: Text(
                            conv.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: conv.selectedRepository != null
                              ? Text(conv.selectedRepository!,
                                  maxLines: 1, overflow: TextOverflow.ellipsis)
                              : null,
                          enabled: staged.isNotEmpty,
                          onTap: staged.isEmpty
                              ? null
                              : () => _sendToConversation(context, conv),
                        );
                      },
                    ),
                  );
                }
                return const SizedBox.shrink();
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Horizontal strip of staged image previews — one tile per
/// inbound share image. No remove button here (this is the
/// "preview before send" surface, not the composer); the user can
/// cancel the whole share via the app-bar × instead. Once routed
/// into a chat the composer's normal × buttons remove individual
/// images.
class _StagedImagesStrip extends StatelessWidget {
  const _StagedImagesStrip({super.key, required this.attachments});

  final List<PickedAttachment> attachments;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: SizedBox(
        height: 96,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: attachments.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (context, i) {
            final att = attachments[i];
            return ClipRRect(
              key: ValueKey('share-intake-staged-$i'),
              borderRadius: BorderRadius.circular(10),
              child: Container(
                width: 96,
                height: 96,
                color: scheme.surfaceContainerHigh,
                child: Image.memory(
                  att.bytes,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  errorBuilder: (context, error, stack) => Icon(
                    Icons.broken_image_outlined,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Used for the unauthorized / error / empty-chat-list placeholder
/// underneath the "Start a new chat" CTA. Keeps the visual
/// language consistent with ProjectListScreen / ProjectDetailScreen.
class _RecentChatsPlaceholder extends StatelessWidget {
  const _RecentChatsPlaceholder({
    super.key,
    required this.icon,
    required this.message,
    this.onRetry,
  });

  final IconData icon;
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              message,
              style: text.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const ValueKey('share-intake-retry'),
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
                label: const Text('Try again'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
