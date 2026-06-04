// The Project Settings surface (GoCode Project Settings PRD §5.2 / Phase-3).
//
// This iteration builds the TOP of the single-scroll screen — the two
// foundational groups the PRD's acceptance criteria turn on:
//   1. Models       — the five per-project default-LLM overrides (default model,
//      Default Autopilot Model, oracle, oracle-prime, sentinel). Each writes the
//      matching `llm.*` override; a blank value clears it back to "inherit
//      global".
//   2. Git publishing — the git-publish defaults PRD B reads: a default-branch
//      picker, the publish-mode segmented control (Merge & push [default] vs
//      Create PR), the auto-publish switch (OFF by default, gated by a
//      first-enable confirmation that explains it pushes code automatically),
//      and the protected-branch guard switch (OFF by default).
//
//   3. Notify (auto-push / stop hook) — a single row that routes to the Notify
//      PRD's `NotifySettingsScreen` (single source of truth; we do NOT rebuild
//      that UI, PRD §5.2 / NG3). If the Notify route isn't wired yet (older
//      build / no router in a test harness) the row degrades to a disabled
//      "coming soon" tile rather than crashing.
//   4. Phone notifications — the `push.*` Firebase toggles (Autopilot finished/
//      halted/asked-a-question, chat reply) plus an optional quiet-hours window
//      (`push.quiet_hours == null` = off). These are DISTINCT from Notify: Notify
//      is the dev-machine git stop-hook; push is app-side phone pings (PRD §3).
//
// The entry-point rows / route registration (the next Phase-3 task) slot in via
// `project_detail_screen.dart` + the Settings Hub — this screen is reached, not
// self-registering.
//
// Scope-aware: constructed with a `repoKey` it edits that repo's EFFECTIVE
// (merged `global ← override`) view and renders an "Inheriting global · Override"
// affordance per field; constructed without one it edits the GLOBAL defaults
// blob (no inherit chips — global IS the source). All writes flow through
// [ProjectSettingsController] (Phase-2) with optimistic + revert semantics, so
// every control feels instant and never lies about the stored value. The screen
// never supplies a `user_id` (per-user isolation, PRD §A7). Reuse the app's
// Material 3 primitives (`SwitchListTile`, `SegmentedButton`, `ListTile`,
// `showModalBottomSheet`) — no new design system (PRD §5).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/server/server_config.dart';
import '../../conversations/profiles_service.dart';
import '../global_mcps_screen.dart';
import '../mcp/recommended_flag.dart';
import '../notify/notify_settings_screen.dart';
import 'project_settings_controller.dart';
import 'project_settings_model.dart';

/// The Project Settings screen (PRD §5.2). Opened per-repo (pass [repoKey] +
/// optional [repoLabel]) for the effective override view, or with no repo for
/// the global defaults. Built incrementally across Phase 3; this file owns the
/// Models + Git-publishing groups.
class ProjectSettingsScreen extends ConsumerStatefulWidget {
  const ProjectSettingsScreen({super.key, this.repoKey, this.repoLabel});

  /// The repo this screen edits, or `null` for the GLOBAL defaults scope.
  final String? repoKey;

  /// A human label (e.g. `owner/repo`) for the app bar + override metadata.
  final String? repoLabel;

  static const String routePath = '/settings/project';
  static const String routeName = 'projectSettings';

  @override
  ConsumerState<ProjectSettingsScreen> createState() =>
      _ProjectSettingsScreenState();
}

