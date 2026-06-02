// The sleek, first-class GoCode Notify settings surface
// (GOCODE_NOTIFY_ENHANCEMENT PRD §5.2 / T-A3).
//
// This iteration (T-A3) builds the TOP of the single-scroll screen:
//   1. Status header card  — server health dot + "Send test push" button.
//   2. Auto-push to git     — the headline new feature: a master switch with a
//      first-enable confirmation dialog (PRD §0.5 conservative posture), a
//      default-branch picker, the branch guard ("allow main/master") with a
//      warning subtitle, and the commit-message-mode picker.
//
// What-gets-notified + quiet-hours (T-A4), connected-machines + per-project
// overrides (T-A5), discoverability/route registration (T-A6), and the chat
// branch chip (T-A7) land in later tasks — the screen is intentionally left
// open for those groups to slot in below the auto-push section.
//
// All state flows through [NotifySettingsController] (T-A2): every toggle is an
// OPTIMISTIC + REVERT partial PUT, so the UI feels instant and never lies about
// the stored value. The screen never supplies a `user_id` (per-user isolation,
// PRD §0.4). Reuse the app's Material 3 primitives (`SwitchListTile`,
// `ListTile`, `showModalBottomSheet`) — no new design system (PRD §5).

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import '../../../core/auth/auth_controller.dart';
import '../../../core/server/server_config.dart';
import '../../../services/push_notification_service.dart';
import 'notify_settings.dart';
import 'notify_settings_controller.dart';

/// The GoCode Notify settings screen (PRD §5.2). Built incrementally across
/// T-A3..T-A7; this file owns the status header + auto-push group.
class NotifySettingsScreen extends ConsumerStatefulWidget {
  const NotifySettingsScreen({super.key});

  static const String routePath = '/settings/notify';
  static const String routeName = 'notifySettings';

  @override
  ConsumerState<NotifySettingsScreen> createState() =>
      _NotifySettingsScreenState();
}

class _NotifySettingsScreenState extends ConsumerState<NotifySettingsScreen> {
  @override
  void initState() {
    super.initState();
    // Defer the first load to after the first frame so the controller's state
    // change doesn't fire during build (same pattern as connected_agents).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(notifySettingsControllerProvider.notifier).refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(notifySettingsControllerProvider);
    final controller = ref.read(notifySettingsControllerProvider.notifier);

    return Scaffold(
      appBar: AppBar(title: const Text('GoCode Notify')),
      body: state.isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: () => controller.refresh(),
              child: ListView(
                key: const ValueKey('notify-settings-list'),
                padding: const EdgeInsets.only(bottom: 32),
                children: [
                  _StatusHeaderCard(state: state),
                  if (state.saving)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: LinearProgressIndicator(
                        key: ValueKey('notify-saving-indicator'),
                      ),
                    ),
                  const _SectionHeader('Auto-push to git'),
                  _AutoPushGroup(state: state, controller: controller),
                  if (state.unauthorized || state.lastError != null)
                    _MessageBanner(
                      message: state.unauthorized
                          ? 'Your session expired. Please sign in again.'
                          : state.lastError!,
                    ),
                  if (state.updatedBy.isNotEmpty) _ChangedFromFooter(state: state),
                ],
              ),
            ),
    );
  }
}

// --------------------------------------------------------------------------
// 1. Status header
// --------------------------------------------------------------------------

/// Health of the Notify connection, derived from the controller's load/save
/// state. Drives the coloured dot + label in the status card.
enum _Health { ok, warning, error }

/// Status header card (PRD §5.2 item 1): a health dot + a one-line status and a
/// prominent "Send test push" button. The paired-machine count and push
/// permission live in later groups (T-A5); here the dot reflects whether the
/// server accepted the last settings read/write.
class _StatusHeaderCard extends StatelessWidget {
  const _StatusHeaderCard({required this.state});

  final NotifySettingsState state;

  _Health get _health {
    if (state.unauthorized) return _Health.error;
    if (state.lastError != null) return _Health.warning;
    return _Health.ok;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (color, label) = switch (_health) {
      _Health.ok => (Colors.green, 'Connected to GoCode'),
      _Health.warning => (Colors.amber, 'Can’t reach GoCode right now'),
      _Health.error => (theme.colorScheme.error, 'Session expired — sign in'),
    };

    return Card(
      key: const ValueKey('notify-status-card'),
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  key: const ValueKey('notify-health-dot'),
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(label, style: theme.textTheme.titleMedium),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Phone notifications when your coding agents finish — free.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            const _SendTestPushButton(),
          ],
        ),
      ),
    );
  }
}

/// "Send test push" — fires the existing end-to-end push test
/// (`POST /api/v1/push/device-tokens/test`) to every device registered for the
/// account and reports the outcome in a SnackBar. Mirrors the settings-hub
/// `_SendTestPushRow` flow (PRD §5.2: "reuse the test-push flow").
class _SendTestPushButton extends ConsumerStatefulWidget {
  const _SendTestPushButton();

