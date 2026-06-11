// Widget tests for T-RP-K3 — `lib/screens/ralph_dashboard_screen.dart`.
//
// Covers (per the task's exit criteria — "widget test renders screen
// against a stub-server fixture; tap actions navigate correctly"):
//   - The screen polls `GET /ralph/status` on mount and renders the
//     §6.4 status card: status badge, iter counts, tracker progress
//     bar, runtime, and the current iter log tail.
//   - Pending-question cards render when `/status` carries questions.
//   - The "📋 N queued" strip renders only when the queue is non-empty,
//     and tapping it fires the `onOpenQueue` callback.
//   - "Stream live" / "View report" buttons fire their callbacks.
//   - The Stop action appears for an active loop, opens a confirm
//     modal, and a confirmed stop POSTs `/ralph/stop`.
//   - A queue-halted `/status` renders the yellow banner.
//   - A non-2xx `/status` renders the error state with a Retry button.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/screens/ralph_dashboard_screen.dart';

// ─── Scripted fake HTTP adapter (mirrors ralph_api_test.dart) ────────

class _Reply {
  _Reply.json(this.statusCode, Object body)
      : bytes = utf8.encode(jsonEncode(body));

  final int statusCode;
  final List<int> bytes;
}

class _FakeAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];
  final List<String> bodies = <String>[];
  final Map<String, _Reply> _rules = <String, _Reply>{};

  void on(String suffix, _Reply reply) => _rules[suffix] = reply;

  bool hit(String suffix, String method) => requests.any(
        (r) => r.uri.path.endsWith(suffix) && r.method == method,
      );

  Map<String, dynamic> get lastBodyJson =>
      (jsonDecode(bodies.last) as Map).cast<String, dynamic>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requestStream != null) {
      final chunks = <int>[];
      await for (final c in requestStream) {
        chunks.addAll(c);
      }
      bodies.add(utf8.decode(chunks));
    } else {
      bodies.add('');
    }
    _Reply? reply;
    // Longest-suffix-first so `/queue/add` would win over `/queue`.
    final keys = _rules.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final k in keys) {
      if (options.uri.path.endsWith(k)) {
        reply = _rules[k];
        break;
      }
    }
    reply ??= _Reply.json(200, const <String, Object>{});
    return ResponseBody.fromBytes(
      reply.bytes,
      reply.statusCode,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _fakeDio(_FakeAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

// ─── Fixtures ───────────────────────────────────────────────────────

Map<String, dynamic> _statusJson({
  String status = 'running',
  int queuePendingCount = 0,
  bool queueHalted = false,
  String? queueHaltReason,
  List<Map<String, dynamic>> pendingQuestions = const <Map<String, dynamic>>[],
  String? blockedReason,
}) =>
    <String, dynamic>{
      'loop_id': 'openhandapp-20260520-031234',
      'status': status,
      'iter_current': 13,
      'iter_total_done': 11,
      'iter_total_failed': 1,
      'tracker_done': 11,
      'tracker_total': 18,
      'started_at': '2026-05-20T03:12:34.000Z',
      'last_commit_sha': 'abc1234',
      'last_commit_msg': 'Add JWT refresh endpoint',
      'current_iter_log_tail': '> Running flutter test...\n> 42 tests pass',
      'pending_questions': pendingQuestions,
      'consecutive_failures': 0,
      'runtime_seconds': 15780,
      'last_network_outage_sec': 0,
      'current_iter_elapsed_sec': 2734,
      'current_iter_extensions_used': 1,
      'current_iter_hang_budget_sec': 3000,
      'blocked_reason': blockedReason,
      'queue_halted': queueHalted,
      'queue_halt_reason': ?queueHaltReason,
      'queue_pending_count': queuePendingCount,
    };

Future<_FakeAdapter> _pumpDashboard(
  WidgetTester tester, {
  required Map<String, dynamic> statusJson,
  int statusCode = 200,
  VoidCallback? onStreamLive,
  VoidCallback? onViewReport,
  VoidCallback? onOpenQueue,
}) async {
  final adapter = _FakeAdapter()
    ..on('/ralph/status', _Reply.json(statusCode, statusJson))
    ..on('/ralph/stop', _Reply.json(200, const <String, Object>{'ok': true}))
    ..on('/ralph/answer', _Reply.json(200, const <String, Object>{'ok': true}));
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        // Pin the poll to "effectively never" — observe only the
        // initial poll, no timer ticks racing the harness.
        ralphDashboardPollIntervalProvider
            .overrideWithValue(const Duration(days: 1)),
      ],
      child: MaterialApp(
        home: RalphDashboardScreen(
          projectId: 'openhandapp',
          title: 'auth-refactor',
          onStreamLive: onStreamLive,
          onViewReport: onViewReport,
          onOpenQueue: onOpenQueue,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return adapter;
}

void main() {
  testWidgets('renders the status card from a stub-server fixture',
      (tester) async {
    final adapter = await _pumpDashboard(tester, statusJson: _statusJson());

    expect(adapter.hit('/ralph/status', 'GET'), isTrue);
    expect(find.text('Autopilot: auth-refactor'), findsOneWidget);
    expect(find.byKey(const Key('ralph-dashboard-status-label')),
        findsOneWidget);
    expect(find.text('RUNNING'), findsOneWidget);
    // Iter counts + tracker progress.
    expect(find.text('13 (11 ✓, 1 ✗)'), findsOneWidget);
    expect(find.text('11/18 done — 61%'), findsOneWidget);
    expect(find.byKey(const Key('ralph-dashboard-tracker-bar')),
        findsOneWidget);
    // Runtime 15780s == 4h 23m.
    expect(find.text('4h 23m'), findsOneWidget);
    // Current iter log tail rendered in the monospace block.
    expect(find.byKey(const Key('ralph-dashboard-log')), findsOneWidget);
  });

  testWidgets('shows the productive-extension hint, not a "stuck" warning',
      (tester) async {
    await _pumpDashboard(tester, statusJson: _statusJson());
    // currentIterExtensionsUsed == 1 in the fixture.
    expect(find.textContaining('Productive'), findsOneWidget);
  });

  testWidgets('renders pending-question cards when present', (tester) async {
    await _pumpDashboard(
      tester,
      statusJson: _statusJson(
        status: 'paused_question',
        pendingQuestions: <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'Q-20260520-040112',
            'summary': 'HS256 or RS256 for JWT signing?',
            'default_guess': 'RS256',
          },
        ],
      ),
    );
    expect(find.byKey(const Key('ralph-dashboard-questions')), findsOneWidget);
    expect(find.text('HS256 or RS256 for JWT signing?'), findsOneWidget);
    expect(find.textContaining('RS256'), findsWidgets);
  });

  testWidgets(
      'Phase 5: picking the default-guess option + Submit POSTs /ralph/answer '
      'with the guess text', (tester) async {
    final adapter = await _pumpDashboard(
      tester,
      statusJson: _statusJson(
        status: 'paused_question',
        pendingQuestions: <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'Q-20260520-040112',
            'summary': 'HS256 or RS256 for JWT signing?',
            'default_guess': 'RS256',
          },
        ],
      ),
    );

    // Select the synthesized "use the default guess" option row.
    final optionRow =
        find.byKey(const ValueKey('option-Q-20260520-040112-__default_guess__'));
    expect(optionRow, findsOneWidget);
    await tester.ensureVisible(optionRow);
    await tester.pumpAndSettle();
    await tester.tap(optionRow);
    await tester.pumpAndSettle();

    // Submit resolves the question via POST /ralph/answer.
    final submit =
        find.byKey(const ValueKey('question-card-submit-Q-20260520-040112'));
    expect(submit, findsOneWidget);
    await tester.ensureVisible(submit);
    await tester.pumpAndSettle();
    await tester.tap(submit);
    await tester.pumpAndSettle();

    expect(adapter.hit('/ralph/answer', 'POST'), isTrue);
    final answerBody = adapter.bodies
        .map((b) => b.isEmpty ? const <String, dynamic>{} : jsonDecode(b))
        .whereType<Map<dynamic, dynamic>>()
        .firstWhere((m) => m.containsKey('answer_markdown'),
            orElse: () => const <String, dynamic>{});
    expect(answerBody['project_id'], 'openhandapp');
    expect(answerBody['question_id'], 'Q-20260520-040112');
    expect(answerBody['answer_markdown'], 'RS256');
  });

  testWidgets(
      'Phase 5: an "Other" free-text answer POSTs /ralph/answer verbatim',
      (tester) async {
    final adapter = await _pumpDashboard(
      tester,
      statusJson: _statusJson(
        status: 'paused_question',
        pendingQuestions: <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'Q-20260520-051200',
            'summary': 'Which cache backend?',
          },
        ],
      ),
    );

    // No default guess → only the always-present "Other" row exists.
    final otherRow =
        find.byKey(const ValueKey('option-Q-20260520-051200-other'));
    expect(otherRow, findsOneWidget);
    await tester.ensureVisible(otherRow);
    await tester.pumpAndSettle();
    await tester.tap(otherRow);
    await tester.pumpAndSettle();

    final field =
        find.byKey(const ValueKey('question-Q-20260520-051200-other-text'));
    expect(field, findsOneWidget);
    await tester.enterText(field, 'Redis, single node');
    await tester.pumpAndSettle();

    final submit =
        find.byKey(const ValueKey('question-card-submit-Q-20260520-051200'));
    await tester.ensureVisible(submit);
    await tester.pumpAndSettle();
    await tester.tap(submit);
    await tester.pumpAndSettle();

    expect(adapter.hit('/ralph/answer', 'POST'), isTrue);
    final answerBody = adapter.bodies
        .map((b) => b.isEmpty ? const <String, dynamic>{} : jsonDecode(b))
        .whereType<Map<dynamic, dynamic>>()
        .firstWhere((m) => m.containsKey('answer_markdown'),
            orElse: () => const <String, dynamic>{});
    expect(answerBody['question_id'], 'Q-20260520-051200');
    expect(answerBody['answer_markdown'], 'Redis, single node');
  });

  testWidgets('queue strip is hidden when the queue is empty',
      (tester) async {
    await _pumpDashboard(tester, statusJson: _statusJson());
    expect(find.byKey(const Key('ralph-dashboard-queue-strip')), findsNothing);
  });

  testWidgets('queue strip renders and fires onOpenQueue when non-empty',
      (tester) async {
    bool opened = false;
    await _pumpDashboard(
      tester,
      statusJson: _statusJson(queuePendingCount: 3),
      onOpenQueue: () => opened = true,
    );
    final strip = find.byKey(const Key('ralph-dashboard-queue-strip'));
    expect(strip, findsOneWidget);
    expect(find.text('3 PRDs queued'), findsOneWidget);
    // The strip is below the fold — scroll it into view before tapping.
    await tester.ensureVisible(strip);
    await tester.pumpAndSettle();
    await tester.tap(strip);
    await tester.pumpAndSettle();
    expect(opened, isTrue);
  });

  testWidgets('Stream live / View report buttons fire their callbacks',
      (tester) async {
    bool stream = false;
    bool report = false;
    await _pumpDashboard(
      tester,
      statusJson: _statusJson(),
      onStreamLive: () => stream = true,
      onViewReport: () => report = true,
    );

    await tester.tap(find.byKey(const Key('ralph-dashboard-stream-btn')));
    await tester.pumpAndSettle();
    expect(stream, isTrue);

    await tester.tap(find.byKey(const Key('ralph-dashboard-report-btn')));
    await tester.pumpAndSettle();
    expect(report, isTrue);
  });

  testWidgets('Stop action confirms then POSTs /ralph/stop', (tester) async {
    final adapter = await _pumpDashboard(tester, statusJson: _statusJson());

    final stopBtn = find.byKey(const Key('ralph-dashboard-stop'));
    expect(stopBtn, findsOneWidget);
    await tester.tap(stopBtn);
    await tester.pumpAndSettle();

    // Confirm modal up — cancel first, no POST.
    expect(find.text('Stop this Autopilot loop?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(adapter.hit('/ralph/stop', 'POST'), isFalse);

    // Re-open and confirm.
    await tester.tap(stopBtn);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stop loop'));
    await tester.pumpAndSettle();
    expect(adapter.hit('/ralph/stop', 'POST'), isTrue);
  });

  testWidgets('Stop action is hidden for a completed loop', (tester) async {
    await _pumpDashboard(
      tester,
      statusJson: _statusJson(status: 'completed'),
    );
    expect(find.byKey(const Key('ralph-dashboard-stop')), findsNothing);
    expect(find.text('COMPLETED'), findsOneWidget);
  });

  testWidgets('renders the queue-halted banner', (tester) async {
    await _pumpDashboard(
      tester,
      statusJson: _statusJson(
        status: 'paused_question',
        queuePendingCount: 2,
        queueHalted: true,
        queueHaltReason: 'paused on a question',
      ),
    );
    expect(find.byKey(const Key('ralph-dashboard-queue-halted')),
        findsOneWidget);
    expect(find.textContaining('Queue halted'), findsOneWidget);
  });

  testWidgets('renders the error state on a non-2xx /status', (tester) async {
    await _pumpDashboard(
      tester,
      statusJson: const <String, dynamic>{'detail': 'no loop'},
      statusCode: 404,
    );
    expect(find.byKey(const Key('ralph-dashboard-error')), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  // V-17 — Ralph dashboard accurately reflects state.json: tracker
  // checkboxes, iter count, runtime, last commit. The other tests cover
  // these incidentally; this one pins all four assertions in one place so
  // a future regression on any single field fails a clearly-named test.
  testWidgets('V-17: dashboard reflects state.json — tracker, iter, '
      'runtime, last commit', (tester) async {
    await _pumpDashboard(tester, statusJson: _statusJson());
    // Tracker checkboxes (tracker_done/tracker_total).
    expect(find.text('11/18 done — 61%'), findsOneWidget);
    expect(find.byKey(const Key('ralph-dashboard-tracker-bar')),
        findsOneWidget);
    // Iter count (iter_current / iter_total_done / iter_total_failed).
    expect(find.text('13 (11 ✓, 1 ✗)'), findsOneWidget);
    // Runtime (runtime_seconds → "4h 23m" via _fmtDuration).
    expect(find.text('4h 23m'), findsOneWidget);
    // Last commit (last_commit_msg row label + value).
    expect(find.text('Last commit'), findsOneWidget);
    expect(find.text('Add JWT refresh endpoint'), findsOneWidget);
  });

  // D3.3: blockedReason surface — red banner shows when set, hides when null
  testWidgets('D3.3: blockedReason renders in red banner when set',
      (tester) async {
    await _pumpDashboard(
      tester,
      statusJson: _statusJson(
        status: 'blocked',
        blockedReason: 'Failed to connect to database after 3 retries',
      ),
    );

    // The "Blocked" header appears
    expect(find.text('Blocked'), findsOneWidget);
    // The reason text appears
    expect(find.text('Failed to connect to database after 3 retries'),
        findsOneWidget);
  });

  testWidgets('D3.3: blockedReason banner is hidden when null or empty',
      (tester) async {
    await _pumpDashboard(
      tester,
      statusJson: _statusJson(
        status: 'blocked',
        blockedReason: null,
      ),
    );

    // No "Blocked" header when reason is null
    expect(find.text('Blocked'), findsNothing);

    // Also hide when empty string
    await _pumpDashboard(
      tester,
      statusJson: _statusJson(
        status: 'blocked',
        blockedReason: '',
      ),
    );
    expect(find.text('Blocked'), findsNothing);
  });

  testWidgets('D3.3: blockedReason banner does NOT show for non-blocked status',
      (tester) async {
    // Even if blockedReason is present, only show for 'blocked' status
    await _pumpDashboard(
      tester,
      statusJson: _statusJson(
        status: 'running',
        blockedReason: 'Some unrelated reason',
      ),
    );

    // "Blocked" header should not appear when status is not 'blocked'
    expect(find.text('Blocked'), findsNothing);
  });
}
