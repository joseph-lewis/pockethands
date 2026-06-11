// Tests for T-RP-K1 — `lib/services/ralph_api.dart`.
//
// Covers:
//   - JSON serialization (fromJson ⇄ toJson round-trip) for every model:
//     RalphStatus, RalphProgress (+ every nested type), RalphStreamEvent
//     (all 7 sealed variants + the unknown catch-all), RalphQueueEntry,
//     RalphArchive, RalphStartResult, RalphQueue.
//   - tolerant decoding: missing keys fall back to sane defaults; bad
//     list rows are dropped, never crash.
//   - every RalphApi method's request shape (path / verb / query / body)
//     and response decoding, via a scripted fake `HttpClientAdapter`.
//   - the SSE parser (`RalphApi.parseSseStream`) against a synthetic
//     `text/event-stream` byte stream.
//   - error mapping: non-2xx → RalphApiException with status code +
//     server `reason` carried through (the 422 no-checkboxes path).

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/services/ralph_api.dart';

// ─── Scripted fake HTTP adapter ─────────────────────────────────────

class _Reply {
  _Reply.json(this.statusCode, Object body)
      : bytes = utf8.encode(jsonEncode(body)),
        contentType = 'application/json';
  _Reply.text(this.statusCode, String body)
      : bytes = utf8.encode(body),
        contentType = 'text/event-stream';

  final int statusCode;
  final List<int> bytes;
  final String contentType;
}

class _FakeAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];
  final List<String> bodies = <String>[];
  final Map<String, _Reply> _rules = <String, _Reply>{};

  void on(String suffix, _Reply reply) => _rules[suffix] = reply;

  RequestOptions get lastRequest => requests.last;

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
    // Longest-suffix-first so `/queue/add` wins over `/queue`.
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

RalphApi _api(_FakeAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return RalphApi(dio: dio);
}

const String _baseUrl = 'https://server.example.com';

// ─── Fixtures ───────────────────────────────────────────────────────

Map<String, dynamic> _statusJson() => <String, dynamic>{
      'loop_id': 'openhandapp-20260520-031234',
      'status': 'running',
      'iter_current': 13,
      'iter_total_done': 11,
      'iter_total_failed': 1,
      'tracker_done': 11,
      'tracker_total': 18,
      'started_at': '2026-05-20T03:12:34.000Z',
      'last_iter_at': '2026-05-20T07:31:00.000Z',
      'last_commit_sha': 'abc1234',
      'last_commit_msg': 'Add JWT refresh endpoint',
      'current_iter_log_tail': '> running\n> done',
      'pending_questions': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'Q-20260520-040112',
          'summary': 'HS256 or RS256?',
          'default_guess': 'RS256',
          'raised_at': '2026-05-20T04:01:12.000Z',
        },
      ],
      'consecutive_failures': 0,
      'runtime_seconds': 12300,
      'last_network_outage_sec': 0,
      'current_iter_elapsed_sec': 2734,
      'current_iter_extensions_used': 1,
      'current_iter_hang_budget_sec': 3000,
      'queue_halted': false,
      'queue_pending_count': 2,
    };

Map<String, dynamic> _progressJson() => <String, dynamic>{
      'loop_id': 'openhandapp-20260520-031234',
      'header': <String, dynamic>{
        'project': 'openhandapp',
        'branch': 'ralph/20260520-031234-auth-refactor',
        'runner_kind': 'claude-tmux',
        'started_at': '2026-05-20T03:12:34.000Z',
        'last_active_at': '2026-05-20T07:31:00.000Z',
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
      ],
      'questions_raised': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'Q-20260520-040112',
          'iter': 7,
          'question': 'HS256 or RS256?',
          'oracle_answer': 'RS256',
          'oracle_confidence': 0.85,
          'sentinel_verdict': 'agreed',
        },
      ],
      'failed_iters': <Map<String, dynamic>>[
        <String, dynamic>{
          'iter': 5,
          'task': 'Wire JWT middleware',
          'lesson': 'forgot the import',
        },
      ],
      'hangs_detected': <Map<String, dynamic>>[
        <String, dynamic>{
          'iter': 9,
          'killed_at': '2026-05-20T05:00:00.000Z',
          'elapsed_sec_at_kill': 5400,
          'extensions_granted': 3,
          'kill_reason': 'max_total_reached',
          'last_pane_excerpt': '...',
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
        ],
      },
      'sentinel_reviews': <Map<String, dynamic>>[
        <String, dynamic>{'iter': 13, 'critical': 0, 'warning': 1, 'info': 3},
      ],
      'commits': <Map<String, dynamic>>[
        <String, dynamic>{
          'sha': 'abc1234',
          'msg': 'Add JWT refresh endpoint',
          'at': '2026-05-20T07:30:00.000Z',
        },
      ],
      'attention_items': <Map<String, dynamic>>[
        <String, dynamic>{
          'kind': 'low_confidence_oracle_answer',
          'iter': 7,
          'summary': 'Oracle picked RS256 with 0.65 confidence',
        },
      ],
    };

