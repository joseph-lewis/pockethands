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
import 'package:go_router/go_router.dart';

import '../../../core/api/api_client.dart';
import '../../../core/auth/auth_controller.dart';
import '../../../core/server/server_config.dart';
import '../../../services/push_notification_service.dart';
import '../../ide_chats/ide_chats_list_screen.dart';
import '../../ide_chats/ide_chats_service.dart';
import '../connect_agent/connect_agent_screen.dart';
import '../connect_agent/connect_agent_service.dart';
import 'notify_project_overrides_screen.dart';
import 'notify_settings.dart';
import 'notify_settings_controller.dart';
import 'notify_settings_service.dart';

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
                  const _SectionHeader('What gets notified'),
                  _WhatGetsNotifiedGroup(state: state, controller: controller),
                  const _SectionHeader('Quiet hours'),
                  _QuietHoursGroup(state: state, controller: controller),
                  const _SectionHeader('Sync my IDE chat'),
                  const _IdeChatSyncGroup(),
                  const _SectionHeader('Connected machines'),
                  const _ConnectedMachinesGroup(),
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
              'Phone notifications when a coding run on your connected '
              'devices finishes — free.',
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
            'Commit and push your changes automatically when a coding run '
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
          ListTile(
            key: const ValueKey('notify-overrides-tile'),
            leading: const Icon(Icons.folder_outlined),
            title: const Text('Per-project overrides'),
            subtitle: const Text(
              'Use different auto-push settings for specific repos.',
            ),
            trailing: const Icon(Icons.chevron_right),
            enabled: !state.saving,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const NotifyProjectOverridesScreen(),
              ),
            ),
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
          'After every coding run that changes files, GoCode will commit your '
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
// 3. What gets notified (per-kind toggles + minimum duration)
// --------------------------------------------------------------------------

/// One per-notification-kind row plus its label/description. Order matches the
/// PRD §5.2 list (Finished / Error / Needs you / Loop completed / Loop halted).
class _KindRow {
  const _KindRow({
    required this.jsonKey,
    required this.title,
    required this.description,
    required this.value,
    required this.apply,
  });

  /// The snake_case key inside the `kinds` block (drives the ValueKey).
  final String jsonKey;
  final String title;
  final String description;
  final bool value;

  /// Returns the toggles block with THIS kind flipped to [next].
  final NotifyKindToggles Function(NotifyKindToggles current, bool next) apply;
}

/// "What gets notified" group (PRD §5.2 item 3): five per-kind toggles and a
/// minimum-duration picker. Each kind toggle persists the FULL `kinds` block
/// (self-contained group — see [NotifySettingsController.setKinds]); the diff is
/// the whole block, not a single leaf, so the five flags stay internally
/// consistent.
class _WhatGetsNotifiedGroup extends StatelessWidget {
  const _WhatGetsNotifiedGroup({required this.state, required this.controller});

  final NotifySettingsState state;
  final NotifySettingsController controller;

