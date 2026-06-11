// RalphDashboardScreen — the dedicated full-screen Ralph loop view
// (PRD §6.4 UI sketch, tracker T-RP-K3).
//
// What this screen ships:
//   - App bar: "Ralph: <suffix>" title + a Stop action (confirm modal,
//     calls POST /ralph/stop) shown only while the loop is still active.
//   - A status card mirroring the §6.4 mock: status badge, iter counts
//     (current / ✓ done / ✗ failed), tracker progress bar + percentage,
//     branch, runtime, and an ETA estimate (remaining tasks × ~3 min).
//   - A "waiting for network" soft-state line (offline duration) and a
//     "📈 productive, extended" hint when the live iter has crossed the
//     30-min soft ceiling but is still productive (PRD §5.4 note / §7.5)
//     — the screen NEVER renders "stuck" UI purely from elapsed time.
//   - Pending-question cards — INTERACTIVE (Phase 5): each pending
//     question renders through the shared Phase 2 `QuestionCard`;
//     submitting POSTs `/ralph/answer` (writes `answered/`, moves
//     `pending/`→`resolved/`) to resume the paused loop, then re-polls.
//   - The current iter log tail in a monospace block.
//   - "Stream live" + "View report" buttons that hand off to the
//     dedicated screens (T-RP-K3.2 / T-RP-K3.1) via injected callbacks,
//     so this screen never imports siblings that don't exist yet.
//   - A "📋 N queued" tap-target strip that opens the queue screen
//     (T-RP-K3.3), plus a yellow banner when the queue is halted.
//
// Data source: it polls `GET /ralph/status` (cheap) every
// [ralphDashboardPollIntervalProvider] (default 10s, PRD §6.4 / T-RP-K4
// "≥10s interval"). The rich morning-after report lives behind the
// "View report" button (`/ralph/progress`, T-RP-K3.1).
//
// Navigation is callback-driven (`onStreamLive` / `onViewReport` /
// `onOpenQueue`) rather than hard-wired to go_router routes: the
// dedicated screens are later T-RP-K3.x tasks, and a caller (the status
// tile / chat screen) wires the real navigation once they exist.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/server/server_config.dart';
import '../features/conversations/question_card.dart';
import '../services/ralph_api.dart';
import '../services/structured_questions.dart';
import '../widgets/origin_badge.dart';

/// How often [RalphDashboardScreen] re-polls `GET /ralph/status`.
/// Provider-scoped so widget tests can pin it to "effectively never"
/// and observe only the initial poll. PRD §6.4 / T-RP-K4 specify a
/// ≥10s cadence for the dashboard / status tile.
final ralphDashboardPollIntervalProvider =
    Provider<Duration>((_) => const Duration(seconds: 10));

/// Full-screen dashboard for one project's Ralph loop.
class RalphDashboardScreen extends ConsumerStatefulWidget {
  const RalphDashboardScreen({
    super.key,
    required this.projectId,
    this.title,
    this.ideLabel,
    this.onStreamLive,
    this.onViewReport,
    this.onOpenQueue,
  });

  /// Route path / name — registered in `app.dart` (PRD §6 Phase 1 / T04).
  /// `projectId` (= conversation id) is an opaque UUID with no embedded
  /// `/`, so it is safe as a path segment — same convention as
  /// `ChatScreen.routePath` (`/conversations/:id`).
  static const String routePath = '/ralph/dashboard/:projectId';
  static const String routeName = 'ralph-dashboard';

  /// The project whose loop this dashboard tracks. Forwarded verbatim
  /// to every `/ralph/*` call.
  final String projectId;

  /// Shown after "Ralph: " in the app bar (typically the branch
  /// suffix). Falls back to the loop id, then [projectId].
  final String? title;

  /// IDE label when this loop was launched from a desktop IDE (Remote
  /// Autopilot Launch §5 #2). When set, the header badges "Launched from
  /// `<IDE>`" so the origin stays visible across the Autopilot screens.
  final String? ideLabel;

  /// Opens the live SSE stream screen (T-RP-K3.2).
  final VoidCallback? onStreamLive;

  /// Opens the rich progress report screen (T-RP-K3.1).
  final VoidCallback? onViewReport;

  /// Opens the queue management screen (T-RP-K3.3).
  final VoidCallback? onOpenQueue;

  @override
  ConsumerState<RalphDashboardScreen> createState() =>
      _RalphDashboardScreenState();
}

class _RalphDashboardScreenState extends ConsumerState<RalphDashboardScreen> {
  Timer? _timer;
  RalphStatus? _status;
  RalphApiException? _error;
  bool _loading = true;
  bool _refreshing = false;
  bool _stopping = false;

