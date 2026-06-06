// RalphProgressScreen — the rich "morning-after" Ralph report
// (PRD §5.2 `/progress` shape, tracker T-RP-K3.1).
//
// What this screen ships, in the §5.2 section order:
//   - 🔴 Attention items — PINNED at the very top (the things a human
//     must look at before merging). Rendered only when non-empty.
//   - Header card: project / branch / runner kind / current state /
//     started + last-active timestamps.
//   - Progress card: tasks done-of-total + a progress bar, iters run,
//     last iter outcome, and the `loop_status` flags (pid alive, STOP
//     file present, blocked reason).
//   - Recent activity: the last few iter outcomes.
//   - Expandable cards for questions+oracle answers, failed iters,
//     hangs, and sentinel reviews (collapsed by default — tap to open).
//   - The `extensions_granted_summary` section is rendered BETWEEN
//     "Failed iters" and "Hangs detected" (PRD §7.5), and only when the
//     server actually sent it (it is omitted when no iter was extended).
//   - Commit log pinned at the bottom.
//
// Data source: a single `GET /ralph/progress` fetch on mount (this is a
// morning-after report, not a live view — pull-to-refresh re-fetches).
// When [archiveSlug] is set the screen instead fetches
// `GET /ralph/review?archive=<slug>`, which returns the exact same
// `RalphProgress` shape — this is the "variant pointed at an archived
// dir" that T-RP-K3.4 reuses.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/server/server_config.dart';
import '../services/ralph_api.dart';
import '../widgets/origin_badge.dart';

/// Full-screen rich progress report for one project's Ralph loop, or —
/// when [archiveSlug] is supplied — for one archived `.ralph-<slug>/`.
class RalphProgressScreen extends ConsumerStatefulWidget {
  const RalphProgressScreen({
    super.key,
    required this.projectId,
    this.title,
    this.ideLabel,
    this.archiveSlug,
  });

  /// Route path / name — registered in `app.dart` (PRD §6 Phase 1 / T04).
  /// `projectId` (= conversation id) rides as a path segment (same
  /// convention as `ChatScreen.routePath`).
  static const String routePath = '/ralph/progress/:projectId';
  static const String routeName = 'ralph-progress';

  /// The project whose report this screen renders.
  final String projectId;

  /// Shown after "Ralph report: " in the app bar (typically the branch
  /// suffix). Falls back to [archiveSlug], then [projectId].
  final String? title;

  /// IDE label when this loop was launched from a desktop IDE (Remote
  /// Autopilot Launch §5 #2). When set, the header badges "Launched from
  /// `<IDE>`".
  final String? ideLabel;

  /// When set, the screen reads `GET /ralph/review?archive=<slug>`
  /// instead of `/progress` — the archived-report variant (T-RP-K3.4).
  final String? archiveSlug;

  @override
  ConsumerState<RalphProgressScreen> createState() =>
      _RalphProgressScreenState();
}

class _RalphProgressScreenState extends ConsumerState<RalphProgressScreen> {
  RalphProgress? _report;
  RalphApiException? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      final RalphProgress report;
      final slug = widget.archiveSlug;
      if (slug != null) {
        final result = await api.review(
          baseUrl: baseUrl,
          projectId: widget.projectId,
          archive: slug,
        );
        if (result is RalphReviewReport) {
          report = result.report;
        } else {
          throw const RalphApiException(
              200, 'The archive did not return a report.');
        }
      } else {
        report = await api.progress(
          baseUrl: baseUrl,
          projectId: widget.projectId,
        );
      }
      if (!mounted) return;
      setState(() {
        _report = report;
        _error = null;
        _loading = false;
      });
    } on RalphApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final titleSuffix =
        widget.title ?? widget.archiveSlug ?? widget.projectId;
    final ideLabel = widget.ideLabel;
    final titleText = widget.archiveSlug != null
        ? 'Autopilot archive: $titleSuffix'
        : 'Autopilot report: $titleSuffix';
    return Scaffold(
      appBar: AppBar(
        title: (ideLabel != null && ideLabel.isNotEmpty)
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(titleText, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  OriginBadge(ide: ideLabel, compact: true),
                ],
              )
            : Text(titleText, overflow: TextOverflow.ellipsis),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: _buildBody(context),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _report == null) {
      return const Center(
        key: Key('ralph-progress-loading'),
        child: CircularProgressIndicator(),
      );
    }
    final report = _report;
    if (report == null) {
      return _ErrorState(
        key: const Key('ralph-progress-error'),
        message: _error?.message ?? 'Could not load the Autopilot report.',
        onRetry: _load,
      );
    }
    return SingleChildScrollView(
      key: const Key('ralph-progress-list'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // 🔴 Attention items — pinned at the very top.
          if (report.attentionItems.isNotEmpty) ...<Widget>[
            _AttentionCard(items: report.attentionItems),
            const SizedBox(height: 12),
          ],
          _HeaderCard(header: report.header, loopId: report.loopId),
          const SizedBox(height: 12),
          _ProgressCard(
            progress: report.progress,
            loopStatus: report.loopStatus,
          ),
          const SizedBox(height: 12),
          if (report.recentActivity.isNotEmpty) ...<Widget>[
            _RecentActivityCard(activity: report.recentActivity),
            const SizedBox(height: 12),
          ],
          if (report.questionsRaised.isNotEmpty) ...<Widget>[
            _QuestionsCard(questions: report.questionsRaised),
            const SizedBox(height: 12),
          ],
          if (report.failedIters.isNotEmpty) ...<Widget>[
            _FailedItersCard(iters: report.failedIters),
            const SizedBox(height: 12),
          ],
          // §7.5 — between "Failed iters" and "Hangs detected".
          if (report.extensionsGrantedSummary != null) ...<Widget>[
            _ExtensionsCard(summary: report.extensionsGrantedSummary!),
            const SizedBox(height: 12),
          ],
          if (report.hangsDetected.isNotEmpty) ...<Widget>[
            _HangsCard(hangs: report.hangsDetected),
            const SizedBox(height: 12),
          ],
          if (report.sentinelReviews.isNotEmpty) ...<Widget>[
            _SentinelCard(reviews: report.sentinelReviews),
            const SizedBox(height: 12),
          ],
          // Commit log — pinned at the bottom.
          _CommitsCard(commits: report.commits),
        ],
      ),
    );
  }
}

