// Chat app-bar branch chip + branch picker bottom sheet
// (GOCODE_NOTIFY_ENHANCEMENT PRD §5.3 / D3 / T-A7).
//
// The human chose the chat-screen app bar as the always-visible home for the
// auto-push target branch (D3). This widget is that chip: a compact pill
// (branch glyph + the resolved branch name) that sits in the chat `AppBar`
// actions. It reflects the RESOLVED push branch for the conversation's repo
// (per-repo override → global default → "current") and edits it in one tap.
//
// Two tap behaviours by state (PRD §5.3):
//   • Auto-push ON  → tap opens the branch picker bottom sheet (searchable
//     `/git/branches/search` list + free-text fallback + "use current branch").
//     Selecting writes the per-repo `auto_push.default_branch` override (or the
//     global default when this chat has no stable `repo_key` yet — see below).
//   • Auto-push OFF → the chip is MUTED with a tooltip ("Auto-push is off — tap
//     to configure") and tapping DEEP-LINKS to the Notify settings screen
//     instead of the picker, so the indicator never implies auto-push is
//     happening when it isn't.
//
// repo_key scope: a chat conversation does not yet carry the stable
// `repo_key` (sha256 of the git remote, PRD §2.5) the per-repo override needs —
// the chat screen only knows a `conversationId`. When [repoKey] is supplied the
// chip reads/writes the per-repo override; when it is null the chip operates
// against the GLOBAL Notify settings (display + write the global default
// branch) so the affordance is still live. Plumbing the conversation's real
// repo identity is a follow-up (tracked separately) — it slots in by passing
// [repoKey] / [repoLabel] / [repoFullName] here with no other change.
//
// Network/parse follows the forgiving Notify contract: a failed initial load
// renders the conservative muted default (auto-push OFF) rather than throwing.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/connectivity/connectivity_controller.dart';
import '../../core/server/server_config.dart';
import '../../providers/branch_default_provider.dart';
import '../settings/notify/notify_settings_screen.dart';
import '../settings/notify/notify_settings_service.dart';
import 'git_branches_service.dart';

/// The chat app-bar branch chip. Self-contained: loads its own merged Notify
/// settings on mount, holds the resolved branch + auto-push state locally, and
/// persists branch changes through the injected [NotifySettingsService] (so it
/// stays test-friendly without touching the singleton settings controller the
/// full Notify screen uses).
class ChatBranchChip extends ConsumerStatefulWidget {
  const ChatBranchChip({
    super.key,
    required this.conversationId,
    this.repoKey,
    this.repoLabel,
    this.repoFullName,
    this.gitProvider,
  });

  final String conversationId;

  /// Stable per-repo key (PRD §2.5). When non-null the chip reads/writes the
  /// per-repo override; when null it falls back to the global settings blob.
  final String? repoKey;
  final String? repoLabel;

  /// `owner/repo` used to scope the `/git/branches/search` list. When null/blank
  /// the picker degrades to a free-text field.
  final String? repoFullName;
  final String? gitProvider;

  @override
  ConsumerState<ChatBranchChip> createState() => _ChatBranchChipState();
}

class _ChatBranchChipState extends ConsumerState<ChatBranchChip> {
  bool _loading = true;
  bool _autoPushEnabled = false;

  /// Resolved push branch, or null → "use current checked-out branch".
  String? _branch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void didUpdateWidget(covariant ChatBranchChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The conversation's stable repo identity is fetched ASYNCHRONOUSLY by the
    // chat screen and arrives AFTER the chip first mounts (repoKey null →
    // resolved). When it changes, reload so the chip reflects the PER-REPO
    // override instead of the global default (T-A7 follow-up).
    if (oldWidget.repoKey != widget.repoKey ||
        oldWidget.repoLabel != widget.repoLabel ||
        oldWidget.repoFullName != widget.repoFullName) {
      _load();
    }
  }