  @override
  ConsumerState<_SendTestPushButton> createState() =>
      _SendTestPushButtonState();
}

class _SendTestPushButtonState extends ConsumerState<_SendTestPushButton> {
  bool _sending = false;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      key: const ValueKey('notify-test-push-button'),
      onPressed: _sending ? null : _send,
      icon: _sending
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.notifications_active_outlined),
      label: Text(_sending ? 'Sending…' : 'Send test push'),
    );
  }

  Future<void> _send() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _sending = true);
    try {
      final service = ref.read(pushNotificationServiceProvider);
      final baseUrl = ref.read(serverConfigProvider).baseUrl;
      final dio = Dio(
        BaseOptions(baseUrl: ApiClient.normalizeBaseUrl(baseUrl) ?? baseUrl),
      );
      final jwt = ref.read(authControllerProvider).value?.jwt;
      final result = await service.sendTestNotification(dio: dio, jwt: jwt);
      messenger.showSnackBar(SnackBar(content: Text(_describe(result))));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  static String _describe(PushTestResult result) {
    if (!result.ok) return result.message ?? 'Test push failed.';
    if (!result.fcmEnabled) return 'Push is not configured on the server yet.';
    if (result.sent == 0) return 'No devices registered for this account yet.';
    final plural = result.sent == 1 ? 'device' : 'devices';
    return 'Test push sent to ${result.sent} $plural.';
  }
}

// --------------------------------------------------------------------------
// 2. Auto-push to git
// --------------------------------------------------------------------------

/// The headline auto-push group (PRD §5.2 item 2): master switch with a
/// first-enable confirmation, and — when ON — the default-branch picker, the
/// branch guard, and the commit-message-mode picker.
class _AutoPushGroup extends StatelessWidget {
  const _AutoPushGroup({required this.state, required this.controller});

  final NotifySettingsState state;
  final NotifySettingsController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final autoPush = state.settings.autoPush;
    final branchLabel = (autoPush.defaultBranch == null ||
            autoPush.defaultBranch!.trim().isEmpty)
        ? 'Current branch'
        : autoPush.defaultBranch!.trim();

    return Column(
      children: [
        SwitchListTile(
          key: const ValueKey('notify-autopush-switch'),
          secondary: const Icon(Icons.cloud_upload_outlined),
          title: const Text('Auto-push after every prompt'),
          subtitle: const Text(
            'Commit and push your changes automatically when an agent turn '
            'finishes. Off by default.',
          ),
          value: autoPush.enabled,
          onChanged: state.saving
              ? null
              : (v) => _onToggle(context, currentlyEnabled: autoPush.enabled,
                  next: v),
        ),
        if (autoPush.enabled) ...[
          ListTile(
            key: const ValueKey('notify-branch-tile'),
            leading: const Icon(Icons.call_split),
            title: const Text('Default branch'),
            subtitle: Text(branchLabel),
            trailing: const Icon(Icons.chevron_right),
            enabled: !state.saving,
            onTap: () => _pickBranch(context),
          ),
          SwitchListTile(
            key: const ValueKey('notify-allow-protected-switch'),
            secondary: Icon(Icons.shield_outlined,
                color: theme.colorScheme.error),
            title: const Text('Allow auto-push to main/master'),
            subtitle: Text(
              'Off keeps you safe: pushes to protected branches are blocked. '
              'Turn on only if you really want to auto-ship to production.',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.error),
            ),
            value: autoPush.allowProtected,
            onChanged: state.saving
                ? null
                : (v) => controller.setAllowProtected(v),
          ),
          ListTile(
            key: const ValueKey('notify-commit-mode-tile'),
            leading: const Icon(Icons.edit_note_outlined),
            title: const Text('Commit messages'),
            subtitle: Text(_commitModeLabel(state.settings.commitMessage.mode)),
            trailing: const Icon(Icons.chevron_right),
            enabled: !state.saving,
            onTap: () => _pickCommitMode(context),
          ),
        ],
      ],
    );
  }

  /// On a master-switch change: turning OFF persists immediately; turning ON
  /// shows the first-enable confirmation (PRD §0.5) and only persists if the
  /// user confirms.
  Future<void> _onToggle(
    BuildContext context, {
    required bool currentlyEnabled,
    required bool next,
  }) async {
    if (!next) {
      await controller.setAutoPushEnabled(false);
      return;
    }
    final branch = (state.settings.autoPush.defaultBranch == null ||
            state.settings.autoPush.defaultBranch!.trim().isEmpty)
        ? 'the current branch'
        : state.settings.autoPush.defaultBranch!.trim();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('notify-confirm-enable-dialog'),
        title: const Text('Turn on auto-push?'),
        content: Text(
          'After every agent turn that changes files, GoCode will commit your '
          'changes and push them to $branch.\n\n'
          'It never force-pushes, and protected branches stay blocked unless '
          'you allow them. You can turn this off any time.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('notify-confirm-enable-cancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('notify-confirm-enable-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Turn on'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await controller.setAutoPushEnabled(true);
    }
  }

  Future<void> _pickBranch(BuildContext context) async {
    final result = await showModalBottomSheet<_BranchChoice>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _BranchSheet(
        initial: state.settings.autoPush.defaultBranch ?? '',
      ),
    );
    if (result == null) return;
    await controller.setDefaultBranch(result.clear ? null : result.branch);
  }

  Future<void> _pickCommitMode(BuildContext context) async {
    final selected = await showModalBottomSheet<CommitMessageMode>(
      context: context,
      builder: (ctx) {
        final current = state.settings.commitMessage.mode;
        return SafeArea(
          child: Column(
            key: const ValueKey('notify-commit-mode-sheet'),
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Commit messages'),
                ),
              ),
              for (final mode in CommitMessageMode.values)
                ListTile(
                  key: ValueKey('notify-commit-mode-${mode.name}'),
                  title: Text(_commitModeLabel(mode)),
                  subtitle: Text(_commitModeDescription(mode)),
                  trailing: mode == current
                      ? const Icon(Icons.check, color: Colors.green)
                      : null,
                  onTap: () => Navigator.of(ctx).pop(mode),
                ),
            ],
          ),
        );
      },
    );
    if (selected == null) return;
    await controller.setCommitMessageMode(selected);
  }

  static String _commitModeLabel(CommitMessageMode mode) => switch (mode) {
        CommitMessageMode.ai => 'AI (use your local model)',
        CommitMessageMode.auto => 'Auto (AI with fallback)',
        CommitMessageMode.deterministic => 'Plain summary',
      };

  static String _commitModeDescription(CommitMessageMode mode) =>
      switch (mode) {
        CommitMessageMode.ai =>
          'Summarise with the model already on your machine.',
        CommitMessageMode.auto =>
          'Try AI; fall back to a plain summary if unavailable.',
        CommitMessageMode.deterministic =>
          'Skip AI — a deterministic file-change summary.',
      };
}

