// AutoDeploySheet — the "Auto-deploy on push…" connection surface (Git-Push
// Auto-Deploy PRD §4 "App UX" / T-G8). Opened from the web Open menu, it is the
// one place a user connects a repo for auto-deploy, sees its status, pauses it,
// or disconnects. Everything here is OPTIONAL (PRD §4 "Non-mandatory") — manual
// Install/Update keeps working with zero connections.
//
// States it renders (one widget test per state, T-G8 acceptance):
//   * NOT connected → "Connect GitHub" + "Connect GitLab" entries (GitLab needs
//     a deployed site first; GitHub install is account-level).
//   * connected ON  → "Auto-deploy: ON (branch `x`)", last-deploy line, a toggle,
//     Disconnect.
//   * connected OFF → same surface, toggle off, "paused" copy.
//   * building      → a spinner + "Deploying `<sha7>`…" while a push deploy runs.
//   * error/reconnect → red "Last deploy failed — Reconnect needed" affordance.
//
// The connections come from [gitConnectionsProvider]; mutations go through
// [gitConnectionsServiceProvider] and invalidate the list so the surface
// refreshes in place. The GitHub install URL is opened via [webSiteOpenerProvider]
// (the same injectable opener the live site "Open" uses), so widget tests drive
// the connect flow with zero network/browser.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import 'git_connection_service.dart';
import 'web_opener.dart';

/// Show the auto-deploy connection sheet for [repoFullName]. [siteSlug] is the
/// owned site this repo deploys to (from the live `WebSiteRecord`); it is
/// required to connect GitLab (you can't auto-deploy a site that doesn't exist
/// yet, PRD §4) — pass `null` when the repo isn't deployed yet and the sheet
/// shows the "deploy first" hint.
Future<void> showAutoDeploySheet(
  BuildContext context, {
  required String repoFullName,
  String? siteSlug,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
      ),
      child: AutoDeploySheet(repoFullName: repoFullName, siteSlug: siteSlug),
    ),
  );
}

/// The body of the auto-deploy sheet (kept a public widget so widget tests pump
/// it directly without going through `showModalBottomSheet`).
class AutoDeploySheet extends ConsumerWidget {
  const AutoDeploySheet({
    super.key,
    required this.repoFullName,
    this.siteSlug,
  });

  final String repoFullName;
  final String? siteSlug;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final async = ref.watch(gitConnectionsProvider);
    final connection = async.maybeWhen(
      data: (list) => list.connectionForRepo(repoFullName),
      orElse: () => null,
    );

    return Column(
      key: const ValueKey('auto-deploy-sheet'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.rocket_launch_outlined),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Auto-deploy on push',
                style: theme.textTheme.titleMedium,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Optional — every push to the connected branch redeploys your live '
          'site automatically. Manual Install/Update still works without this.',
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.outline),
        ),
        const SizedBox(height: 16),
        if (async.isLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(
              child: SizedBox(
                key: ValueKey('auto-deploy-loading'),
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (connection != null)
          _ConnectedBody(connection: connection)
        else
          _DisconnectedBody(repoFullName: repoFullName, siteSlug: siteSlug),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// The surface when the repo has NO connection yet: the two Connect entries
/// (PRD §4 connect flows). GitLab needs a deployed [siteSlug]; if there isn't one
/// the sheet explains why and disables GitLab connect (PRD §4 "you can't
/// auto-deploy a site that doesn't exist yet").
class _DisconnectedBody extends ConsumerWidget {
  const _DisconnectedBody({required this.repoFullName, this.siteSlug});

  final String repoFullName;
  final String? siteSlug;

  Future<void> _connectGithub(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(gitConnectionsServiceProvider);
    final url = await service.githubInstallUrl(baseUrl: baseUrl);
    if (url == null) {
      messenger.showSnackBar(const SnackBar(
        content: Text("Couldn't start GitHub connect — try again."),
      ));
      return;
    }
    if (!context.mounted) return;
    final opener = ref.read(webSiteOpenerProvider);
    await opener(context, url);
    messenger.showSnackBar(const SnackBar(
      content: Text('Finish installing GoCode on GitHub, then reopen this sheet.'),
    ));
  }

  Future<void> _connectGitlab(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final slug = siteSlug;
    if (slug == null || slug.isEmpty) return;
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(gitConnectionsServiceProvider);
    final projects = await service.gitlabProjects(baseUrl: baseUrl);
    if (!context.mounted) return;
    final match = projects.where((p) => p.repoFullName == repoFullName).toList();
    final project = match.isNotEmpty
        ? match.first
        : (projects.isNotEmpty ? projects.first : null);
    if (project == null) {
      messenger.showSnackBar(const SnackBar(
        content: Text('No GitLab projects you can connect were found.'),
      ));
      return;
    }
    try {
      await service.gitlabConnect(
        baseUrl: baseUrl,
        repoId: project.repoId,
        repoFullName: project.repoFullName,
        branch: project.defaultBranch.isNotEmpty ? project.defaultBranch : 'main',
        siteSlug: slug,
      );
      ref.invalidate(gitConnectionsProvider);
      messenger.showSnackBar(const SnackBar(content: Text('Auto-deploy connected.')));
    } on GitConnectionError catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final hasSite = siteSlug != null && siteSlug!.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!hasSite)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              'Deploy this site once first — auto-deploy redeploys an existing '
              'site, so GitLab connect unlocks after the first Install.',
              key: const ValueKey('auto-deploy-empty-hint'),
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.outline),
            ),
          ),
        OutlinedButton.icon(
          key: const ValueKey('auto-deploy-connect-github'),
          onPressed: () => _connectGithub(context, ref),
          icon: const Icon(Icons.code),
          label: const Text('Connect GitHub'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('auto-deploy-connect-gitlab'),
          onPressed: hasSite ? () => _connectGitlab(context, ref) : null,
          icon: const Icon(Icons.merge_type),
          label: const Text('Connect GitLab'),
        ),
      ],
    );
  }
}

