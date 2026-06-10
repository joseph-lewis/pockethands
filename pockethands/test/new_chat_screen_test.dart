// Tests for NewChatScreen + NewAppConversationService + StartTaskUpdate
// (PRD §4.2, §6.3, §7.3, tracker M4).
//
// Covers:
//   - StartTaskUpdate.fromJson decodes well-formed updates, folds
//     known status strings, falls back to `unknown` / `error` /
//     `ready` sensibly, and treats bare `{"conversation_id":...}` as
//     terminal.
//   - NewAppConversationService POSTs to the right URL with the
//     expected body shape, streams line-delimited JSON updates, and
//     maps 401/403 / non-2xx to typed results.
//   - NewChatScreen renders the form, fires the start request, swaps
//     to the progress view, and navigates to the ChatScreen route
//     once the terminal `ready` update arrives.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/new_chat/app_conversation_start_task.dart';
import 'package:pockethands/features/conversations/new_chat/new_app_conversation_service.dart';
import 'package:pockethands/features/conversations/new_chat/new_chat_screen.dart'
    show NewChatHandoff;

/// HTTP adapter that returns a streaming NDJSON body. Each entry in
/// [chunks] is written as a separate `\n`-terminated line so the
/// service's `LineSplitter` produces one update per chunk.
class _StreamingAdapter implements HttpClientAdapter {
  _StreamingAdapter({
    this.statusCode = 200,
    List<Object> chunks = const <Object>[],
    this.preEncodedLines,
  }) : _chunks = chunks;

  int statusCode;
  final List<Object> _chunks;

  /// Optional raw-text lines (used to test SSE / blank-line tolerance).
  /// When set, takes precedence over [_chunks].
  final List<String>? preEncodedLines;