/// Result of the branch picker bottom sheet — either a chosen branch name or an
/// explicit "use current" (clears the override to JSON null).
class _BranchChoice {
  const _BranchChoice({this.branch = '', this.clear = false});
  final String branch;
  final bool clear;
}

/// Branch picker bottom-sheet body. A [StatefulWidget] so it owns and disposes
/// its own [TextEditingController] cleanly (disposing it inline after the sheet
/// pops races the exit animation and corrupts the focus scope). For T-A3 this
/// is a free-text field + "use current branch"; the searchable `/git/branches`
/// list is wired in the chat branch chip (T-A7).
class _BranchSheet extends StatefulWidget {
  const _BranchSheet({required this.initial});
  final String initial;

  @override
  State<_BranchSheet> createState() => _BranchSheetState();
}

class _BranchSheetState extends State<_BranchSheet> {
  late final TextEditingController _field =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
          Text('Push branch', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Leave blank to push to whatever branch is checked out.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('notify-branch-field'),
            controller: _field,
            decoration: const InputDecoration(
              labelText: 'Branch name',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              TextButton(
                key: const ValueKey('notify-branch-use-current'),
                onPressed: () =>
                    Navigator.of(context).pop(const _BranchChoice(clear: true)),
                child: const Text('Use current branch'),
              ),
              const Spacer(),
              FilledButton(
                key: const ValueKey('notify-branch-save'),
                onPressed: () => Navigator.of(context)
                    .pop(_BranchChoice(branch: _field.text)),
                child: const Text('Save'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------------------------------
// Shared bits
// --------------------------------------------------------------------------

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title);
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _MessageBanner extends StatelessWidget {
  const _MessageBanner({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(
        message,
        key: const ValueKey('notify-error-banner'),
        style: theme.textTheme.bodyMedium
            ?.copyWith(color: theme.colorScheme.error),
      ),
    );
  }
}

/// "Last changed from `<updated_by>` `<relative time>`" (PRD §3.6 / §5.2 footer).
class _ChangedFromFooter extends StatelessWidget {
  const _ChangedFromFooter({required this.state});
  final NotifySettingsState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final who = _friendlySource(state.updatedBy);
    final when = state.updatedAt == null ? '' : ' ${_ago(state.updatedAt!)}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Text(
        'Last changed from $who$when',
        key: const ValueKey('notify-changed-from'),
        style: theme.textTheme.bodySmall,
      ),
    );
  }

  static String _friendlySource(String updatedBy) {
    if (updatedBy == 'app') return 'this app';
    if (updatedBy.startsWith('cli:')) {
      final label = updatedBy.substring(4).trim();
      return label.isEmpty ? 'the command line' : label;
    }
    return updatedBy;
  }

  static String _ago(DateTime when) {
    final diff = DateTime.now().difference(when);
    if (diff.isNegative || diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}
