// Widget tests for T-RP-K4 — `lib/widgets/ralph_status_tile.dart`.
//
// Covers the task's exit criteria — "widget test against running /
// queued / idle states":
//   - running  : the tile polls `GET /ralph/status` on mount and
//     renders the §6.4 compact tile (status verb, summary line,
//     last-commit line, tracker bar); no "+N queued" badge.
//   - queued   : a `/status` with `queue_pending_count > 0` renders
//     the subtle "+N queued" badge.
//   - idle     : a 404 `/status` (no loop) collapses the tile to
//     `SizedBox.shrink()` — nothing on the home screen.
// Plus: a completed loop renders with the "finished" verb, tapping the
// tile fires `onTap`, and tapping the badge fires `onOpenQueue`.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/widgets/ralph_status_tile.dart';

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

Map<String, dynamic> _statusJson({
  String status = 'running',
  int queuePendingCount = 0,
  String? lastCommitMsg = 'Add JWT refresh endpoint',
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
      'last_commit_msg': ?lastCommitMsg,
      'runtime_seconds': 15780,
      'queue_pending_count': queuePendingCount,
    };

Future<_FakeAdapter> _pumpTile(
  WidgetTester tester, {
  required Object statusBody,
  int statusCode = 200,
  VoidCallback? onTap,
  VoidCallback? onOpenQueue,
}) async {
  final adapter = _FakeAdapter()
    ..on('/ralph/status', _Reply.json(statusCode, statusBody));
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        // Pin the poll to "effectively never" — observe only the
        // initial poll, no timer ticks racing the harness.
        ralphStatusTilePollIntervalProvider
            .overrideWithValue(const Duration(days: 1)),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: RalphStatusTile(
            projectId: 'openhandapp',
            title: 'auth-refactor',
            onTap: onTap,
            onOpenQueue: onOpenQueue,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return adapter;
}

void main() {
  testWidgets('running: polls /status on mount and renders the tile',
      (tester) async {
    final adapter = await _pumpTile(tester, statusBody: _statusJson());

    expect(adapter.hit('/ralph/status', 'GET'), isTrue);
    expect(find.byKey(RalphStatusTile.tileKey), findsOneWidget);
    expect(find.text('Autopilot running on auth-refactor'), findsOneWidget);
    // Summary line: 11/18 ✓ — iter 13 — runtime 15780s == 4h 23m.
    expect(find.text('11/18 tasks ✓ — iter 13 — 4h 23m'), findsOneWidget);
    expect(find.text('Last: "Add JWT refresh endpoint"'), findsOneWidget);
    expect(find.byKey(const Key('ralph-status-tile-bar')), findsOneWidget);
    // No queue → no badge.
    expect(find.byKey(const Key('ralph-status-tile-queued-badge')),
        findsNothing);
  });

  testWidgets('queued: renders the subtle "+N queued" badge',
      (tester) async {
    await _pumpTile(
      tester,
      statusBody: _statusJson(queuePendingCount: 3),
    );
    expect(find.byKey(const Key('ralph-status-tile-queued-badge')),
        findsOneWidget);
    expect(find.text('+3 queued'), findsOneWidget);
  });

  testWidgets('idle: a 404 /status collapses the tile to nothing',
      (tester) async {
    await _pumpTile(
      tester,
      statusBody: const <String, dynamic>{'detail': 'no active loop'},
      statusCode: 404,
    );
    expect(find.byKey(RalphStatusTile.tileKey), findsNothing);
  });

  testWidgets('idle: an explicit "idle" status also collapses the tile',
      (tester) async {
    await _pumpTile(
      tester,
      statusBody: _statusJson(status: 'idle'),
    );
    expect(find.byKey(RalphStatusTile.tileKey), findsNothing);
  });

  testWidgets('completed: renders with the "finished" verb',
      (tester) async {
    await _pumpTile(
      tester,
      statusBody: _statusJson(status: 'completed'),
    );
    expect(find.byKey(RalphStatusTile.tileKey), findsOneWidget);
    expect(find.text('Autopilot finished auth-refactor'), findsOneWidget);
  });

  testWidgets(
      'awaiting_human: stays visible and reflects the paused-for-you verb',
      (tester) async {
    // Phase 5 async escalation halts the loop on `awaiting_human` while it
    // waits for the human to answer an in-loop question. The status strip
    // must keep surfacing the loop (not collapse) and reflect the state.
    await _pumpTile(
      tester,
      statusBody: _statusJson(status: 'awaiting_human'),
    );
    expect(find.byKey(RalphStatusTile.tileKey), findsOneWidget);
    expect(find.text('Autopilot awaiting you on auth-refactor'), findsOneWidget);
  });

  testWidgets('tapping the tile fires onTap', (tester) async {
    var tapped = false;
    await _pumpTile(
      tester,
      statusBody: _statusJson(),
      onTap: () => tapped = true,
    );
    await tester.tap(find.byKey(const Key('ralph-status-tile-summary')));
    await tester.pumpAndSettle();
    expect(tapped, isTrue);
  });

  testWidgets('tapping the badge fires onOpenQueue', (tester) async {
    var openedQueue = false;
    var openedTile = false;
    await _pumpTile(
      tester,
      statusBody: _statusJson(queuePendingCount: 2),
      onTap: () => openedTile = true,
      onOpenQueue: () => openedQueue = true,
    );
    await tester.tap(find.byKey(const Key('ralph-status-tile-queued-badge')));
    await tester.pumpAndSettle();
    expect(openedQueue, isTrue);
    // The badge tap-target does not bubble up to the whole-tile onTap.
    expect(openedTile, isFalse);
  });

  testWidgets('hides the last-commit line when /status carries none',
      (tester) async {
    await _pumpTile(
      tester,
      statusBody: _statusJson(lastCommitMsg: null),
    );
    expect(find.byKey(RalphStatusTile.tileKey), findsOneWidget);
    expect(find.byKey(const Key('ralph-status-tile-last')), findsNothing);
  });
}
