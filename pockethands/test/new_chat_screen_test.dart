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
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/app.dart';
import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/github_oauth_service.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/features/conversations/new_chat/app_conversation_start_task.dart';
import 'package:pockethands/features/conversations/new_chat/new_app_conversation_service.dart';
import 'package:pockethands/features/conversations/new_chat/new_chat_screen.dart';

/// HTTP adapter that returns a streaming NDJSON body. Each entry in
/// [chunks] is written as a separate `\n`-terminated line so the
/// service's `LineSplitter` produces one update per chunk.
class _StreamingAdapter implements HttpClientAdapter {
  _StreamingAdapter({
    this.statusCode = 200,
    List<Object> chunks = const <Object>[],
    this.preEncodedLines,
    this.holdOpenAfterChunks = false,
  }) : _chunks = chunks;

  int statusCode;
  final List<Object> _chunks;

  /// When true, the streaming body stays open after all chunks are
  /// written so the screen sits in the `streaming` phase. Tests that
  /// want to observe the progress view (rather than the post-stream
  /// `ready` / `error` view) set this to `true` and let the adapter's
  /// `close()` hook tear down the stream at the end of the test.
  final bool holdOpenAfterChunks;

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
        if (!holdOpenAfterChunks) {
          await controller.close();
        }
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

/// An adapter that fails the first [failuresBeforeSuccess] stream-start
/// requests with [failureStatus], then serves a successful NDJSON stream
/// built from [successChunks]. Used to exercise the controller's
/// transparent retry path.
class _FlakyAdapter extends _StreamingAdapter {
  _FlakyAdapter({
    required this.failuresBeforeSuccess,
    required this.failureStatus,
    required List<Object> successChunks,
  })  : _successChunks = successChunks,
        super();