// ─── Attention items (🔴 pinned top) ────────────────────────────────

class _AttentionCard extends StatelessWidget {
  const _AttentionCard({required this.items});

  final List<RalphAttentionItem> items;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: const Key('ralph-progress-attention'),
      color: Colors.red.shade50,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.priority_high, color: Colors.red.shade700),
                const SizedBox(width: 8),
                Text(
                  '${items.length} item${items.length == 1 ? '' : 's'} '
                  'need your attention',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: Colors.red.shade700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final item in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Text('🔴  '),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(item.summary),
                          Text(
                            '${item.kind}'
                            '${item.iter == null ? '' : ' · iter ${item.iter}'}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ─── Header ─────────────────────────────────────────────────────────

class _HeaderCard extends StatelessWidget {
  const _HeaderCard({required this.header, required this.loopId});

  final RalphProgressHeader header;
  final String loopId;

  @override
  Widget build(BuildContext context) {
    final chrome = _stateChrome(header.currentState);
    return Card(
      key: const Key('ralph-progress-header'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(chrome.icon, color: chrome.color),
                const SizedBox(width: 8),
                Text(
                  chrome.label,
                  key: const Key('ralph-progress-state-label'),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: chrome.color,
                  ),
                ),
              ],
            ),
            const Divider(height: 24),
            _kv(context, 'Project', header.project),
            _kv(context, 'Branch', header.branch),
            if (header.runnerKind.isNotEmpty)
              _kv(context, 'Runner', header.runnerKind),
            if (loopId.isNotEmpty) _kv(context, 'Loop id', loopId),
            if (header.startedAt != null)
              _kv(context, 'Started', _fmtTimestamp(header.startedAt!)),
            if (header.lastActiveAt != null)
              _kv(context, 'Last active', _fmtTimestamp(header.lastActiveAt!)),
          ],
        ),
      ),
    );
  }
}

// ─── Progress + loop status ─────────────────────────────────────────

class _ProgressCard extends StatelessWidget {
  const _ProgressCard({required this.progress, required this.loopStatus});

  final RalphProgressCounts progress;
  final RalphLoopStatus loopStatus;

  @override
  Widget build(BuildContext context) {
    final total = progress.tasksTotal;
    final done = progress.tasksDone;
    final pct = total > 0 ? (done / total * 100).round() : 0;
    return Card(
      key: const Key('ralph-progress-counts'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'Progress',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text('$done/$total tasks done — $pct%'),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  key: const Key('ralph-progress-bar'),
                  value: total > 0 ? done / total : 0,
                  minHeight: 8,
                ),
              ),
            ),
            _kv(context, 'Iters run', '${progress.itersRun}'),
            if (progress.lastIterOutcome != null)
              _kv(context, 'Last iter', progress.lastIterOutcome!),
            _kv(context, 'Driver',
                loopStatus.pidAlive ? 'alive' : 'not running'),
            if (loopStatus.stopFilePresent)
              _kv(context, 'STOP file', 'present'),
            if (loopStatus.blockedReason != null)
              _kv(context, 'Blocked', loopStatus.blockedReason!),
          ],
        ),
      ),
    );
  }
}