  @override
  Widget build(BuildContext context) {
    final kinds = state.settings.kinds;
    final rows = <_KindRow>[
      _KindRow(
        jsonKey: 'finished',
        title: 'Finished',
        description: 'When a run on your device completes.',
        value: kinds.finished,
        apply: (c, v) => c.copyWith(finished: v),
      ),
      _KindRow(
        jsonKey: 'error',
        title: 'Error',
        description: 'When something fails (including a rejected auto-push).',
        value: kinds.error,
        apply: (c, v) => c.copyWith(error: v),
      ),
      _KindRow(
        jsonKey: 'awaiting_input',
        title: 'Needs you',
        description: 'When a run on your device is waiting on your input.',
        value: kinds.awaitingInput,
        apply: (c, v) => c.copyWith(awaitingInput: v),
      ),
      _KindRow(
        jsonKey: 'loop_completed',
        title: 'Loop completed',
        description: 'When an autonomous loop finishes all its work.',
        value: kinds.loopCompleted,
        apply: (c, v) => c.copyWith(loopCompleted: v),
      ),
      _KindRow(
        jsonKey: 'loop_halted',
        title: 'Loop halted',
        description: 'When a loop stops early and needs attention.',
        value: kinds.loopHalted,
        apply: (c, v) => c.copyWith(loopHalted: v),
      ),
    ];

    return Column(
      children: [
        for (final row in rows)
          SwitchListTile(
            key: ValueKey('notify-kind-${row.jsonKey}'),
            title: Text(row.title),
            subtitle: Text(row.description),
            value: row.value,
            onChanged: state.saving
                ? null
                : (v) => controller.setKinds(row.apply(kinds, v)),
          ),
        ListTile(
          key: const ValueKey('notify-min-duration-tile'),
          leading: const Icon(Icons.timer_outlined),
          title: const Text('Minimum duration'),
          subtitle: Text(_minDurationSubtitle(state.settings.minDurationSeconds)),
          trailing: const Icon(Icons.chevron_right),
          enabled: !state.saving,
          onTap: () => _pickMinDuration(context),
        ),
        // Branded desktop banners on the computer (GOCODE_NOTIFY_DESKTOP PRD §3).
        // ON by default — the @trygocode/notify CLI raises a "GoCode" banner on
        // your Mac/Windows/Linux machine alongside the phone push. Server-synced
        // so this toggle flips the computer banner everywhere.
        SwitchListTile(
          key: const ValueKey('notify-desktop-switch'),
          secondary: const Icon(Icons.desktop_windows_outlined),
          title: const Text('Desktop notifications'),
          subtitle: const Text(
            'Also show a GoCode banner on your computer when a coding run '
            'finishes. On by default (needs the @trygocode/notify tool).',
          ),
          value: state.settings.desktop.enabled,
          onChanged: state.saving
              ? null
              : (v) => controller.setDesktopEnabled(v),
        ),
        if (state.settings.desktop.enabled)
          SwitchListTile(
            key: const ValueKey('notify-desktop-sound-switch'),
            secondary: const Icon(Icons.volume_up_outlined),
            title: const Text('Desktop sound'),
            subtitle: const Text(
              'Play a sound with the computer banner.',
            ),
            value: state.settings.desktop.sound,
            onChanged: state.saving
                ? null
                : (v) => controller.setDesktopSound(v),
          ),
      ],
    );
  }

  Future<void> _pickMinDuration(BuildContext context) async {
    final selected = await showModalBottomSheet<int>(
      context: context,
      builder: (ctx) {
        final current = state.settings.minDurationSeconds;
        return SafeArea(
          child: Column(
            key: const ValueKey('notify-min-duration-sheet'),
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Only notify if the run lasted at least this long.',
                  ),
                ),
              ),
              for (final option in _kMinDurationPresets)
                ListTile(
                  key: ValueKey('notify-min-duration-${option.seconds}'),
                  title: Text(_minDurationLabel(option.seconds)),
                  trailing: option.seconds == current
                      ? const Icon(Icons.check, color: Colors.green)
                      : null,
                  onTap: () => Navigator.of(ctx).pop(option.seconds),
                ),
              ListTile(
                key: const ValueKey('notify-min-duration-custom'),
                title: const Text('Custom…'),
                onTap: () => Navigator.of(ctx).pop(-1),
              ),
            ],
          ),
        );
      },
    );
    if (selected == null) return;
    if (selected == -1) {
      if (!context.mounted) return;
      await _pickCustomMinDuration(context);
      return;
    }
    await controller.setMinDurationSeconds(selected);
  }

  Future<void> _pickCustomMinDuration(BuildContext context) async {
    final seconds = await showDialog<int>(
      context: context,
      builder: (ctx) => const _CustomDurationDialog(),
    );
    if (seconds == null) return;
    await controller.setMinDurationSeconds(seconds);
  }

  /// One-line subtitle for the min-duration tile.
  static String _minDurationSubtitle(int seconds) {
    if (seconds <= 0) return 'Always notify';
    return 'At least ${_minDurationLabel(seconds)}';
  }

  /// "Off" / "15s" / "1m" / "1m 30s" for a given duration in seconds.
  static String _minDurationLabel(int seconds) {
    if (seconds <= 0) return 'Off';
    if (seconds < 60) return '${seconds}s';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return s == 0 ? '${m}m' : '${m}m ${s}s';
  }
}

/// A min-duration preset entry (seconds + the menu order is the list order).
class _MinDurationPreset {
  const _MinDurationPreset(this.seconds);
  final int seconds;
}

