// Widget tests for T-RP-K3.2 — `lib/screens/ralph_stream_screen.dart`.
//
// Covers (per the task's exit criteria — "widget test with mock SSE
// stream renders each event type correctly; backgrounding test verifies
// SSE close + subprocess reap"):
//   - Each `RalphStreamEvent` variant renders the right widget: header
//     card, appended log lines, footer divider, queue-advance rollover
//     banner, granted/denied extension banners, heartbeat indicator,
//     end banner.
//   - A rollover CLEARS the log before the next iter's header.
//   - The §7.5 hang-like UI flips ONLY on a denied extension or a
//     `RALPH_HANG` footer — never from elapsed time.
//   - Backgrounding the app cancels the SSE subscription (the server
//     reaps `ralph_stream.sh` on disconnect).
//   - With no injected opener the screen opens the stream via
//     `RalphApi.stream` (a real `GET /ralph/stream`).
//   - A failed open renders an error state with a Retry button.
//   - The Stop action calls `POST /ralph/stop`.

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/screens/ralph_stream_screen.dart';
import 'package:pockethands/services/ralph_api.dart';

// ─── Scripted fake HTTP adapter (mirrors ralph_progress_screen_test) ──

class _Reply {
  _Reply.json(this.statusCode, Object body)
      : bytes = utf8.encode(jsonEncode(body)),
        contentType = 'application/json';

  _Reply.raw(this.statusCode, String body, this.contentType)
      : bytes = utf8.encode(body);

  final int statusCode;
  final List<int> bytes;
  final String contentType;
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
        Headers.contentTypeHeader: <String>[reply.contentType],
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

// ─── Pump helpers ───────────────────────────────────────────────────

Future<void> _pump(
  WidgetTester tester, {
  RalphStreamOpener? opener,
  Dio? dio,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        if (dio != null) authenticatedDioProvider.overrideWithValue(dio),
      ],
      child: MaterialApp(
        home: RalphStreamScreen(
          projectId: 'openhandapp',
          title: 'auth-refactor',
          streamOpener: opener,
        ),
      ),
    ),
  );
  // Resolve the connect() Future + apply the post-connect setState.
  await tester.pump();
  await tester.pump();
}

/// A controlled opener backed by a [StreamController] the test drives.
({RalphStreamOpener opener, StreamController<RalphStreamEvent> controller})
    _controlled() {
  final controller = StreamController<RalphStreamEvent>();
  return (opener: () async => controller.stream, controller: controller);
}

/// Emits one event and pumps twice — once to flush the stream's
/// microtask delivery, once to render the resulting setState.
Future<void> _emit(
  WidgetTester tester,
  StreamController<RalphStreamEvent> controller,
  RalphStreamEvent event,
) async {
  controller.add(event);
  await tester.pump();
  await tester.pump();
}

String _sse(String type, Map<String, dynamic> data) =>
    'event: $type\ndata: ${jsonEncode(data)}\n\n';

// A bare header event reused across tests.
const _header = RalphStreamHeader(
  iter: 13,
  project: 'openhandapp',
  session: 'ralph-openhandapp-iter-013',
  tasksDone: 26,
  tasksTotal: 31,
  firstUnchecked: 'Add JWT refresh endpoint',
);

