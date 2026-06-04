// ExternalIdeChatScreen — the READ-ONLY viewer for an IDE chat synced from the
// user's computer via the optional `@trygocode/sync` companion
// (FUTURE_PRD_IDE_CHAT_LINK). Clearly badged "Read-only · from <Source> on your
// computer"; there is NO composer — this is a continuity/view feature, not a
// live chat (the PRD is explicit that true "resume" is out of scope).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import '../../services/push_notification_service.dart' show sourceLabelFor;
import 'ide_chats_service.dart';

class ExternalIdeChatScreen extends ConsumerStatefulWidget {
  const ExternalIdeChatScreen({super.key, required this.externalChatId});

  static const String routeName = 'ide-chat';
  static const String routePath = '/ide-chat/:id';

  final String externalChatId;

  @override
  ConsumerState<ExternalIdeChatScreen> createState() =>
      _ExternalIdeChatScreenState();
}

class _ExternalIdeChatScreenState extends ConsumerState<ExternalIdeChatScreen> {
  IdeChatDetailResult? _result;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await ref.read(ideChatsServiceProvider).getChat(
          baseUrl: baseUrl,
          externalChatId: widget.externalChatId,
        );
    if (!mounted) return;
    setState(() {
      _result = result;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final detail = result is IdeChatDetailOk ? result.detail : null;
    final sourceLabel =
        detail != null ? (sourceLabelFor(detail.source) ?? 'your IDE') : 'your IDE';

    return Scaffold(
      appBar: AppBar(
        title: Text(detail?.title?.trim().isNotEmpty == true
            ? detail!.title!
            : 'IDE chat'),
        actions: [
          IconButton(
            key: const Key('ide_chat_refresh'),
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _buildBody(context, result, sourceLabel),
    );
  }

  Widget _buildBody(
    BuildContext context,
    IdeChatDetailResult? result,
    String sourceLabel,
  ) {
    if (result is IdeChatDetailNotFound) {
      return _Centered(
        icon: Icons.search_off,
        title: 'Chat not found',
        body: 'This synced chat is no longer available.',
      );
    }
    if (result is IdeChatDetailError) {
      return _Centered(
        icon: Icons.error_outline,
        title: 'Couldn\u2019t load chat',
        body: result.message,
        onRetry: _load,
      );
    }
    if (result is! IdeChatDetailOk) {
      return const SizedBox.shrink();
    }
    final detail = result.detail;
    final theme = Theme.of(context);

    return Column(
      children: [
        // Read-only provenance banner (PRD: "clearly badged read-only").
        Container(
          key: const Key('ide_chat_readonly_banner'),
          width: double.infinity,
          color: theme.colorScheme.secondaryContainer,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.lock_outline,
                  size: 18, color: theme.colorScheme.onSecondaryContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Read-only \u00b7 synced from $sourceLabel on your computer',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: detail.messages.isEmpty
              ? _Centered(
                  icon: Icons.forum_outlined,
                  title: 'No messages',
                  body: 'This chat has no messages yet.',
                )
              : ListView.builder(
                  key: const Key('ide_chat_message_list'),
                  padding: const EdgeInsets.all(12),
                  itemCount: detail.messages.length,
                  itemBuilder: (context, i) =>
                      _MessageBubble(message: detail.messages[i]),
                ),
        ),
      ],
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message});

  final IdeChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isUser = message.role == 'user';
    final align = isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    final bg = isUser
        ? theme.colorScheme.primaryContainer
        : theme.colorScheme.surfaceContainerHighest;
    final fg = isUser
        ? theme.colorScheme.onPrimaryContainer
        : theme.colorScheme.onSurface;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: align,
        children: [
          Text(
            _roleLabel(message.role),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Container(
            constraints: const BoxConstraints(maxWidth: 560),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(12),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            // Render the verbatim markdown as selectable text. (We deliberately
            // do not depend on a markdown widget here to keep the viewer
            // dependency-light; the content is preserved verbatim.)
            child: SelectableText(
              message.content,
              style: theme.textTheme.bodyMedium?.copyWith(color: fg),
            ),
          ),
        ],
      ),
    );
  }

  static String _roleLabel(String role) {
    switch (role) {
      case 'user':
        return 'You';
      case 'assistant':
        return 'Assistant';
      case 'system':
        return 'System';
      case 'tool':
        return 'Tool';
      default:
        return role;
    }
  }
}

class _Centered extends StatelessWidget {
  const _Centered({
    required this.icon,
    required this.title,
    required this.body,
    this.onRetry,
  });

  final IconData icon;
  final String title;
  final String body;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(body,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                )),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              FilledButton.tonal(onPressed: onRetry, child: const Text('Retry')),
            ],
          ],
        ),
      ),
    );
  }
}