class _ProjectSettingsScreenState extends ConsumerState<ProjectSettingsScreen> {
  @override
  void initState() {
    super.initState();
    // Defer the first load to after the first frame so the controller's state
    // change doesn't fire during build (same pattern as notify_settings).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(projectSettingsControllerProvider.notifier).refresh(
            repoKey: widget.repoKey,
            repoLabel: widget.repoLabel,
          );
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(projectSettingsControllerProvider);
    final controller = ref.read(projectSettingsControllerProvider.notifier);
    final isProject = widget.repoKey != null;
    final title = isProject
        ? (widget.repoLabel?.trim().isNotEmpty == true
            ? widget.repoLabel!.trim()
            : 'Project settings')
        : 'Project defaults';

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: state.isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: () => controller.refresh(),
              child: ListView(
                key: const ValueKey('project-settings-list'),
                padding: const EdgeInsets.only(bottom: 32),
                children: [
                  if (isProject) _ScopeBanner(state: state),
                  if (state.saving)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: LinearProgressIndicator(
                        key: ValueKey('project-settings-saving-indicator'),
                      ),
                    ),
                  const _SectionHeader('Models'),
                  _ModelsGroup(state: state, controller: controller),
                  const _SectionHeader('Git publishing'),
                  _GitPublishingGroup(state: state, controller: controller),
                  // T15: the two notification layers are co-located under one
                  // "Notifications" group with clearly labelled sub-headers.
                  // They are DIFFERENT layers (PRD §3 "Why notify and push are
                  // separate") so their toggles are NOT merged — only grouped +
                  // labelled so they don't read as duplicate device-notify
                  // logic.
                  const _SectionHeader('Notifications'),
                  const _NotifySubHeader(
                    title: 'Git stop-hook (your computer)',
                    explainer:
                        'Auto-push & commit-message settings that run on your '
                        'dev machine when a coding run finishes.',
                  ),
                  const _NotifyGroup(),
                  const _NotifySubHeader(
                    title: 'Phone alerts (this app, FCM)',
                    explainer:
                        'Push pings sent to this phone via Firebase when '
                        'Autopilot or a chat event happens.',
                  ),
                  _PhoneNotificationsGroup(
                      state: state, controller: controller),
                  // T21(b): an explicit, plainly-labelled entry into the MCP
                  // opt-in/opt-out surface ([GlobalMcpsScreen]) so the opt-out
                  // engine is reachable from a Settings screen — not buried
                  // behind the ⭐ "Recommended MCPs" icon. Account-wide, so it
                  // links to the same screen in both global and per-repo scope.
                  const _SectionHeader('Agents & integrations'),
                  const _AgentsIntegrationsGroup(),
                  if (state.unauthorized || state.lastError != null)
                    _MessageBanner(
                      message: state.unauthorized
                          ? 'Your session expired. Please sign in again.'
                          : state.lastError!,
                    ),
                ],
              ),
            ),
    );
  }
}

// --------------------------------------------------------------------------
// Per-project scope banner + revert
// --------------------------------------------------------------------------

/// In per-project mode: a banner explaining the inherit/override model and — when
/// at least one field is overridden — a "Revert all to global" action that drops
/// the WHOLE per-repo override (PRD §5.2 "revert clears the override"; the only
/// server-side revert is the whole-override DELETE, [revertToGlobal]).
class _ScopeBanner extends StatelessWidget {
  const _ScopeBanner({required this.state});

