// Per-project auto-push overrides screen
// (GOCODE_NOTIFY_ENHANCEMENT PRD §5.2 item 2 / T-A5).
//
// Lists the user's per-repo override rows (`GET /notify/settings/projects`):
// repos the CLI has touched, each carrying ONLY the subset of §3.4 keys that
// differ from the global blob (most commonly `auto_push.enabled` +
// `auto_push.default_branch`). The user can:
//   • tap a row → edit that repo's auto-push enabled flag + push branch
//     (`PUT /notify/settings/projects/{repo_key}` with a PARTIAL overrides diff),
//   • remove a row → revert that repo to the global settings
//     (`DELETE /notify/settings/projects/{repo_key}`).
//
// This screen does NOT add a brand-new override from scratch: a fresh override
// needs a stable `repo_key` (§2.5) that only the dev machine (CLI) or the chat
// branch chip (T-A7) can supply. Here we manage the repos the server already
// knows about. Per-user isolation is enforced server-side via the JWT on
// [authenticatedDioProvider]; the client never supplies a `user_id` (§0.4).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import 'notify_settings.dart';
import 'notify_settings_service.dart';

enum _Status { loading, ready, error }

class NotifyProjectOverridesScreen extends ConsumerStatefulWidget {
  const NotifyProjectOverridesScreen({super.key});

  static const String routePath = '/settings/notify/projects';
  static const String routeName = 'notifyProjectOverrides';

  @override
  ConsumerState<NotifyProjectOverridesScreen> createState() =>
      _NotifyProjectOverridesScreenState();
}

class _NotifyProjectOverridesScreenState
    extends ConsumerState<NotifyProjectOverridesScreen> {
  _Status _status = _Status.loading;
  List<NotifyProjectOverride> _overrides = const [];
  String? _errorMessage;

  /// Repo keys currently mid-write (edit save or remove) — disables the row and
  /// shows a spinner so a double-tap can't fire two requests.
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _status = _Status.loading;
      _errorMessage = null;
    });
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await ref
        .read(notifySettingsServiceProvider)
        .listProjectOverrides(baseUrl: baseUrl);
    if (!mounted) return;
    switch (result) {
      case ProjectOverridesLoadOk(:final overrides):
        setState(() {
          _overrides = overrides;
          _status = _Status.ready;
        });
      case ProjectOverridesLoadUnauthorized():
        setState(() {
          _status = _Status.error;
          _errorMessage = 'Your session has expired. Please sign in again.';
        });
      case ProjectOverridesLoadError(:final message):
        setState(() {
          _status = _Status.error;
          _errorMessage = message;
        });
    }
  }

  Future<void> _edit(NotifyProjectOverride override) async {
    final edit = await showModalBottomSheet<_OverrideEdit>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _ProjectOverrideEditor(entry: override),
    );
    if (edit == null || !mounted) return;

    final branch = edit.branch.trim();
    final overrides = <String, dynamic>{
      'auto_push': <String, dynamic>{
        'enabled': edit.enabled,
        'default_branch': branch.isEmpty ? null : branch,
      },
    };

    setState(() => _busy.add(override.repoKey));
    final messenger = ScaffoldMessenger.of(context);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await ref.read(notifySettingsServiceProvider).putProjectOverride(
          baseUrl: baseUrl,
          repoKey: override.repoKey,
          overrides: overrides,
          repoLabel: override.repoLabel,
        );
    if (!mounted) return;
    setState(() => _busy.remove(override.repoKey));

    switch (result) {
      case ProjectOverrideWriteOk(:final override):
        setState(() {
          _overrides = [
            for (final o in _overrides)
              if (o.repoKey == override.repoKey) override else o,
          ];
        });
        messenger.showSnackBar(
          SnackBar(content: Text('Updated ${override.repoLabel}')),
        );
      case ProjectOverrideWriteUnauthorized():
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Your session has expired. Please sign in again.'),
          ),
        );
      case ProjectOverrideWriteError(:final message):
        messenger.showSnackBar(
          SnackBar(content: Text('Could not save: $message')),
        );
    }
  }

  Future<void> _remove(NotifyProjectOverride override) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('notify-override-remove-dialog'),
        title: const Text('Remove override?'),
        content: Text(
          '"${override.repoLabel}" will fall back to your global Notify '
          'settings. You can set a new override any time.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('notify-override-remove-cancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('notify-override-remove-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy.add(override.repoKey));
    final messenger = ScaffoldMessenger.of(context);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await ref
        .read(notifySettingsServiceProvider)
        .deleteProjectOverride(baseUrl: baseUrl, repoKey: override.repoKey);
    if (!mounted) return;
    setState(() => _busy.remove(override.repoKey));

    switch (result) {
      case ProjectOverrideDeleteOk():
        setState(() {
          _overrides = [
            for (final o in _overrides)
              if (o.repoKey != override.repoKey) o,
          ];
        });
        messenger.showSnackBar(
          SnackBar(content: Text('Removed override for ${override.repoLabel}')),
        );
      case ProjectOverrideDeleteUnauthorized():
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Your session has expired. Please sign in again.'),
          ),
        );
      case ProjectOverrideDeleteError(:final message):
        messenger.showSnackBar(
          SnackBar(content: Text('Could not remove: $message')),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Per-project overrides')),
      body: SafeArea(
        child: switch (_status) {
          _Status.loading => const Center(child: CircularProgressIndicator()),
          _Status.error => _ErrorBody(
              message: _errorMessage ?? 'Something went wrong.',
              onRetry: _load,
            ),
          _Status.ready when _overrides.isEmpty => const _EmptyBody(),
          _Status.ready => RefreshIndicator(
              onRefresh: _load,
              child: ListView.separated(
                key: const ValueKey('notify-overrides-list'),
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: _overrides.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final override = _overrides[index];
                  return _OverrideRow(
                    entry: override,
                    busy: _busy.contains(override.repoKey),
                    onEdit: () => _edit(override),
                    onRemove: () => _remove(override),
                  );
                },
              ),
            ),
        },
      ),
    );
  }
}