  Future<void> _load() async {
    final service = ref.read(notifySettingsServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await service.getSettings(
      baseUrl: baseUrl,
      repoKey: widget.repoKey,
      repoLabel: widget.repoLabel,
    );
    if (!mounted) return;
    if (result is NotifySettingsLoadOk) {
      setState(() {
        _autoPushEnabled = result.result.settings.autoPush.enabled;
        _branch = result.result.settings.autoPush.defaultBranch;
        _loading = false;
      });
    } else {
      // Auth/error/unauthorized → keep the conservative muted default so the
      // app bar never carries a misleading "branch is live" pill.
      setState(() {
        _autoPushEnabled = false;
        _loading = false;
      });
    }
  }

  String get _label {
    if (_loading) return '…';
    // Priority: shared default → server-resolved branch → 'dev' (F2).
    final repo = widget.repoFullName;
    final prov = widget.gitProvider;
    if (repo != null && repo.isNotEmpty && prov != null && prov.isNotEmpty) {
      final repoKey = branchDefaultRepoKey(provider: prov, repoFullName: repo);
      final saved = ref.watch(perProjectDefaultBranchProvider(repoKey));
      if (saved != null && saved.isNotEmpty) return saved;
    }
    final b = _branch?.trim();
    return (b == null || b.isEmpty) ? 'dev' : b;
  }

  Future<void> _onTap() async {
    // D5.2b: When offline, show a graceful "no network" message instead of the
    // branch list (which requires a server round-trip to fetch).
    if (ref.read(connectivityControllerProvider).isOffline) {
      unawaited(showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => const Padding(
          padding: EdgeInsets.all(24),
          child: Row(
            children: [
              Icon(Icons.wifi_off_outlined),
              SizedBox(width: 12),
              Text('Connect to pick a branch'),
            ],
          ),
        ),
      ));
      return;
    }
    // Issue 9: tapping the branch chip ALWAYS opens the branch picker — it lists
    // every branch the server can see for this repo and lets the user switch.
    // (Previously, when auto-push was OFF the chip deep-linked to Notify
    // Settings, which felt broken — "the branch button just opens Notify
    // Settings". The auto-push toggle + notify-settings shortcut now live INSIDE
    // the picker sheet so the chip's primary job is branch selection.)
    final choice = await showModalBottomSheet<_BranchChoice>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _BranchPickerSheet(
        repository: widget.repoFullName ?? '',
        gitProvider: widget.gitProvider,
        initial: _branch,
        autoPushEnabled: _autoPushEnabled,
      ),
    );
    if (choice == null || !mounted) return;
    // The sheet can ask us to open the full Notify settings screen (e.g. to
    // toggle auto-push on/off or set the rich per-project notify config).
    if (choice.openNotifySettings) {
      context.pushNamed(NotifySettingsScreen.routeName);
      return;
    }
    await _persist(choice);
  }

  Future<void> _persist(_BranchChoice choice) async {
    final clear = choice.clear || choice.branch.trim().isEmpty;
    final next = clear ? null : choice.branch.trim();
    // Write shared default (F2) so other screens see the same selection.
    final repo = widget.repoFullName;
    final prov = widget.gitProvider;
    if (repo != null && repo.isNotEmpty && prov != null && prov.isNotEmpty) {
      final repoKey = branchDefaultRepoKey(provider: prov, repoFullName: repo);
      ref.read(perProjectDefaultBranchProvider(repoKey).notifier).set(next);
    }
    final diff = <String, dynamic>{
      'auto_push': <String, dynamic>{'default_branch': next},
    };

    final service = ref.read(notifySettingsServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final messenger = ScaffoldMessenger.of(context);

    // Optimistic: reflect the new branch in the chip immediately, then confirm
    // (or revert) against the server (PRD §3.6).
    final prev = _branch;
    setState(() => _branch = next);

    final repoKey = widget.repoKey;
    String? error;
    if (repoKey != null && repoKey.isNotEmpty) {
      final r = await service.putProjectOverride(
        baseUrl: baseUrl,
        repoKey: repoKey,
        overrides: diff,
        repoLabel: widget.repoLabel,
      );
      switch (r) {
        case ProjectOverrideWriteOk(:final override):
          if (mounted) setState(() => _branch = override.branch);
        case ProjectOverrideWriteUnauthorized():
          error = 'Your session expired. Please sign in again.';
        case ProjectOverrideWriteError(:final message):
          error = message;
      }
    } else {
      final r = await service.updateSettings(baseUrl: baseUrl, diff: diff);
      switch (r) {
        case NotifySettingsLoadOk(:final result):
          if (mounted) {
            setState(() => _branch = result.settings.autoPush.defaultBranch);
          }
        case NotifySettingsLoadUnauthorized():
          error = 'Your session expired. Please sign in again.';
        case NotifySettingsLoadError(:final message):
          error = message;
      }
    }

    if (!mounted) return;
    if (error != null) {
      setState(() => _branch = prev);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not update branch: $error')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = !_autoPushEnabled;

    final chip = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 140),
      child: Material(
        color: muted
            ? scheme.surfaceContainerHighest
            : scheme.secondaryContainer,
        shape: const StadiumBorder(),
        elevation: muted ? 0 : 1,
        child: InkWell(
          key: const ValueKey('chat-branch-chip'),
          customBorder: const StadiumBorder(),
          onTap: _onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.call_split,
                  size: 16,
                  color: muted
                      ? scheme.onSurfaceVariant
                      : scheme.onSecondaryContainer,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: Text(
                      _label,
                      key: ValueKey('chat-branch-label-$_label'),
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: muted
                            ? scheme.onSurfaceVariant
                            : scheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Center(
        child: muted
            ? Tooltip(
                key: const ValueKey('chat-branch-chip-off-tooltip'),
                message: 'Branch: tap to view & switch branches '
                    '(auto-push is off)',
                child: chip,
              )
            : chip,
      ),
    );
  }
}

/// Result of the branch picker — a chosen branch name, `clear` for "use the
/// current checked-out branch" (persisted as JSON `null`), or
/// `openNotifySettings` to bounce the caller to the full Notify settings screen
/// (e.g. to flip auto-push on/off).
class _BranchChoice {
  const _BranchChoice({
    this.branch = '',
    this.clear = false,
    this.openNotifySettings = false,
  });
  final String branch;
  final bool clear;
  final bool openNotifySettings;
}

/// Branch picker bottom-sheet body. A [StatefulWidget] so it owns and disposes
/// its own [TextEditingController] cleanly (disposing inline after the sheet
/// pops races the exit animation and corrupts the focus scope — see the
/// guardrails). The field doubles as the search box AND the free-text fallback:
/// the typed text searches `/git/branches/search` and, if the user wants a
/// branch that isn't listed (or the endpoint is unavailable), "Use this branch"
/// commits the raw text.
class _BranchPickerSheet extends ConsumerStatefulWidget {
  const _BranchPickerSheet({
    required this.repository,
    required this.gitProvider,
    required this.initial,
    this.autoPushEnabled = false,
  });

  final String repository;
  final String? gitProvider;
  final String? initial;

  /// Whether auto-push is currently enabled — drives the explainer banner at
  /// the top of the sheet (so the user understands whether the branch they pick
  /// will actually be pushed to, or just remembered for when they enable it).
  final bool autoPushEnabled;

  @override
  ConsumerState<_BranchPickerSheet> createState() => _BranchPickerSheetState();
}

class _BranchPickerSheetState extends ConsumerState<_BranchPickerSheet> {
  late final TextEditingController _field =
      TextEditingController(text: widget.initial ?? '');

  bool _loading = false;
  String? _error;
  List<String> _branches = const <String>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _search());
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    // The service now REQUIRES a non-empty repository + provider (F2). When this
    // chat has no resolved repo yet, skip the call and degrade to the free-text
    // field instead of throwing ArgumentError.
    if (widget.repository.trim().isEmpty) {
      if (!mounted) return;
      setState(() {
        _branches = const <String>[];
        _loading = false;
        _error = 'No repository for this chat yet — type a branch name.';
      });
      return;
    }
    final service = ref.read(gitBranchesServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await service.search(
      baseUrl: baseUrl,
      repository: widget.repository,
      provider: widget.gitProvider ?? 'github',
      query: _field.text,
    );
    if (!mounted) return;
    switch (result) {
      case GitBranchesOk(:final branches):
        setState(() {
          _branches = branches;
          _loading = false;
        });
      case GitBranchesUnauthorized():
        setState(() {
          _branches = const <String>[];
          _loading = false;
          _error = 'Your session expired — type a branch name instead.';
        });
      case GitBranchesError(:final message):
        setState(() {
          _branches = const <String>[];
          _loading = false;
          _error = '$message Type a branch name instead.';
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final typed = _field.text.trim();
    final showUseTyped =
        typed.isNotEmpty && !_branches.contains(typed);

    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 8,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Branch for this repo',
                    style: theme.textTheme.titleMedium),
              ),
              TextButton.icon(
                key: const ValueKey('chat-branch-open-notify-settings'),
                icon: const Icon(Icons.tune, size: 18),
                label: const Text('Notify settings'),
                onPressed: () => Navigator.of(context)
                    .pop(const _BranchChoice(openNotifySettings: true)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          // Make the auto-push state explicit so picking a branch never feels
          // like a no-op when auto-push happens to be off.
          Container(
            key: const ValueKey('chat-branch-autopush-banner'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: widget.autoPushEnabled
                  ? theme.colorScheme.secondaryContainer
                  : theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(
                  widget.autoPushEnabled
                      ? Icons.cloud_upload_outlined
                      : Icons.cloud_off_outlined,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.autoPushEnabled
                        ? 'Auto-push is ON. The branch you pick is where commits '
                            'land after each chat.'
                        : 'Auto-push is OFF. You can still set the target branch '
                            'here — turn auto-push on in Notify settings to use it.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Leave it on “current” to follow whatever branch is checked out.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('chat-branch-search-field'),
            controller: _field,
            decoration: InputDecoration(
              labelText: 'Search or type a branch',
              prefixIcon: const Icon(Icons.search),
              border: const OutlineInputBorder(),
              suffixIcon: _loading
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : null,
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _search(),
          ),
          const SizedBox(height: 8),
          ListTile(
            key: const ValueKey('chat-branch-use-current'),
            leading: const Icon(Icons.my_location),
            title: const Text('Use current branch'),
            subtitle: const Text('Follow the checked-out branch'),
            onTap: () =>
                Navigator.of(context).pop(const _BranchChoice(clear: true)),
          ),
          if (showUseTyped)
            ListTile(
              key: const ValueKey('chat-branch-freetext-save'),
              leading: const Icon(Icons.add),
              title: Text('Use “$typed”'),
              subtitle: const Text('Set this exact branch name'),
              onTap: () =>
                  Navigator.of(context).pop(_BranchChoice(branch: typed)),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _error!,
                key: const ValueKey('chat-branch-error'),
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.error),
              ),
            ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final b in _branches)
                  ListTile(
                    key: ValueKey('chat-branch-option-$b'),
                    leading: const Icon(Icons.call_split),
                    title: Text(b),
                    trailing: b == (widget.initial ?? '')
                        ? const Icon(Icons.check, color: Colors.green)
                        : null,
                    onTap: () =>
                        Navigator.of(context).pop(_BranchChoice(branch: b)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
