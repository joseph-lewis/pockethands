// IdeChatsListScreen — lists the IDE chats synced from the user's computer via
// the optional `@trygocode/sync` companion (FUTURE_PRD_IDE_CHAT_LINK). Each row
// opens the read-only [ExternalIdeChatScreen]. When sync is OFF (the default)
// or nothing has synced yet, an explainer + a deep-link to the opt-in toggle is
// shown instead of an empty list.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/server/server_config.dart';
import '../../services/push_notification_service.dart' show sourceLabelFor;
import 'external_ide_chat_screen.dart';
import 'ide_chats_service.dart';

class IdeChatsListScreen extends ConsumerStatefulWidget {
  const IdeChatsListScreen({super.key});

  static const String routeName = 'ide-chats';
  static const String routePath = '/ide-chats';

  @override
  ConsumerState<IdeChatsListScreen> createState() => _IdeChatsListScreenState();
}

class _IdeChatsListScreenState extends ConsumerState<IdeChatsListScreen> {
  IdeChatsListResult? _result;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result =
        await ref.read(ideChatsServiceProvider).listChats(baseUrl: baseUrl);
    if (!mounted) return;
    setState(() {
      _result = result;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('IDE chats'),
        actions: [
          IconButton(
            key: const Key('ide_chats_refresh'),
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(onRefresh: _load, child: _buildBody(context)),
    );
  }

  Widget _buildBody(BuildContext context) {
    final result = _result;
    final theme = Theme.of(context);

    if (result is IdeChatsListUnauthorized) {
      return _scrollableMessage(
        icon: Icons.lock_outline,
        title: 'Sign in required',
        body: 'Sign in to view chats synced from your computer.',
      );
    }
    if (result is IdeChatsListError) {
      return _scrollableMessage(
        icon: Icons.error_outline,
        title: 'Couldn\u2019t load IDE chats',
        body: result.message,
        onRetry: _load,
      );
    }
    if (result is! IdeChatsListOk || result.chats.isEmpty) {
      return _scrollableMessage(
        icon: Icons.sync,
        title: 'No synced chats yet',
        body: 'Turn on "Sync my IDE chat" and install @trygocode/sync on your '
            'computer to see your current Cursor / Claude Code / OpenCode '
            'conversation here.',
      );
    }

    final chats = result.chats;
    return ListView.separated(
      key: const Key('ide_chats_list'),
      itemCount: chats.length,
      separatorBuilder: (context, index) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final c = chats[i];
        final label = sourceLabelFor(c.source) ?? c.source;
        final title = c.title?.trim().isNotEmpty == true
            ? c.title!
            : (c.project?.trim().isNotEmpty == true
                ? '$label \u00b7 ${c.project!.trim()}'
                : '$label chat');
        return ListTile(
          key: Key('ide_chat_row_${c.externalChatId}'),
          leading: const Icon(Icons.forum_outlined),
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '$label \u00b7 ${c.messageCount} message${c.messageCount == 1 ? '' : 's'}',
            style: theme.textTheme.bodySmall,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => context.pushNamed(
            ExternalIdeChatScreen.routeName,
            pathParameters: {'id': c.externalChatId},
          ),
        );
      },
    );
  }

  Widget _scrollableMessage({
    required IconData icon,
    required String title,
    required String body,
    VoidCallback? onRetry,
  }) {
    final theme = Theme.of(context);
    return ListView(
      children: [
        const SizedBox(height: 80),
        Icon(icon, size: 48, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Center(child: Text(title, style: theme.textTheme.titleMedium)),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            body,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        if (onRetry != null) ...[
          const SizedBox(height: 16),
          Center(
            child: FilledButton.tonal(
              onPressed: onRetry,
              child: const Text('Retry'),
            ),
          ),
        ],
      ],
    );
  }
}
