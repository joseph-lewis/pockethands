// Widget tests for the chat-page Ralph status pill
// (`lib/features/conversations/chat_ralph_status_pill.dart`).
//
// Covers the FIRST §3 tracker box — "Chat-page pill appears when
// GET /ralph/status returns a running/paused loop for this project's
// projectId":
//   - running          : the pill polls `/ralph/status` on mount and
//                         renders the collapsed pill.
//   - paused (question): a paused loop still surfaces the pill.
//   - awaiting_human   : a paused-for-you loop still surfaces the pill.
//   - no loop (404)    : the pill collapses to `SizedBox.shrink()`.
//   - explicit idle    : an `idle` status also collapses the pill.
//
// The harness mirrors `test/ralph_status_tile_test.dart` (same scripted
// `_FakeAdapter`, a day-long poll interval so `pumpAndSettle` only fires
// the initial poll).

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/conversations/chat_ralph_status_pill.dart';
import 'package:pockethands/screens/ralph_queue_screen.dart';
import 'package:pockethands/services/ralph_api.dart';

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

  void on(String suffix, _Reply reply) => _rules[suffix] = reply;

  bool hit(String suffix, String method) => requests.any(
        (r) => r.uri.path.endsWith(suffix) && r.method == method,
      );

  int count(String suffix, String method) => requests
      .where((r) => r.uri.path.endsWith(suffix) && r.method == method)
      .length;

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

/// An adapter whose `/ralph/status` reply is gated on a [Completer] so a
/// test can observe the pill's loading skeleton WHILE the first poll is in
/// flight (PRD §3.1), then resolve the poll and assert the resolved state.
/// Any other endpoint (e.g. `/ralph/queue`) resolves immediately empty.
class _DeferredStatusAdapter implements HttpClientAdapter {
  _DeferredStatusAdapter(this._statusReply);