/// The surface when the repo HAS a connection (PRD §4 status surface + manage).
class _ConnectedBody extends ConsumerStatefulWidget {
  const _ConnectedBody({required this.connection});

  final GitConnection connection;

  @override
  ConsumerState<_ConnectedBody> createState() => _ConnectedBodyState();
}

class _ConnectedBodyState extends ConsumerState<_ConnectedBody> {
  bool _busy = false;

  GitConnection get _c => widget.connection;

  Future<void> _toggle(bool value) async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(gitConnectionsServiceProvider);
    try {
      await service.setAutoDeploy(
        baseUrl: baseUrl,
        provider: _c.provider,
        connectionId: _c.connectionId,
        enabled: value,
      );
      ref.invalidate(gitConnectionsProvider);
    } on GitConnectionError catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(gitConnectionsServiceProvider);
    try {
      await service.disconnect(
        baseUrl: baseUrl,
        provider: _c.provider,
        connectionId: _c.connectionId,
      );
      ref.invalidate(gitConnectionsProvider);
      messenger.showSnackBar(
        const SnackBar(content: Text('Auto-deploy disconnected.')),
      );
    } on GitConnectionError catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final on = _c.autoDeployEnabled;
    final providerLabel = _c.provider == 'github' ? 'GitHub' : 'GitLab';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Status line (PRD §4): ON/OFF + branch.
        Text(
          on
              ? 'Auto-deploy: ON (branch ${_c.branch})'
              : 'Auto-deploy: OFF (branch ${_c.branch})',
          key: const ValueKey('auto-deploy-status'),
          style: theme.textTheme.titleSmall?.copyWith(
            color: on ? scheme.primary : scheme.outline,
          ),
        ),
        Text(
          '$providerLabel · ${_c.repoFullName}',
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline),
        ),
        const SizedBox(height: 8),
        _LastDeployLine(connection: _c),
        const SizedBox(height: 8),
        SwitchListTile(
          key: const ValueKey('auto-deploy-toggle'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Auto-deploy on push'),
          subtitle: Text(
            on
                ? 'Pushes to ${_c.branch} redeploy the live site.'
                : 'Paused — pushes will not redeploy until you turn this back on.',
          ),
          value: on,
          onChanged: _busy ? null : (v) => _toggle(v),
        ),
        const SizedBox(height: 4),
        TextButton.icon(
          key: const ValueKey('auto-deploy-disconnect'),
          onPressed: _busy ? null : _disconnect,
          icon: Icon(Icons.link_off, color: scheme.error),
          label: Text('Disconnect', style: TextStyle(color: scheme.error)),
        ),
      ],
    );
  }
}

/// The last-deploy status line under the connection header (PRD §4): a spinner +
/// "Deploying `<sha7>`…" while a push deploy runs; a red "Last deploy failed —
/// Reconnect needed" on error; otherwise "Last deployed `<sha7>` `<relative>`".
class _LastDeployLine extends StatelessWidget {
  const _LastDeployLine({required this.connection});

  final GitConnection connection;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final sha = connection.shortCommit;
    final when = connection.lastActivityLabel(DateTime.now());

    if (connection.isBuilding) {
      return Row(
        key: const ValueKey('auto-deploy-building'),
        children: [
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              sha.isNotEmpty ? 'Deploying $sha…' : 'Deploying…',
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      );
    }

    if (connection.isError) {
      return Row(
        key: const ValueKey('auto-deploy-error'),
        children: [
          Icon(Icons.error_outline, size: 16, color: scheme.error),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Last deploy failed — Reconnect needed',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ),
        ],
      );
    }

    if (sha.isEmpty) {
      return Text(
        'No pushes deployed yet.',
        key: const ValueKey('auto-deploy-idle'),
        style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline),
      );
    }

    final label =
        when.isNotEmpty ? 'Last deployed $sha · $when' : 'Last deployed $sha';
    return Text(
      label,
      key: const ValueKey('auto-deploy-last'),
      style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline),
    );
  }
}