  final ProjectSettingsState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasOverride = state.overridden.isNotEmpty;
    return Card(
      key: const ValueKey('project-settings-scope-banner'),
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'These settings override the global defaults for this project. '
              'Fields you haven’t changed inherit the global value.',
              style: theme.textTheme.bodyMedium,
            ),
            if (hasOverride) ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const ValueKey('project-settings-revert-button'),
                  icon: const Icon(Icons.settings_backup_restore),
                  label: const Text('Revert all to global'),
                  onPressed:
                      state.saving ? null : () => _confirmRevert(context),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _confirmRevert(BuildContext context) async {
    final container = ProviderScope.containerOf(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('project-settings-revert-dialog'),
        title: const Text('Revert to global defaults?'),
        content: const Text(
          'This clears every override for this project, so it goes back to '
          'following your global project defaults. You can override fields '
          'again at any time.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('project-settings-revert-cancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('project-settings-revert-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Revert'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await container
          .read(projectSettingsControllerProvider.notifier)
          .revertToGlobal();
    }
  }
}

/// The "Inheriting global · Override" affordance shown beside a field in
/// per-project mode. Renders a compact chip: an outlined "Inheriting global" when
/// the field is NOT overridden, or a filled "Override" when it is. Hidden
/// entirely in global mode (global IS the source — nothing to inherit from).
class _InheritChip extends StatelessWidget {
  const _InheritChip({required this.state, required this.path});

  final ProjectSettingsState state;

  /// The dotted leaf path (e.g. `git_publish.mode`) this chip reflects.
  final String path;

  @override
  Widget build(BuildContext context) {
    if (!state.isProjectScope) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final overridden = state.isOverridden(path);
    final key = ValueKey('project-settings-chip-$path');
    if (overridden) {
      return Chip(
        key: key,
        label: const Text('Override'),
        visualDensity: VisualDensity.compact,
        backgroundColor: theme.colorScheme.primaryContainer,
        labelStyle: TextStyle(color: theme.colorScheme.onPrimaryContainer),
        side: BorderSide.none,
      );
    }
    return Chip(
      key: key,
      label: const Text('Inheriting global'),
      visualDensity: VisualDensity.compact,
      labelStyle: theme.textTheme.bodySmall,
    );
  }
}

// --------------------------------------------------------------------------
// 1. Models — per-project default-LLM overrides
// --------------------------------------------------------------------------

/// One Models row: the field label/description, the currently-selected profile
/// name (or "Inherit global default"), the value, and the setter to apply a new
/// profile name (or null to clear → inherit).
class _ModelRow {
  const _ModelRow({
    required this.path,
    required this.title,
    required this.description,
    required this.value,
    required this.apply,
  });

  /// Dotted leaf path inside the `llm` block (drives the ValueKey + chip).
  final String path;
  final String title;
  final String description;

  /// The profile name override, or null = inherit the global value.
  final String? value;

  /// Persists a new profile name (trimmed) or null = clear the override.
  final Future<void> Function(String? profile) apply;
}

/// Models group (PRD §5.2 "Models"): the per-project default-LLM overrides.
///
/// T20: each row now opens a **profile picker** (the saved-LLM-profiles
/// bottom-sheet, same source as the chat `model_badge.dart`) plus an "Inherit
/// global default" option — no more free-text profile-name entry. "Default
/// model" and "Sentinel review model" stay top-level; the Autopilot models
/// (default Autopilot model, oracle, oracle-prime, and the not-yet-server-backed
/// Worker) collapse under one `ExpansionTile` so the list isn't tall. A concise
/// one-line explainer accompanies Autopilot and every model row.
class _ModelsGroup extends StatelessWidget {
  const _ModelsGroup({required this.state, required this.controller});

  final ProjectSettingsState state;
  final ProjectSettingsController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final llm = state.settings.llm;

    final defaultRow = _ModelRow(
      path: 'llm.default_profile',
      title: 'Default model',
      description: 'Used for everyday chat in this project.',
      value: llm.defaultProfile,
      apply: controller.setDefaultProfile,
    );
    final sentinelRow = _ModelRow(
      path: 'llm.sentinel_review_profile',
      title: 'Sentinel review model',
      description: 'Reviews each change for bugs before it lands.',
      value: llm.sentinelReviewProfile,
      apply: controller.setSentinelReviewProfile,
    );
    final autopilotRows = <_ModelRow>[
      _ModelRow(
        path: 'llm.default_autopilot_profile',
        title: 'Default Autopilot model',
        description: 'Drives the build loop — writes and edits the code.',
        value: llm.defaultAutopilotProfile,
        apply: controller.setDefaultAutopilotProfile,
      ),
      _ModelRow(
        path: 'llm.autopilot_oracle_profile',
        title: 'Autopilot oracle',
        description: 'Answers the loop’s blocking questions when it’s stuck.',
        value: llm.autopilotOracleProfile,
        apply: controller.setAutopilotOracleProfile,
      ),
      _ModelRow(
        path: 'llm.autopilot_oracle_prime_profile',
        title: 'Oracle prime',
        description: 'The escalation oracle for the harder judgement calls.',
        value: llm.autopilotOraclePrimeProfile,
        apply: controller.setAutopilotOraclePrimeProfile,
      ),
    ];

    return Column(
      children: [
        _modelTile(context, defaultRow),
        ExpansionTile(
          key: const ValueKey('project-settings-autopilot-models-group'),
          leading: const Icon(Icons.smart_toy_outlined),
          title: const Text('Autopilot models'),
          subtitle: const Text(
            'Autopilot runs multi-step coding loops on its own.',
          ),
          childrenPadding: const EdgeInsets.only(bottom: 8),
          children: [
            for (final row in autopilotRows) _modelTile(context, row),
            // Worker — there is NO server-side `llm` field for it yet (the
            // project-settings schema's LLM slots are default / autopilot /
            // oracle / oracle-prime / sentinel — no `worker`). Surface it as a
            // disabled, clearly-labelled placeholder rather than writing to a
            // key the server would reject. Tracked in
            // docs/server-notes/2026-06-05-T20-autopilot-worker-llm-field.md
            // (`### Needs server field`). T20 (b).
            ListTile(
              key: const ValueKey(
                  'project-settings-llm.autopilot_worker_profile-disabled'),
              leading: const Icon(Icons.engineering_outlined),
              title: const Text('Worker'),
              isThreeLine: true,
              subtitle: Text(
                'Per-task sub-agent the oracle hands work to.\n'
                'Coming soon — needs a server field.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              enabled: false,
            ),
          ],
        ),
        _modelTile(context, sentinelRow),
      ],
    );
  }

  /// A single tappable model row: title, the selected profile (or "Inherit
  /// global default"), a muted one-line explainer, and the inherit/override
  /// chip. Tapping opens the [_ModelProfilePickerSheet].
  Widget _modelTile(BuildContext context, _ModelRow row) {
    final theme = Theme.of(context);
    final selected = (row.value == null || row.value!.trim().isEmpty)
        ? 'Inherit global default'
        : row.value!.trim();
    return ListTile(
      key: ValueKey('project-settings-${row.path}'),
      leading: const Icon(Icons.psychology_outlined),
      title: Text(row.title),
      isThreeLine: true,
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(selected),
          Text(
            row.description,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _InheritChip(state: state, path: row.path),
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right),
        ],
      ),
      enabled: !state.saving,
      onTap: () => _pickProfile(context, row),
    );
  }