  final Future<_Reply> _statusReply;
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final reply = options.uri.path.endsWith('/ralph/status')
        ? await _statusReply
        : _Reply.json(200, const <String, Object>{});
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

Dio _fakeDioFrom(HttpClientAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

// ─── Fixtures ───────────────────────────────────────────────────────

Map<String, dynamic> _statusJson({
  String status = 'running',
  int queuePendingCount = 0,
  int trackerDone = 13,
  int trackerTotal = 20,
  String? lastCommitMsg,
}) =>
    <String, dynamic>{
      'loop_id': 'openhandapp-20260520-031234',
      'status': status,
      'iter_current': 13,
      'tracker_done': trackerDone,
      'tracker_total': trackerTotal,
      'runtime_seconds': 15780,
      'queue_pending_count': queuePendingCount,
      'last_commit_msg': ?lastCommitMsg,
    };

Map<String, dynamic> _queueJson({int pending = 2}) => <String, dynamic>{
      'project_id': 'openhandapp',
      'version': 1,
      'entries': <Map<String, dynamic>>[
        for (var i = 0; i < pending; i++)
          <String, dynamic>{
            'id': 'q$i',
            'prd_path': 'prd_$i.md',
            'prd_title': 'Queued PRD $i',
            'status': 'pending',
          },
      ],
    };

Future<_FakeAdapter> _pumpPill(
  WidgetTester tester, {
  required Object statusBody,
  int statusCode = 200,
  Object? queueBody,
}) async {
  final adapter = _FakeAdapter()
    ..on('/ralph/status', _Reply.json(statusCode, statusBody));
  if (queueBody != null) {
    adapter.on('/ralph/queue', _Reply.json(200, queueBody));
  }
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        // Pin the poll to "effectively never" — observe only the
        // initial poll, no timer ticks racing the harness.
        chatRalphStatusPillPollIntervalProvider
            .overrideWithValue(const Duration(days: 1)),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: ChatRalphStatusPill(conversationId: 'openhandapp'),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return adapter;
}

/// A sentinel key the test's stub queue route renders so the navigation
/// can be asserted without standing up the real [RalphQueueScreen] (which
/// would fire its own server polls on mount).
const Key _queueRouteSentinel = ValueKey('test-queue-route-sentinel');

/// Pumps the pill inside a `GoRouter` whose `RalphQueueScreen` route is
/// stubbed with a sentinel — so the "Manage queue →" navigation (PRD §3.4
/// Section 2 / Task D §5) can be exercised end-to-end.
Future<GoRouter> _pumpPillRouted(
  WidgetTester tester, {
  required Object statusBody,
  Object? queueBody,
}) async {
  final adapter = _FakeAdapter()
    ..on('/ralph/status', _Reply.json(200, statusBody));
  if (queueBody != null) {
    adapter.on('/ralph/queue', _Reply.json(200, queueBody));
  }
  final router = GoRouter(
    initialLocation: '/',
    routes: <RouteBase>[
      GoRoute(
        path: '/',
        builder: (context, state) => const Scaffold(
          body: ChatRalphStatusPill(conversationId: 'openhandapp'),
        ),
      ),
      GoRoute(
        path: RalphQueueScreen.routePath,
        name: RalphQueueScreen.routeName,
        builder: (context, state) {
          final projectId = state.pathParameters['projectId'] ?? '';
          return Scaffold(
            body: Center(
              key: _queueRouteSentinel,
              child: Text('queue:$projectId'),
            ),
          );
        },
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        chatRalphStatusPillPollIntervalProvider
            .overrideWithValue(const Duration(days: 1)),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

void main() {
  testWidgets('running: polls /status on mount and renders the pill',
      (tester) async {
    final adapter = await _pumpPill(tester, statusBody: _statusJson());

    expect(adapter.hit('/ralph/status', 'GET'), isTrue);
    expect(find.byKey(ChatRalphStatusPill.pillKey), findsOneWidget);
    expect(find.byKey(const Key('chat-ralph-status-pill-label')),
        findsOneWidget);
  });

  testWidgets('label: shows "Autopilot 65%" for trackerDone=13/trackerTotal=20',
      (tester) async {
    await _pumpPill(tester, statusBody: _statusJson());
    expect(find.text('Autopilot 65%'), findsOneWidget);
  });

  testWidgets('label: shows "Autopilot —%" when trackerTotal is 0',
      (tester) async {
    await _pumpPill(
      tester,
      statusBody: _statusJson(trackerDone: 0, trackerTotal: 0),
    );
    expect(find.text('Autopilot —%'), findsOneWidget);
  });

  testWidgets('badge: shows "+2 queued" when queuePendingCount=2',
      (tester) async {
    await _pumpPill(tester, statusBody: _statusJson(queuePendingCount: 2));
    expect(find.byKey(const Key('chat-ralph-status-pill-queued-badge')),
        findsOneWidget);
    expect(find.text('+2 queued'), findsOneWidget);
  });

  testWidgets('badge: absent when queuePendingCount=0', (tester) async {
    await _pumpPill(tester, statusBody: _statusJson());
    expect(find.byKey(const Key('chat-ralph-status-pill-queued-badge')),
        findsNothing);
  });

  testWidgets('paused_question: a paused loop still surfaces the pill',
      (tester) async {
    await _pumpPill(tester, statusBody: _statusJson(status: 'paused_question'));
    expect(find.byKey(ChatRalphStatusPill.pillKey), findsOneWidget);
  });

  testWidgets('awaiting_human: a paused-for-you loop surfaces the pill',
      (tester) async {
    await _pumpPill(tester, statusBody: _statusJson(status: 'awaiting_human'));
    expect(find.byKey(ChatRalphStatusPill.pillKey), findsOneWidget);
  });

  testWidgets('no loop: a 404 /status collapses the pill to nothing',
      (tester) async {
    await _pumpPill(
      tester,
      statusBody: const <String, dynamic>{'detail': 'no active loop'},
      statusCode: 404,
    );
    expect(find.byKey(ChatRalphStatusPill.pillKey), findsNothing);
  });

  testWidgets('idle: an explicit "idle" status also collapses the pill',
      (tester) async {
    await _pumpPill(tester, statusBody: _statusJson(status: 'idle'));
    expect(find.byKey(ChatRalphStatusPill.pillKey), findsNothing);
  });

  // ── §3.1 loading state — "Pill is absent / shimmer when no loop / first
  //    poll in flight" ─────────────────────────────────────────────────

  testWidgets('shimmer: shows the loading skeleton (not a blank gap, not the '
      'pill) while the first /status poll is in flight', (tester) async {
    final completer = Completer<_Reply>();
    final adapter = _DeferredStatusAdapter(completer.future);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          authenticatedDioProvider.overrideWithValue(_fakeDioFrom(adapter)),
          chatRalphStatusPillPollIntervalProvider
              .overrideWithValue(const Duration(days: 1)),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: ChatRalphStatusPill(conversationId: 'openhandapp'),
          ),
        ),
      ),
    );
    // One frame: the poll fired in initState but its future is still
    // pending — so we should see the skeleton, NOT the pill.
    await tester.pump();
    expect(find.byKey(ChatRalphStatusPill.skeletonKey), findsOneWidget);
    expect(find.byKey(ChatRalphStatusPill.pillKey), findsNothing);

    // Resolve the in-flight poll → the skeleton is replaced by the pill.
    completer.complete(_Reply.json(200, _statusJson()));
    await tester.pumpAndSettle();
    expect(find.byKey(ChatRalphStatusPill.skeletonKey), findsNothing);
    expect(find.byKey(ChatRalphStatusPill.pillKey), findsOneWidget);
  });

  testWidgets('shimmer: a first poll that resolves to no loop (404) leaves '
      'neither skeleton nor pill — fully absent', (tester) async {
    await _pumpPill(
      tester,
      statusBody: const <String, dynamic>{'detail': 'no active loop'},
      statusCode: 404,
    );
    // The first poll has resolved with no live loop: the skeleton is gone
    // and the pill is absent (PRD §3.1 "auto-hidden … when there is no
    // active Ralph loop").
    expect(find.byKey(ChatRalphStatusPill.skeletonKey), findsNothing);
    expect(find.byKey(ChatRalphStatusPill.pillKey), findsNothing);
  });

  testWidgets('shimmer: a resolved running loop shows no leftover skeleton',
      (tester) async {
    await _pumpPill(tester, statusBody: _statusJson());
    expect(find.byKey(ChatRalphStatusPill.skeletonKey), findsNothing);
    expect(find.byKey(ChatRalphStatusPill.pillKey), findsOneWidget);
  });

  // ── §3.6 auto-refresh — "Pill refreshes every 2 min (fake timers) and
  //    on app-resume" ────────────────────────────────────────────────────

  testWidgets('refresh: periodic timer re-polls /ralph/status each interval '
      '(fake timers)', (tester) async {
    final adapter = _FakeAdapter()
      ..on('/ralph/status', _Reply.json(200, _statusJson()));
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
          // A real (short) cadence so advancing the fake clock fires the
          // periodic timer; mirrors the 2-minute production default.
          chatRalphStatusPillPollIntervalProvider
              .overrideWithValue(const Duration(minutes: 2)),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: ChatRalphStatusPill(conversationId: 'openhandapp'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Mount fired exactly one status poll.
    expect(adapter.count('/ralph/status', 'GET'), 1);

    // Advance the fake clock one full interval → the periodic timer fires a
    // second poll.
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(adapter.count('/ralph/status', 'GET'), 2);

    // A second interval → a third poll. Proves it is *periodic*, not a
    // one-shot timer.
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(adapter.count('/ralph/status', 'GET'), 3);
  });

  testWidgets('refresh: app returning to the foreground re-polls /ralph/status',
      (tester) async {
    final adapter = _FakeAdapter()
      ..on('/ralph/status', _Reply.json(200, _statusJson()));
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
          // Pin the periodic timer to "never" so the only polls in this
          // test are the mount poll and the app-resume poll.
          chatRalphStatusPillPollIntervalProvider
              .overrideWithValue(const Duration(days: 1)),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: ChatRalphStatusPill(conversationId: 'openhandapp'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(adapter.count('/ralph/status', 'GET'), 1);

    // Backgrounding the app must NOT poll (only `resumed` triggers a fetch).
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pumpAndSettle();
    expect(adapter.count('/ralph/status', 'GET'), 1,
        reason: 'paused must not trigger a poll');

    // Returning to the foreground fires a fresh poll (PRD §3.6).
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(adapter.count('/ralph/status', 'GET'), 2);
  });

  // ── §3.4 expanded sheet — "Tapping pill opens expanded sheet with
  //    ETA, elapsed time, queue list" ──────────────────────────────────

  testWidgets('sheet: tapping the pill opens the expanded sheet with an '
      'ETA row', (tester) async {
    await _pumpPill(tester, statusBody: _statusJson());

    await tester.tap(find.byKey(ChatRalphStatusPill.pillKey));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat-ralph-status-sheet')), findsOneWidget);
    expect(find.byKey(const Key('chat-ralph-sheet-eta')), findsOneWidget);
    expect(find.text('ETA to finish'), findsOneWidget);
  });

  testWidgets('sheet: shows total elapsed time from runtimeSeconds',
      (tester) async {
    await _pumpPill(tester, statusBody: _statusJson());

    await tester.tap(find.byKey(ChatRalphStatusPill.pillKey));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat-ralph-sheet-elapsed')), findsOneWidget);
    // runtime_seconds == 15780 → "4h 23m".
    expect(find.text('4h 23m'), findsOneWidget);
  });

  testWidgets('sheet: renders the pending queue list when the queue is '
      'non-empty', (tester) async {
    await _pumpPill(
      tester,
      statusBody: _statusJson(queuePendingCount: 2),
      queueBody: _queueJson(pending: 2),
    );

    await tester.tap(find.byKey(ChatRalphStatusPill.pillKey));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat-ralph-sheet-queue-list')),
        findsOneWidget);
    expect(find.text('Queued PRD 0'), findsOneWidget);
    expect(find.text('Queued PRD 1'), findsOneWidget);
    // Each row surfaces an ETA-until-start subtitle (PRD §3.4 Section 2).
    expect(find.textContaining('ETA to start:'), findsNWidgets(2));
  });

  testWidgets('sheet: queue section is absent when the queue is empty',
      (tester) async {
    await _pumpPill(tester, statusBody: _statusJson());

    await tester.tap(find.byKey(ChatRalphStatusPill.pillKey));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat-ralph-sheet-queue-list')), findsNothing);
  });

  // ── §3.4 Section 2 / Task D §5 — "Manage queue →" navigation ──────────

  testWidgets('sheet: "Manage queue →" button is present when the queue is '
      'non-empty', (tester) async {
    await _pumpPillRouted(
      tester,
      statusBody: _statusJson(queuePendingCount: 2),
      queueBody: _queueJson(pending: 2),
    );

    await tester.tap(find.byKey(ChatRalphStatusPill.pillKey));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat-ralph-sheet-manage-queue')), findsOneWidget);
    expect(find.text('Manage queue'), findsOneWidget);
  });

  testWidgets('sheet: "Manage queue →" button is absent when the queue is '
      'empty', (tester) async {
    await _pumpPillRouted(tester, statusBody: _statusJson());

    await tester.tap(find.byKey(ChatRalphStatusPill.pillKey));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat-ralph-sheet-manage-queue')), findsNothing);
  });

  testWidgets('sheet: tapping "Manage queue →" navigates to RalphQueueScreen '
      'with the conversation id as projectId', (tester) async {
    final router = await _pumpPillRouted(
      tester,
      statusBody: _statusJson(queuePendingCount: 2),
      queueBody: _queueJson(pending: 2),
    );

    await tester.tap(find.byKey(ChatRalphStatusPill.pillKey));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-ralph-sheet-manage-queue')));
    await tester.pumpAndSettle();

    // The stub queue route rendered (sheet closed, queue screen pushed),
    // and the conversation id was forwarded verbatim as projectId — the
    // sentinel's "queue:openhandapp" text proves both the route name and
    // the path parameter resolved correctly.
    expect(find.byKey(_queueRouteSentinel), findsOneWidget);
    expect(find.text('queue:openhandapp'), findsOneWidget);
    // The RalphQueueScreen route is on top of the stack.
    expect(
      router.routerDelegate.currentConfiguration.last.matchedLocation,
      '/ralph/queue/openhandapp',
    );
    // The expanded sheet is gone — navigation closed it first.
    expect(find.byKey(const Key('chat-ralph-status-sheet')), findsNothing);
  });

  // ── §3.4 Section 3 — "Stop loop" confirm + POST /ralph/stop ──────────

  testWidgets('sheet: "Stop loop" button is present even when the queue is '
      'empty (it acts on the current run)', (tester) async {
    await _pumpPill(tester, statusBody: _statusJson());

    await tester.tap(find.byKey(ChatRalphStatusPill.pillKey));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat-ralph-sheet-stop-loop')), findsOneWidget);
  });

  testWidgets('sheet: tapping "Stop loop" shows the confirmation dialog',
      (tester) async {
    await _pumpPill(tester, statusBody: _statusJson());

    await tester.tap(find.byKey(ChatRalphStatusPill.pillKey));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-ralph-sheet-stop-loop')));
    await tester.pumpAndSettle();

    // The dashboard's confirm dialog copy — same wording (PRD §3.4 §3).
    expect(find.text('Stop this Autopilot loop?'), findsOneWidget);
    expect(find.byKey(const Key('chat-ralph-sheet-stop-loop-confirm')),
        findsOneWidget);
  });

  testWidgets('sheet: cancelling the confirm dialog does NOT call /ralph/stop '
      'and leaves the sheet open', (tester) async {
    final adapter = await _pumpPill(tester, statusBody: _statusJson());

    await tester.tap(find.byKey(ChatRalphStatusPill.pillKey));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-ralph-sheet-stop-loop')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(adapter.hit('/ralph/stop', 'POST'), isFalse);
    // The sheet is still open after cancelling.
    expect(find.byKey(const Key('chat-ralph-status-sheet')), findsOneWidget);
  });

  testWidgets('sheet: confirming "Stop loop" calls POST /ralph/stop, closes '
      'the sheet, and shows a snackbar', (tester) async {
    final adapter = await _pumpPill(tester, statusBody: _statusJson());

    await tester.tap(find.byKey(ChatRalphStatusPill.pillKey));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-ralph-sheet-stop-loop')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-ralph-sheet-stop-loop-confirm')));
    await tester.pumpAndSettle();

    expect(adapter.hit('/ralph/stop', 'POST'), isTrue);
    // The stop request carried this conversation's id as project_id.
    final stopReq = adapter.requests.firstWhere(
      (r) => r.uri.path.endsWith('/ralph/stop') && r.method == 'POST',
    );
    expect((stopReq.data as Map)['project_id'], 'openhandapp');
    // The sheet closed on success.
    expect(find.byKey(const Key('chat-ralph-status-sheet')), findsNothing);
    // A confirming snackbar appeared.
    expect(find.text('Stop requested — loop will exit soon.'), findsOneWidget);
  });