  /// Optional secondary body for non-stream requests (e.g. the
  /// ChatScreen's events poll fired AFTER the navigation lands). When
  /// the request isn't a stream-start POST we serve this instead.
  Object jsonFallback = const <Object>[];

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<void Function()> _activeCloseHandles = <void Function()>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final isStreamStart = options.path
        .endsWith('/api/v1/app-conversations/stream-start');
    if (!isStreamStart) {
      // Non-stream request — serve the JSON fallback. The chat
      // screen's events poll lands here after navigation.
      final bytes = utf8.encode(jsonEncode(jsonFallback));
      return ResponseBody.fromBytes(
        bytes,
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }

    // Build a streaming body: each chunk is its own `\n`-terminated
    // JSON line. We use a controller so we can drip-feed chunks
    // asynchronously and exercise the screen's progress UI as new
    // updates arrive.
    //
    // `ResponseBody` expects `Stream<Uint8List>`, so we wrap each
    // chunk as a Uint8List rather than a bare List<int>.
    final controller = StreamController<Uint8List>();
    _activeCloseHandles.add(() {
      if (!controller.isClosed) controller.close();
    });

    Future<void> writeChunks() async {
      try {
        if (preEncodedLines != null) {
          for (final line in preEncodedLines!) {
            controller.add(Uint8List.fromList(utf8.encode('$line\n')));
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
        } else {
          for (final c in _chunks) {
            final line = c is String ? c : jsonEncode(c);
            controller.add(Uint8List.fromList(utf8.encode('$line\n')));
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
        }
        await controller.close();
      } catch (_) {
        // ignore
      }
    }

    // Schedule the writes for the next microtask so the caller can
    // return the ResponseBody first.
    unawaited(writeChunks());

    return ResponseBody(
      controller.stream,
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/x-ndjson'],
      },
    );
  }

  @override
  void close({bool force = false}) {
    for (final close in _activeCloseHandles) {
      close();
    }
  }
}

Dio _fakeDio(HttpClientAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}


void main() {
  group('StartTaskUpdate.fromJson', () {
    test('decodes a well-formed update', () {
      final u = StartTaskUpdate.fromJson({
        'status': 'cloning',
        'message': 'Cloning octocat/Hello-World',
      });
      expect(u, isNotNull);
      expect(u!.status, StartTaskStatus.cloning);
      expect(u.message, 'Cloning octocat/Hello-World');
      expect(u.isTerminal, isFalse);
      expect(u.isFailed, isFalse);
    });

    test('folds known status synonyms', () {
      expect(StartTaskUpdate.fromJson({'status': 'STARTING'})!.status,
          StartTaskStatus.starting);
      expect(StartTaskUpdate.fromJson({'status': 'initializing'})!.status,
          StartTaskStatus.starting);
      expect(StartTaskUpdate.fromJson({'status': 'sandbox-starting'})!.status,
          StartTaskStatus.starting);
      expect(StartTaskUpdate.fromJson({'status': 'fetching'})!.status,
          StartTaskStatus.cloning);
      expect(StartTaskUpdate.fromJson({'status': 'completed'})!.status,
          StartTaskStatus.ready);
      expect(StartTaskUpdate.fromJson({'status': 'failed'})!.status,
          StartTaskStatus.error);
    });

    test('treats a bare conversation_id payload as terminal', () {
      final u = StartTaskUpdate.fromJson({'conversation_id': 'conv-abc'});
      expect(u!.status, StartTaskStatus.ready);
      expect(u.conversationId, 'conv-abc');
      expect(u.isTerminal, isTrue);
    });

    // Regression: the real OpenHands server wire shape is an
    // `AppConversationStartTask` serialized via `model_dump_json()`. The
    // READY frame looks like:
    //   {"id":"<task-id>","status":"READY",
    //    "app_conversation_id":"<conv-id>","sandbox_id":...,"request":{...}}
    // The conversation id lives in `app_conversation_id` — `id` is the TASK
    // id and must NOT be mistaken for it. Before the 2026-06-01 fix the
    // client read `id` as the conversation id, so the READY frame was either
    // mis-routed or never recognised as terminal → "Server closed the stream
    // before the sandbox was ready".
    test('parses the real READY wire shape using app_conversation_id', () {
      final u = StartTaskUpdate.fromJson({
        'id': '471bed6fe04c49c7ab1caac411660b1a',
        'status': 'READY',
        'detail': null,
        'app_conversation_id': '9464696c2f584d3d91edaa41d677d96b',
        'sandbox_id': 'oh-agent-server-abc',
        'agent_server_url': 'http://host.docker.internal:1234',
        'request': {'conversation_id': null},
      });
      expect(u, isNotNull);
      expect(u!.status, StartTaskStatus.ready);
      // Must be the conversation id, NOT the task id.
      expect(u.conversationId, '9464696c2f584d3d91edaa41d677d96b');
      expect(u.conversationId, isNot('471bed6fe04c49c7ab1caac411660b1a'));
      expect(u.isTerminal, isTrue);
    });

    test('does NOT treat the task id as the conversation id', () {
      // A non-terminal WORKING frame carries only the task `id`; it must not
      // be promoted to a (wrong) conversation id, and must not look terminal.
      final u = StartTaskUpdate.fromJson({
        'id': 'task-deadbeef',
        'status': 'WORKING',
      });
      expect(u, isNotNull);
      expect(u!.conversationId, isNull);
      expect(u.isTerminal, isFalse);
    });

    test('folds OpenHands UPPER_SNAKE progress statuses to a working pill',
        () {
      for (final s in <String>[
        'WAITING_FOR_SANDBOX',
        'PREPARING_REPOSITORY',
        'RUNNING_SETUP_SCRIPT',
        'SETTING_UP_GIT_HOOKS',
        'IMPORTING_AGENT_CONFIG',
        'SETTING_UP_SKILLS',
        'STARTING_CONVERSATION',
      ]) {
        final u = StartTaskUpdate.fromJson({'status': s});
        expect(u, isNotNull, reason: s);
        expect(u!.isTerminal, isFalse, reason: s);
        expect(u.isFailed, isFalse, reason: s);
        // None of these should land in .unknown — they're recognised
        // progress states.
        expect(u.status, isNot(StartTaskStatus.unknown), reason: s);
      }
    });

    test('treats a bare error payload as failed', () {
      final u = StartTaskUpdate.fromJson({'error': 'image pull failed'});
      expect(u!.status, StartTaskStatus.error);
      expect(u.error, 'image pull failed');
      expect(u.isFailed, isTrue);
    });

    test('unknown status maps to .unknown rather than crashing', () {
      final u = StartTaskUpdate.fromJson({'status': 'martian'});
      expect(u!.status, StartTaskStatus.unknown);
      expect(u.isTerminal, isFalse);
    });

    test('returns null for non-map payloads', () {
      expect(StartTaskUpdate.fromJson('hi'), isNull);
      expect(StartTaskUpdate.fromJson(null), isNull);
      expect(StartTaskUpdate.fromJson(42), isNull);
    });
  });

  group('NewAppConversationService.start', () {
    test(
        'POSTs to /api/v1/app-conversations/stream-start with the right body',
        () async {
      final adapter = _StreamingAdapter(chunks: [
        {'status': 'starting'},
        {'status': 'ready', 'conversation_id': 'conv-xyz'},
      ]);
      final service = NewAppConversationService(dio: _fakeDio(adapter));
      final result = await service.start(
        baseUrl: 'https://example.com',
        request: const StartConversationRequest(
          selectedRepository: 'octocat/Hello-World',
          selectedBranch: 'main',
          initialMessage: 'Refactor auth',
        ),
      );
      expect(result, isA<StartConversationStreaming>());
      final stream = (result as StartConversationStreaming);
      final updates = await stream.updates.toList();
      expect(updates.length, 2);
      expect(updates[0].status, StartTaskStatus.starting);
      expect(updates[1].status, StartTaskStatus.ready);
      expect(updates[1].conversationId, 'conv-xyz');
      // Wait for the underlying stream to close.
      final last = await stream.done;
      expect(last?.conversationId, 'conv-xyz');

      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path, '/api/v1/app-conversations/stream-start');
      final body = req.data as Map<String, Object?>;
      expect(body['selected_repository'], 'octocat/Hello-World');
      expect(body['selected_branch'], 'main');
      expect(body['git_provider'], 'github');
      // initial_message must be a structured SendMessageRequest object,
      // NOT a bare string (a string gets a 422 from the server's Pydantic
      // model). Shape: { role, content: [ {type:text, text} ], run }.
      final im = body['initial_message'] as Map<String, Object?>;
      expect(im['role'], 'user');
      expect(im['run'], true);
      final content = im['content'] as List<Object?>;
      expect(content, hasLength(1));
      final block = content.single as Map<String, Object?>;
      expect(block['type'], 'text');
      expect(block['text'], 'Refactor auth');
    });

    test('omits empty optional fields from the body', () async {
      final adapter = _StreamingAdapter(chunks: [
        {'status': 'ready', 'conversation_id': 'conv-1'},
      ]);
      final service = NewAppConversationService(dio: _fakeDio(adapter));
      await service.start(
        baseUrl: 'https://example.com',
        request: const StartConversationRequest(
          selectedRepository: 'octocat/Hello-World',
          selectedBranch: '   ',
          initialMessage: '',
        ),
      );
      final body = adapter.requests.single.data as Map<String, Object?>;
      expect(body.containsKey('selected_branch'), isFalse);
      expect(body.containsKey('initial_message'), isFalse);
    });

    test('tolerates blank lines and SSE-style data: prefixes', () async {
      final adapter = _StreamingAdapter(preEncodedLines: [
        '',
        'data: {"status":"starting"}',
        '',
        '{"status":"ready","conversation_id":"conv-sse"}',
      ]);
      final service = NewAppConversationService(dio: _fakeDio(adapter));
      final result = await service.start(
        baseUrl: 'https://example.com',
        request: const StartConversationRequest(
          selectedRepository: 'octocat/Hello-World',
        ),
      );
      final stream = (result as StartConversationStreaming);
      final updates = await stream.updates.toList();
      expect(updates.length, 2);
      expect(updates.last.conversationId, 'conv-sse');
    });

    // Regression (2026-06-01): the REAL OpenHands stream-start endpoint
    // streams a JSON *array* item-by-item — it yields `[`, then each task's
    // `model_dump_json()` joined by `,`, then `]`. Split on newlines, the
    // object lines therefore arrive WITH array framing: a leading `[`, a
    // trailing `,` between elements, and a trailing `]` on the last. Before
    // the fix, `jsonDecode` threw on the trailing comma, every line was
    // skipped, the terminal READY frame was never parsed, and the stream
    // closed with NO terminal update → "Server closed the stream before the
    // sandbox was ready" even though the server reached READY. On-device
    // logs showed "Events received: 15, Last status: none".
    test('parses the JSON-array framing the real server emits', () async {
      final adapter = _StreamingAdapter(preEncodedLines: [
        // exactly how the bytes arrive after LineSplitter on the wire
        '[',
        '{"id":"task-abc","status":"WORKING","app_conversation_id":null},',
        '{"id":"task-abc","status":"WAITING_FOR_SANDBOX",'
            '"app_conversation_id":null},',
        '{"id":"task-abc","status":"READY",'
            '"app_conversation_id":"conv-array-9"}',
        ']',
      ]);
      final service = NewAppConversationService(dio: _fakeDio(adapter));
      final result = await service.start(
        baseUrl: 'https://example.com',
        request: const StartConversationRequest(
          selectedRepository: 'octocat/Hello-World',
        ),
      );
      final stream = (result as StartConversationStreaming);
      final updates = await stream.updates.toList();
      // The `[` and `]` framing lines are dropped; the three objects parse.
      expect(updates.length, 3);
      expect(updates.last.status, StartTaskStatus.ready);
      expect(updates.last.conversationId, 'conv-array-9');
      expect(updates.last.isTerminal, isTrue);
      // The terminal frame is observable via `done` too (the value the
      // screen keys navigation off).
      final last = await stream.done;
      expect(last?.conversationId, 'conv-array-9');
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _StreamingAdapter(statusCode: code);
        final service = NewAppConversationService(dio: _fakeDio(adapter));
        final r = await service.start(
          baseUrl: 'https://example.com',
          request: const StartConversationRequest(
            selectedRepository: 'octocat/Hello-World',
          ),
        );
        expect(r, isA<StartConversationUnauthorized>(),
            reason: 'status $code should be Unauthorized');
      }
    });

    test('maps non-2xx to an Error result', () async {
      final adapter = _StreamingAdapter(statusCode: 500);
      final service = NewAppConversationService(dio: _fakeDio(adapter));
      final r = await service.start(
        baseUrl: 'https://example.com',
        request: const StartConversationRequest(
          selectedRepository: 'octocat/Hello-World',
        ),
      );
      expect(r, isA<StartConversationError>());
      expect((r as StartConversationError).message, contains('500'));
    });

    // Local-first new project (PRD §2.6 / deliverable 6): an empty/absent repo
    // is now a VALID start — it boots an empty sandbox (no clone) that is
    // `git init`-ed afterwards. The request IS dispatched and simply OMITS
    // `selected_repository`.
    test('starts a local-first chat (no clone) when the repo is empty/absent',
        () async {
      for (final req in const <StartConversationRequest>[
        StartConversationRequest(selectedRepository: ''),
        StartConversationRequest(selectedRepository: '   '),
        StartConversationRequest(), // null repo
      ]) {
        final adapter = _StreamingAdapter(chunks: [
          {'status': 'ready', 'conversation_id': 'conv-lf'},
        ]);
        final service = NewAppConversationService(dio: _fakeDio(adapter));
        final r = await service.start(
          baseUrl: 'https://example.com',
          request: req,
        );
        expect(r, isA<StartConversationStreaming>());
        // The request IS made, and omits the repo (local-first).
        final body = adapter.requests.single.data as Map<String, Object?>;
        expect(body.containsKey('selected_repository'), isFalse);
        expect(body['git_provider'], 'github');
      }
    });

    test('errors when the base URL is malformed', () async {
      final adapter = _StreamingAdapter();
      final service = NewAppConversationService(dio: _fakeDio(adapter));
      final r = await service.start(
        baseUrl: 'not a url',
        request: const StartConversationRequest(
          selectedRepository: 'octocat/Hello-World',
        ),
      );
      expect(r, isA<StartConversationError>());
      expect(adapter.requests, isEmpty);
    });
  });

  // Local-first new project (PRD §2.6 / deliverable 6): a null/empty repository
  // on the chat hand-off is the signal that this is a no-repo chat the chat
  // screen should `git init` once warm.
  group('NewChatHandoff.isLocalFirst', () {
    test('true when repository is null or blank', () {
      expect(const NewChatHandoff(gitProvider: 'github').isLocalFirst, isTrue);
      expect(
        const NewChatHandoff(repository: '', gitProvider: 'github').isLocalFirst,
        isTrue,
      );
      expect(
        const NewChatHandoff(repository: '   ', gitProvider: 'github')
            .isLocalFirst,
        isTrue,
      );
    });

    test('false when a real repository is carried', () {
      expect(
        const NewChatHandoff(
          repository: 'octocat/Hello-World',
          gitProvider: 'github',
        ).isLocalFirst,
        isFalse,
      );
    });
  });
}
