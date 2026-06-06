// Widget + model tests for T-DW5 — the in-chat Dynamic Workflow live
// progress tile (Dynamic Workflows PRD §3.3).
//
// Covers the task's verify criteria:
//   - running   : a ≥20-worker run polls `GET /api/v1/workflows/{id}/progress`
//     on mount and renders a moving bar (workersDone/totalAgents), the stage,
//     OK/failed counts, elapsed + live tokens.
//   - finished  : a terminal snapshot collapses the tile to the one-line
//     summary ("Fanned out N workers · X OK · Y failed · elapsed").
//   - starting  : before the first poll resolves, the tile shows a placeholder
//     (the run was launched explicitly, so the tile always appears).
// Plus pure-helper coverage for the model decode + summary line.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/conversations/dynamic_workflow_tile.dart';
import 'package:pockethands/services/dynamic_workflow_progress.dart';

// ─── Scripted fake HTTP adapter (mirrors ralph_status_tile_test) ────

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

Map<String, dynamic> _progressJson({
  String stage = 'fan-out',
  int totalAgents = 24,
  int workersDone = 6,
  int workersOk = 5,
  int workersFailed = 1,
  int elapsedSec = 73,
  int tokensSoFar = 12400,
  bool done = false,
  bool failed = false,
}) =>
    <String, dynamic>{
      'runId': 'wf-abc123',
      'stage': stage,
      'totalAgents': totalAgents,
      'workersDone': workersDone,
      'workersOk': workersOk,
      'workersFailed': workersFailed,
      'elapsedSec': elapsedSec,
      'tokensSoFar': tokensSoFar,
      'done': done,
      'failed': failed,
    };

Future<_FakeAdapter> _pumpTile(
  WidgetTester tester, {
  required Object progressBody,
  int statusCode = 200,
}) async {
  final adapter = _FakeAdapter()
    ..on('/progress', _Reply.json(statusCode, progressBody));
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        // Pin the poll to "effectively never" so we observe only the initial
        // poll, with no timer ticks racing the harness.
        dynamicWorkflowTilePollIntervalProvider
            .overrideWithValue(const Duration(days: 1)),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: DynamicWorkflowTile(runId: 'wf-abc123'),
        ),
      ),
    ),
  );
  // Pump fixed frames (not pumpAndSettle): the "starting" placeholder shows an
  // indeterminate spinner that never settles, so settling would hang. A handful
  // of short frames flushes the initial poll future and the rebuild.
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  return adapter;
}

