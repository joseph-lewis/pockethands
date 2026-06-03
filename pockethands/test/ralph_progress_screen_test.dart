// Widget tests for T-RP-K3.1 — `lib/screens/ralph_progress_screen.dart`.
//
// Covers (per the task's exit criteria — "widget test against a fixture
// progress JSON with all sections populated"):
//   - The screen fetches `GET /ralph/progress` on mount and renders
//     every PRD §5.2 section: header, progress + loop status, recent
//     activity, questions, failed iters, extensions summary, hangs,
//     sentinel reviews, and the commit log.
//   - 🔴 attention items are pinned at the very top.
//   - The `extensions_granted_summary` section sits BETWEEN "Failed
//     iters" and "Hangs detected" (PRD §7.5).
//   - Question / failed-iter cards are expandable — tapping reveals the
//     oracle answer / lesson.
//   - A non-2xx `/progress` renders the error state with a Retry button.
//   - With `archiveSlug` set the screen reads `GET /ralph/review`
//     instead (the T-RP-K3.4 archived-report variant).

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/screens/ralph_progress_screen.dart';

// ─── Scripted fake HTTP adapter (mirrors ralph_dashboard_screen_test) ─

class _Reply {
  _Reply.json(this.statusCode, Object body)
      : bytes = utf8.encode(jsonEncode(body));

  final int statusCode;
  final List<int> bytes;
}

class _FakeAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];
  final Map<String, _Reply> _rules = <String, _Reply>{};

  void on(String suffix, _Reply reply) => _rules[suffix] = reply;

  bool hit(String suffix, String method) => requests.any(
        (r) => r.uri.path.endsWith(suffix) && r.method == method,
      );

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    _Reply? reply;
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

/// A `/progress` body with EVERY §5.2 section populated.
Map<String, dynamic> _progressJson() => <String, dynamic>{
      'loop_id': 'openhandapp-20260520-031234',
      'header': <String, dynamic>{
        'project': 'openhandapp',
        'branch': 'ralph/20260520-031234-auth-refactor',
        'runner_kind': 'claude-tmux',
        'started_at': '2026-05-20T03:12:34.000Z',
        'last_active_at': '2026-05-20T07:45:00.000Z',
        'current_state': 'running',
      },
      'progress': <String, dynamic>{
        'tasks_done': 11,
        'tasks_total': 18,
        'iters_run': 13,
        'last_iter_outcome': 'RALPH_ITER_OK',
      },
      'loop_status': <String, dynamic>{
        'pid_alive': true,
        'stop_file_present': false,
        'blocked_reason': null,
      },
      'recent_activity': <Map<String, dynamic>>[
        <String, dynamic>{
          'iter': 13,
          'outcome': 'RALPH_ITER_OK',
          'task': 'Add JWT refresh endpoint',
          'duration_sec': 187,
        },
        <String, dynamic>{
          'iter': 12,
          'outcome': 'RALPH_ITER_FAIL',
          'task': 'Wire JWT middleware',
          'duration_sec': 240,
        },
      ],
      'questions_raised': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'Q-20260520-040112',
          'iter': 7,
          'question': 'HS256 or RS256 for JWT signing?',
          'oracle_answer': 'Use RS256 — standard for distributed systems.',
          'oracle_confidence': 0.85,
          'sentinel_verdict': 'agreed',
        },
      ],
      'failed_iters': <Map<String, dynamic>>[
        <String, dynamic>{
          'iter': 5,
          'task': 'Wire JWT middleware',
          'lesson': 'Forgot to register the middleware in the router.',
        },
      ],
      'hangs_detected': <Map<String, dynamic>>[
        <String, dynamic>{
          'iter': 9,
          'killed_at': '2026-05-20T05:00:00.000Z',
          'elapsed_sec_at_kill': 5400,
          'extensions_granted': 3,
          'kill_reason': 'max_total_reached',
          'last_pane_excerpt': '> still compiling...',
        },
      ],
      'extensions_granted_summary': <String, dynamic>{
        'total_extensions_granted': 7,
        'iters_with_extensions': <Map<String, dynamic>>[
          <String, dynamic>{
            'iter': 13,
            'extensions_granted': 2,
            'final_runtime_sec': 4800,
            'outcome': 'RALPH_ITER_OK',
          },
          <String, dynamic>{
            'iter': 17,
            'extensions_granted': 3,
            'final_runtime_sec': 5400,
            'outcome': 'RALPH_HANG',
          },
        ],
      },
      'sentinel_reviews': <Map<String, dynamic>>[
        <String, dynamic>{
          'iter': 13,
          'critical': 0,
          'warning': 1,
          'info': 3,
        },
      ],
      'commits': <Map<String, dynamic>>[
        <String, dynamic>{
          'sha': 'abc1234def',
          'msg': 'Add JWT refresh endpoint',
          'at': '2026-05-20T07:00:00.000Z',
        },
        <String, dynamic>{
          'sha': 'def5678abc',
          'msg': 'Wire JWT middleware',
          'at': '2026-05-20T06:00:00.000Z',
        },
      ],
      'attention_items': <Map<String, dynamic>>[
        <String, dynamic>{
          'kind': 'low_confidence_oracle_answer',
          'iter': 7,
          'summary': 'Oracle picked RS256 with low confidence — review it.',
        },
      ],
    };