  Future<void> _pickProfile(BuildContext context, _ModelRow row) async {
    final result = await showModalBottomSheet<_ProfileChoice>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) =>
          _ModelProfilePickerSheet(title: row.title, current: row.value),
    );
    if (result == null) return;
    await row.apply(result.clear ? null : result.profile);
  }
}

/// Result of the profile entry sheet — a chosen profile name, or an explicit
/// "inherit global" (clears the override to JSON null).
class _ProfileChoice {
  const _ProfileChoice({this.profile = '', this.clear = false});
  final String profile;
  final bool clear;
}

/// Profile-picker bottom-sheet for a single Models row (T20). Fetches the
/// user's saved LLM profiles (`GET /settings/profiles`, the same source the chat
/// model badge uses) and lets them pick one or choose "Inherit global default".
/// A [ConsumerStatefulWidget] so it can read the profiles service + server
/// config and own its own load state. Pops a [_ProfileChoice]: `clear: true` for
/// inherit, or a concrete `profile` name. The user's globally-active profile is
/// starred (★); the currently-bound choice is check-marked.
class _ModelProfilePickerSheet extends ConsumerStatefulWidget {
  const _ModelProfilePickerSheet({required this.title, required this.current});

  final String title;

  /// The currently-selected profile name (override), or null = inheriting.
  final String? current;

  @override
  ConsumerState<_ModelProfilePickerSheet> createState() =>
      _ModelProfilePickerSheetState();
}

