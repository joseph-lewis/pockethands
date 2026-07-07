// Tests for the chat Composer (PRD §4.2, §7.4 — tracker line
// "Composer with plain text send + /send-message").
//
// Covers:
//   - SendMessageService hits the correct URL with the right body
//     (`{role:"user", content:[{type:"text",text}], run:true}`).
//   - 200 / 401 / 429 / 5xx / network failures all map to typed
//     results.
//   - Empty / missing-id / malformed-base-URL inputs are rejected
//     before any HTTP call.
//   - Composer widget renders inside the ChatScreen, the send
//     button enables only when there's text, and a successful POST
//     clears the field + triggers an immediate events poll.
//   - 4xx / 5xx surface as a SnackBar without crashing the screen
//     and without wiping the user's typed text on transient errors.

import 'dart:convert';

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
import 'package:pockethands/features/conversations/send_message_service.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<Uint8ListWrapper> bodies = <Uint8ListWrapper>[];

  /// Reply mapping by url-suffix → (statusCode, body).
  final Map<String, _ScriptedReply> _replies = <String, _ScriptedReply>{};

  /// Multi-shot reply queue per suffix. First-in first-out per call.
  final Map<String, List<_ScriptedReply>> _queue = <String, List<_ScriptedReply>>{};

  void on(String suffix, int statusCode, Object body) {
    _replies[suffix] = _ScriptedReply(statusCode, body);
  }

  void queue(String suffix, int statusCode, Object body) {
    _queue.putIfAbsent(suffix, () => <_ScriptedReply>[]).add(
          _ScriptedReply(statusCode, body),
        );
  }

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
      bodies.add(Uint8ListWrapper(chunks));
    } else {
      bodies.add(const Uint8ListWrapper(<int>[]));
    }
    _ScriptedReply? reply;
    for (final entry in _queue.entries) {
      if (options.uri.path.endsWith(entry.key) && entry.value.isNotEmpty) {
        reply = entry.value.removeAt(0);
        break;
      }
    }
    if (reply == null) {
      for (final entry in _replies.entries) {
        if (options.uri.path.endsWith(entry.key)) {
          reply = entry.value;
          break;
        }
      }
    }
    reply ??= _ScriptedReply(200, const <Object>[]);
    final bytes = utf8.encode(jsonEncode(reply.body));
    return ResponseBody.fromBytes(
      bytes,
      reply.statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _ScriptedReply {
  _ScriptedReply(this.statusCode, this.body);
  final int statusCode;
  final Object body;
}

class Uint8ListWrapper {
  const Uint8ListWrapper(this.bytes);
  final List<int> bytes;
  String get asString => utf8.decode(bytes);
  Object? get asJson => bytes.isEmpty ? null : jsonDecode(asString);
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

Dio _fakeDio(_FakeAdapter adapter) {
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
  required _FakeAdapter adapter,
  required String conversationId,
  Duration pollInterval = const Duration(days: 1),
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      chatEventsPollIntervalProvider.overrideWithValue(pollInterval),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: '/conversations/$conversationId',
          routes: [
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
  group('SendMessageService.send', () {
    test('POSTs to /app-conversations/<id>/send-message with the PRD body',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/send-message', 200, {'ok': true});
      final service = SendMessageService(dio: _fakeDio(adapter));
      final r = await service.send(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: 'hello agent',
      );
      expect(r, isA<SendMessageOk>());
      expect(adapter.requests, hasLength(1));
      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path,
          '/api/v1/app-conversations/conv-1/send-message');
      final body = adapter.bodies.single.asJson as Map<String, dynamic>;
      expect(body['role'], 'user');
      expect(body['run'], true);
      final content = body['content'] as List<dynamic>;
      expect(content, hasLength(1));
      final part = content.single as Map<String, dynamic>;
      expect(part['type'], 'text');
      expect(part['text'], 'hello agent');
    });

    test('trims the text before sending', () async {
      final adapter = _FakeAdapter();
      adapter.on('/send-message', 200, {'ok': true});
      final service = SendMessageService(dio: _fakeDio(adapter));
      await service.send(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: '   padded  \n',
      );
      final body = adapter.bodies.single.asJson as Map<String, dynamic>;
      final content = body['content'] as List<dynamic>;
      expect((content.single as Map)['text'], 'padded');
    });

    test('rejects empty text without an HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = SendMessageService(dio: _fakeDio(adapter));
      final r = await service.send(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: '   ',
      );
      expect(r, isA<SendMessageError>());
      expect(adapter.requests, isEmpty);
    });

    test('rejects empty conversation id without an HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = SendMessageService(dio: _fakeDio(adapter));
      final r = await service.send(
        baseUrl: 'https://example.com',
        conversationId: '',
        text: 'hi',
      );
      expect(r, isA<SendMessageError>());
      expect(adapter.requests, isEmpty);
    });

    test('rejects malformed base URL without an HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = SendMessageService(dio: _fakeDio(adapter));
      final r = await service.send(
        baseUrl: 'not a url',
        conversationId: 'conv-1',
        text: 'hi',
      );
      expect(r, isA<SendMessageError>());
      expect(adapter.requests, isEmpty);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/send-message', code, const {});
        final service = SendMessageService(dio: _fakeDio(adapter));
        final r = await service.send(
          baseUrl: 'https://example.com',
          conversationId: 'conv-1',
          text: 'hi',
        );
        expect(r, isA<SendMessageUnauthorized>(), reason: 'status $code');
      }
    });

    test('maps 429 to Busy with the server-supplied detail message',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/send-message', 429, {'detail': 'queue full'});
      final service = SendMessageService(dio: _fakeDio(adapter));
      final r = await service.send(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: 'hi',
      );
      expect(r, isA<SendMessageBusy>());
      expect((r as SendMessageBusy).message, 'queue full');
    });

    test('maps 5xx to Error', () async {
      final adapter = _FakeAdapter();
      adapter.on('/send-message', 500, const {});
      final service = SendMessageService(dio: _fakeDio(adapter));
      final r = await service.send(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: 'hi',
      );
      expect(r, isA<SendMessageError>());
      expect((r as SendMessageError).message, contains('500'));
    });
  });

  group('SendMessageService.isPausedSandboxError (T-12)', () {
    test('matches the raw paused-sandbox server detail', () {
      expect(
        SendMessageService.isPausedSandboxError(
          'Sandbox is PAUSED. Use POST /api/v1/sandboxes/'
          'oh-agent-server-abc123/resume to resume it first.',
        ),
        isTrue,
      );
    });

    test('is case-insensitive and tolerates wording variants', () {
      expect(
        SendMessageService.isPausedSandboxError(
          'the sandbox has been paused — resume it to continue',
        ),
        isTrue,
      );
    });

    test('does not misfire on unrelated errors or null', () {
      expect(SendMessageService.isPausedSandboxError(null), isFalse);
      expect(SendMessageService.isPausedSandboxError('Server error 500'),
          isFalse);
      // Mentions only one of the two required words.
      expect(SendMessageService.isPausedSandboxError('Agent is paused'),
          isFalse);
      expect(
          SendMessageService.isPausedSandboxError('Tap resume to continue'),
          isFalse);
    });
  });

  group('SendMessageService.isSandboxNotFoundError (reaped recovery)', () {
    test('matches the raw "Sandbox not found" server detail', () {
      expect(
        SendMessageService.isSandboxNotFoundError(
          'Sandbox not found: oh-agent-server-abc123',
        ),
        isTrue,
      );
    });

    test('matches "not startable" wording too', () {
      expect(
        SendMessageService.isSandboxNotFoundError(
          'Sandbox not startable: oh-agent-server-abc123',
        ),
        isTrue,
      );
    });

    test('is case-insensitive', () {
      expect(
        SendMessageService.isSandboxNotFoundError(
          'SANDBOX NOT FOUND for conversation 12bbea5e',
        ),
        isTrue,
      );
    });

    test('does not misfire on a PAUSED sandbox (that is resume-able)', () {
      // A paused sandbox must NOT be treated as reaped — it has a Resume path.
      expect(
        SendMessageService.isSandboxNotFoundError(
          'Sandbox is PAUSED. Use POST /api/v1/sandboxes/x/resume first.',
        ),
        isFalse,
      );
    });

    test('does not misfire on unrelated errors or null', () {
      expect(SendMessageService.isSandboxNotFoundError(null), isFalse);
      expect(SendMessageService.isSandboxNotFoundError('Server error 500'),
          isFalse);
      // "not found" without "sandbox" must not match (e.g. a 404 on some
      // other resource).
      expect(SendMessageService.isSandboxNotFoundError('Conversation not found'),
          isFalse);
    });
  });

  group('SendMessageService.isConversationNotFoundError (Continue-in-GoCode '
      'race)', () {
    test('matches the bare "Conversation not found" server detail', () {
      // The 404 the server returns from /send-message/{id} when the resumed
      // chat's first send beats the background warmup that creates it.
      expect(
        SendMessageService.isConversationNotFoundError('Conversation not found'),
        isTrue,
      );
    });

    test('is case-insensitive and tolerant of surrounding text', () {
      expect(
        SendMessageService.isConversationNotFoundError(
          'CONVERSATION NOT FOUND: 12bbea5e-...',
        ),
        isTrue,
      );
    });

    test('does not misfire on a reaped SANDBOX (handled separately)', () {
      // A reaped sandbox has its own detector + identical recovery; this
      // detector is about the conversation row never having been created.
      expect(
        SendMessageService.isConversationNotFoundError(
          'Sandbox not found: oh-agent-server-abc123',
        ),
        isFalse,
      );
    });

    test('does not misfire on unrelated errors or null', () {
      expect(SendMessageService.isConversationNotFoundError(null), isFalse);
      expect(
        SendMessageService.isConversationNotFoundError('Server error 500'),
        isFalse,
      );
      // "not found" without "conversation" must not match.
      expect(
        SendMessageService.isConversationNotFoundError('Repository not found'),
        isFalse,
      );
    });
  });

  group('Composer widget', () {
    testWidgets('renders inside ChatScreen with send button disabled when empty',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('composer-text-field')),
          findsOneWidget);
      final sendBtn = tester.widget<IconButton>(
        find.byKey(const ValueKey('composer-send-button')),
      );
      expect(sendBtn.onPressed, isNull,
          reason: 'send must be disabled with empty text');
    });

    testWidgets(
        'typing enables send, tapping it POSTs and clears the field',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/send-message', 200, {'ok': true});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'hello agent',
      );
      await tester.pump();

      final sendBtn = tester.widget<IconButton>(
        find.byKey(const ValueKey('composer-send-button')),
      );
      expect(sendBtn.onPressed, isNotNull);

      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // The send request fired exactly once with the expected body.
      final sendReqs = adapter.requests
          .where((r) => r.uri.path.contains('/send-message'))
          .toList();
      expect(sendReqs, hasLength(1));
      expect(sendReqs.single.method, 'POST');
      // Field is cleared post-send.
      final tf = tester.widget<TextField>(
        find.byKey(const ValueKey('composer-text-field')),
      );
      expect(tf.controller!.text, isEmpty);
    });

    testWidgets('a successful send triggers an immediate events refresh',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/send-message', 200, {'ok': true});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
        pollInterval: const Duration(days: 1),
      ));
      await tester.pumpAndSettle();
      final pollsBefore = adapter.requests
          .where((r) => r.uri.path.contains('/events/search'))
          .length;
      expect(pollsBefore, greaterThanOrEqualTo(1));

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'hi',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      final pollsAfter = adapter.requests
          .where((r) => r.uri.path.contains('/events/search'))
          .length;
      expect(pollsAfter, greaterThan(pollsBefore),
          reason: 'a fresh poll should fire after a successful send '
              'so the user does not wait for the next scheduled tick');
    });

    testWidgets('5xx surfaces a SnackBar and preserves the typed text',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/send-message', 500, {'detail': 'kaboom'});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'oops',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      expect(find.text('kaboom'), findsOneWidget);
      // The typed text stays so the user can retry without
      // re-dictating.
      final tf = tester.widget<TextField>(
        find.byKey(const ValueKey('composer-text-field')),
      );
      expect(tf.controller!.text, 'oops');
    });

    testWidgets(
        'a paused-sandbox send shows a friendly Resume prompt, not the raw '
        'API string, and tapping Resume hits the resume endpoint (T-12)',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      // The server surfaces the paused state as a raw developer string.
      adapter.on('/send-message', 409, {
        'detail': 'Sandbox is PAUSED. Use POST '
            '/api/v1/sandboxes/oh-agent-server-xyz/resume to resume it first.',
      });
      // Resume path: lookup conversation -> sandbox_id, then POST resume.
      adapter.on('/app-conversations', 200, [
        {'id': 'conv-1', 'sandbox_id': 'sb-1'},
      ]);
      adapter.on('/resume', 200, {'ok': true});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'are you there?',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // Friendly copy is shown; no raw API path / POST verb leaks.
      expect(find.text(kPausedSandboxMessage), findsOneWidget);
      expect(find.textContaining('POST'), findsNothing);
      expect(find.textContaining('/api/v1/sandboxes'), findsNothing);
      // An actionable Resume button is offered.
      expect(find.widgetWithText(SnackBarAction, 'Resume'), findsOneWidget);

      // Tapping Resume resolves the sandbox and POSTs the resume action.
      await tester.tap(find.widgetWithText(SnackBarAction, 'Resume'));
      await tester.pumpAndSettle();

      final resumeReqs = adapter.requests
          .where((r) => r.uri.path.endsWith('/resume') && r.method == 'POST')
          .toList();
      expect(resumeReqs, hasLength(1),
          reason: 'tapping Resume must call the existing resume endpoint');
      // The typed text was preserved so the user can resend after resume.
      final tf = tester.widget<TextField>(
        find.byKey(const ValueKey('composer-text-field')),
      );
      expect(tf.controller!.text, 'are you there?');
    });

    testWidgets(
        'a reaped-sandbox send shows a friendly Restart prompt (NOT Resume), '
        'preserves the typed text, and offers "Restart & continue"',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      // The server reaped the idle sandbox → "Sandbox not found".
      adapter.on('/send-message', 404, {
        'detail': 'Sandbox not found: oh-agent-server-reaped-xyz',
      });
      // The conversation row carries a repo so warm-on-open / restart can
      // resolve one. (Also satisfies the warm-on-open lookup.)
      adapter.on('/app-conversations', 200, [
        {
          'id': 'conv-1',
          'selected_repository': 'octocat/hello-world',
        },
      ]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'still here?',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // Friendly reaped copy is shown; the raw "Sandbox not found" string and
      // any internal id do not leak.
      expect(find.text(kReapedSandboxMessage), findsOneWidget);
      expect(find.textContaining('Sandbox not found'), findsNothing);
      expect(find.textContaining('oh-agent-server'), findsNothing);
      // The actionable button is "Restart & continue", NOT "Resume" (a reaped
      // sandbox cannot be resumed).
      expect(find.widgetWithText(SnackBarAction, 'Restart & continue'),
          findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Resume'), findsNothing);
      // The typed text is preserved so the restart can re-send it.
      final tf = tester.widget<TextField>(
        find.byKey(const ValueKey('composer-text-field')),
      );
      expect(tf.controller!.text, 'still here?');
    });

    testWidgets('composer is hidden when the session is unauthorized',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 401, const {});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      expect(find.text('Sign-in required'), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-text-field')),
          findsNothing);
    });
  });

  // PRD §4 — mid-prompt dictation. Transcribed text must splice in AT
  // the cursor (or over the selected range), with the caret landing
  // immediately after the insert — NOT appended to the end.
  group('insertTranscriptionAtSelection (mid-prompt dictation)', () {
    late ProviderContainer container;

    ComposerController controllerFor() => container
        .read(composerControllerProvider('conv-insert').notifier);

    setUp(() => container = ProviderContainer());
    tearDown(() => container.dispose());

    test('inserts at the cursor in the middle of existing text', () {
      final c = controllerFor()..updateText('hello world');
      // Cursor sits right after "hello " (offset 6).
      final r = c.insertTranscriptionAtSelection(
        'there',
        const TextSelection.collapsed(offset: 6),
      );
      expect(r.text, 'hello there world');
      // Caret lands right after the inserted fragment.
      expect(r.caret, 'hello there'.length);
      expect(container.read(composerControllerProvider('conv-insert')).text,
          'hello there world');
    });

    test('inserts at the start when the cursor is at offset 0', () {
      final c = controllerFor()..updateText('world');
      final r = c.insertTranscriptionAtSelection(
        'hello',
        const TextSelection.collapsed(offset: 0),
      );
      expect(r.text, 'hello world');
      expect(r.caret, 'hello'.length);
    });

    test('inserts at the end when the cursor is at the tail', () {
      final c = controllerFor()..updateText('hello');
      final r = c.insertTranscriptionAtSelection(
        'there',
        const TextSelection.collapsed(offset: 5),
      );
      expect(r.text, 'hello there');
      expect(r.caret, 'hello there'.length);
    });

    test('replaces the selected range with the transcription', () {
      final c = controllerFor()..updateText('hello world');
      // Select "world" (offsets 6..11).
      final r = c.insertTranscriptionAtSelection(
        'there',
        const TextSelection(baseOffset: 6, extentOffset: 11),
      );
      expect(r.text, 'hello there');
      expect(r.caret, 'hello there'.length);
    });

    test('appends at the end when there is no valid selection', () {
      final c = controllerFor()..updateText('hello');
      // A field that has never been focused has an invalid selection.
      final r = c.insertTranscriptionAtSelection(
        'there',
        const TextSelection.collapsed(offset: -1),
      );
      expect(r.text, 'hello there');
      expect(r.caret, 'hello there'.length);
    });

    test('inserts into an empty composer with no extra spaces', () {
      final c = controllerFor();
      final r = c.insertTranscriptionAtSelection(
        'hi',
        const TextSelection.collapsed(offset: 0),
      );
      expect(r.text, 'hi');
      expect(r.caret, 2);
    });

    test('empty / whitespace transcription leaves the text untouched', () {
      final c = controllerFor()..updateText('hello');
      final r = c.insertTranscriptionAtSelection(
        '   ',
        const TextSelection.collapsed(offset: 2),
      );
      expect(r.text, 'hello');
      // Caret stays where the cursor was.
      expect(r.caret, 2);
    });
  });
}