Future<_FakeAdapter> _pumpProgress(
  WidgetTester tester, {
  Map<String, dynamic>? progressJson,
  int statusCode = 200,
  String? archiveSlug,
}) async {
  final body = progressJson ?? _progressJson();
  final adapter = _FakeAdapter()
    ..on('/ralph/progress', _Reply.json(statusCode, body))
    ..on('/ralph/review', _Reply.json(statusCode, body));
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      ],
      child: MaterialApp(
        home: RalphProgressScreen(
          projectId: 'openhandapp',
          title: 'auth-refactor',
          archiveSlug: archiveSlug,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return adapter;
}

void main() {
  testWidgets('renders every §5.2 section from a populated fixture',
      (tester) async {
    final adapter = await _pumpProgress(tester);

    expect(adapter.hit('/ralph/progress', 'GET'), isTrue);
    expect(find.text('Autopilot report: auth-refactor'), findsOneWidget);

    // All section cards present.
    expect(find.byKey(const Key('ralph-progress-attention')), findsOneWidget);
    expect(find.byKey(const Key('ralph-progress-header')), findsOneWidget);
    expect(find.byKey(const Key('ralph-progress-counts')), findsOneWidget);
    expect(find.byKey(const Key('ralph-progress-recent')), findsOneWidget);
    expect(find.byKey(const Key('ralph-progress-questions')), findsOneWidget);
    expect(find.byKey(const Key('ralph-progress-failed')), findsOneWidget);
    expect(find.byKey(const Key('ralph-progress-extensions')), findsOneWidget);
    expect(find.byKey(const Key('ralph-progress-hangs')), findsOneWidget);
    expect(find.byKey(const Key('ralph-progress-sentinel')), findsOneWidget);
    expect(find.byKey(const Key('ralph-progress-commits')), findsOneWidget);

    // Header + progress content.
    expect(find.text('RUNNING'), findsOneWidget);
    expect(find.text('11/18 tasks done — 61%'), findsOneWidget);
    expect(find.byKey(const Key('ralph-progress-bar')), findsOneWidget);
    // Commit log shows the short SHA.
    expect(find.text('abc1234'), findsOneWidget);
  });

  testWidgets('🔴 attention items are pinned at the top', (tester) async {
    await _pumpProgress(tester);
    final attention = find.byKey(const Key('ralph-progress-attention'));
    final header = find.byKey(const Key('ralph-progress-header'));
    expect(attention, findsOneWidget);
    // Attention card sits above the header card.
    expect(
      tester.getTopLeft(attention).dy,
      lessThan(tester.getTopLeft(header).dy),
    );
    expect(find.textContaining('need your attention'), findsOneWidget);
  });

  testWidgets(
      'extensions summary sits between failed iters and hangs (§7.5)',
      (tester) async {
    await _pumpProgress(tester);
    final failedY = tester
        .getTopLeft(find.byKey(const Key('ralph-progress-failed')))
        .dy;
    final extY = tester
        .getTopLeft(find.byKey(const Key('ralph-progress-extensions')))
        .dy;
    final hangsY = tester
        .getTopLeft(find.byKey(const Key('ralph-progress-hangs')))
        .dy;
    expect(failedY, lessThan(extY));
    expect(extY, lessThan(hangsY));
    expect(find.textContaining('smart-extension'), findsOneWidget);
  });

  testWidgets('question card expands to reveal the oracle answer',
      (tester) async {
    await _pumpProgress(tester);
    // Collapsed — the oracle answer is not built yet.
    expect(find.textContaining('Use RS256'), findsNothing);
    final tile =
        find.byKey(const Key('ralph-progress-question-Q-20260520-040112'));
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.textContaining('Use RS256'), findsOneWidget);
    expect(find.textContaining('Sentinel verdict: agreed'), findsOneWidget);
  });

  testWidgets('failed-iter card expands to reveal the lesson',
      (tester) async {
    await _pumpProgress(tester);
    expect(find.textContaining('register the middleware'), findsNothing);
    final tile = find.byKey(const Key('ralph-progress-failed-5'));
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.textContaining('register the middleware'), findsOneWidget);
  });

  testWidgets('renders the error state on a non-2xx /progress',
      (tester) async {
    await _pumpProgress(
      tester,
      progressJson: const <String, dynamic>{'detail': 'no loop'},
      statusCode: 404,
    );
    expect(find.byKey(const Key('ralph-progress-error')), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('archiveSlug variant reads /ralph/review', (tester) async {
    final adapter = await _pumpProgress(tester, archiveSlug: 'auth-refactor');
    expect(adapter.hit('/ralph/review', 'GET'), isTrue);
    expect(adapter.hit('/ralph/progress', 'GET'), isFalse);
    expect(find.text('Autopilot archive: auth-refactor'), findsOneWidget);
    expect(find.byKey(const Key('ralph-progress-commits')), findsOneWidget);
  });
}