  @override
  void initState() {
    super.initState();
    final interval = ref.read(ralphDashboardPollIntervalProvider);
    _timer = Timer.periodic(interval, (_) => unawaited(_poll()));
    unawaited(_poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  Future<void> _poll() async {
    if (!mounted) return;
    setState(() {
      _refreshing = _status != null;
      _loading = _status == null;
    });
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      final s = await api.status(
        baseUrl: baseUrl,
        projectId: widget.projectId,
      );
      if (!mounted) return;
      setState(() {
        _status = s;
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

  /// Whether the loop is still live (so the Stop action is meaningful).
  bool get _isActive {
    final s = _status?.status;
    return s == 'running' ||
        s == 'waiting_for_network' ||
        s == 'paused_question' ||
        s == 'paused_thrash';
  }

  Future<void> _confirmStop() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Stop this Autopilot loop?'),
        content: const Text(
          'The loop finishes the current iteration, then exits. '
          'Queued PRDs will not auto-advance.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Stop loop'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _stopping = true);
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      await api.stop(baseUrl: baseUrl, projectId: widget.projectId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Stop requested — loop will exit soon.')),
      );
      await _poll();
    } on RalphApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not stop the loop: ${e.message}')),
      );
    } finally {
      if (mounted) setState(() => _stopping = false);
    }
  }

  /// Resolve a dashboard pending question via `POST /ralph/answer`
  /// (Phase 5). Returns true when the answer was accepted so the
  /// [QuestionCard] can lock itself; false leaves it editable for a
  /// retry. On success we re-poll so the status flips away from
  /// `paused_question` once the loop resumes. `/ralph/answer` already
  /// writes `answered/` + moves `pending/`→`resolved/`, so it is the
  /// right (not "too thin") path — we just flatten the structured
  /// [AnswerRound] selections into the markdown body it expects.
  Future<bool> _answerPending(
    RalphPendingQuestion question,
    AnswerRound round,
    String summary,
  ) async {
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final answerMarkdown = _pendingAnswerMarkdown(question, round, summary);
    try {
      await api.answer(
        baseUrl: baseUrl,
        projectId: widget.projectId,
        questionId: question.id,
        answerMarkdown: answerMarkdown,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Answer sent — the loop will resume.')),
        );
        unawaited(_poll());
      }
      return true;
    } on RalphApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not send your answer: ${e.message}')),
        );
      }
      return false;
    }
  }

  void _handleStreamLive() => _navOrToast(widget.onStreamLive, 'live stream');

  void _handleViewReport() =>
      _navOrToast(widget.onViewReport, 'progress report');

  void _handleOpenQueue() => _navOrToast(widget.onOpenQueue, 'queue');

  void _navOrToast(VoidCallback? cb, String what) {
    if (cb != null) {
      cb();
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('The Autopilot $what screen is not wired up yet.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final titleSuffix = widget.title ?? _status?.loopId ?? widget.projectId;
    final ideLabel = widget.ideLabel;
    return Scaffold(
      appBar: AppBar(
        title: (ideLabel != null && ideLabel.isNotEmpty)
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Autopilot: $titleSuffix',
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  OriginBadge(ide: ideLabel, compact: true),
                ],
              )
            : Text('Autopilot: $titleSuffix',
                overflow: TextOverflow.ellipsis),
        actions: <Widget>[
          if (_status != null && _isActive)
            TextButton.icon(
              key: const Key('ralph-dashboard-stop'),
              onPressed: _stopping ? null : _confirmStop,
              icon: const Icon(Icons.stop_circle_outlined),
              label: const Text('Stop'),
            ),
        ],
        bottom: _refreshing
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: RefreshIndicator(
        onRefresh: _poll,
        child: _buildBody(context),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _status == null) {
      return const Center(
        key: Key('ralph-dashboard-loading'),
        child: CircularProgressIndicator(),
      );
    }
    final status = _status;
    if (status == null) {
      return _ErrorState(
        key: const Key('ralph-dashboard-error'),
        message: _error?.message ?? 'Could not load the Autopilot loop.',
        onRetry: _poll,
      );
    }
    // A SingleChildScrollView (not a lazy ListView) so every section is
    // always laid out — the dashboard has a small, fixed set of cards
    // and eager layout keeps the off-screen sections testable.
    return SingleChildScrollView(
      key: const Key('ralph-dashboard-list'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (status.queueHalted)
            _QueueHaltedBanner(reason: status.queueHaltReason),
          _StatusCard(status: status, branchTitle: widget.title),
          const SizedBox(height: 12),
          if (status.pendingQuestions.isNotEmpty) ...<Widget>[
            _PendingQuestionsCard(
              questions: status.pendingQuestions,
              projectId: widget.projectId,
              onAnswer: _answerPending,
            ),
            const SizedBox(height: 12),
          ],
          _IterLogCard(logTail: status.currentIterLogTail),
          const SizedBox(height: 12),
          _ActionButtons(
            onStreamLive: _handleStreamLive,
            onViewReport: _handleViewReport,
          ),
          if (status.queuePendingCount > 0) ...<Widget>[
            const SizedBox(height: 12),
            _QueueStrip(
              count: status.queuePendingCount,
              onTap: _handleOpenQueue,
            ),
          ],
        ],
      ),
    );
  }
}