void main() {
  // ── Model JSON serialization ──────────────────────────────────────

  group('model JSON round-trips', () {
    Object? roundTrip(Object? json) => jsonDecode(jsonEncode(json));

    test('RalphStatus', () {
      final a = RalphStatus.fromJson(_statusJson());
      final b = RalphStatus.fromJson(roundTrip(a.toJson()));
      expect(b, a);
      expect(a.loopId, 'openhandapp-20260520-031234');
      expect(a.pendingQuestions.single.id, 'Q-20260520-040112');
      expect(a.currentIterExtensionsUsed, 1);
    });

    test('RalphPendingQuestion', () {
      final a = RalphStatus.fromJson(_statusJson()).pendingQuestions.single;
      expect(RalphPendingQuestion.fromJson(roundTrip(a.toJson())), a);
    });

    test('RalphStartResult', () {
      final a = RalphStartResult.fromJson(<String, dynamic>{
        'loop_id': 'openhandapp-20260520-031234',
        'branch': 'ralph/20260520-031234-auth-refactor',
        'tracker_count': 18,
        'pid': 142857,
        'started_at': '2026-05-20T03:12:34.000Z',
        'status': 'running',
        'expected_completion_eta_min': 54,
      });
      expect(RalphStartResult.fromJson(roundTrip(a.toJson())), a);
      expect(a.trackerCount, 18);
      expect(a.pid, 142857);
    });

    test('RalphProgress (+ every nested type)', () {
      final a = RalphProgress.fromJson(_progressJson());
      final b = RalphProgress.fromJson(roundTrip(a.toJson()));
      expect(b, a);
      expect(a.header.project, 'openhandapp');
      expect(a.progress.tasksDone, 11);
      expect(a.loopStatus.pidAlive, isTrue);
      expect(a.recentActivity.single.outcome, 'RALPH_ITER_OK');
      expect(a.questionsRaised.single.oracleConfidence, 0.85);
      expect(a.failedIters.single.lesson, 'forgot the import');
      expect(a.hangsDetected.single.killReason, 'max_total_reached');
      expect(a.extensionsGrantedSummary!.totalExtensionsGranted, 7);
      expect(a.extensionsGrantedSummary!.itersWithExtensions.single.iter, 13);
      expect(a.sentinelReviews.single.warning, 1);
      expect(a.commits.single.sha, 'abc1234');
      expect(a.attentionItems.single.kind, 'low_confidence_oracle_answer');
    });

    test('RalphProgress omits extensions_granted_summary when absent', () {
      final json = _progressJson()..remove('extensions_granted_summary');
      final p = RalphProgress.fromJson(json);
      expect(p.extensionsGrantedSummary, isNull);
      expect(p.toJson().containsKey('extensions_granted_summary'), isFalse);
    });

    test('RalphQueueEntry', () {
      final a = RalphQueueEntry.fromJson(<String, dynamic>{
        'id': 'q-1716345600-billing-prd',
        'prd_path': '/abs/.ralph/queue/prds/billing.md',
        'prd_title': 'Stripe billing',
        'prd_summary_first_line': 'Add webhook handler...',
        'tracker_count': 14,
        'added_at': '2026-05-20T14:50:00.000Z',
        'status': 'pending',
        'init_args': <String>['--max-iter', '40'],
        'position': 1,
      })!;
      expect(RalphQueueEntry.fromJson(roundTrip(a.toJson())), a);
      expect(a.initArgs, <String>['--max-iter', '40']);
    });

    test('RalphQueue', () {
      final a = RalphQueue.fromJson(<String, dynamic>{
        'project_id': 'openhandapp',
        'queue_file': '/abs/.ralph/queue.json',
        'version': 1,
        'entries': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'q-1-a',
            'prd_path': '/p/a.md',
            'status': 'pending',
          },
        ],
        'active_loop_id': 'openhandapp-20260520-031234',
        'active_loop_status': 'running',
        'auto_advance_enabled': true,
      });
      expect(RalphQueue.fromJson(roundTrip(a.toJson())), a);
      expect(a.entries.single.id, 'q-1-a');
    });

    test('RalphArchive', () {
      final a = RalphArchive.fromJson(<String, dynamic>{
        'slug': 'auth-refactor',
        'completed_at': '2026-05-20T08:14:22.000Z',
        'tracker_done': 18,
        'tracker_total': 18,
        'branch': 'ralph/20260519-2200-auth-refactor',
      })!;
      expect(RalphArchive.fromJson(roundTrip(a.toJson())), a);
      expect(a.slug, 'auth-refactor');
    });
  });

  group('RalphStreamEvent JSON serialization', () {
    void roundTripsAs(String type, RalphStreamEvent ev) {
      final decoded = jsonDecode(jsonEncode(ev.toJson()));
      expect(RalphStreamEvent.fromSse(type, decoded), ev);
      expect(ev.eventType, type);
    }

    test('header', () {
      roundTripsAs(
        'header',
        const RalphStreamHeader(
          iter: 13,
          project: 'openhandapp',
          session: 'ralph-openhandapp-iter-013-142857',
          tasksDone: 26,
          tasksTotal: 31,
          firstUnchecked: 'Add JWT refresh endpoint',
          intervalSec: 3,
          durationSec: 1800,
        ),
      );
    });

    test('lines', () {
      roundTripsAs('lines',
          const RalphStreamLines(iter: 13, text: '> 42 tests pass'));
    });

    test('footer', () {
      roundTripsAs(
          'footer',
          const RalphStreamFooter(iter: 13, exitMarker: 'RALPH_ITER_OK'));
    });

    test('rollover (queue_advance)', () {
      roundTripsAs(
        'rollover',
        const RalphStreamRollover(
          prevIter: 13,
          nextIter: 1,
          newSession: 's2',
          reason: 'queue_advance',
          nextSlug: 'billing-prd',
        ),
      );
    });

    test('heartbeat', () {
      roundTripsAs('heartbeat', const RalphStreamHeartbeat(elapsedSec: 30));
    });

    test('extension (granted)', () {
      const ev = RalphStreamExtension(
        iter: 13,
        extensionsUsed: 2,
        maxExtensions: 3,
        newTotalLimitSec: 4200,
        maxTotalSec: 5400,
        logGrowthBytes: 3247,
        windowSec: 60,
      );
      roundTripsAs('extension', ev);
      expect(ev.granted, isTrue);
    });

    test('extension (denied)', () {
      const ev = RalphStreamExtension(
        iter: 13,
        extensionsUsed: 2,
        decision: 'denied',
        reason: 'productivity_check_failed',
        logGrowthBytes: 312,
      );
      roundTripsAs('extension', ev);
      expect(ev.granted, isFalse);
    });

    test('end', () {
      roundTripsAs('end', const RalphStreamEnd(reason: 'duration_cap'));
    });

    test('unknown event name decodes to RalphStreamUnknown', () {
      final ev = RalphStreamEvent.fromSse(
          'future_event', <String, dynamic>{'x': 1});
      expect(ev, isA<RalphStreamUnknown>());
      expect((ev as RalphStreamUnknown).event, 'future_event');
      expect(ev.toJson(), <String, dynamic>{'x': 1});
    });
  });

  group('tolerant decoding', () {
    test('RalphStatus fills defaults for missing keys', () {
      final s = RalphStatus.fromJson(const <String, dynamic>{});
      expect(s.loopId, '');
      expect(s.status, 'unknown');
      expect(s.trackerTotal, 0);
      expect(s.pendingQuestions, isEmpty);
      expect(s.queueHalted, isFalse);
    });

    test('list decoders drop malformed rows', () {
      final rows = RalphCommit.listFromJson(<Object?>[
        <String, dynamic>{'sha': 'abc', 'msg': 'ok'},
        <String, dynamic>{'msg': 'no sha — dropped'},
        'not a map — dropped',
      ]);
      expect(rows, hasLength(1));
      expect(rows.single.sha, 'abc');
    });

    test('RalphProgress survives an entirely empty body', () {
      final p = RalphProgress.fromJson(const <String, dynamic>{});
      expect(p.loopId, '');
      expect(p.recentActivity, isEmpty);
      expect(p.extensionsGrantedSummary, isNull);
    });
  });

  // ── SSE parser ────────────────────────────────────────────────────

  group('parseSseStream', () {
    Stream<List<int>> bytesOf(String s) =>
        Stream<List<int>>.value(utf8.encode(s));

    test('decodes a full multi-event frame sequence', () async {
      const sse = 'event: header\n'
          'data: {"iter":13,"project":"openhandapp","session":"s1",'
          '"tasks_done":26,"tasks_total":31,"first_unchecked":"Add X"}\n'
          '\n'
          'event: lines\n'
          'data: {"iter":13,"text":"hello world"}\n'
          '\n'
          ': keep-alive comment\n'
          'event: heartbeat\n'
          'data: {"elapsed_sec":30}\n'
          '\n'
          'event: extension\n'
          'data: {"iter":13,"extensions_used":2,"log_growth_bytes":3247}\n'
          '\n'
          'event: footer\n'
          'data: {"iter":13,"exit_marker":"RALPH_ITER_OK"}\n'
          '\n'
          'event: rollover\n'
          'data: {"prev_iter":13,"next_iter":14,"new_session":"s2"}\n'
          '\n'
          'event: end\n'
          'data: {"reason":"duration_cap"}\n'
          '\n';
      final events = await RalphApi.parseSseStream(bytesOf(sse)).toList();
      expect(events, hasLength(7));
      expect(events[0], isA<RalphStreamHeader>());
      expect((events[0] as RalphStreamHeader).tasksTotal, 31);
      expect((events[1] as RalphStreamLines).text, 'hello world');
      expect(events[2], isA<RalphStreamHeartbeat>());
      expect((events[3] as RalphStreamExtension).logGrowthBytes, 3247);
      expect((events[4] as RalphStreamFooter).exitMarker, 'RALPH_ITER_OK');
      expect((events[5] as RalphStreamRollover).nextIter, 14);
      expect((events[6] as RalphStreamEnd).reason, 'duration_cap');
    });

    test('flushes a trailing frame with no terminating blank line',
        () async {
      const sse = 'event: end\ndata: {"reason":"loop_stopped"}\n';
      final events = await RalphApi.parseSseStream(bytesOf(sse)).toList();
      expect(events, hasLength(1));
      expect((events.single as RalphStreamEnd).reason, 'loop_stopped');
    });

    test('decodes data: [DONE] as an end event', () async {
      final events =
          await RalphApi.parseSseStream(bytesOf('data: [DONE]\n\n')).toList();
      expect((events.single as RalphStreamEnd).reason, 'done');
    });
  });

  // ── Endpoint methods: request + response shape ────────────────────

  group('RalphApi.start', () {
    test('POSTs base64 PRD body and decodes the result', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/start', _Reply.json(200, <String, dynamic>{
          'loop_id': 'openhandapp-20260520-031234',
          'branch': 'ralph/20260520-031234-auth',
          'tracker_count': 18,
          'pid': 142857,
          'status': 'running',
        }));
      final result = await _api(adapter).start(
        baseUrl: _baseUrl,
        projectId: 'openhandapp',
        prdMarkdown: '# PRD\n- [ ] task one',
        branchSuffix: 'auth',
        maxIter: 40,
      );
      expect(adapter.lastRequest.method, 'POST');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/start');
      final body = adapter.lastBodyJson;
      expect(body['project_id'], 'openhandapp');
      expect(body['branch_suffix'], 'auth');
      expect(body['max_iter'], 40);
      expect(body['runner_kind'], 'claude-tmux');
      expect(
        utf8.decode(base64Decode(body['prd_markdown'] as String)),
        '# PRD\n- [ ] task one',
      );
      expect(result.loopId, 'openhandapp-20260520-031234');
      expect(result.trackerCount, 18);
    });

    test('422 with no_tracker_checkboxes → RalphApiException carries reason',
        () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/start', _Reply.json(422, <String, dynamic>{
          'reason': 'no_tracker_checkboxes',
        }));
      await expectLater(
        _api(adapter).start(
          baseUrl: _baseUrl,
          projectId: 'openhandapp',
          prdMarkdown: 'no checkboxes here',
        ),
        throwsA(isA<RalphApiException>()
            .having((e) => e.statusCode, 'statusCode', 422)
            .having((e) => e.reason, 'reason', 'no_tracker_checkboxes')),
      );
    });
  });

  group('RalphApi.status', () {
    test('GETs /status with project_id and decodes RalphStatus', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/status', _Reply.json(200, _statusJson()));
      final status = await _api(adapter)
          .status(baseUrl: _baseUrl, projectId: 'openhandapp');
      expect(adapter.lastRequest.method, 'GET');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/status');
      expect(adapter.lastRequest.uri.queryParameters['project_id'],
          'openhandapp');
      expect(status.status, 'running');
      expect(status.trackerDone, 11);
    });

    test('403 → RalphApiException with a clear message', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/status', _Reply.json(403, const <String, dynamic>{}));
      await expectLater(
        _api(adapter).status(baseUrl: _baseUrl, projectId: 'openhandapp'),
        throwsA(isA<RalphApiException>()
            .having((e) => e.statusCode, 'statusCode', 403)),
      );
    });
  });

  group('RalphApi.progress', () {
    test('GETs /progress and decodes the rich report', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/progress', _Reply.json(200, _progressJson()));
      final progress = await _api(adapter)
          .progress(baseUrl: _baseUrl, projectId: 'openhandapp');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/progress');
      expect(progress.commits.single.msg, 'Add JWT refresh endpoint');
      expect(progress.extensionsGrantedSummary!.totalExtensionsGranted, 7);
    });
  });

  group('RalphApi.stream', () {
    test('opens SSE with query params and yields decoded events',
        () async {
      const sse = 'event: header\n'
          'data: {"iter":1,"project":"openhandapp","session":"s",'
          '"tasks_done":0,"tasks_total":3}\n'
          '\n'
          'event: end\n'
          'data: {"reason":"loop_completed"}\n'
          '\n';
      final adapter = _FakeAdapter()
        ..on('/ralph/stream', _Reply.text(200, sse));
      final stream = await _api(adapter).stream(
        baseUrl: _baseUrl,
        projectId: 'openhandapp',
        durationSec: 1800,
        intervalSec: 3,
        lines: 120,
      );
      final q = adapter.lastRequest.uri.queryParameters;
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/stream');
      expect(q['project_id'], 'openhandapp');
      expect(q['duration_sec'], '1800');
      expect(q['interval_sec'], '3');
      expect(q['lines'], '120');
      final events = await stream.toList();
      expect(events.first, isA<RalphStreamHeader>());
      expect((events.last as RalphStreamEnd).reason, 'loop_completed');
    });

    test('429 → RalphApiException before any event', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/stream', _Reply.json(429, const <String, dynamic>{}));
      await expectLater(
        _api(adapter).stream(baseUrl: _baseUrl, projectId: 'openhandapp'),
        throwsA(isA<RalphApiException>()
            .having((e) => e.statusCode, 'statusCode', 429)),
      );
    });
  });

  group('RalphApi.stop', () {
    test('POSTs /stop with graceful flag', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/stop', _Reply.json(200, const <String, dynamic>{}));
      await _api(adapter)
          .stop(baseUrl: _baseUrl, projectId: 'openhandapp', graceful: false);
      expect(adapter.lastRequest.method, 'POST');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/stop');
      expect(adapter.lastBodyJson['graceful'], false);
    });
  });

  group('RalphApi.answer', () {
    test('POSTs /answer with question id + markdown', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/answer', _Reply.json(200, const <String, dynamic>{}));
      await _api(adapter).answer(
        baseUrl: _baseUrl,
        projectId: 'openhandapp',
        questionId: 'Q-20260520-040112',
        answerMarkdown: 'Use RS256.',
      );
      final body = adapter.lastBodyJson;
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/answer');
      expect(body['question_id'], 'Q-20260520-040112');
      expect(body['answer_markdown'], 'Use RS256.');
    });
  });

  group('RalphApi queue methods', () {
    test('queueList GETs /queue and decodes entries', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/queue', _Reply.json(200, <String, dynamic>{
          'project_id': 'openhandapp',
          'version': 1,
          'entries': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'q-1-billing',
              'prd_path': '/p/billing.md',
              'status': 'pending',
            },
          ],
        }));
      final queue = await _api(adapter)
          .queueList(baseUrl: _baseUrl, projectId: 'openhandapp');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/queue');
      expect(queue.entries.single.id, 'q-1-billing');
    });

    test('queueAdd POSTs base64 PRD + filename, decodes the new entry',
        () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/queue/add', _Reply.json(200, <String, dynamic>{
          'id': 'q-1716345600-billing-prd',
          'prd_path': '/p/billing.md',
          'prd_title': 'Stripe billing',
          'status': 'pending',
        }));
      final entry = await _api(adapter).queueAdd(
        baseUrl: _baseUrl,
        projectId: 'openhandapp',
        prdMarkdown: '# Billing\n- [ ] webhook',
        prdFilename: 'billing-prd.md',
      );
      final body = adapter.lastBodyJson;
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/queue/add');
      expect(body['prd_filename'], 'billing-prd.md');
      expect(
        utf8.decode(base64Decode(body['prd_markdown'] as String)),
        '# Billing\n- [ ] webhook',
      );
      expect(entry.id, 'q-1716345600-billing-prd');
    });

    test('queueRemove POSTs /queue/remove and decodes the wrapped entry',
        () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/queue/remove', _Reply.json(200, <String, dynamic>{
          'removed': <String, dynamic>{
            'id': 'q-1-billing',
            'prd_path': '/p/billing.md',
            'status': 'pending',
          },
          'entries': <Map<String, dynamic>>[],
        }));
      final removed = await _api(adapter).queueRemove(
        baseUrl: _baseUrl,
        projectId: 'openhandapp',
        target: '1',
      );
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/queue/remove');
      expect(adapter.lastBodyJson['target'], '1');
      expect(removed.id, 'q-1-billing');
    });

    test('queueClear POSTs /queue/clear and returns the cleared count',
        () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/queue/clear',
            _Reply.json(200, <String, dynamic>{'cleared': 3}));
      final cleared = await _api(adapter)
          .queueClear(baseUrl: _baseUrl, projectId: 'openhandapp');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/queue/clear');
      expect(cleared, 3);
    });
  });

  group('RalphApi.review', () {
    test('no archive → RalphReviewArchiveList', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/review', _Reply.json(200, <String, dynamic>{
          'project_id': 'openhandapp',
          'archives': <Map<String, dynamic>>[
            <String, dynamic>{
              'slug': 'auth-refactor',
              'completed_at': '2026-05-20T08:14:22.000Z',
              'tracker_done': 18,
              'tracker_total': 18,
              'branch': 'ralph/20260519-2200-auth-refactor',
            },
          ],
        }));
      final result = await _api(adapter)
          .review(baseUrl: _baseUrl, projectId: 'openhandapp');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/review');
      expect(adapter.lastRequest.uri.queryParameters.containsKey('archive'),
          isFalse);
      expect(result, isA<RalphReviewArchiveList>());
      expect((result as RalphReviewArchiveList).archives.single.slug,
          'auth-refactor');
    });

    test('with archive → RalphReviewReport', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/review', _Reply.json(200, _progressJson()));
      final result = await _api(adapter).review(
        baseUrl: _baseUrl,
        projectId: 'openhandapp',
        archive: 'auth-refactor',
      );
      expect(adapter.lastRequest.uri.queryParameters['archive'],
          'auth-refactor');
      expect(result, isA<RalphReviewReport>());
      expect((result as RalphReviewReport).report.progress.tasksTotal, 18);
    });
  });

  group('synthesize', () {
    test('POSTs message + conversation_id and parses the result', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/synthesize', _Reply.json(200, <String, dynamic>{
          'conversation_id': 'conv-1',
          'ralph_project_id': 'conv-1',
          'prd_markdown': '# Add dark mode\n\n- [ ] Add a toggle\n',
          'prd_title': 'Add dark mode',
          'asked_questions': false,
          'source': 'llm',
          'runner_kind': 'openhands-conversation',
        }));
      final result = await _api(adapter).synthesize(
        baseUrl: _baseUrl,
        message: 'add dark mode',
        conversationId: 'conv-1',
        selectedRepository: 'me/repo',
      );
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/synthesize');
      expect(adapter.lastBodyJson['message'], 'add dark mode');
      expect(adapter.lastBodyJson['conversation_id'], 'conv-1');
      expect(adapter.lastBodyJson['selected_repository'], 'me/repo');
      expect(result.ralphProjectId, 'conv-1');
      expect(result.prdMarkdown, contains('- [ ] Add a toggle'));
      expect(result.prdTitle, 'Add dark mode');
      expect(result.askedQuestions, isFalse);
      expect(result.runnerKind, 'openhands-conversation');
    });

    test('omits selected_repository when null and honors asked_questions',
        () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/synthesize', _Reply.json(200, <String, dynamic>{
          'ralph_project_id': 'conv-2',
          'prd_markdown': '# x\n- [ ] y\n',
          'asked_questions': true,
        }));
      final result = await _api(adapter).synthesize(
        baseUrl: _baseUrl,
        message: 'do something vague',
        conversationId: 'conv-2',
      );
      expect(adapter.lastBodyJson.containsKey('selected_repository'), isFalse);
      expect(result.askedQuestions, isTrue);
    });

    test('a 422 empty_message surfaces as a RalphApiException', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/synthesize', _Reply.json(422, <String, dynamic>{
          'reason': 'empty_message',
          'detail': 'message must be non-empty',
        }));
      expect(
        () => _api(adapter).synthesize(
          baseUrl: _baseUrl,
          message: '',
          conversationId: 'conv-3',
        ),
        throwsA(isA<RalphApiException>()
            .having((e) => e.reason, 'reason', 'empty_message')),
      );
    });
  });

  group('prd', () {
    test('GETs the persisted PRD and parses it', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/prd', _Reply.json(200, <String, dynamic>{
          'project_id': 'conv-1',
          'prd_markdown': '# Title\n\n- [ ] task\n',
          'prd_title': 'Title',
        }));
      final doc =
          await _api(adapter).prd(baseUrl: _baseUrl, projectId: 'conv-1');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/prd');
      expect(adapter.lastRequest.uri.queryParameters['project_id'], 'conv-1');
      expect(doc.prdMarkdown, contains('- [ ] task'));
      expect(doc.prdTitle, 'Title');
    });

    test('a 404 (no PRD persisted yet) surfaces as a RalphApiException',
        () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/prd', _Reply.json(404, <String, dynamic>{
          'detail': 'no PRD persisted',
        }));
      expect(
        () => _api(adapter).prd(baseUrl: _baseUrl, projectId: 'conv-9'),
        throwsA(isA<RalphApiException>()
            .having((e) => e.statusCode, 'statusCode', 404)),
      );
    });
  });

  group('active', () {
    test('GETs /ralph/active and parses the {loops:[...]} envelope',
        () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/active', _Reply.json(200, <String, dynamic>{
          'loops': <Map<String, dynamic>>[
            <String, dynamic>{
              'project_id': 'loop-1',
              'loop_id': 'lp1',
              'origin': 'ide-launch',
              'ide': 'cursor',
              'prd_title': 'Refactor auth',
              'status': 'running',
              'started_at': '2026-06-06T09:00:00.000Z',
            },
            <String, dynamic>{
              'project_id': 'loop-2',
              'loop_id': 'lp2',
              'status': 'running',
            },
          ],
        }));
      final loops = await _api(adapter).active(baseUrl: _baseUrl);
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/active');
      expect(loops, hasLength(2));
      final ideLoop = loops.first;
      expect(ideLoop.projectId, 'loop-1');
      expect(ideLoop.ide, 'cursor');
      expect(ideLoop.prdTitle, 'Refactor auth');
      expect(ideLoop.isIdeLaunched, isTrue);
      expect(ideLoop.startedAt, isNotNull);
      // A loop with no origin is not flagged as IDE-launched.
      expect(loops[1].isIdeLaunched, isFalse);
      expect(loops[1].ide, isNull);
    });

    test('tolerates an empty list and drops rows missing project_id',
        () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/active', _Reply.json(200, <String, dynamic>{
          'loops': <Map<String, dynamic>>[
            <String, dynamic>{'loop_id': 'no-project'},
          ],
        }));
      final loops = await _api(adapter).active(baseUrl: _baseUrl);
      expect(loops, isEmpty);
    });

    test('a 403 (missing ralph:read) surfaces as a RalphApiException',
        () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/active', _Reply.json(403, <String, dynamic>{
          'detail': 'forbidden',
        }));
      expect(
        () => _api(adapter).active(baseUrl: _baseUrl),
        throwsA(isA<RalphApiException>()
            .having((e) => e.statusCode, 'statusCode', 403)),
      );
    });
  });

  group('RalphTokenUsage model', () {
    test('RalphTokenRow parses and round-trips', () {
      final a = RalphTokenRow.fromJson(<String, dynamic>{
        'model': 'glm-4.6',
        'role': 'worker',
        'calls': 42,
        'tokens': 125840,
        'tokens_unknown_count': 0,
        'walltime_seconds': 843,
      })!;
      expect(a.model, 'glm-4.6');
      expect(a.role, 'worker');
      expect(a.calls, 42);
      expect(a.tokens, 125840);
      expect(a.tokensUnknown, isFalse);
      expect(a.tokensUnknownCount, 0);
      expect(a.walltimeSeconds, 843);
      final b = RalphTokenRow.fromJson(a.toJson());
      expect(b, a);
    });

    test('RalphTokenRow with null tokens (subscription model)', () {
      final row = RalphTokenRow.fromJson(<String, dynamic>{
        'model': 'cp/claude-sonnet-4-6',
        'role': 'oracle',
        'calls': 7,
        'tokens': null,
        'tokens_unknown_count': 2,
        'walltime_seconds': 156,
      })!;
      expect(row.tokens, isNull);
      expect(row.tokensUnknown, isTrue);
      expect(row.tokensUnknownCount, 2);
      expect(row.toJson()['tokens'], isNull);
    });

    test('RalphTokenOverall parses with tokens', () {
      final o = RalphTokenOverall.fromJson(<String, dynamic>{
        'calls': 100,
        'tokens': 1234567,
        'walltime_seconds': 5600,
      });
      expect(o.calls, 100);
      expect(o.tokens, 1234567);
      expect(o.tokensUnknown, isFalse);
      expect(o.walltimeSeconds, 5600);
      final roundTrip = RalphTokenOverall.fromJson(o.toJson());
      expect(roundTrip, o);
    });

    test('RalphTokenOverall with null tokens (subscription present)', () {
      final o = RalphTokenOverall.fromJson(<String, dynamic>{
        'calls': 50,
        'tokens': null,
        'walltime_seconds': 2500,
      });
      expect(o.tokens, isNull);
      expect(o.tokensUnknown, isTrue);
    });

    test('RalphTokenUsage aggregates overall + rows', () {
      final usage = RalphTokenUsage.fromJson(<String, dynamic>{
        'loop_id': 'openhandapp-20260520-031234',
        'overall': <String, dynamic>{
          'calls': 100,
          'tokens': 1234567,
          'walltime_seconds': 5600,
        },
        'by_model_role': <Map<String, dynamic>>[
          <String, dynamic>{
            'model': 'glm-4.6',
            'role': 'worker',
            'calls': 85,
            'tokens': 1050000,
            'tokens_unknown_count': 0,
            'walltime_seconds': 4800,
          },
          <String, dynamic>{
            'model': 'cp/claude-sonnet-4-6',
            'role': 'oracle',
            'calls': 15,
            'tokens': null,
            'tokens_unknown_count': 3,
            'walltime_seconds': 800,
          },
        ],
      });
      expect(usage.loopId, 'openhandapp-20260520-031234');
      expect(usage.overall.calls, 100);
      expect(usage.overall.tokens, 1234567);
      expect(usage.overall.tokensUnknown, isFalse);
      expect(usage.byModelRole, hasLength(2));
      expect(usage.byModelRole.first.model, 'glm-4.6');
      expect(usage.byModelRole.last.model, 'cp/claude-sonnet-4-6');
      // tokensUnknownCount aggregates rows with null tokens.
      expect(usage.tokensUnknownCount, 3);
      final roundTrip = RalphTokenUsage.fromJson(usage.toJson());
      expect(roundTrip, usage);
    });

    test('RalphTokenUsage handles empty by_model_role list', () {
      final usage = RalphTokenUsage.fromJson(<String, dynamic>{
        'loop_id': 'loop-1',
        'overall': <String, dynamic>{'calls': 0, 'tokens': 0},
        'by_model_role': <Object>[],
      });
      expect(usage.byModelRole, isEmpty);
      expect(usage.tokensUnknownCount, 0);
    });

    test('RalphTokenUsage missing overall defaults gracefully', () {
      final usage = RalphTokenUsage.fromJson(<String, dynamic>{
        'loop_id': 'loop-1',
      });
      expect(usage.overall.calls, 0);
      expect(usage.overall.tokens, isNull);
      expect(usage.byModelRole, isEmpty);
    });
  });

  group('RalphApi.tokens', () {
    test('GETs /tokens with project_id and decodes RalphTokenUsage',
        () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/tokens', _Reply.json(200, <String, dynamic>{
          'loop_id': 'openhandapp-20260520-031234',
          'overall': <String, dynamic>{
            'calls': 100,
            'tokens': 1234567,
            'walltime_seconds': 5600,
          },
          'by_model_role': <Map<String, dynamic>>[
            <String, dynamic>{
              'model': 'glm-4.6',
              'role': 'worker',
              'calls': 85,
              'tokens': 1050000,
              'tokens_unknown_count': 0,
              'walltime_seconds': 4800,
            },
            <String, dynamic>{
              'model': 'cp/claude-sonnet-4-6',
              'role': 'oracle',
              'calls': 15,
              'tokens': null,
              'tokens_unknown_count': 3,
              'walltime_seconds': 800,
            },
          ],
        }));
      final usage = await _api(adapter)
          .tokens(baseUrl: _baseUrl, projectId: 'openhandapp');
      expect(adapter.lastRequest.method, 'GET');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/tokens');
      expect(adapter.lastRequest.uri.queryParameters['project_id'],
          'openhandapp');
      expect(usage.loopId, 'openhandapp-20260520-031234');
      expect(usage.overall.calls, 100);
      expect(usage.overall.tokens, 1234567);
      expect(usage.byModelRole, hasLength(2));
      expect(usage.byModelRole.first.model, 'glm-4.6');
      expect(usage.byModelRole.last.tokens, isNull);
      expect(usage.tokensUnknownCount, 3);
    });

    test('403 → RalphApiException with a clear message', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/tokens', _Reply.json(403, const <String, dynamic>{}));
      expect(
        () => _api(adapter).tokens(baseUrl: _baseUrl, projectId: 'openhandapp'),
        throwsA(isA<RalphApiException>()
            .having((e) => e.statusCode, 'statusCode', 403)),
      );
    });

    test('handles empty by_model_role gracefully', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/tokens', _Reply.json(200, <String, dynamic>{
          'loop_id': 'loop-1',
          'overall': <String, dynamic>{
            'calls': 0,
            'tokens': 0,
            'walltime_seconds': 0,
          },
          'by_model_role': <Object>[],
        }));
      final usage = await _api(adapter)
          .tokens(baseUrl: _baseUrl, projectId: 'project-1');
      expect(usage.byModelRole, isEmpty);
      expect(usage.overall.calls, 0);
    });
  });
}