// ─── Recent activity ────────────────────────────────────────────────

class _RecentActivityCard extends StatelessWidget {
  const _RecentActivityCard({required this.activity});

  final List<RalphRecentActivity> activity;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: const Key('ralph-progress-recent'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'Recent activity',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            for (final a in activity)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(_outcomeGlyph(a.outcome)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'iter ${a.iter} · ${a.task ?? a.outcome}'
                        '${a.durationSec == null ? '' : ' · ${_fmtDuration(a.durationSec!)}'}',
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ─── Questions + oracle answers (expandable) ────────────────────────

class _QuestionsCard extends StatelessWidget {
  const _QuestionsCard({required this.questions});

  final List<RalphQuestionRecord> questions;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: const Key('ralph-progress-questions'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _cardHeader(
            context,
            Icons.help_outline,
            '${questions.length} question'
            '${questions.length == 1 ? '' : 's'} raised',
          ),
          for (final q in questions)
            ExpansionTile(
              key: Key('ralph-progress-question-${q.id}'),
              title: Text('iter ${q.iter} · ${q.question}'),
              subtitle: q.oracleConfidence == null
                  ? null
                  : Text(
                      'oracle confidence '
                      '${(q.oracleConfidence! * 100).round()}%',
                    ),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (q.oracleAnswer != null) ...<Widget>[
                  const Text(
                    'Oracle answer',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(q.oracleAnswer!),
                ] else
                  const Text('No oracle answer recorded.'),
                if (q.sentinelVerdict != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Text('Sentinel verdict: ${q.sentinelVerdict}'),
                ],
              ],
            ),
        ],
      ),
    );
  }
}

// ─── Failed iters (expandable) ──────────────────────────────────────

class _FailedItersCard extends StatelessWidget {
  const _FailedItersCard({required this.iters});

  final List<RalphFailedIter> iters;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: const Key('ralph-progress-failed'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _cardHeader(
            context,
            Icons.error_outline,
            '${iters.length} failed iter${iters.length == 1 ? '' : 's'}',
            color: Colors.red.shade700,
          ),
          for (final f in iters)
            ExpansionTile(
              key: Key('ralph-progress-failed-${f.iter}'),
              title: Text('iter ${f.iter} · ${f.task ?? 'unknown task'}'),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text(
                  'Lesson learned',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(f.lesson ?? 'No lesson recorded.'),
              ],
            ),
        ],
      ),
    );
  }
}

// ─── Extensions granted summary (§7.5) ──────────────────────────────

class _ExtensionsCard extends StatelessWidget {
  const _ExtensionsCard({required this.summary});

  final RalphExtensionsSummary summary;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: const Key('ralph-progress-extensions'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Text('📈  '),
                Expanded(
                  child: Text(
                    '${summary.totalExtensionsGranted} smart-extension'
                    '${summary.totalExtensionsGranted == 1 ? '' : 's'} '
                    'granted this loop',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final e in summary.itersWithExtensions)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(
                  'iter ${e.iter} · ${e.extensionsGranted} extension'
                  '${e.extensionsGranted == 1 ? '' : 's'}'
                  '${e.finalRuntimeSec == null ? '' : ' · ran ${_fmtDuration(e.finalRuntimeSec!)}'}'
                  '${e.outcome == null ? '' : ' · ${e.outcome}'}',
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ─── Hangs detected (expandable) ────────────────────────────────────

class _HangsCard extends StatelessWidget {
  const _HangsCard({required this.hangs});

  final List<RalphHang> hangs;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: const Key('ralph-progress-hangs'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _cardHeader(
            context,
            Icons.hourglass_disabled,
            '${hangs.length} hang${hangs.length == 1 ? '' : 's'} detected',
            color: Colors.orange.shade800,
          ),
          for (final h in hangs)
            ExpansionTile(
              key: Key('ralph-progress-hang-${h.iter}'),
              title: Text(
                'iter ${h.iter}'
                '${h.killReason == null ? '' : ' · ${h.killReason}'}',
              ),
              subtitle: h.elapsedSecAtKill == null
                  ? null
                  : Text('ran ${_fmtDuration(h.elapsedSecAtKill!)}'
                      '${h.extensionsGranted == null ? '' : ' · ${h.extensionsGranted} extension(s)'}'),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (h.killedAt != null)
                  Text('Killed at ${_fmtTimestamp(h.killedAt!)}'),
                if (h.lastPaneExcerpt != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: SelectableText(
                      h.lastPaneExcerpt!,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }
}

// ─── Sentinel reviews (expandable) ──────────────────────────────────

class _SentinelCard extends StatelessWidget {
  const _SentinelCard({required this.reviews});

  final List<RalphSentinelReview> reviews;

  @override
  Widget build(BuildContext context) {
    final criticalTotal =
        reviews.fold<int>(0, (sum, r) => sum + r.critical);
    return Card(
      key: const Key('ralph-progress-sentinel'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _cardHeader(
            context,
            criticalTotal > 0 ? Icons.shield : Icons.verified_user,
            '${reviews.length} sentinel review'
            '${reviews.length == 1 ? '' : 's'}'
            '${criticalTotal > 0 ? ' · $criticalTotal critical' : ''}',
            color: criticalTotal > 0 ? Colors.red.shade700 : null,
          ),
          for (final r in reviews)
            ExpansionTile(
              key: Key('ralph-progress-sentinel-${r.iter}'),
              title: Text('iter ${r.iter}'),
              subtitle: Text(
                '${r.critical} critical · ${r.warning} warning · '
                '${r.info} info',
              ),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  r.critical > 0
                      ? 'This review flagged ${r.critical} critical '
                          'finding(s) — review before merging.'
                      : 'No critical findings.',
                ),
              ],
            ),
        ],
      ),
    );
  }
}

// ─── Commit log (pinned bottom) ─────────────────────────────────────

class _CommitsCard extends StatelessWidget {
  const _CommitsCard({required this.commits});

  final List<RalphCommit> commits;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: const Key('ralph-progress-commits'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'Commit log',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            if (commits.isEmpty)
              Text(
                'No commits yet.',
                style: Theme.of(context).textTheme.bodySmall,
              )
            else
              for (final c in commits)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        _shortSha(c.sha),
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(c.msg)),
                    ],
                  ),
                ),
          ],
        ),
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