class _ModelProfilePickerSheetState
    extends ConsumerState<_ModelProfilePickerSheet> {
  bool _loading = true;
  String? _error;
  List<LlmProfile> _profiles = const <LlmProfile>[];
  String? _activeProfile;

  @override
  void initState() {
    super.initState();
    // ignore: discarded_futures
    _load();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final service = ref.read(profilesServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await service.list(baseUrl: baseUrl);
    if (!mounted) return;
    switch (result) {
      case ListProfilesOk(:final profiles, :final activeProfile):
        setState(() {
          _loading = false;
          _profiles = profiles;
          _activeProfile = activeProfile;
        });
      case ListProfilesUnauthorized():
        setState(() {
          _loading = false;
          _error = 'Your session expired. Please sign in again.';
        });
      case ListProfilesError(:final message):
        setState(() {
          _loading = false;
          _error = message;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final current = widget.current?.trim();
    final isInheriting = current == null || current.isEmpty;

    Widget body;
    if (_loading) {
      body = const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (_error != null) {
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 48, color: scheme.error),
            const SizedBox(height: 8),
            Text("Couldn't load profiles",
                style: theme.textTheme.titleMedium, textAlign: TextAlign.center),
            const SizedBox(height: 4),
            Text(
              _error!,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton.tonal(
              key: const ValueKey('project-settings-profile-picker-retry'),
              onPressed: _load,
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    } else {
      body = ListView(
        key: const ValueKey('project-settings-profile-picker-list'),
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        children: [
          // "Inherit global default" is always the first, always-available row.
          ListTile(
            key: const ValueKey('project-settings-profile-picker-inherit'),
            leading: Icon(
              isInheriting ? Icons.check_circle : Icons.public,
              color: isInheriting ? scheme.primary : scheme.onSurfaceVariant,
            ),
            title: const Text('Inherit global default'),
            subtitle: const Text('Use the global default for this slot.'),
            onTap: () => Navigator.of(context)
                .pop(const _ProfileChoice(clear: true)),
          ),
          if (_profiles.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                'No saved profiles yet. Create one in Settings → Profiles.',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            )
          else
            for (final p in _profiles)
              ListTile(
                key: ValueKey(
                    'project-settings-profile-picker-row-${p.name}'),
                leading: Icon(
                  p.name == current ? Icons.check_circle : Icons.tune,
                  color:
                      p.name == current ? scheme.primary : scheme.onSurfaceVariant,
                ),
                title: Row(
                  children: [
                    Flexible(
                      child: Text(
                        p.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (p.name == _activeProfile)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child:
                            Icon(Icons.star, size: 16, color: scheme.primary),
                      ),
                  ],
                ),
                subtitle: p.model == null
                    ? null
                    : Text(p.model!,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () => Navigator.of(context)
                    .pop(_ProfileChoice(profile: p.name)),
              ),
        ],
      );
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: scheme.outlineVariant,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(widget.title, style: theme.textTheme.titleMedium),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Flexible(child: body),
          ],
        ),
      ),
    );
  }
}

// --------------------------------------------------------------------------
// 2. Git publishing — the defaults PRD B reads
// --------------------------------------------------------------------------

/// Git-publishing group (PRD §5.2 "Git publishing"): default-branch picker,
/// publish-mode segmented control (Merge & push default vs Create PR), the
/// auto-publish switch (OFF default, first-enable confirm), and the
/// protected-branch guard switch (OFF default).
class _GitPublishingGroup extends StatelessWidget {
  const _GitPublishingGroup({required this.state, required this.controller});

  final ProjectSettingsState state;
  final ProjectSettingsController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final git = state.settings.gitPublish;
    final branchLabel =
        (git.defaultBranch == null || git.defaultBranch!.trim().isEmpty)
            ? 'Current branch'
            : git.defaultBranch!.trim();

    return Column(
      children: [
        // --- Default target branch ---
        ListTile(
          key: const ValueKey('project-settings-branch-tile'),
          leading: const Icon(Icons.call_split),
          title: const Text('Default branch'),
          subtitle: Text(branchLabel),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _InheritChip(state: state, path: 'git_publish.default_branch'),
              const SizedBox(width: 4),
              const Icon(Icons.chevron_right),
            ],
          ),
          enabled: !state.saving,
          onTap: () => _pickBranch(context),
        ),
        // --- Publish mode (segmented) ---
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: Text('Publish mode', style: theme.textTheme.bodyLarge),
              ),
              _InheritChip(state: state, path: 'git_publish.mode'),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: SegmentedButton<GitPublishMode>(
              key: const ValueKey('project-settings-publish-mode-segmented'),
              segments: const [
                ButtonSegment<GitPublishMode>(
                  value: GitPublishMode.mergePush,
                  icon: Icon(Icons.merge_type),
                  label: Text('Merge & push'),
                ),
                ButtonSegment<GitPublishMode>(
                  value: GitPublishMode.createPr,
                  icon: Icon(Icons.compare_arrows),
                  label: Text('Create PR'),
                ),
              ],
              selected: <GitPublishMode>{git.mode},
              onSelectionChanged: state.saving
                  ? null
                  : (sel) => controller.setPublishMode(sel.first),
            ),
          ),
        ),
        // --- Auto-publish when Autopilot finishes (first-enable confirm) ---
        SwitchListTile(
          key: const ValueKey('project-settings-autopublish-switch'),
          secondary: const Icon(Icons.cloud_upload_outlined),
          title: const Text('Auto-publish when Autopilot finishes'),
          subtitle: Text(
            git.mode == GitPublishMode.createPr
                ? 'Open a PR automatically when an Autopilot loop finishes. '
                    'Off by default.'
                : 'Merge & push automatically when an Autopilot loop finishes. '
                    'Off by default.',
          ),
          value: git.autoOnFinish,
          onChanged: state.saving
              ? null
              : (v) => _onAutoPublishToggle(context, next: v),
        ),
        // --- Protected-branch guard ---
        SwitchListTile(
          key: const ValueKey('project-settings-allow-protected-switch'),
          secondary:
              Icon(Icons.shield_outlined, color: theme.colorScheme.error),
          title: const Text('Allow publishing to protected branches'),
          subtitle: Text(
            'Off keeps you safe: publishing to main/master is blocked. Turn on '
            'only if you really want to ship straight to a protected branch.',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.error),
          ),
          value: git.allowProtectedBranch,
          onChanged: state.saving
              ? null
              : (v) => controller.setAllowProtectedBranch(v),
        ),
        if (state.isProjectScope)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                _InheritChip(
                    state: state, path: 'git_publish.auto_on_finish'),
                const SizedBox(width: 8),
                _InheritChip(
                    state: state, path: 'git_publish.allow_protected_branch'),
              ],
            ),
          ),
      ],
    );
  }

  /// Turning OFF persists immediately; turning ON shows the first-enable
  /// confirmation (PRD §5.2 — "first-enable confirm dialog explaining it pushes
  /// code automatically") and only persists if the user confirms.
  Future<void> _onAutoPublishToggle(
    BuildContext context, {
    required bool next,
  }) async {
    if (!next) {
      await controller.setAutoOnFinish(false);
      return;
    }
    final isPr = state.settings.gitPublish.mode == GitPublishMode.createPr;
    final action = isPr
        ? 'open a pull request with your changes'
        : 'commit, merge, and push your changes';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('project-settings-confirm-enable-dialog'),
        title: const Text('Turn on auto-publish?'),
        content: Text(
          'When an Autopilot loop finishes here, GoCode will $action '
          'automatically — without asking first.\n\n'
          'Protected branches stay blocked unless you allow them, and you can '
          'turn this off any time.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('project-settings-confirm-enable-cancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('project-settings-confirm-enable-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Turn on'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await controller.setAutoOnFinish(true);
    }
  }

  Future<void> _pickBranch(BuildContext context) async {
    final result = await showModalBottomSheet<_BranchChoice>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _BranchSheet(
        initial: state.settings.gitPublish.defaultBranch ?? '',
      ),
    );
    if (result == null) return;
    await controller.setDefaultBranch(result.clear ? null : result.branch);
  }
}

