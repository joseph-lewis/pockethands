// Tests for T-RP-K2 — `lib/services/slash_command_handler.dart`.
//
// Covers:
//   - SlashCommandParser: every one of the 12 commands + 3 stream
//     aliases (PRD §6.2) parses to the correct kind; bare vs.
//     args-bearing forms; case-insensitivity; non-command text and
//     unknown `/slashes` return null.
//   - SlashCommandHandler.dispatch: each command "fires via simulated
//     text input" and dispatches to the correct RalphApi endpoint
//     (asserted via a scripted fake HttpClientAdapter — same harness
//     style as ralph_api_test.dart).
//   - PRD-attachment gating (/ralph + /ralph-queue-add without a file
//     → SlashCommandNeedsPrd, no HTTP call), argument validation
//     (/ralph-answer, /ralph-queue-remove), and error mapping
//     (non-2xx → SlashCommandFailure carrying the status code).

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/services/ralph_api.dart';
import 'package:pockethands/services/slash_command_handler.dart';

// ─── Scripted fake HTTP adapter (mirrors ralph_api_test.dart) ────────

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

  bool get hasRequest => requests.isNotEmpty;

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

/// A fake adapter pre-loaded with a happy-path reply for every Ralph
/// endpoint, so a dispatch test only has to assert the path that was
/// hit.
_FakeAdapter _happyAdapter() {
  return _FakeAdapter()
    ..on(
        '/ralph/start',
        _Reply.json(200, <String, dynamic>{
          'loop_id': 'conv-1-20260522',
          'branch': 'ralph/20260522-auth',
          'tracker_count': 12,
          'status': 'running',
          'expected_completion_eta_min': 36,
        }))
    ..on('/ralph/status', _Reply.json(200, <String, dynamic>{
          'loop_id': 'conv-1',
          'status': 'running',
          'iter_current': 5,
          'tracker_done': 4,
          'tracker_total': 12,
          'queue_pending_count': 2,
        }))
    ..on('/ralph/progress', _Reply.json(200, <String, dynamic>{
          'loop_id': 'conv-1',
          'header': <String, dynamic>{'project': 'conv-1'},
          'progress': <String, dynamic>{
            'tasks_done': 4,
            'tasks_total': 12,
            'iters_run': 5,
          },
          'loop_status': <String, dynamic>{
            'pid_alive': true,
            'stop_file_present': false,
          },
          'commits': <Map<String, dynamic>>[
            <String, dynamic>{'sha': 'abc', 'msg': 'x'},
          ],
        }))
    ..on(
        '/ralph/stream',
        _Reply.text(
            200,
            'event: header\n'
            'data: {"iter":5,"project":"conv-1","session":"s",'
            '"tasks_done":4,"tasks_total":12}\n'
            '\n'
            'event: end\n'
            'data: {"reason":"loop_completed"}\n'
            '\n'))
    ..on('/ralph/stop', _Reply.json(200, const <String, dynamic>{}))
    ..on('/ralph/answer', _Reply.json(200, const <String, dynamic>{}))
    ..on('/ralph/queue', _Reply.json(200, <String, dynamic>{
          'project_id': 'conv-1',
          'entries': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'q-1-billing',
              'prd_path': '/p/billing.md',
              'prd_title': 'Stripe billing',
              'status': 'pending',
            },
          ],
        }))
    ..on('/ralph/queue/add', _Reply.json(200, <String, dynamic>{
          'id': 'q-2-notif',
          'prd_path': '/p/notif.md',
          'prd_title': 'Push notifications',
          'status': 'pending',
        }))
    ..on('/ralph/queue/remove', _Reply.json(200, <String, dynamic>{
          'removed': <String, dynamic>{
            'id': 'q-1-billing',
            'prd_path': '/p/billing.md',
            'prd_title': 'Stripe billing',
            'status': 'pending',
          },
          'entries': <Map<String, dynamic>>[],
        }))
    ..on('/ralph/queue/clear',
        _Reply.json(200, <String, dynamic>{'cleared': 3}))
    ..on('/ralph/review', _Reply.json(200, <String, dynamic>{
          'project_id': 'conv-1',
          'archives': <Map<String, dynamic>>[
            <String, dynamic>{'slug': 'auth-refactor'},
          ],
        }));
}

