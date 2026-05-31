// Widget + unit tests for the composer Ralph status strip
// (lib/features/conversations/ralph_composer_status_strip.dart, PRD §3.1).
//
// Covers:
//   - running : the strip polls `/ralph/status` on mount, renders (reusing
//     RalphStatusTile) and shows the Stream / View-PRD / Stop affordances.
//   - idle/404 + completed/stopped : the strip collapses to nothing.
//   - Stop : tapping Stop POSTs `/ralph/stop` for this conversation.
//   - ralphStripVisibleForStatus : pure visibility contract.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/conversations/ralph_composer_status_strip.dart';
import 'package:pockethands/services/ralph_api.dart';
import 'package:pockethands/widgets/ralph_status_tile.dart';

// ─── Scripted fake HTTP adapter (mirrors ralph_status_tile_test) ─────

class _Reply {
  _Reply.json(this.statusCode, Object body)
      : bytes = utf8.encode(jsonEncode(body));

  final int statusCode;
  final List<int> bytes;
}

class _FakeAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];
  final Map<String, _Reply> _rules = <String, _Reply>{};
  // Per-suffix reply queues — each call pops the next reply; the last one
  // sticks for all subsequent calls. Lets a test script running → 404.
  final Map<String, List<_Reply>> _seq = <String, List<_Reply>>{};

  void on(String suffix, _Reply reply) => _rules[suffix] = reply;
  void onSeq(String suffix, List<_Reply> replies) => _seq[suffix] = replies;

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
    final seqKeys = _seq.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final k in seqKeys) {
      if (options.uri.path.endsWith(k)) {
        final q = _seq[k]!;
        reply = q.length > 1 ? q.removeAt(0) : q.first;
        break;
      }
    }
    final keys = _rules.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final k in keys) {
      if (reply != null) break;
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

Map<String, dynamic> _statusJson({String status = 'running'}) =>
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
      'runtime_seconds': 15780,
    };

Future<_FakeAdapter> _pumpStrip(
  WidgetTester tester, {
  required Object statusBody,
  int statusCode = 200,
  _Reply? stopReply,
}) async {
  final adapter = _FakeAdapter()
    ..on('/ralph/status', _Reply.json(statusCode, statusBody))
    ..on('/ralph/stop', stopReply ?? _Reply.json(200, const <String, Object>{}));
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        ralphStatusTilePollIntervalProvider
            .overrideWithValue(const Duration(days: 1)),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: RalphComposerStatusStrip(conversationId: 'openhandapp'),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  // The embedded RalphStatusTile mounts only after the strip's first poll,
  // then fires its own poll; a second settle flushes that in-flight request
  // so no Dio response timer leaks past teardown.
  await tester.pumpAndSettle();
  return adapter;
}

void main() {
  group('ralphStripVisibleForStatus', () {
    RalphStatus mk(String status, {String loopId = 'l1'}) => RalphStatus(
          loopId: loopId,
          status: status,
          iterCurrent: 1,
          iterTotalDone: 0,
          iterTotalFailed: 0,
          trackerDone: 0,
          trackerTotal: 1,
        );

    test('null / empty loop id collapse', () {
      expect(ralphStripVisibleForStatus(null), isFalse);
      expect(ralphStripVisibleForStatus(mk('running', loopId: '')), isFalse);
    });

    test('terminal + idle statuses collapse', () {
      for (final s in <String>['idle', 'none', 'no_loop', 'completed', 'stopped']) {
        expect(ralphStripVisibleForStatus(mk(s)), isFalse, reason: s);
      }
    });

    test('live + novel-active statuses show', () {
      for (final s in <String>[
        'running',
        'paused_question',
        'awaiting_human',
        'blocked',
        'wat',
      ]) {
        expect(ralphStripVisibleForStatus(mk(s)), isTrue, reason: s);
      }
    });
  });

  testWidgets('running: polls /status and shows the strip + affordances',
      (tester) async {
    final adapter = await _pumpStrip(tester, statusBody: _statusJson());

    expect(adapter.hit('/ralph/status', 'GET'), isTrue);
    expect(find.byKey(RalphComposerStatusStrip.stripKey), findsOneWidget);
    // Reuses RalphStatusTile for the display (mounted in the tree; the tile
    // runs its own async poll for the inner content).
    expect(find.byType(RalphStatusTile), findsOneWidget);
    expect(find.byKey(const ValueKey('ralph-strip-stream')), findsOneWidget);
    expect(find.byKey(const ValueKey('ralph-strip-view-prd')), findsOneWidget);
    expect(find.byKey(const ValueKey('ralph-strip-stop')), findsOneWidget);
  });

  testWidgets(
      'awaiting_human: the strip stays visible while the loop is paused for '
      'the human', (tester) async {
    // Phase 5 async escalation pauses the loop on `awaiting_human` pending a
    // human answer. The composer strip must remain mounted (not collapse like
    // a terminal status) so the user can still answer / Stream / View-PRD.
    await _pumpStrip(tester, statusBody: _statusJson(status: 'awaiting_human'));
    expect(find.byKey(RalphComposerStatusStrip.stripKey), findsOneWidget);
    expect(find.byType(RalphStatusTile), findsOneWidget);
  });

  testWidgets('idle: a 404 /status collapses the strip', (tester) async {
    await _pumpStrip(
      tester,
      statusBody: const <String, dynamic>{'detail': 'no active loop'},
      statusCode: 404,
    );
    expect(find.byKey(RalphComposerStatusStrip.stripKey), findsNothing);
  });

  testWidgets('completed: a terminal status collapses the strip',
      (tester) async {
    await _pumpStrip(tester, statusBody: _statusJson(status: 'completed'));
    expect(find.byKey(RalphComposerStatusStrip.stripKey), findsNothing);
  });

  testWidgets('Stop: tapping Stop POSTs /ralph/stop', (tester) async {
    final adapter = await _pumpStrip(tester, statusBody: _statusJson());
    await tester.tap(find.byKey(const ValueKey('ralph-strip-stop')));
    await tester.pumpAndSettle();
    expect(adapter.hit('/ralph/stop', 'POST'), isTrue);
  });

  testWidgets('a 404 after a running loop collapses the strip', (tester) async {
    // Script /ralph/status: running first (strip + embedded tile), then 404
    // sticks. The Stop re-poll then sees no loop → the strip must collapse.
    final adapter = _FakeAdapter()
      ..onSeq('/ralph/status', <_Reply>[
        _Reply.json(200, _statusJson()),
        _Reply.json(404, const <String, dynamic>{'detail': 'no active loop'}),
      ])
      ..on('/ralph/stop', _Reply.json(200, const <String, Object>{}));
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
          ralphStatusTilePollIntervalProvider
              .overrideWithValue(const Duration(days: 1)),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: RalphComposerStatusStrip(conversationId: 'openhandapp'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    // Strip is visible for the running loop.
    expect(find.byKey(RalphComposerStatusStrip.stripKey), findsOneWidget);
    // Stop → its follow-up poll returns 404 → the strip collapses.
    await tester.tap(find.byKey(const ValueKey('ralph-strip-stop')));
    await tester.pumpAndSettle();
    expect(find.byKey(RalphComposerStatusStrip.stripKey), findsNothing);
  });
}