/// Result of the branch picker bottom sheet — a chosen branch name or an explicit
/// "use current" (clears the override to JSON null = repo HEAD branch).
class _BranchChoice {
  const _BranchChoice({this.branch = '', this.clear = false});
  final String branch;
  final bool clear;
}

/// Branch picker bottom-sheet body. A [StatefulWidget] so it owns and disposes
/// its own [TextEditingController] cleanly (disposing inline after the sheet pops
/// races the exit animation and corrupts the focus scope — guardrail 2026-06-03).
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
          Text('Default branch', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Leave blank to publish to whatever branch is checked out.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('project-settings-branch-field'),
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
                key: const ValueKey('project-settings-branch-use-current'),
                onPressed: () =>
                    Navigator.of(context).pop(const _BranchChoice(clear: true)),
                child: const Text('Use current branch'),
              ),
              const Spacer(),
              FilledButton(
                key: const ValueKey('project-settings-branch-save'),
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
// 3. Notify (auto-push / stop hook) — route to the Notify PRD's surface
// --------------------------------------------------------------------------

/// Notify group (PRD §5.2 "Notify (auto-push / stop hook)"): a single row that
/// routes to the Notify PRD's [NotifySettingsScreen] — the single source of
/// truth for auto-push / stop-hook settings, which we deliberately do NOT
/// rebuild here (PRD §5.2 / NG3).
///
/// Graceful degradation (PRD §5.2 — "degrade gracefully if the Notify screen
/// isn't present yet … never crash"): navigation goes through go_router by
/// name. If there's no router in scope (a plain-`MaterialApp` test harness) or
/// the Notify route isn't registered (an older build where the Notify PRD hasn't
/// shipped), the row renders as a DISABLED "coming soon" tile instead of a live
/// link — so a tap can never throw an unknown-route error.
class _NotifyGroup extends StatelessWidget {
  const _NotifyGroup();

  @override
  Widget build(BuildContext context) {
    // The Notify route is compile-time present (imported) and registered in
    // `app.dart`, so the only "not present" case in practice is a context with
    // no go_router in scope (a plain-`MaterialApp` test harness). Detecting that
    // — rather than calling `context.pushNamed` blind — keeps a tap from ever
    // throwing an unknown-route assertion.
    final available = GoRouter.maybeOf(context) != null;

    if (!available) {
      return const ListTile(
        key: ValueKey('project-settings-notify-tile'),
        leading: Icon(Icons.notifications_off_outlined),
        title: Text('GoCode Notify'),
        subtitle: Text('Auto-push & stop-hook settings — coming soon'),
        enabled: false,
      );
    }

    return ListTile(
      key: const ValueKey('project-settings-notify-tile'),
      leading: const Icon(Icons.notifications_active_outlined),
      title: const Text('GoCode Notify'),
      subtitle: const Text('Auto-push, quiet hours, what gets notified'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.pushNamed(NotifySettingsScreen.routeName),
    );
  }
}

/// T21(b): deep-link into the MCP opt-in/opt-out surface ([GlobalMcpsScreen]).
/// Gives the opt-out engine a plainly-labelled "Agents & integrations — turn
/// any on/off" entry from a Settings screen, instead of being hidden behind the
/// ⭐ "Recommended MCPs" icon. The opt-in state is per-USER (account-wide), so
/// this links to the same screen regardless of project scope.
///
/// Gated behind [kRecommendedMcpsEnabled] to match the existing
/// "Browse recommended" gating rationale (`mcp_global_screen.dart`): hide the
/// opt-in entry point if the per-user reconciler is ever turned back off.
/// Route-presence is detected the same way as [_NotifyGroup] so a plain
/// `MaterialApp` test harness can't trip an unknown-route assertion.
class _AgentsIntegrationsGroup extends StatelessWidget {
  const _AgentsIntegrationsGroup();

  @override
  Widget build(BuildContext context) {
    if (!kRecommendedMcpsEnabled) return const SizedBox.shrink();
    final available = GoRouter.maybeOf(context) != null;

    if (!available) {
      return const ListTile(
        key: ValueKey('project-settings-agents-integrations-tile'),
        leading: Icon(Icons.hub_outlined),
        title: Text('Agents & integrations'),
        subtitle: Text('Turn Sentinel, Obsidian, MemPalace & more on or off'),
        enabled: false,
      );
    }

    return ListTile(
      key: const ValueKey('project-settings-agents-integrations-tile'),
      leading: const Icon(Icons.hub_outlined),
      title: const Text('Agents & integrations'),
      subtitle: const Text(
        'Turn any integration on or off — Sentinel, Obsidian, MemPalace, '
        'Playwright & more (applies to your account).',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.pushNamed(GlobalMcpsScreen.routeName),
    );
  }
}

// --------------------------------------------------------------------------
// 4. Phone notifications — the push.* Firebase toggles + quiet hours
// --------------------------------------------------------------------------

/// Phone-notifications group (PRD §5.2 "Phone notifications"): the four `push.*`
/// event toggles (Autopilot finished/halted/asked-a-question, chat reply) plus
/// an optional quiet-hours window. These are app-side Firebase pings, DISTINCT
/// from the Notify stop-hook above (PRD §3 "Why notify and push are separate").
///
/// `push.quiet_hours == null` IS the disabled state, so the quiet-hours switch
/// toggles between `null` and a default [PushQuietHours]; when on, the start/end
/// tiles edit the window (the device-local time zone is shown, not edited).
class _PhoneNotificationsGroup extends StatelessWidget {
  const _PhoneNotificationsGroup({
    required this.state,
    required this.controller,
  });

  final ProjectSettingsState state;
  final ProjectSettingsController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final push = state.settings.push;
    final quiet = push.quietHours;

    Widget toggle({
      required String keySuffix,
      required IconData icon,
      required String title,
      required String subtitle,
      required bool value,
      required Future<void> Function(bool) onChanged,
    }) {
      return SwitchListTile(
        key: ValueKey('project-settings-push-$keySuffix-switch'),
        secondary: Icon(icon),
        title: Text(title),
        subtitle: Text(subtitle),
        isThreeLine: false,
        value: value,
        onChanged: state.saving ? null : (v) => onChanged(v),
      );
    }

    return Column(
      children: [
        toggle(
          keySuffix: 'autopilot-finished',
          icon: Icons.check_circle_outline,
          title: 'Autopilot finished',
          subtitle: 'Ping my phone when an Autopilot loop finishes.',
          value: push.autopilotFinished,
          onChanged: controller.setPushAutopilotFinished,
        ),
        toggle(
          keySuffix: 'autopilot-halted',
          icon: Icons.pause_circle_outline,
          title: 'Autopilot halted',
          subtitle: 'Ping me if a loop halts or hits an error.',
          value: push.autopilotHalted,
          onChanged: controller.setPushAutopilotHalted,
        ),
        toggle(
          keySuffix: 'autopilot-question',
          icon: Icons.help_outline,
          title: 'Autopilot asked a question',
          subtitle: 'Ping me when a loop needs an answer to continue.',
          value: push.autopilotQuestion,
          onChanged: controller.setPushAutopilotQuestion,
        ),
        toggle(
          keySuffix: 'chat-reply',
          icon: Icons.chat_bubble_outline,
          title: 'Chat reply',
          subtitle: 'Ping me when a chat reply arrives.',
          value: push.chatReply,
          onChanged: controller.setPushChatReply,
        ),
        // Per-project inherit/override chips for the four push leaves.
        if (state.isProjectScope)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                _InheritChip(state: state, path: 'push.autopilot_finished'),
                _InheritChip(state: state, path: 'push.autopilot_halted'),
                _InheritChip(state: state, path: 'push.autopilot_question'),
                _InheritChip(state: state, path: 'push.chat_reply'),
              ],
            ),
          ),
        // Quiet hours (null = off).
        SwitchListTile(
          key: const ValueKey('project-settings-push-quiet-switch'),
          secondary: const Icon(Icons.bedtime_outlined),
          title: const Text('Quiet hours'),
          subtitle: const Text(
            'Hold phone pings during this window. They still appear in the app.',
          ),
          value: quiet != null,
          onChanged: state.saving
              ? null
              : (v) => controller
                  .setPushQuietHours(v ? const PushQuietHours() : null),
        ),
        if (quiet != null) ...[
          ListTile(
            key: const ValueKey('project-settings-push-quiet-start-tile'),
            leading: const Icon(Icons.nightlight_outlined),
            title: const Text('Start'),
            subtitle: Text(_prettyTime(quiet.start)),
            trailing: const Icon(Icons.chevron_right),
            enabled: !state.saving,
            onTap: () => _pickTime(context, quiet, isStart: true),
          ),
          ListTile(
            key: const ValueKey('project-settings-push-quiet-end-tile'),
            leading: const Icon(Icons.wb_sunny_outlined),
            title: const Text('End'),
            subtitle: Text(_prettyTime(quiet.end)),
            trailing: const Icon(Icons.chevron_right),
            enabled: !state.saving,
            onTap: () => _pickTime(context, quiet, isStart: false),
          ),
          ListTile(
            key: const ValueKey('project-settings-push-quiet-tz-tile'),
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
        if (state.isProjectScope)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: _InheritChip(state: state, path: 'push.quiet_hours'),
            ),
          ),
      ],
    );
  }

  Future<void> _pickTime(
    BuildContext context,
    PushQuietHours quiet, {
    required bool isStart,
  }) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _parseTime(isStart ? quiet.start : quiet.end),
    );
    if (picked == null) return;
    final formatted = _formatTime(picked);
    final next = isStart
        ? quiet.copyWith(start: formatted)
        : quiet.copyWith(end: formatted);
    await controller.setPushQuietHours(next);
  }

  /// Parse a stored "HH:mm" into a [TimeOfDay], tolerating a malformed value by
  /// falling back to midnight (the raw string stays persisted untouched until
  /// the user picks a new time — mirrors the model's forgiving contract).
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

  /// Human-friendly rendering of a stored "HH:mm" for a tile subtitle; keeps the
  /// raw string if it can't be parsed (forgiving, mirrors the model).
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

/// A labelled sub-header inside the consolidated "Notifications" group (T15):
/// a bold layer title plus a one-line explainer, so the two distinct layers
/// (the dev-machine git stop-hook vs the app-side Firebase phone alerts) read
/// as clearly separate rather than duplicate device-notify logic. The toggles
/// underneath each header are NOT merged — this only co-locates + labels them.
class _NotifySubHeader extends StatelessWidget {
  const _NotifySubHeader({required this.title, required this.explainer});

  final String title;
  final String explainer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            key: ValueKey('project-settings-notify-subheader-$title'),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Text(explainer, style: theme.textTheme.bodySmall),
        ],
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
        key: const ValueKey('project-settings-error-banner'),
        style: theme.textTheme.bodyMedium
            ?.copyWith(color: theme.colorScheme.error),
      ),
    );
  }
}