// ─── Status card ────────────────────────────────────────────────────

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.status, this.branchTitle});

  final RalphStatus status;
  final String? branchTitle;

  @override
  Widget build(BuildContext context) {
    final chrome = _statusChrome(status.status);
    final total = status.trackerTotal;
    final done = status.trackerDone;
    final pct = total > 0 ? (done / total * 100).round() : 0;
    final remainingMin = total > done ? (total - done) * 3 : 0;
    final extended = status.currentIterExtensionsUsed > 0;

    return Card(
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
                  key: const Key('ralph-dashboard-status-label'),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: chrome.color,
                  ),
                ),
              ],
            ),
            if (status.status == 'waiting_for_network' &&
                status.lastNetworkOutageSec > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Offline ${_fmtDuration(status.lastNetworkOutageSec)} — '
                  'will resume automatically.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            if (extended)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '📈 Productive — current iter extended '
                  '(${status.currentIterExtensionsUsed} '
                  'extension${status.currentIterExtensionsUsed == 1 ? '' : 's'})',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: Colors.green.shade700),
                ),
              ),
            const Divider(height: 24),
            _kv(context, 'Iter',
                '${status.iterCurrent} (${status.iterTotalDone} ✓, '
                '${status.iterTotalFailed} ✗)'),
            _kv(context, 'Tracker', '$done/$total done — $pct%'),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  key: const Key('ralph-dashboard-tracker-bar'),
                  value: total > 0 ? done / total : 0,
                  minHeight: 8,
                ),
              ),
            ),
            if (branchTitle != null || status.lastCommitSha != null)
              _kv(context, 'Branch', branchTitle ?? status.loopId),
            _kv(context, 'Runtime', _fmtDuration(status.runtimeSeconds)),
            if (status.status == 'running' && remainingMin > 0)
              _kv(context, 'ETA', '~$remainingMin min remaining'),
            if (status.lastCommitMsg != null)
              _kv(context, 'Last commit', status.lastCommitMsg!),
            // D3.3: Surface the blocker reason when the loop is halted
            if (status.blockedReason != null &&
                status.blockedReason!.isNotEmpty &&
                status.status.contains('blocked'))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.red.shade50,
                    border: Border.all(color: Colors.red.shade300),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Blocked',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: Colors.red.shade700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        status.blockedReason!,
                        style: TextStyle(color: Colors.red.shade700),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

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
}

// ─── Pending questions ──────────────────────────────────────────────

/// Sentinel option id for the synthesized "use the default guess" row.
/// Underscored so it never collides with a server-authored option id.
const String _kDefaultGuessOptionId = '__default_guess__';

class _PendingQuestionsCard extends StatelessWidget {
  const _PendingQuestionsCard({
    required this.questions,
    required this.projectId,
    required this.onAnswer,
  });

  final List<RalphPendingQuestion> questions;

  /// Forwarded into each synthesized round as `conversation_id` /
  /// `ralph_project_id` so the surface matches a Phase 2 round.
  final String projectId;