const List<_MinDurationPreset> _kMinDurationPresets = <_MinDurationPreset>[
  _MinDurationPreset(0),
  _MinDurationPreset(15),
  _MinDurationPreset(30),
  _MinDurationPreset(60),
  _MinDurationPreset(120),
  _MinDurationPreset(300),
];

/// Custom min-duration entry dialog. A [StatefulWidget] so it owns and disposes
/// its own [TextEditingController] (disposing inline after the dialog pops races
/// the exit animation and corrupts the focus scope — guardrail 2026-06-03).
class _CustomDurationDialog extends StatefulWidget {
  const _CustomDurationDialog();

  @override
  State<_CustomDurationDialog> createState() => _CustomDurationDialogState();
}

class _CustomDurationDialogState extends State<_CustomDurationDialog> {
  final TextEditingController _field = TextEditingController();

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('notify-min-duration-custom-dialog'),
      title: const Text('Custom minimum duration'),
      content: TextField(
        key: const ValueKey('notify-min-duration-custom-field'),
        controller: _field,
        keyboardType: TextInputType.number,
        decoration: const InputDecoration(
          labelText: 'Seconds',
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('notify-min-duration-custom-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('notify-min-duration-custom-save'),
          onPressed: () {
            final parsed = int.tryParse(_field.text.trim());
            Navigator.of(context).pop(parsed == null || parsed < 0 ? 0 : parsed);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

// --------------------------------------------------------------------------
// 4. Quiet hours
// --------------------------------------------------------------------------

/// Quiet-hours group (PRD §5.2 item 4): a master switch and, when ON, start/end
/// time pickers + a tz line. Pushes are silenced inside the window (still
/// delivered to the app's history). The whole `quiet_hours` block is persisted
/// at once via [NotifySettingsController.setQuietHours] so start/end/tz stay
/// internally consistent.
class _QuietHoursGroup extends StatelessWidget {
  const _QuietHoursGroup({required this.state, required this.controller});

  final NotifySettingsState state;
  final NotifySettingsController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final quiet = state.settings.quietHours;

    return Column(
      children: [
        SwitchListTile(
          key: const ValueKey('notify-quiet-hours-switch'),
          secondary: const Icon(Icons.bedtime_outlined),
          title: const Text('Quiet hours'),
          subtitle: const Text(
            'Silence pushes during this window. They still appear in the app.',
          ),
          value: quiet.enabled,
          onChanged: state.saving
              ? null
              : (v) => controller.setQuietHoursEnabled(v),
        ),
        if (quiet.enabled) ...[
          ListTile(
            key: const ValueKey('notify-quiet-start-tile'),
            leading: const Icon(Icons.nightlight_outlined),
            title: const Text('Start'),
            subtitle: Text(_prettyTime(quiet.start)),
            trailing: const Icon(Icons.chevron_right),
            enabled: !state.saving,
            onTap: () => _pickTime(context, isStart: true),
          ),
          ListTile(
            key: const ValueKey('notify-quiet-end-tile'),
            leading: const Icon(Icons.wb_sunny_outlined),
            title: const Text('End'),
            subtitle: Text(_prettyTime(quiet.end)),
            trailing: const Icon(Icons.chevron_right),
            enabled: !state.saving,
            onTap: () => _pickTime(context, isStart: false),
          ),
          ListTile(
            key: const ValueKey('notify-quiet-tz-tile'),
            leading: const Icon(Icons.public),
            title: const Text('Time zone'),
            subtitle: Text(quiet.tz),
            enabled: false,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Times are in the device’s local time zone.',
                style: theme.textTheme.bodySmall,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _pickTime(BuildContext context, {required bool isStart}) async {
    final quiet = state.settings.quietHours;
    final initial = _parseTime(isStart ? quiet.start : quiet.end);
    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
    );
    if (picked == null) return;
    final formatted = _formatTime(picked);
    final next = isStart
        ? quiet.copyWith(start: formatted)
        : quiet.copyWith(end: formatted);
    await controller.setQuietHours(next);
  }

  /// Parse a stored "HH:mm" into a [TimeOfDay], tolerating a malformed value by
  /// falling back to midnight (the raw string is what's persisted, untouched,
  /// until the user actually picks a new time).
  static TimeOfDay _parseTime(String raw) {
    final parts = raw.split(':');
    if (parts.length == 2) {
      final h = int.tryParse(parts[0].trim());
      final m = int.tryParse(parts[1].trim());
      if (h != null && m != null && h >= 0 && h < 24 && m >= 0 && m < 60) {
        return TimeOfDay(hour: h, minute: m);
      }
    }
    return const TimeOfDay(hour: 0, minute: 0);
  }

  /// Format a [TimeOfDay] as zero-padded 24h "HH:mm" (the schema's wire form).
  static String _formatTime(TimeOfDay t) {
    final h = t.hour.toString().padLeft(2, '0');
    final m = t.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// A human-friendly rendering of a stored "HH:mm" for the tile subtitle. Keeps
  /// the raw string if it can't be parsed (forgiving, mirrors the model).
  static String _prettyTime(String raw) {
    final parts = raw.split(':');
    if (parts.length == 2) {
      final h = int.tryParse(parts[0].trim());
      final m = int.tryParse(parts[1].trim());
      if (h != null && m != null && h >= 0 && h < 24 && m >= 0 && m < 60) {
        final period = h < 12 ? 'AM' : 'PM';
        final hour12 = h % 12 == 0 ? 12 : h % 12;
        return '$hour12:${m.toString().padLeft(2, '0')} $period';
      }
    }
    return raw;
  }
}

// --------------------------------------------------------------------------
// 5. Connected machines (rename inline + revoke)
// --------------------------------------------------------------------------

enum _MachinesStatus { loading, ready, error }

/// Connected-machines group (PRD §5.2 item 5): an inline list of the account's
/// connected agents (`GET /notify/keys`) with an inline RENAME pencil
/// (`PATCH /notify/keys/{id}`) and a REVOKE button (`DELETE /notify/keys/{id}`),
/// plus a "Connect another machine" entry into the existing pairing screen.
///
/// Renames go through [NotifySettingsService.renameKey]; list + revoke reuse the
/// existing [ConnectAgentService] (same endpoints the standalone "Connected
/// agents" screen drives). Per-user isolation holds server-side via the JWT;
/// the client never supplies a `user_id` (PRD §0.4).
class _ConnectedMachinesGroup extends ConsumerStatefulWidget {
  const _ConnectedMachinesGroup();

  @override
  ConsumerState<_ConnectedMachinesGroup> createState() =>
      _ConnectedMachinesGroupState();
}

class _ConnectedMachinesGroupState
    extends ConsumerState<_ConnectedMachinesGroup> {
  _MachinesStatus _status = _MachinesStatus.loading;
  List<ConnectedAgent> _machines = const [];
  String? _errorMessage;

  /// Ids currently mid-write (rename or revoke) — disables the row's actions and
  /// shows a spinner so a double-tap can't fire two requests.
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _status = _MachinesStatus.loading;
      _errorMessage = null;
    });
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result =
        await ref.read(connectAgentServiceProvider).listKeys(baseUrl: baseUrl);
    if (!mounted) return;
    switch (result) {
      case ListKeysOk(:final agents):
        setState(() {
          _machines = agents;
          _status = _MachinesStatus.ready;
        });
      case ListKeysUnauthorized():
        setState(() {
          _status = _MachinesStatus.error;
          _errorMessage = 'Your session has expired. Please sign in again.';
        });
      case ListKeysError(:final message):
        setState(() {
          _status = _MachinesStatus.error;
          _errorMessage = message;
        });
    }
  }

  Future<void> _rename(ConnectedAgent machine) async {
    final newLabel = await showDialog<String>(
      context: context,
      builder: (ctx) => _RenameMachineDialog(initial: machine.label),
    );
    if (newLabel == null || !mounted) return;
    final trimmed = newLabel.trim();
    if (trimmed.isEmpty || trimmed == machine.label) return;

    setState(() => _busy.add(machine.id));
    final messenger = ScaffoldMessenger.of(context);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await ref.read(notifySettingsServiceProvider).renameKey(
          baseUrl: baseUrl,
          id: machine.id,
          label: trimmed,
        );
    if (!mounted) return;
    setState(() => _busy.remove(machine.id));

    switch (result) {
      case RenameKeyOk(:final key):
        setState(() {
          _machines = [
            for (final m in _machines)
              if (m.id == machine.id)
                ConnectedAgent(
                  id: m.id,
                  label: key.label,
                  createdAt: m.createdAt,
                  lastUsedAt: m.lastUsedAt,
                )
              else
                m,
          ];
        });
        messenger.showSnackBar(
          SnackBar(content: Text('Renamed to "${key.label}"')),
        );
      case RenameKeyNotFound():
        messenger.showSnackBar(
          const SnackBar(content: Text('That machine no longer exists.')),
        );
      case RenameKeyUnauthorized():
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Your session has expired. Please sign in again.'),
          ),
        );
      case RenameKeyError(:final message):
        messenger.showSnackBar(
          SnackBar(content: Text('Could not rename: $message')),
        );
    }
  }

  Future<void> _revoke(ConnectedAgent machine) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('notify-machine-revoke-dialog'),
        title: const Text('Revoke this machine?'),
        content: Text(
          '"${machine.label}" will stop being able to send notifications to '
          'your phone. You can reconnect it any time.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('notify-machine-revoke-cancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('notify-machine-revoke-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy.add(machine.id));
    final messenger = ScaffoldMessenger.of(context);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await ref
        .read(connectAgentServiceProvider)
        .revokeKey(baseUrl: baseUrl, id: machine.id);
    if (!mounted) return;
    setState(() => _busy.remove(machine.id));

    switch (result) {
      case RevokeKeyOk():
        setState(() {
          _machines = [
            for (final m in _machines)
              if (m.id != machine.id) m,
          ];
        });
        messenger.showSnackBar(
          SnackBar(content: Text('Revoked "${machine.label}"')),
        );
      case RevokeKeyUnauthorized():
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Your session has expired. Please sign in again.'),
          ),
        );
      case RevokeKeyError(:final message):
        messenger.showSnackBar(
          SnackBar(content: Text('Could not revoke: $message')),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final connectTile = ListTile(
      key: const ValueKey('notify-connect-another-tile'),
      leading: const Icon(Icons.add_link),
      title: const Text('Connect another machine'),
      trailing: const Icon(Icons.chevron_right),
      // go_router screen: must use context.pushNamed(routeName), NOT
      // Navigator.pushNamed(routePath). The app's Navigator has no
      // onGenerateRoute, so the legacy call silently did nothing — this was
      // the "Connect another machine does nothing" bug. The connect screen
      // refreshes this list on return so the new machine appears.
      onTap: () async {
        await context.pushNamed(ConnectAgentScreen.routeName);
        if (context.mounted) _load();
      },
    );

    return switch (_status) {
      _MachinesStatus.loading => const Padding(
          key: ValueKey('notify-machines-loading'),
          padding: EdgeInsets.symmetric(vertical: 16),
          child: Center(
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
      _MachinesStatus.error => Column(
          children: [
            ListTile(
              key: const ValueKey('notify-machines-error'),
              leading: Icon(
                Icons.error_outline,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text(_errorMessage ?? 'Could not load connected machines.'),
              trailing: TextButton(
                key: const ValueKey('notify-machines-retry'),
                onPressed: _load,
                child: const Text('Retry'),
              ),
            ),
            connectTile,
          ],
        ),
      _MachinesStatus.ready => Column(
          children: [
            if (_machines.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'No machines connected yet.',
                    key: ValueKey('notify-machines-empty'),
                  ),
                ),
              )
            else
              for (final machine in _machines)
                _MachineRow(
                  machine: machine,
                  busy: _busy.contains(machine.id),
                  onRename: () => _rename(machine),
                  onRevoke: () => _revoke(machine),
                ),
            connectTile,
          ],
        ),
    };
  }
}

/// One connected-machine row: label + last-used/added subtitle, a rename pencil
/// and a revoke button (or a spinner while a write is in flight).
class _MachineRow extends StatelessWidget {
  const _MachineRow({
    required this.machine,
    required this.busy,
    required this.onRename,
    required this.onRevoke,
  });

  final ConnectedAgent machine;
  final bool busy;
  final VoidCallback onRename;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      key: ValueKey('notify-machine-${machine.id}'),
      leading: const Icon(Icons.smart_toy_outlined),
      title: Text(machine.label),
      subtitle: Text(_subtitle(), style: theme.textTheme.bodySmall),
      trailing: busy
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: ValueKey('notify-machine-rename-${machine.id}'),
                  tooltip: 'Rename',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: onRename,
                ),
                TextButton(
                  key: ValueKey('notify-machine-revoke-${machine.id}'),
                  onPressed: onRevoke,
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.error,
                  ),
                  child: const Text('Revoke'),
                ),
              ],
            ),
    );
  }