void main() {
  testWidgets('renders the iter header card from a header event',
      (tester) async {
    final c = _controlled();
    addTearDown(c.controller.close);
    await _pump(tester, opener: c.opener);

    await _emit(tester, c.controller, _header);

    expect(find.byKey(const Key('ralph-stream-header-13')), findsOneWidget);
    expect(find.text('Iteration 13'), findsOneWidget);
    expect(find.text('26/31 tasks complete'), findsOneWidget);
    expect(find.textContaining('Add JWT refresh endpoint'), findsOneWidget);
  });

  testWidgets('appends lines events to the log append-only', (tester) async {
    final c = _controlled();
    addTearDown(c.controller.close);
    await _pump(tester, opener: c.opener);

    await _emit(tester, c.controller, _header);
    await _emit(tester, c.controller,
        const RalphStreamLines(iter: 13, text: '> flutter test\n'));
    await _emit(tester, c.controller,
        const RalphStreamLines(iter: 13, text: '> 42 tests pass\n'));

    expect(find.text('> flutter test'), findsOneWidget);
    expect(find.text('> 42 tests pass'), findsOneWidget);
  });

  testWidgets('footer renders an iter divider with the exit marker',
      (tester) async {
    final c = _controlled();
    addTearDown(c.controller.close);
    await _pump(tester, opener: c.opener);

    await _emit(tester, c.controller, _header);
    await _emit(tester, c.controller,
        const RalphStreamFooter(iter: 13, exitMarker: 'RALPH_ITER_OK'));

    expect(find.byKey(const Key('ralph-stream-footer-13')), findsOneWidget);
    expect(find.text('iter 13 ended · RALPH_ITER_OK'), findsOneWidget);
  });

  testWidgets('rollover clears the log and shows the queue-advance banner',
      (tester) async {
    final c = _controlled();
    addTearDown(c.controller.close);
    await _pump(tester, opener: c.opener);

    await _emit(tester, c.controller, _header);
    await _emit(tester, c.controller,
        const RalphStreamLines(iter: 13, text: 'old output\n'));
    expect(find.text('old output'), findsOneWidget);

    await _emit(
      tester,
      c.controller,
      const RalphStreamRollover(
        prevIter: 13,
        nextIter: 14,
        reason: 'queue_advance',
        nextSlug: 'billing-prd',
      ),
    );

    // The log is cleared — old iter content is gone.
    expect(find.text('old output'), findsNothing);
    expect(find.byKey(const Key('ralph-stream-header-13')), findsNothing);
    // The queue-advance banner is shown.
    expect(find.byKey(const Key('ralph-stream-rollover-14')), findsOneWidget);
    expect(find.textContaining('starting billing-prd'), findsOneWidget);

    await _emit(
      tester,
      c.controller,
      const RalphStreamHeader(
        iter: 14,
        project: 'openhandapp',
        session: 's14',
        tasksDone: 27,
        tasksTotal: 31,
      ),
    );
    expect(find.byKey(const Key('ralph-stream-header-14')), findsOneWidget);
  });

  testWidgets('granted extension renders a green productive banner',
      (tester) async {
    final c = _controlled();
    addTearDown(c.controller.close);
    await _pump(tester, opener: c.opener);

    await _emit(tester, c.controller, _header);
    await _emit(
      tester,
      c.controller,
      const RalphStreamExtension(
        iter: 13,
        extensionsUsed: 2,
        maxExtensions: 3,
        newTotalLimitSec: 4200,
      ),
    );

    expect(find.textContaining('📈'), findsOneWidget);
    expect(find.textContaining('ext 2/3'), findsOneWidget);
    expect(find.textContaining('70min'), findsOneWidget);
    // §7.5 — a GRANTED extension is NOT a hang signal.
    expect(find.textContaining('Hang detected'), findsNothing);
  });

  testWidgets('denied extension renders a hang banner + hang status',
      (tester) async {
    final c = _controlled();
    addTearDown(c.controller.close);
    await _pump(tester, opener: c.opener);

    await _emit(tester, c.controller, _header);
    await _emit(
      tester,
      c.controller,
      const RalphStreamExtension(
        iter: 13,
        extensionsUsed: 2,
        decision: 'denied',
        reason: 'productivity_check_failed',
        logGrowthBytes: 312,
        windowSec: 60,
      ),
    );

    expect(find.textContaining('💀'), findsOneWidget);
    expect(find.textContaining('312 bytes/60s'), findsOneWidget);
    // §7.5 — a denied extension IS a genuine hang signal.
    expect(find.textContaining('Hang detected'), findsOneWidget);
  });

  testWidgets('a RALPH_HANG footer flips the status strip to hang-like',
      (tester) async {
    final c = _controlled();
    addTearDown(c.controller.close);
    await _pump(tester, opener: c.opener);

    await _emit(tester, c.controller, _header);
    await _emit(tester, c.controller,
        const RalphStreamFooter(iter: 13, exitMarker: 'RALPH_HANG'));

    expect(find.text('iter 13 ended · RALPH_HANG'), findsOneWidget);
    expect(find.textContaining('Hang detected'), findsOneWidget);
  });

  testWidgets('heartbeat updates the live status strip', (tester) async {
    final c = _controlled();
    addTearDown(c.controller.close);
    await _pump(tester, opener: c.opener);

    await _emit(tester, c.controller, _header);
    await _emit(
        tester, c.controller, const RalphStreamHeartbeat(elapsedSec: 245));

    expect(find.byKey(const Key('ralph-stream-status')), findsOneWidget);
    expect(find.textContaining('245s elapsed'), findsOneWidget);
  });

  testWidgets('end event renders an end banner and hides the Stop action',
      (tester) async {
    final c = _controlled();
    addTearDown(c.controller.close);
    await _pump(tester, opener: c.opener);

    await _emit(tester, c.controller, _header);
    // Stop is offered while the stream is live.
    expect(find.byKey(const Key('ralph-stream-stop')), findsOneWidget);

    await _emit(tester, c.controller,
        const RalphStreamEnd(reason: 'loop_completed'));

    expect(find.byKey(const Key('ralph-stream-ended')), findsOneWidget);
    expect(find.text('stream ended · loop_completed'), findsOneWidget);
    expect(
        find.textContaining('Stream ended (loop_completed)'), findsOneWidget);
    // Stop is withdrawn once the loop has ended.
    expect(find.byKey(const Key('ralph-stream-stop')), findsNothing);
  });

  testWidgets('backgrounding the app cancels the SSE subscription',
      (tester) async {
    final c = _controlled();
    addTearDown(c.controller.close);
    await _pump(tester, opener: c.opener);

    // Connected — the screen is listening to the stream.
    expect(c.controller.hasListener, isTrue);

    // Background the app — the SSE connection must close (the server
    // reaps the `ralph_stream.sh` subprocess on disconnect).
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await tester.pump();

    expect(c.controller.hasListener, isFalse);
  });

  testWidgets('opens the stream via RalphApi when no opener is injected',
      (tester) async {
    final sse = _sse('header', <String, dynamic>{
          'iter': 13,
          'project': 'openhandapp',
          'session': 's',
          'tasks_done': 26,
          'tasks_total': 31,
          'first_unchecked': 'Add JWT refresh endpoint',
        }) +
        _sse('lines', <String, dynamic>{
          'iter': 13,
          'text': '> flutter analyze\n',
        }) +
        _sse('end', <String, dynamic>{'reason': 'loop_completed'});
    final adapter = _FakeAdapter()
      ..on('/ralph/stream', _Reply.raw(200, sse, 'text/event-stream'));

    await _pump(tester, dio: _fakeDio(adapter));
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(adapter.hit('/ralph/stream', 'GET'), isTrue);
    expect(find.byKey(const Key('ralph-stream-header-13')), findsOneWidget);
    expect(find.text('> flutter analyze'), findsOneWidget);
    expect(find.byKey(const Key('ralph-stream-ended')), findsOneWidget);
  });

  testWidgets('a failed open renders an error state with Retry',
      (tester) async {
    await _pump(
      tester,
      opener: () => Future<Stream<RalphStreamEvent>>.error(
        const RalphApiException(429, 'A Ralph stream is already open.'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('ralph-stream-error')), findsOneWidget);
    expect(find.textContaining('already open'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('the Stop action calls POST /ralph/stop', (tester) async {
    final c = _controlled();
    addTearDown(c.controller.close);
    final adapter = _FakeAdapter()
      ..on('/ralph/stop', _Reply.json(200, const <String, Object>{}));

    await _pump(tester, opener: c.opener, dio: _fakeDio(adapter));
    await _emit(tester, c.controller, _header);

    await tester.tap(find.byKey(const Key('ralph-stream-stop')));
    await tester.pumpAndSettle();
    // Confirm in the dialog.
    await tester.tap(find.widgetWithText(FilledButton, 'Stop'));
    await tester.pumpAndSettle();

    expect(adapter.hit('/ralph/stop', 'POST'), isTrue);
    expect(find.textContaining('Stop requested'), findsOneWidget);
  });
}