void main() {
  group('DynamicWorkflowProgress model', () {
    test('decodes the bridge camelCase payload', () {
      final p = DynamicWorkflowProgress.fromJson(_progressJson());
      expect(p.runId, 'wf-abc123');
      expect(p.stage, DynamicWorkflowStage.fanOut);
      expect(p.totalAgents, 24);
      expect(p.workersDone, 6);
      expect(p.workersOk, 5);
      expect(p.workersFailed, 1);
      expect(p.tokensSoFar, 12400);
      expect(p.finished, isFalse);
      // 6 / 24 == 0.25.
      expect(p.progress, closeTo(0.25, 1e-9));
    });

    test('also decodes a snake_case proxy payload', () {
      final p = DynamicWorkflowProgress.fromJson(<String, dynamic>{
        'run_id': 'wf-x',
        'phase': 'synth',
        'total_agents': 10,
        'workers_done': 10,
        'workers_ok': 9,
        'workers_failed': 1,
        'elapsed_sec': 200,
        'tokens_so_far': 1500,
      });
      expect(p.runId, 'wf-x');
      expect(p.stage, DynamicWorkflowStage.synth);
      expect(p.totalAgents, 10);
      expect(p.workersOk, 9);
    });

    test('progress is indeterminate (null) before the worker count is known',
        () {
      final p = DynamicWorkflowProgress.fromJson(<String, dynamic>{
        'stage': 'decompose',
        'totalAgents': 0,
      });
      expect(p.stage, DynamicWorkflowStage.decompose);
      expect(p.progress, isNull);
    });

    test('a terminal state marks the run finished and clamps progress to 1', () {
      final p = DynamicWorkflowProgress.fromJson(<String, dynamic>{
        'state': 'completed',
        'totalAgents': 30,
        'workersDone': 30,
        'workersOk': 28,
        'workersFailed': 2,
      });
      expect(p.finished, isTrue);
      expect(p.failed, isFalse);
      expect(p.progress, 1.0);
    });

    test('an error state marks the run failed', () {
      final p = DynamicWorkflowProgress.fromJson(<String, dynamic>{
        'state': 'failed',
      });
      expect(p.finished, isTrue);
      expect(p.failed, isTrue);
    });

    test('workersDone falls back to ok + failed when omitted', () {
      final p = DynamicWorkflowProgress.fromJson(<String, dynamic>{
        'totalAgents': 12,
        'workersOk': 7,
        'workersFailed': 2,
      });
      expect(p.workersDone, 9);
    });

    test('an unknown stage falls through without crashing', () {
      final p = DynamicWorkflowProgress.fromJson(<String, dynamic>{
        'stage': 'reticulating-splines',
      });
      expect(p.stage, DynamicWorkflowStage.unknown);
      expect(p.stage.label, 'Working');
    });
  });

  group('summaryLine', () {
    test('reports the worker fan-out and outcome counts', () {
      final p = DynamicWorkflowProgress.fromJson(_progressJson(
        totalAgents: 100,
        workersDone: 100,
        workersOk: 98,
        workersFailed: 2,
        elapsedSec: 252,
        done: true,
      ));
      expect(summaryLine(p), 'Fanned out 100 workers · 98 OK · 2 failed · 4m 12s');
    });

    test('leads with "Workflow failed" for a failed run', () {
      final p = DynamicWorkflowProgress.fromJson(<String, dynamic>{
        'state': 'failed',
        'totalAgents': 5,
        'workersOk': 1,
        'workersFailed': 4,
        'elapsedSec': 30,
      });
      expect(summaryLine(p), startsWith('Workflow failed'));
    });
  });

  group('DynamicWorkflowTile widget', () {
    testWidgets('running: polls progress on mount and renders the live bar',
        (tester) async {
      final adapter = await _pumpTile(tester, progressBody: _progressJson());

      expect(adapter.hit('/progress', 'GET'), isTrue);
      expect(find.byKey(DynamicWorkflowTile.tileKey), findsOneWidget);
      expect(find.text('Dynamic Workflow · Fanning out'), findsOneWidget);
      expect(find.text('6/24 workers'), findsOneWidget);
      expect(find.byKey(const ValueKey('dynamic-workflow-tile-bar')),
          findsOneWidget);
      expect(find.text('5 OK · 1 failed'), findsOneWidget);
      // Elapsed 73s == "1m 13s"; tokens 12400 == "12.4k".
      expect(find.text('1m 13s · 12.4k tok'), findsOneWidget);
      // Not finished → no collapsed summary.
      expect(find.byKey(const ValueKey('dynamic-workflow-tile-summary')),
          findsNothing);
    });

    testWidgets('finished: collapses to the one-line summary', (tester) async {
      await _pumpTile(
        tester,
        progressBody: _progressJson(
          totalAgents: 20,
          workersDone: 20,
          workersOk: 19,
          workersFailed: 1,
          elapsedSec: 145,
          done: true,
        ),
      );
      expect(find.byKey(DynamicWorkflowTile.tileKey), findsOneWidget);
      expect(find.byKey(const ValueKey('dynamic-workflow-tile-summary')),
          findsOneWidget);
      expect(find.text('Fanned out 20 workers · 19 OK · 1 failed · 2m 25s'),
          findsOneWidget);
      // The live bar is gone in the collapsed state.
      expect(find.byKey(const ValueKey('dynamic-workflow-tile-bar')),
          findsNothing);
    });

    testWidgets('starting: a 404 (run not yet registered) shows the placeholder',
        (tester) async {
      await _pumpTile(
        tester,
        progressBody: const <String, dynamic>{'detail': 'no such run yet'},
        statusCode: 404,
      );
      // The tile still renders (the run was launched explicitly) and shows the
      // pre-first-snapshot placeholder rather than collapsing away.
      expect(find.byKey(DynamicWorkflowTile.tileKey), findsOneWidget);
      expect(find.text('Starting Dynamic Workflow…'), findsOneWidget);
    });
  });
}