SlashCommandHandler _handler(_FakeAdapter adapter) {
  final dio = Dio()..httpClientAdapter = adapter;
  return SlashCommandHandler(api: RalphApi(dio: dio));
}

const String _baseUrl = 'https://server.example.com';
const String _projectId = 'conv-1';

const _prd = SlashCommandAttachment(
  prdMarkdown: '# PRD\n- [ ] task one',
  filename: 'auth-prd.md',
);

Future<SlashCommandResult> _dispatch(
  _FakeAdapter adapter,
  String text, {
  SlashCommandAttachment? attachment,
}) async {
  final parsed = SlashCommandParser.parse(text);
  expect(parsed, isNotNull, reason: 'expected "$text" to parse');
  return _handler(adapter).dispatch(
    parsed!,
    baseUrl: _baseUrl,
    projectId: _projectId,
    attachment: attachment,
  );
}

void main() {
  // ── Parser ────────────────────────────────────────────────────────

  group('SlashCommandParser.parse — command vocabulary', () {
    void parsesAs(String text, SlashCommandKind kind, {String args = ''}) {
      final p = SlashCommandParser.parse(text);
      expect(p, isNotNull, reason: '"$text" should parse');
      expect(p!.kind, kind, reason: '"$text" → $kind');
      expect(p.args, args, reason: '"$text" args');
    }

    test('all 12 commands map to the right kind', () {
      parsesAs('/ralph', SlashCommandKind.start);
      parsesAs('/ralph-status', SlashCommandKind.status);
      parsesAs('/ralph-progress', SlashCommandKind.progress);
      parsesAs('/ralph-stream', SlashCommandKind.stream);
      parsesAs('/ralph-stop', SlashCommandKind.stop);
      parsesAs('/ralph-answer', SlashCommandKind.answer);
      parsesAs('/ralph-queue', SlashCommandKind.queueList);
      parsesAs('/ralph-queue-list', SlashCommandKind.queueList);
      parsesAs('/ralph-queue-add', SlashCommandKind.queueAdd);
      parsesAs('/ralph-queue-remove', SlashCommandKind.queueRemove);
      parsesAs('/ralph-queue-clear', SlashCommandKind.queueClear);
      parsesAs('/ralph-review', SlashCommandKind.review);
    });

    test('the 3 stream aliases all map to SlashCommandKind.stream', () {
      parsesAs('/ralph-tail', SlashCommandKind.stream);
      parsesAs('/ralph-watch', SlashCommandKind.stream);
      parsesAs('/ralph-live', SlashCommandKind.stream);
    });

    test('captures trailing args, trimmed', () {
      parsesAs('/ralph build the auth refactor', SlashCommandKind.start,
          args: 'build the auth refactor');
      parsesAs('/ralph-answer Q-1 use RS256', SlashCommandKind.answer,
          args: 'Q-1 use RS256');
      parsesAs('/ralph-queue-remove 2', SlashCommandKind.queueRemove,
          args: '2');
      parsesAs('/ralph-review auth-refactor', SlashCommandKind.review,
          args: 'auth-refactor');
    });

    test('longer tokens are never shadowed by shorter prefixes', () {
      // `/ralph-queue-add` must not parse as `/ralph-queue` + "add",
      // nor `/ralph-status` as `/ralph` + "-status".
      expect(SlashCommandParser.parse('/ralph-queue-add')!.command,
          'ralph-queue-add');
      expect(SlashCommandParser.parse('/ralph-status')!.command,
          'ralph-status');
    });

    test('trailing / leading whitespace is tolerated', () {
      parsesAs('  /ralph-status  ', SlashCommandKind.status);
      parsesAs('/ralph-queue   ', SlashCommandKind.queueList);
    });

    test('is case-insensitive', () {
      parsesAs('/RALPH-STATUS', SlashCommandKind.status);
      parsesAs('/Ralph-Queue-Add', SlashCommandKind.queueAdd);
      expect(SlashCommandParser.parse('/RALPH-STATUS')!.command,
          'ralph-status');
    });

    test('non-command text and unknown slashes return null', () {
      expect(SlashCommandParser.parse('hello world'), isNull);
      expect(SlashCommandParser.parse(''), isNull);
      expect(SlashCommandParser.parse('   '), isNull);
      expect(SlashCommandParser.parse('/ralphify'), isNull);
      expect(SlashCommandParser.parse('/ralph-unknown'), isNull);
      expect(SlashCommandParser.parse('/send-message hi'), isNull);
      expect(SlashCommandParser.parse('not /ralph at the start'), isNull);
    });

    test('isSlashCommand mirrors parse', () {
      expect(SlashCommandParser.isSlashCommand('/ralph-status'), isTrue);
      expect(SlashCommandParser.isSlashCommand('just chatting'), isFalse);
    });
  });

  // ── /autopilot + /auto family (PRD §5.1) ──────────────────────────

  group('SlashCommandParser.parse — /autopilot + /auto family', () {
    void parsesAs(String text, SlashCommandKind kind, {String args = ''}) {
      final p = SlashCommandParser.parse(text);
      expect(p, isNotNull, reason: '"$text" should parse');
      expect(p!.kind, kind, reason: '"$text" → $kind');
      expect(p.args, args, reason: '"$text" args');
    }

    test('/autopilot <text> parses to start', () {
      parsesAs('/autopilot build the auth refactor', SlashCommandKind.start,
          args: 'build the auth refactor');
      expect(SlashCommandParser.parse('/autopilot build it')!.command,
          'autopilot');
    });

    test('/auto <text> parses to start', () {
      parsesAs('/auto build the auth refactor', SlashCommandKind.start,
          args: 'build the auth refactor');
      expect(
          SlashCommandParser.parse('/auto build it')!.command, 'auto');
    });

    test('/ralph <text> still parses to start (hidden back-compat)', () {
      parsesAs('/ralph build the auth refactor', SlashCommandKind.start,
          args: 'build the auth refactor');
      expect(SlashCommandParser.parse('/ralph build it')!.command, 'ralph');
    });

    test('the full /autopilot* family maps to the right kinds', () {
      parsesAs('/autopilot', SlashCommandKind.start);
      parsesAs('/autopilot-status', SlashCommandKind.status);
      parsesAs('/autopilot-progress', SlashCommandKind.progress);
      parsesAs('/autopilot-stream', SlashCommandKind.stream);
      parsesAs('/autopilot-tail', SlashCommandKind.stream);
      parsesAs('/autopilot-watch', SlashCommandKind.stream);
      parsesAs('/autopilot-live', SlashCommandKind.stream);
      parsesAs('/autopilot-stop', SlashCommandKind.stop);
      parsesAs('/autopilot-answer', SlashCommandKind.answer);
      parsesAs('/autopilot-queue', SlashCommandKind.queueList);
      parsesAs('/autopilot-queue-list', SlashCommandKind.queueList);
      parsesAs('/autopilot-queue-add', SlashCommandKind.queueAdd);
      parsesAs('/autopilot-queue-remove', SlashCommandKind.queueRemove);
      parsesAs('/autopilot-queue-clear', SlashCommandKind.queueClear);
      parsesAs('/autopilot-review', SlashCommandKind.review);
    });

    test('longest-first ordering resolves /autopilot-queue-add correctly', () {
      // `/autopilot-queue-add` must not parse as `/autopilot-queue` + "add",
      // nor `/autopilot-status` as `/autopilot` + "-status", nor `/auto` as
      // a prefix of `/autopilot`.
      expect(SlashCommandParser.parse('/autopilot-queue-add')!.command,
          'autopilot-queue-add');
      expect(SlashCommandParser.parse('/autopilot-queue-add')!.kind,
          SlashCommandKind.queueAdd);
      expect(SlashCommandParser.parse('/autopilot-queue-add')!.args, '');
      expect(SlashCommandParser.parse('/autopilot-status')!.command,
          'autopilot-status');
      expect(
          SlashCommandParser.parse('/autopilot')!.command, 'autopilot');
      expect(SlashCommandParser.parse('/auto')!.command, 'auto');
    });

    test('/autopilot and /auto are case-insensitive', () {
      parsesAs('/AUTOPILOT', SlashCommandKind.start);
      parsesAs('/Auto', SlashCommandKind.start);
      parsesAs('/Autopilot-Queue-Add', SlashCommandKind.queueAdd);
      expect(SlashCommandParser.parse('/AUTOPILOT-STATUS')!.command,
          'autopilot-status');
    });

    test('/auto* (besides bare /auto) is not a recognised command', () {
      // `auto` is only the bare start alias — `/auto-status` etc. were
      // never defined, so they fall through to the normal chat path.
      expect(SlashCommandParser.parse('/auto-status'), isNull);
      expect(SlashCommandParser.parse('/autopilotxyz'), isNull);
    });
  });

  // ── Dispatch → correct endpoint ───────────────────────────────────

  group('SlashCommandHandler.dispatch — endpoint routing', () {
    test('/ralph (with PRD) → POST /ralph/start', () async {
      final adapter = _happyAdapter();
      final result = await _dispatch(adapter, '/ralph build auth refactor',
          attachment: _prd);
      expect(adapter.lastRequest.method, 'POST');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/start');
      // The free-text after /ralph is slugified into the branch suffix.
      expect(adapter.lastBodyJson['branch_suffix'], 'build-auth-refactor');
      expect(result, isA<SlashCommandSuccess>());
      expect((result as SlashCommandSuccess).message,
          contains('ralph/20260522-auth'));
    });

    test('/autopilot and /auto (with PRD) → POST /ralph/start', () async {
      for (final cmd in <String>['/autopilot build it', '/auto build it']) {
        final adapter = _happyAdapter();
        final result = await _dispatch(adapter, cmd, attachment: _prd);
        expect(adapter.lastRequest.method, 'POST', reason: cmd);
        expect(adapter.lastRequest.uri.path, '/api/v1/ralph/start',
            reason: cmd);
        expect(adapter.lastBodyJson['branch_suffix'], 'build-it', reason: cmd);
        expect(result, isA<SlashCommandSuccess>(), reason: cmd);
      }
    });

    test('/ralph without a PRD → SlashCommandNeedsPrd, no HTTP call',
        () async {
      final adapter = _happyAdapter();
      final result = await _dispatch(adapter, '/ralph build it');
      expect(result, isA<SlashCommandNeedsPrd>());
      expect((result as SlashCommandNeedsPrd).kind, SlashCommandKind.start);
      expect(adapter.hasRequest, isFalse);
    });

    test('/ralph-status → GET /ralph/status', () async {
      final adapter = _happyAdapter();
      final result = await _dispatch(adapter, '/ralph-status');
      expect(adapter.lastRequest.method, 'GET');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/status');
      expect(adapter.lastRequest.uri.queryParameters['project_id'],
          _projectId);
      expect((result as SlashCommandSuccess).message, contains('running'));
    });

    test('/ralph-progress → GET /ralph/progress', () async {
      final adapter = _happyAdapter();
      final result = await _dispatch(adapter, '/ralph-progress');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/progress');
      expect(result, isA<SlashCommandSuccess>());
    });

    test('/ralph-stream → GET /ralph/stream, returns the SSE stream',
        () async {
      final adapter = _happyAdapter();
      final result = await _dispatch(adapter, '/ralph-stream');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/stream');
      expect(result, isA<SlashCommandStreamOpened>());
      final events =
          await (result as SlashCommandStreamOpened).events.toList();
      expect(events.first, isA<RalphStreamHeader>());
    });

    test('stream aliases /ralph-tail, /ralph-watch, /ralph-live all '
        'hit /ralph/stream', () async {
      for (final cmd in <String>[
        '/ralph-tail',
        '/ralph-watch',
        '/ralph-live'
      ]) {
        final adapter = _happyAdapter();
        final result = await _dispatch(adapter, cmd);
        expect(adapter.lastRequest.uri.path, '/api/v1/ralph/stream',
            reason: cmd);
        expect(result, isA<SlashCommandStreamOpened>(), reason: cmd);
      }
    });

    test('/ralph-stop → POST /ralph/stop graceful by default', () async {
      final adapter = _happyAdapter();
      await _dispatch(adapter, '/ralph-stop');
      expect(adapter.lastRequest.method, 'POST');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/stop');
      expect(adapter.lastBodyJson['graceful'], true);
    });

    test('/ralph-stop force → POST /ralph/stop with graceful=false',
        () async {
      final adapter = _happyAdapter();
      await _dispatch(adapter, '/ralph-stop force');
      expect(adapter.lastBodyJson['graceful'], false);
    });

    test('/ralph-answer <id> <text> → POST /ralph/answer', () async {
      final adapter = _happyAdapter();
      await _dispatch(adapter, '/ralph-answer Q-20260522-01 use RS256 keys');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/answer');
      final body = adapter.lastBodyJson;
      expect(body['question_id'], 'Q-20260522-01');
      expect(body['answer_markdown'], 'use RS256 keys');
    });

    test('/ralph-answer with no answer text → SlashCommandFailure, no call',
        () async {
      final adapter = _happyAdapter();
      final result = await _dispatch(adapter, '/ralph-answer Q-1');
      expect(result, isA<SlashCommandFailure>());
      expect(adapter.hasRequest, isFalse);
    });

    test('/ralph-queue and /ralph-queue-list → GET /ralph/queue', () async {
      for (final cmd in <String>['/ralph-queue', '/ralph-queue-list']) {
        final adapter = _happyAdapter();
        final result = await _dispatch(adapter, cmd);
        expect(adapter.lastRequest.method, 'GET', reason: cmd);
        expect(adapter.lastRequest.uri.path, '/api/v1/ralph/queue',
            reason: cmd);
        expect(result, isA<SlashCommandSuccess>(), reason: cmd);
      }
    });

    test('/ralph-queue-add (with PRD) → POST /ralph/queue/add', () async {
      final adapter = _happyAdapter();
      final result =
          await _dispatch(adapter, '/ralph-queue-add', attachment: _prd);
      expect(adapter.lastRequest.method, 'POST');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/queue/add');
      expect(adapter.lastBodyJson['prd_filename'], 'auth-prd.md');
      expect((result as SlashCommandSuccess).message,
          contains('Push notifications'));
    });

    test('/ralph-queue-add without a PRD → SlashCommandNeedsPrd', () async {
      final adapter = _happyAdapter();
      final result = await _dispatch(adapter, '/ralph-queue-add');
      expect(result, isA<SlashCommandNeedsPrd>());
      expect((result as SlashCommandNeedsPrd).kind,
          SlashCommandKind.queueAdd);
      expect(adapter.hasRequest, isFalse);
    });

    test('/ralph-queue-remove <n> → POST /ralph/queue/remove', () async {
      final adapter = _happyAdapter();
      await _dispatch(adapter, '/ralph-queue-remove 2');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/queue/remove');
      expect(adapter.lastBodyJson['target'], '2');
    });

    test('/ralph-queue-remove with no target → SlashCommandFailure', () async {
      final adapter = _happyAdapter();
      final result = await _dispatch(adapter, '/ralph-queue-remove');
      expect(result, isA<SlashCommandFailure>());
      expect(adapter.hasRequest, isFalse);
    });

    test('/ralph-queue-clear → POST /ralph/queue/clear', () async {
      final adapter = _happyAdapter();
      final result = await _dispatch(adapter, '/ralph-queue-clear');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/queue/clear');
      expect((result as SlashCommandSuccess).message, contains('3'));
    });

    test('/ralph-review (bare) → GET /ralph/review, archive list', () async {
      final adapter = _happyAdapter();
      final result = await _dispatch(adapter, '/ralph-review');
      expect(adapter.lastRequest.uri.path, '/api/v1/ralph/review');
      expect(adapter.lastRequest.uri.queryParameters.containsKey('archive'),
          isFalse);
      expect((result as SlashCommandSuccess).message,
          contains('auth-refactor'));
    });

    test('/ralph-review <slug> → GET /ralph/review?archive=<slug>',
        () async {
      final adapter = _happyAdapter()
        ..on(
            '/ralph/review',
            _Reply.json(200, <String, dynamic>{
              'loop_id': 'conv-1',
              'header': <String, dynamic>{'project': 'conv-1'},
              'progress': <String, dynamic>{
                'tasks_done': 18,
                'tasks_total': 18,
                'iters_run': 30,
              },
              'loop_status': <String, dynamic>{
                'pid_alive': false,
                'stop_file_present': false,
              },
            }));
      final result = await _dispatch(adapter, '/ralph-review auth-refactor');
      expect(adapter.lastRequest.uri.queryParameters['archive'],
          'auth-refactor');
      expect(result, isA<SlashCommandSuccess>());
    });
  });

  // ── Error mapping ─────────────────────────────────────────────────

  group('SlashCommandHandler.dispatch — error mapping', () {
    test('a non-2xx reply → SlashCommandFailure carrying the status code',
        () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/status', _Reply.json(403, const <String, dynamic>{}));
      final result = await _dispatch(adapter, '/ralph-status');
      expect(result, isA<SlashCommandFailure>());
      final failure = result as SlashCommandFailure;
      expect(failure.statusCode, 403);
      expect(failure.kind, SlashCommandKind.status);
    });

    test('a 422 no-checkbox PRD on /ralph → SlashCommandFailure', () async {
      final adapter = _FakeAdapter()
        ..on('/ralph/start', _Reply.json(422, <String, dynamic>{
              'reason': 'no_tracker_checkboxes',
            }));
      final result =
          await _dispatch(adapter, '/ralph go', attachment: _prd);
      expect(result, isA<SlashCommandFailure>());
      expect((result as SlashCommandFailure).statusCode, 422);
    });
  });

  // ── Dynamic Workflows — /workflow + /fanout (Lane B, T-DW4) ────────

  group('SlashCommandParser.parse — /workflow + /fanout', () {
    test('/workflow and /fanout both map to SlashCommandKind.workflow', () {
      expect(
          SlashCommandParser.parse('/workflow audit X')!.kind,
          SlashCommandKind.workflow);
      expect(
          SlashCommandParser.parse('/fanout audit X')!.kind,
          SlashCommandKind.workflow);
    });

    test('captures the task as trimmed args', () {
      final p = SlashCommandParser.parse('/workflow   audit every .dart file  ');
      expect(p!.args, 'audit every .dart file');
      expect(p.command, 'workflow');
    });

    test('is case-insensitive and survives the back-compat /ralph family', () {
      expect(SlashCommandParser.parse('/FANOUT go')!.kind,
          SlashCommandKind.workflow);
      // The new tokens never shadow the existing ones.
      expect(SlashCommandParser.parse('/ralph-status')!.kind,
          SlashCommandKind.status);
    });
  });

  group('SlashCommandHandler.dispatch — /workflow (no REST call)', () {
    test('dispatch returns a workflow request with a suggested maxAgents cap',
        () async {
      final adapter = _happyAdapter();
      final result = await _dispatch(adapter, '/workflow audit 200 files');
      expect(result, isA<SlashCommandWorkflowRequested>());
      final req = result as SlashCommandWorkflowRequested;
      expect(req.task, 'audit 200 files');
      // 200 explicit subtasks clamps to the 110 hard ceiling.
      expect(req.suggestedMaxAgents, 110);
      // No Autopilot REST endpoint was touched — this is a client-side hand-off.
      expect(adapter.hasRequest, isFalse);
    });

    test('a bare /workflow with no task → SlashCommandFailure', () async {
      final adapter = _happyAdapter();
      final result = await _dispatch(adapter, '/workflow');
      expect(result, isA<SlashCommandFailure>());
      expect((result as SlashCommandFailure).kind, SlashCommandKind.workflow);
      expect(adapter.hasRequest, isFalse);
    });

    test('/fanout dispatches identically to /workflow', () async {
      final adapter = _happyAdapter();
      final result =
          await _dispatch(adapter, '/fanout review every module');
      expect(result, isA<SlashCommandWorkflowRequested>());
      expect((result as SlashCommandWorkflowRequested).task,
          'review every module');
    });
  });
}
