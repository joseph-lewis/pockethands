// RalphArchivesScreen — the "Archives" view: a list of every completed
// `.ralph-<slug>/` directory for one project (PRD §6.4 / §9.2
// "lib/screens/ralph_archives_screen.dart", tracker T-RP-K3.4).
//
// What this screen ships:
//   - App bar: "Ralph archives: <suffix>" + a Refresh action.
//   - The archive list from `GET /ralph/review` with NO `archive=`
//     parameter (which makes the endpoint return the list of archives,
//     not a report — see PRD §5.2). Each row shows the archive slug,
//     its tracker N/N count, the completion timestamp, and the branch.
//   - Tapping a row opens a `RalphProgressScreen` in archive mode —
//     i.e. pointed at `GET /ralph/review?...&archive=<slug>`, which
//     returns the exact same `RalphProgress` shape as `/progress`.
//     This is the "variant of ralph_progress_screen.dart" the task
//     names; `RalphProgressScreen.archiveSlug` is the hook K3.1 left.
//   - Loading / empty / error (with Retry) states.
//
// Data source: a single `GET /ralph/review` fetch on mount (archives
// are immutable history — pull-to-refresh re-fetches in case a queued
// PRD finished while the screen was open).
//
// Row navigation is funnelled through [onOpenArchive] so a widget test
// can inject a recorder; when that callback is null the screen performs
// the real `Navigator.push` to the progress-screen variant.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/server/server_config.dart';
import '../services/ralph_api.dart';
import 'ralph_progress_screen.dart';

/// Full-screen list of one project's completed Ralph archives.
class RalphArchivesScreen extends ConsumerStatefulWidget {
  const RalphArchivesScreen({
    super.key,
    required this.projectId,
    this.title,
    this.onOpenArchive,
  });

  /// Route path / name — registered in `app.dart` (PRD §6 Phase 1 / T04).
  /// `projectId` (= conversation id) rides as a path segment (same
  /// convention as `ChatScreen.routePath`).
  static const String routePath = '/ralph/archives/:projectId';
  static const String routeName = 'ralph-archives';

  /// The project whose archives this screen lists. Forwarded verbatim
  /// to every `/ralph/*` call.
  final String projectId;

  /// Shown after "Ralph archives: " in the app bar (typically the
  /// branch suffix). Falls back to [projectId].
  final String? title;

  /// What a row tap does. When null (the default) the screen pushes a
  /// [RalphProgressScreen] in archive mode — the T-RP-K3.4 behaviour.
  /// Tests inject a recorder to assert the tapped archive without
  /// driving the progress screen's own async fetch.
  final void Function(BuildContext context, RalphArchive archive)?
      onOpenArchive;

  @override
  ConsumerState<RalphArchivesScreen> createState() =>
      _RalphArchivesScreenState();
}

class _RalphArchivesScreenState extends ConsumerState<RalphArchivesScreen> {
  List<RalphArchive>? _archives;
  RalphApiException? _error;
  bool _loading = true;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  /// Fetches `GET /ralph/review` (no `archive=`) — the archive list.
  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _refreshing = _archives != null;
      _loading = _archives == null;
    });
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      final result =
          await api.review(baseUrl: baseUrl, projectId: widget.projectId);
      if (!mounted) return;
      if (result is! RalphReviewArchiveList) {
        // `review()` with no `archive=` must return the list shape; a
        // report here means a malformed server response.
        setState(() {
          _error = const RalphApiException(
              200, 'The server did not return an archive list.');
          _loading = false;
          _refreshing = false;
        });
        return;
      }
      setState(() {
        _archives = result.archives;
        _error = null;
        _loading = false;
        _refreshing = false;
      });
    } on RalphApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
        _refreshing = false;
      });
    }
  }

  /// Opens one archive — either through the injected [onOpenArchive]
  /// recorder, or (default) by pushing the archive-mode progress screen.
  void _openArchive(RalphArchive archive) {
    final custom = widget.onOpenArchive;
    if (custom != null) {
      custom(context, archive);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RalphProgressScreen(
          projectId: widget.projectId,
          archiveSlug: archive.slug,
          title: archive.slug,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final titleSuffix = widget.title ?? widget.projectId;
    return Scaffold(
      appBar: AppBar(
        title: Text('Autopilot archives: $titleSuffix',
            overflow: TextOverflow.ellipsis),
        actions: <Widget>[
          IconButton(
            key: const Key('ralph-archives-refresh'),
            tooltip: 'Refresh',
            onPressed: _refreshing ? null : () => unawaited(_load()),
            icon: const Icon(Icons.refresh),
          ),
        ],
        bottom: _refreshing
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: RefreshIndicator(onRefresh: _load, child: _buildBody(context)),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _archives == null) {
      return const Center(
        key: Key('ralph-archives-loading'),
        child: CircularProgressIndicator(),
      );
    }
    final archives = _archives;
    if (archives == null) {
      return _ErrorState(
        key: const Key('ralph-archives-error'),
        message: _error?.message ?? 'Could not load the Autopilot archives.',
        onRetry: _load,
      );
    }
    if (archives.isEmpty) return _buildEmptyState(context);
    return ListView.builder(
      key: const Key('ralph-archives-list'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: archives.length,
      itemBuilder: (context, index) {
        final archive = archives[index];
        return _ArchiveRow(
          archive: archive,
          onTap: () => _openArchive(archive),
        );
      },
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    // A scrollable so the RefreshIndicator still works when empty.
    return ListView(
      key: const Key('ralph-archives-empty'),
      physics: const AlwaysScrollableScrollPhysics(),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 72),
          child: Column(
            children: <Widget>[
              const Text('📦', style: TextStyle(fontSize: 40)),
              const SizedBox(height: 12),
              Text(
                'No archives yet.',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              Text(
                'When a queued PRD finishes cleanly, Autopilot archives its '
                '.ralph/ directory here as .ralph-<slug>/ — a full audit '
                'trail you can revisit any time.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ─── Archive row ────────────────────────────────────────────────────

class _ArchiveRow extends StatelessWidget {
  const _ArchiveRow({required this.archive, required this.onTap});

  final RalphArchive archive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final a = archive;
    final complete = a.trackerTotal > 0 && a.trackerDone >= a.trackerTotal;
    final tracker = '${a.trackerDone}/${a.trackerTotal} tasks';
    return Card(
      key: Key('ralph-archives-row-${a.slug}'),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: ListTile(
        leading: Icon(
          complete ? Icons.check_circle : Icons.inventory_2,
          color: complete ? Colors.green : null,
        ),
        title:
            Text(a.slug, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '$tracker • completed ${_fmtTimestamp(a.completedAt)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            if (a.branch != null && a.branch!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  a.branch!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                  ),
                ),
              ),
          ],
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}

// ─── Error state ────────────────────────────────────────────────────

class _ErrorState extends StatelessWidget {
  const _ErrorState({super.key, required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 64),
          child: Column(
            children: <Widget>[
              const Icon(Icons.cloud_off, size: 48),
              const SizedBox(height: 12),
              Text(message, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: () => unawaited(onRetry()),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ─── Shared helpers ─────────────────────────────────────────────────

/// "2026-05-20 14:50" in the device's local time — compact, no `intl`
/// dependency (matches the queue screen's helper). Falls back to a
/// plain label when the server omitted the timestamp.
String _fmtTimestamp(DateTime? dt) {
  if (dt == null) return 'unknown time';
  final l = dt.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${l.year}-${two(l.month)}-${two(l.day)} '
      '${two(l.hour)}:${two(l.minute)}';
}