  testWidgets('sheet: a failed stop keeps the sheet open and shows an error '
      'snackbar', (tester) async {
    final adapter = _FakeAdapter()
      ..on('/ralph/status', _Reply.json(200, _statusJson()))
      ..on('/ralph/stop',
          _Reply.json(500, const <String, dynamic>{'detail': 'boom'}));
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
          chatRalphStatusPillPollIntervalProvider
              .overrideWithValue(const Duration(days: 1)),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: ChatRalphStatusPill(conversationId: 'openhandapp'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(ChatRalphStatusPill.pillKey));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-ralph-sheet-stop-loop')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-ralph-sheet-stop-loop-confirm')));
    await tester.pumpAndSettle();

    expect(adapter.hit('/ralph/stop', 'POST'), isTrue);
    // The sheet stays open so the user can retry.
    expect(find.byKey(const Key('chat-ralph-status-sheet')), findsOneWidget);
    expect(find.textContaining('Could not stop the loop'), findsOneWidget);
  });

  group('chatRalphFmtDuration', () {
    test('compact h/m/s, no seconds once past an hour', () {
      expect(chatRalphFmtDuration(0), '0s');
      expect(chatRalphFmtDuration(45), '45s');
      expect(chatRalphFmtDuration(90), '1m 30s');
      expect(chatRalphFmtDuration(3600), '1h');
      expect(chatRalphFmtDuration(3660), '1h 1m');
      expect(chatRalphFmtDuration(15780), '4h 23m');
    });
  });

  group('chatRalphEtaToFinish', () {
    RalphStatus mk({
      required int done,
      required int total,
      required int runtime,
    }) =>
        RalphStatus.fromJson(<String, dynamic>{
          'loop_id': 'loop-1',
          'status': 'running',
          'tracker_done': done,
          'tracker_total': total,
          'runtime_seconds': runtime,
        });

    test('"—" when there is no usable history', () {
      expect(chatRalphEtaToFinish(mk(done: 0, total: 20, runtime: 100)), '—');
      expect(chatRalphEtaToFinish(mk(done: 5, total: 0, runtime: 100)), '—');
      expect(chatRalphEtaToFinish(mk(done: 5, total: 20, runtime: 0)), '—');
    });

    test('extrapolates "~<duration>" from the per-task rate', () {
      // 13/20 done in 15780s → 7 tasks × 1213.8s ≈ 8497s ≈ "~2h 21m".
      expect(
        chatRalphEtaToFinish(mk(done: 13, total: 20, runtime: 15780)),
        '~2h 21m',
      );
    });

    test('"almost done" when remaining extrapolates to zero', () {
      expect(
        chatRalphEtaToFinish(mk(done: 20, total: 20, runtime: 15780)),
        'almost done',
      );
    });
  });

  group('chatRalphEtaToStart', () {
    RalphStatus mk() => RalphStatus.fromJson(<String, dynamic>{
          'loop_id': 'loop-1',
          'status': 'running',
          'tracker_done': 13,
          'tracker_total': 20,
          'runtime_seconds': 15780,
        });

    test('index 0 equals the current run\'s ETA-to-finish', () {
      expect(chatRalphEtaToStart(mk(), 0), chatRalphEtaToFinish(mk()));
    });

    test('grows by one avg-PRD per position behind the next', () {
      // avgSecondsPerPrd = 15780 / (13/20) ≈ 24277s. ETA(1) = remaining
      // (~8497s) + 1×24277s ≈ 32774s ≈ "~9h 6m".
      expect(chatRalphEtaToStart(mk(), 1), '~9h 6m');
    });

    test('"—" when there is no usable history', () {
      final s = RalphStatus.fromJson(<String, dynamic>{
        'loop_id': 'loop-1',
        'status': 'running',
        'tracker_done': 0,
        'tracker_total': 20,
        'runtime_seconds': 100,
      });
      expect(chatRalphEtaToStart(s, 2), '—');
    });
  });

  group('chatRalphPillVisibleForStatus', () {
    RalphStatus mk(String status, {String loopId = 'loop-1'}) =>
        RalphStatus.fromJson(<String, dynamic>{
          'loop_id': loopId,
          'status': status,
        });

    test('null / empty-loop / idle markers are hidden', () {
      expect(chatRalphPillVisibleForStatus(null), isFalse);
      expect(chatRalphPillVisibleForStatus(mk('running', loopId: '')), isFalse);
      for (final s in const <String>['idle', 'none', 'no_loop']) {
        expect(chatRalphPillVisibleForStatus(mk(s)), isFalse, reason: s);
      }
    });

    test('running / paused / novel statuses are shown', () {
      for (final s in const <String>[
        'running',
        'paused_question',
        'awaiting_human',
        'waiting_for_network',
        'some_future_status',
      ]) {
        expect(chatRalphPillVisibleForStatus(mk(s)), isTrue, reason: s);
      }
    });
  });

  group('chatRalphPillLabel', () {
    RalphStatus mk({required int done, required int total}) =>
        RalphStatus.fromJson(<String, dynamic>{
          'loop_id': 'loop-1',
          'status': 'running',
          'tracker_done': done,
          'tracker_total': total,
        });

    test('rounds (trackerDone / trackerTotal) to a whole percent', () {
      expect(chatRalphPillLabel(mk(done: 13, total: 20)), 'Autopilot 65%');
      expect(chatRalphPillLabel(mk(done: 1, total: 3)), 'Autopilot 33%');
      expect(chatRalphPillLabel(mk(done: 2, total: 3)), 'Autopilot 67%');
    });

    test('degrades to "Autopilot —%" when trackerTotal <= 0', () {
      expect(chatRalphPillLabel(mk(done: 0, total: 0)), 'Autopilot —%');
      expect(chatRalphPillLabel(mk(done: 5, total: 0)), 'Autopilot —%');
    });

    test('0% and 100% endpoints render', () {
      expect(chatRalphPillLabel(mk(done: 0, total: 20)), 'Autopilot 0%');
      expect(chatRalphPillLabel(mk(done: 20, total: 20)), 'Autopilot 100%');
    });

    test('clamps an out-of-bounds payload into [0, 100]', () {
      expect(chatRalphPillLabel(mk(done: -3, total: 20)), 'Autopilot 0%');
      expect(chatRalphPillLabel(mk(done: 25, total: 20)), 'Autopilot 100%');
    });
  });
}