  /// Submits a resolved pending question. Returns true on success so the
  /// [QuestionCard] locks; false leaves it editable for a retry.
  final Future<bool> Function(
    RalphPendingQuestion question,
    AnswerRound round,
    String summary,
  ) onAnswer;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: const Key('ralph-dashboard-questions'),
      color: Colors.amber.shade50,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.help_outline, color: Colors.amber.shade800),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${questions.length} question'
                    '${questions.length == 1 ? '' : 's'} awaiting an answer',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            // Each pending question renders through the SAME Phase 2
            // QuestionCard the chat surface uses. The Ralph pending-question
            // file is free-form (a `summary` + optional `default_guess`), so
            // the synthesized round carries the summary as the prompt, the
            // default guess as a pre-baked option, and leans on the card's
            // always-present "Other" free-text row for an arbitrary answer.
            for (final q in questions)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: QuestionCard(
                  key: ValueKey('question-card-${q.id}'),
                  round: _pendingQuestionRound(q, projectId),
                  onSubmit: (round, summary) => onAnswer(q, round, summary),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Build a single-question [QuestionRound] for a dashboard pending
/// question so it renders through the shared Phase 2 [QuestionCard].
QuestionRound _pendingQuestionRound(RalphPendingQuestion q, String projectId) {
  final options = <QuestionOption>[];
  final guess = q.defaultGuess;
  if (guess != null && guess.isNotEmpty) {
    options.add(QuestionOption(
      id: _kDefaultGuessOptionId,
      label: 'Use the default guess',
      description: guess,
    ));
  }
  return QuestionRound(
    roundId: q.id,
    origin: QuestionOrigin.ralphInloop,
    conversationId: projectId,
    ralphProjectId: projectId,
    questions: <Question>[
      Question(
        id: q.id,
        header: 'Answer',
        prompt: q.summary.isNotEmpty ? q.summary : 'Pending question',
        options: options,
      ),
    ],
  );
}

/// Flatten the user's [AnswerRound] selections into the markdown body the
/// `/ralph/answer` endpoint writes to `.ralph/questions/answered/`. The
/// default-guess option resolves back to the guess text; "Other" free
/// text passes through verbatim. Falls back to [summary] if empty.
String _pendingAnswerMarkdown(
  RalphPendingQuestion q,
  AnswerRound round,
  String summary,
) {
  final parts = <String>[];
  for (final a in round.answers) {
    for (final id in a.selectedOptionIds) {
      if (id == _kDefaultGuessOptionId && q.defaultGuess != null) {
        parts.add(q.defaultGuess!);
      } else {
        parts.add(id);
      }
    }
    final other = a.otherText;
    if (other != null && other.isNotEmpty) parts.add(other);
  }
  final body = parts.join('\n').trim();
  return body.isNotEmpty ? body : summary.trim();
}

// ─── Current iter log ───────────────────────────────────────────────

class _IterLogCard extends StatelessWidget {
  const _IterLogCard({this.logTail});

  final String? logTail;

  @override
  Widget build(BuildContext context) {
    final tail = logTail;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'Current iter log',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            if (tail == null || tail.isEmpty)
              Text(
                'No log output yet.',
                style: Theme.of(context).textTheme.bodySmall,
              )
            else
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: SelectableText(
                  tail,
                  key: const Key('ralph-dashboard-log'),
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ─── Action buttons ─────────────────────────────────────────────────

class _ActionButtons extends StatelessWidget {
  const _ActionButtons({
    required this.onStreamLive,
    required this.onViewReport,
  });

  final VoidCallback onStreamLive;
  final VoidCallback onViewReport;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          child: OutlinedButton.icon(
            key: const Key('ralph-dashboard-stream-btn'),
            onPressed: onStreamLive,
            icon: const Icon(Icons.terminal),
            label: const Text('Stream live'),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: OutlinedButton.icon(
            key: const Key('ralph-dashboard-report-btn'),
            onPressed: onViewReport,
            icon: const Icon(Icons.assessment_outlined),
            label: const Text('View report'),
          ),
        ),
      ],
    );
  }
}

// ─── Queue strip ────────────────────────────────────────────────────

class _QueueStrip extends StatelessWidget {
  const _QueueStrip({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        key: const Key('ralph-dashboard-queue-strip'),
        leading: const Text('📋', style: TextStyle(fontSize: 20)),
        title: Text('$count PRD${count == 1 ? '' : 's'} queued'),
        subtitle: const Text('Tap to manage the queue'),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}

// ─── Queue-halted banner ────────────────────────────────────────────

class _QueueHaltedBanner extends StatelessWidget {
  const _QueueHaltedBanner({this.reason});

  final String? reason;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('ralph-dashboard-queue-halted'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.amber.shade100,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.amber.shade700),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.warning_amber, color: Colors.amber.shade900),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Queue halted${reason == null ? '' : ' — $reason'}. '
              'Resolve this loop before the next PRD runs.',
            ),
          ),
        ],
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

/// Colour / icon / label for a `/status` status string. Unknown values
/// fall through to a neutral chip so a new server status never crashes.
({Color color, IconData icon, String label}) _statusChrome(String status) {
  switch (status) {
    case 'running':
      return (color: Colors.green, icon: Icons.play_circle_fill, label: 'RUNNING');
    case 'waiting_for_network':
      return (color: Colors.blue, icon: Icons.wifi_off, label: 'WAITING FOR NETWORK');
    case 'paused_question':
      return (
        color: Colors.amber.shade800,
        icon: Icons.help,
        label: 'PAUSED — QUESTION',
      );
    case 'paused_thrash':
      return (color: Colors.red, icon: Icons.error, label: 'PAUSED — REPEATED FAILURES');
    case 'completed':
      return (color: Colors.green, icon: Icons.check_circle, label: 'COMPLETED');
    case 'blocked':
      return (color: Colors.red, icon: Icons.block, label: 'BLOCKED');
    case 'stopped':
      return (color: Colors.grey, icon: Icons.stop_circle, label: 'STOPPED');
    default:
      return (
        color: Colors.grey,
        icon: Icons.help_outline,
        label: status.toUpperCase(),
      );
  }
}

/// "4h 23m" / "23m 10s" / "10s" — compact, never shows seconds once the
/// duration crosses an hour.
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