  /// `Last used … · Added …` — omits parts the server didn't send.
  String _subtitle() {
    final parts = <String>[];
    parts.add(machine.lastUsedAt != null
        ? 'Last used ${_ago(machine.lastUsedAt!)}'
        : 'Never used');
    if (machine.createdAt != null) parts.add('Added ${_ago(machine.createdAt!)}');
    return parts.join(' · ');
  }

  static String _ago(DateTime when) {
    final diff = DateTime.now().difference(when);
    if (diff.isNegative || diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}

/// Inline rename dialog for a connected machine. A [StatefulWidget] so it owns
/// and disposes its own [TextEditingController] (disposing inline after the
/// dialog pops races the exit animation and corrupts the focus scope —
/// guardrail 2026-06-03).
class _RenameMachineDialog extends StatefulWidget {
  const _RenameMachineDialog({required this.initial});
  final String initial;

  @override
  State<_RenameMachineDialog> createState() => _RenameMachineDialogState();
}

class _RenameMachineDialogState extends State<_RenameMachineDialog> {
  late final TextEditingController _field =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('notify-machine-rename-dialog'),
      title: const Text('Rename machine'),
      content: TextField(
        key: const ValueKey('notify-machine-rename-field'),
        controller: _field,
        decoration: const InputDecoration(
          labelText: 'Name',
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('notify-machine-rename-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('notify-machine-rename-save'),
          onPressed: () => Navigator.of(context).pop(_field.text),
          child: const Text('Save'),
        ),
      ],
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

// --------------------------------------------------------------------------
// IDE chat sync (FUTURE_PRD_IDE_CHAT_LINK) — the universal, cross-device opt-in
// for the optional @trygocode/sync companion. Off by default. Toggling on
// persists server-side so every device reflects it; a first-enable dialog makes
// the data-export crystal clear (security posture). A "View synced chats" row
// opens the read-only viewer list.
// --------------------------------------------------------------------------

class _IdeChatSyncGroup extends ConsumerStatefulWidget {
  const _IdeChatSyncGroup();

  @override
  ConsumerState<_IdeChatSyncGroup> createState() => _IdeChatSyncGroupState();
}

class _IdeChatSyncGroupState extends ConsumerState<_IdeChatSyncGroup> {
  bool? _enabled; // null = loading
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final enabled =
        await ref.read(ideChatsServiceProvider).getSyncEnabled(baseUrl: baseUrl);
    if (!mounted) return;
    setState(() => _enabled = enabled);
  }

  Future<void> _toggle(bool value) async {
    // Turning ON exports chat data — confirm first (security posture / PRD).
    if (value && !await _confirmEnable()) return;
    setState(() => _busy = true);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await ref
        .read(ideChatsServiceProvider)
        .setSyncEnabled(baseUrl: baseUrl, enabled: value);
    if (!mounted) return;
    setState(() {
      _enabled = result;
      _busy = false;
    });
  }

  Future<bool> _confirmEnable() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sync your current IDE chat?'),
        content: const Text(
          'When ON, the optional @trygocode/sync tool on your computer uploads '
          'ONLY the chat you are currently working in (Cursor / Claude Code) to '
          'your own GoCode server, so you can read it here. It never reads your '
          'other chats or files. Secrets are masked best-effort and the data '
          'stays in your per-account, isolated storage.\n\n'
          'You must also install @trygocode/sync on your computer for anything '
          'to sync. You can turn this off anytime.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Enable'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _enabled;
    return Column(
      children: [
        SwitchListTile(
          key: const ValueKey('ide-chat-sync-toggle'),
          title: const Text('Sync my IDE chat'),
          subtitle: const Text(
            'Off by default. Uploads only your current Cursor / Claude Code '
            'chat (needs the @trygocode/sync tool on your computer).',
          ),
          value: enabled ?? false,
          onChanged: (enabled == null || _busy) ? null : _toggle,
        ),
        ListTile(
          key: const ValueKey('ide-chat-sync-view'),
          leading: const Icon(Icons.forum_outlined),
          title: const Text('View synced chats'),
          subtitle:
              const Text('Read-only viewer of chats synced from your computer'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const IdeChatsListScreen(),
            ),
          ),
        ),
      ],
    );
  }
}
