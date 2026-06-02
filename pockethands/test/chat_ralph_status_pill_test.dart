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

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/conversations/chat_ralph_status_pill.dart';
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
}) =>
    <String, dynamic>{
      'loop_id': 'openhandapp-20260520-031234',
      'status': status,
      'iter_current': 13,
      'tracker_done': 13,
      'tracker_total': 20,
      'runtime_seconds': 15780,
      'queue_pending_count': queuePendingCount,
    };

Future<_FakeAdapter> _pumpPill(
  WidgetTester tester, {
  required Object statusBody,
  int statusCode = 200,
}) async {
  final adapter = _FakeAdapter()
    ..on('/ralph/status', _Reply.json(statusCode, statusBody));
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

void main() {
  testWidgets('running: polls /status on mount and renders the pill',
      (tester) async {
    final adapter = await _pumpPill(tester, statusBody: _statusJson());

    expect(adapter.hit('/ralph/status', 'GET'), isTrue);
    expect(find.byKey(ChatRalphStatusPill.pillKey), findsOneWidget);
    expect(find.byKey(const Key('chat-ralph-status-pill-label')),
        findsOneWidget);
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
}