  final int failuresBeforeSuccess;
  final int failureStatus;
  final List<Object> _successChunks;
  int _streamStartCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final isStreamStart =
        options.path.endsWith('/api/v1/app-conversations/stream-start');
    if (!isStreamStart) {
      requests.add(options);
      final bytes = utf8.encode(jsonEncode(jsonFallback));
      return ResponseBody.fromBytes(bytes, 200, headers: {
        Headers.contentTypeHeader: ['application/json'],
      });
    }
    requests.add(options);
    _streamStartCount++;
    if (_streamStartCount <= failuresBeforeSuccess) {
      // Empty body + failure status — the service maps this to a
      // retryable StartConversationError.
      return ResponseBody.fromBytes(const <int>[], failureStatus, headers: {
        Headers.contentTypeHeader: ['application/json'],
      });
    }
    // Success: stream the chunks then close.
    final controller = StreamController<Uint8List>();
    Future<void> writeChunks() async {
      for (final c in _successChunks) {
        final line = c is String ? c : jsonEncode(c);
        controller.add(Uint8List.fromList(utf8.encode('$line\n')));
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await controller.close();
    }

    unawaited(writeChunks());
    return ResponseBody(controller.stream, 200, headers: {
      Headers.contentTypeHeader: ['application/x-ndjson'],
    });
  }
}

class _StubApiClient extends ApiClient {
  _StubApiClient();
  @override
  Future<PingResult> pingServer(String baseUrl) async =>
      const PingResult(ok: true, statusCode: 200);
}

class _StubGitHubOAuthService implements GitHubOAuthService {
  @override
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async {
    return const GitHubOAuthOutcome(kind: GitHubOAuthOutcomeKind.cancelled);
  }
}

Dio _fakeDio(HttpClientAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

Future<void> _seedActiveAccount(InMemoryAccountStore store) async {
  await store.upsert(
    const Account(
      userId: 'github:42',
      jwt: 'jwt.payload.sig',
      login: 'octocat',
    ),
  );
}

ProviderScope _harness({
  required AccountStore store,
  required _StreamingAdapter adapter,
  required String fullName,
  String gitProvider = 'github',
  int maxAttempts = 1,
  List<Duration> backoff = const <Duration>[],
}) {
  final initial = StringBuffer('/projects/repo/new-chat?repo=')
    ..write(Uri.encodeQueryComponent(fullName))
    ..write('&gitProvider=')
    ..write(Uri.encodeQueryComponent(gitProvider));
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      // Keep the ChatScreen's poll loop quiet after navigation — we
      // only care that the navigation happened, not about polling
      // cadence here.
      chatEventsPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      // Make the new-chat retry sequence deterministic + fast in tests:
      // by default a single attempt with no backoff, so a persistent
      // failure reaches the error view immediately. Tests exercising the
      // retry path raise maxAttempts.
      newChatMaxAttemptsProvider.overrideWithValue(maxAttempts),
      newChatBackoffProvider.overrideWithValue(backoff),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: initial.toString(),
          routes: [
            GoRoute(
              path: NewChatScreen.routePath,
              name: NewChatScreen.routeName,
              builder: (context, state) {
                final repo = state.uri.queryParameters['repo'] ?? '';
                final provider =
                    state.uri.queryParameters['gitProvider'] ?? 'github';
                return NewChatScreen(fullName: repo, gitProvider: provider);
              },
            ),
            GoRoute(
              path: ChatScreen.routePath,
              name: ChatScreen.routeName,
              builder: (context, state) {
                final id = state.pathParameters['id'] ?? '';
                return ChatScreen(conversationId: id);
              },
            ),
          ],
        );
      }),
    ],
    child: const GoCodeApp(),
  );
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

    test('errors when the repo is empty', () async {
      final adapter = _StreamingAdapter();
      final service = NewAppConversationService(dio: _fakeDio(adapter));
      final r = await service.start(
        baseUrl: 'https://example.com',
        request: const StartConversationRequest(selectedRepository: ''),
      );
      expect(r, isA<StartConversationError>());
      expect(adapter.requests, isEmpty);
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

  group('NewChatScreen widget', () {
    testWidgets('renders the form for the selected repo', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _StreamingAdapter();
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
      ));
      await tester.pumpAndSettle();
      expect(find.text('octocat/Hello-World'), findsWidgets);
      expect(find.text('Start chat'), findsOneWidget);
      expect(find.byKey(const ValueKey('new-chat-branch')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('new-chat-initial-message')),
        findsOneWidget,
      );
    });

    testWidgets(
        'tapping Start fires the stream-start request and shows progress',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _StreamingAdapter(
        chunks: [
          {'status': 'starting', 'message': 'Booting sandbox'},
        ],
        // Hold the stream open so the screen stays in the `streaming`
        // phase long enough for the test to observe the progress view.
        // The adapter's `close()` hook will tear it down at end of
        // test.
        holdOpenAfterChunks: true,
      );
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('new-chat-initial-message')),
        'Refactor auth',
      );
      await tester.tap(find.byKey(const ValueKey('new-chat-start')));
      // Allow the streamed chunks to flush. We deliberately avoid
      // `pumpAndSettle` here — the adapter holds the stream open so
      // the screen sits in the `streaming` phase indefinitely, and
      // settle would time out.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }

      // We should have transitioned to the progress view.
      expect(find.text('Starting your chat'), findsOneWidget);
      // The streamed `starting` update should have rendered a row.
      expect(find.text('Booting sandbox'), findsWidgets);

      // Verify the request body.
      final postReqs = adapter.requests
          .where((r) => r.uri.path.endsWith('/stream-start'))
          .toList();
      expect(postReqs.length, 1);
      final body = postReqs.single.data as Map<String, Object?>;
      expect(body['selected_repository'], 'octocat/Hello-World');
      final im = body['initial_message'] as Map<String, Object?>;
      expect(
        (im['content'] as List<Object?>).single,
        {'type': 'text', 'text': 'Refactor auth'},
      );

      // Tear down the still-open stream so the test framework can
      // settle cleanly.
      adapter.close();
    });

    testWidgets(
        'navigates to ChatScreen once a ready update arrives with an id',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _StreamingAdapter(chunks: [
        {'status': 'starting'},
        {'status': 'cloning', 'message': 'Cloning repo'},
        {'status': 'ready', 'conversation_id': 'conv-ready-1'},
      ]);
      // After navigation, the ChatScreen will fire an events poll.
      // We want it to return an empty body so the screen lands on the
      // "No messages yet" placeholder.
      adapter.jsonFallback = const <Object>[];
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('new-chat-start')));
      // Drain the streaming chunks.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();

      // Should now be on the chat screen.
      expect(find.text('Chat conv-ready-1'), findsOneWidget);
    });

    testWidgets(
        '5xx response, after retries exhausted, surfaces the error view '
        'with a retry button', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _StreamingAdapter(statusCode: 500);
      // maxAttempts:1 (the harness default) → fail-fast: the single
      // attempt's transient 5xx exhausts the budget and we land on the
      // error view.
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('new-chat-start')));
      await tester.pumpAndSettle();

      expect(find.text("Couldn't start the chat"), findsOneWidget);
      expect(find.byKey(const ValueKey('new-chat-retry')), findsOneWidget);
    });

    testWidgets(
        'a 422 validation error is NOT retried — it surfaces immediately '
        'even with retries enabled', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _StreamingAdapter(statusCode: 422);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
        // Generous retry budget — but a 422 must not consume it.
        maxAttempts: 4,
        backoff: const <Duration>[Duration.zero, Duration.zero, Duration.zero],
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('new-chat-start')));
      await tester.pumpAndSettle();

      // Straight to the error view — only ONE request was made.
      expect(find.text("Couldn't start the chat"), findsOneWidget);
      final postReqs = adapter.requests
          .where((r) => r.uri.path.endsWith('/stream-start'))
          .toList();
      expect(postReqs.length, 1,
          reason: 'a deterministic 422 must not be retried');
    });

    testWidgets(
        'a transient 5xx is retried transparently and then succeeds — '
        'no error view, lands in chat', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      // First attempt 503, subsequent attempts 200 with a ready update.
      final adapter = _FlakyAdapter(
        failuresBeforeSuccess: 1,
        failureStatus: 503,
        successChunks: [
          {'status': 'ready', 'conversation_id': 'conv-after-retry'},
        ],
      );
      adapter.jsonFallback = const <Object>[];
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
        maxAttempts: 4,
        backoff: const <Duration>[Duration.zero, Duration.zero, Duration.zero],
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('new-chat-start')));
      // Pump through the (zero-delay) retry + the success stream.
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();

      // Never showed the hard error; landed in the chat after a retry.
      expect(find.text("Couldn't start the chat"), findsNothing);
      expect(find.text('Chat conv-after-retry'), findsOneWidget);
      // Two stream-start POSTs: the 503 then the 200.
      final postReqs = adapter.requests
          .where((r) => r.uri.path.endsWith('/stream-start'))
          .toList();
      expect(postReqs.length, 2);
    });

    testWidgets(
        'gitlab repo: tapping Start posts git_provider=gitlab (T-GL-F9)',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _StreamingAdapter(
        chunks: [
          {'status': 'starting', 'message': 'Booting sandbox'},
        ],
        holdOpenAfterChunks: true,
      );
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
        gitProvider: 'gitlab',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('new-chat-start')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }

      final postReqs = adapter.requests
          .where((r) => r.uri.path.endsWith('/stream-start'))
          .toList();
      expect(postReqs.length, 1);
      final body = postReqs.single.data as Map<String, Object?>;
      expect(body['selected_repository'], 'octocat/Hello-World');
      expect(body['git_provider'], 'gitlab');

      adapter.close();
    });

    testWidgets('an error update from the stream surfaces inline',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _StreamingAdapter(chunks: [
        {'status': 'starting'},
        {'status': 'error', 'error': 'image pull failed'},
      ]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('new-chat-start')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();

      expect(find.text("Couldn't start the chat"), findsOneWidget);
      expect(find.textContaining('image pull failed'), findsWidgets);
    });
  });
}