/// One per-repo override row: the friendly label + a one-line summary of how it
/// differs from the global blob, an edit affordance (tap the row) and a remove
/// button (revert to global).
class _OverrideRow extends StatelessWidget {
  const _OverrideRow({
    required this.entry,
    required this.busy,
    required this.onEdit,
    required this.onRemove,
  });

  final NotifyProjectOverride entry;
  final bool busy;
  final VoidCallback onEdit;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      key: ValueKey('notify-override-${entry.repoKey}'),
      leading: const Icon(Icons.folder_outlined),
      title: Text(entry.repoLabel.isEmpty ? entry.repoKey : entry.repoLabel),
      subtitle: Text(_summary(), style: theme.textTheme.bodySmall),
      onTap: busy ? null : onEdit,
      trailing: busy
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : IconButton(
              key: ValueKey('notify-override-remove-${entry.repoKey}'),
              tooltip: 'Remove override',
              icon: Icon(Icons.delete_outline, color: theme.colorScheme.error),
              onPressed: onRemove,
            ),
    );
  }

  /// Summarise the override against the global blob. Only the keys this repo
  /// actually overrides are mentioned (the rest inherit the global value).
  String _summary() {
    final parts = <String>[];
    final enabled = entry.autoPushEnabled;
    if (enabled != null) {
      parts.add(enabled ? 'Auto-push on' : 'Auto-push off');
    }
    final branch = entry.branch;
    if (branch != null) parts.add('Branch: $branch');
    if (parts.isEmpty) return 'Inherits global settings';
    return parts.join(' · ');
  }
}

/// Result of the override editor sheet — the two fields the per-project UI edits.
class _OverrideEdit {
  const _OverrideEdit({required this.enabled, required this.branch});
  final bool enabled;
  final String branch;
}

/// Bottom-sheet editor for one repo's override. A [StatefulWidget] so it owns
/// and disposes its own [TextEditingController] (disposing inline after the
/// sheet pops races the exit animation and corrupts the focus scope —
/// guardrail 2026-06-03).
class _ProjectOverrideEditor extends StatefulWidget {
  const _ProjectOverrideEditor({required this.entry});
  final NotifyProjectOverride entry;

  @override
  State<_ProjectOverrideEditor> createState() => _ProjectOverrideEditorState();
}

class _ProjectOverrideEditorState extends State<_ProjectOverrideEditor> {
  late bool _enabled = widget.entry.autoPushEnabled ?? false;
  late final TextEditingController _branch =
      TextEditingController(text: widget.entry.branch ?? '');

  @override
  void dispose() {
    _branch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = widget.entry.repoLabel.isEmpty
        ? widget.entry.repoKey
        : widget.entry.repoLabel;
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Override the global auto-push settings just for this repo.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            key: const ValueKey('notify-override-enabled-switch'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Auto-push for this repo'),
            value: _enabled,
            onChanged: (v) => setState(() => _enabled = v),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('notify-override-branch-field'),
            controller: _branch,
            decoration: const InputDecoration(
              labelText: 'Push branch (blank = current branch)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              TextButton(
                key: const ValueKey('notify-override-cancel'),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
              const Spacer(),
              FilledButton(
                key: const ValueKey('notify-override-save'),
                onPressed: () => Navigator.of(context).pop(
                  _OverrideEdit(enabled: _enabled, branch: _branch.text),
                ),
                child: const Text('Save'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EmptyBody extends StatelessWidget {
  const _EmptyBody();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.folder_off_outlined,
              size: 56,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text(
              'No per-project overrides',
              key: const ValueKey('notify-overrides-empty'),
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Every repo uses your global Notify settings. Set a per-repo '
              'override from your dev machine (gocode-notify config --repo) or '
              'from the branch chip in a chat.',
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBody extends StatelessWidget {
  const _ErrorBody({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 48, color: theme.colorScheme.error),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              key: const ValueKey('notify-overrides-retry'),
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}