/// A bold, icon-prefixed header row used at the top of the expandable
/// section cards (questions / failed iters / hangs / sentinel).
Widget _cardHeader(BuildContext context, IconData icon, String label,
    {Color? color}) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Row(
      children: <Widget>[
        Icon(icon, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            style: TextStyle(fontWeight: FontWeight.bold, color: color),
          ),
        ),
      ],
    ),
  );
}

/// A 92px-label key/value row (matches the dashboard's `_kv`).
Widget _kv(BuildContext context, String k, String v) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: 92,
          child: Text(
            k,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        Expanded(child: Text(v)),
      ],
    ),
  );
}

/// Colour / icon / label for a `header.current_state` string. Unknown
/// values fall through to a neutral chip so a new server state never
/// crashes the screen.
({Color color, IconData icon, String label}) _stateChrome(String state) {
  switch (state) {
    case 'running':
      return (
        color: Colors.green,
        icon: Icons.play_circle_fill,
        label: 'RUNNING',
      );
    case 'waiting_for_network':
      return (
        color: Colors.blue,
        icon: Icons.wifi_off,
        label: 'WAITING FOR NETWORK',
      );
    case 'paused_question':
      return (
        color: Colors.amber.shade800,
        icon: Icons.help,
        label: 'PAUSED — QUESTION',
      );
    case 'paused_thrash':
      return (
        color: Colors.red,
        icon: Icons.error,
        label: 'PAUSED — REPEATED FAILURES',
      );
    case 'completed':
      return (
        color: Colors.green,
        icon: Icons.check_circle,
        label: 'COMPLETED',
      );
    case 'blocked':
      return (color: Colors.red, icon: Icons.block, label: 'BLOCKED');
    case 'stopped':
      return (
        color: Colors.grey,
        icon: Icons.stop_circle,
        label: 'STOPPED',
      );
    default:
      return (
        color: Colors.grey,
        icon: Icons.help_outline,
        label: state.toUpperCase(),
      );
  }
}

/// A small glyph for an iter outcome marker in the recent-activity list.
String _outcomeGlyph(String outcome) {
  switch (outcome) {
    case 'RALPH_ITER_OK':
      return '✓';
    case 'RALPH_ITER_FAIL':
      return '✗';
    case 'RALPH_QUESTION':
      return '?';
    case 'RALPH_HANG':
      return '⏱';
    default:
      return '•';
  }
}

/// First 7 chars of a commit SHA (or the whole thing when shorter).
String _shortSha(String sha) => sha.length > 7 ? sha.substring(0, 7) : sha;

/// "4h 23m" / "23m 10s" / "10s" — compact (matches the dashboard).
String _fmtDuration(int seconds) {
  if (seconds <= 0) return '0s';
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  final parts = <String>[];
  if (h > 0) parts.add('${h}h');
  if (m > 0) parts.add('${m}m');
  if (h == 0 && (s > 0 || parts.isEmpty)) parts.add('${s}s');
  return parts.join(' ');
}

/// A compact "2026-05-20 03:12" rendering of a UTC timestamp.
String _fmtTimestamp(DateTime dt) {
  final u = dt.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${u.year}-${two(u.month)}-${two(u.day)} '
      '${two(u.hour)}:${two(u.minute)} UTC';
}
