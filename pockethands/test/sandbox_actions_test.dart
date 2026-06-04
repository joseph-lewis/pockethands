// Tests for the chat-app-bar overflow menu + the SandboxActions service.
// PRD §4.5, §7.4. (UX fix batch 2026-06-04 #10: the manual Pause/Resume
// sandbox MENU ITEMS were removed — stopping is via the composer stop
// control, idle sandboxes are reaped server-side. The pause/resume verbs
// still live on ChatOverflowController for the inline "Resume" SnackBar that
// recovers from a server-paused-sandbox send error, so those are now tested
// at the controller level rather than via menu taps.)
//
// Covers:
//   - SandboxActionsService.lookupSandboxId hits
//     `GET /api/v1/app-conversations?ids=<id>` and resolves the
//     conversation's `sandbox_id`.
//   - 401/403/404/missing-sandbox-id/5xx paths all map to typed
//     results.
//   - SandboxActionsService.pause / resume POST to
//     `/api/v1/sandboxes/{id}/{pause|resume}` with no body.
//   - 401/403/404/409/5xx all map to the matching typed results.
//   - The ChatOverflowMenu renders in the chat app bar and now shows ONLY
//     "View rules" (no Pause/Resume rows).
//   - ChatOverflowController.pause()/resume() (the inline-recovery path)
//     still lookup + POST and return the right outcome/SnackBar text.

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
import 'package:pockethands/features/conversations/sandbox_actions_service.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<Uint8ListWrapper> bodies = <Uint8ListWrapper>[];

  final Map<String, _ScriptedReply> _replies = <String, _ScriptedReply>{};
  final Map<String, List<_ScriptedReply>> _queue =
      <String, List<_ScriptedReply>>{};

  void on(String suffix, int statusCode, Object body) {
    _replies[suffix] = _ScriptedReply(statusCode, body);
  }

  void queue(String suffix, int statusCode, Object body) {
    _queue
        .putIfAbsent(suffix, () => <_ScriptedReply>[])
        .add(_ScriptedReply(statusCode, body));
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
    // Match the most specific suffix first so `/sandboxes/<id>/pause`
    // doesn't accidentally match a hypothetical `/pause` rule on a
    // different path. We sort by descending length.
    final queuedKeys = _queue.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final key in queuedKeys) {
      if (options.uri.path.endsWith(key) && _queue[key]!.isNotEmpty) {
        reply = _queue[key]!.removeAt(0);
        break;
      }
    }
    if (reply == null) {
      final replyKeys = _replies.keys.toList()
        ..sort((a, b) => b.length.compareTo(a.length));
      for (final key in replyKeys) {
        if (options.uri.path.endsWith(key)) {
          reply = _replies[key]!;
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
  group('SandboxActionsService.lookupSandboxId', () {
    test('GETs /app-conversations?ids=<id> and returns sandbox_id',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations', 200, {
        'items': [
          {
            'id': 'conv-1',
            'title': 'Test chat',
            'sandbox_id': 'sb-abc',
          },
        ],
      });
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.lookupSandboxId(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
      );
      expect(r, isA<LookupSandboxIdOk>());
      expect((r as LookupSandboxIdOk).sandboxId, 'sb-abc');
      final req = adapter.requests.single;
      expect(req.method, 'GET');
      expect(req.uri.path, '/api/v1/app-conversations');
      expect(req.uri.queryParameters['ids'], 'conv-1');
    });

    test('tolerates a bare-list response without the items envelope',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations', 200, [
        {
          'id': 'conv-1',
          'title': 'Test chat',
          'sandbox_id': 'sb-bare',
        },
      ]);
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.lookupSandboxId(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
      );
      expect(r, isA<LookupSandboxIdOk>());
      expect((r as LookupSandboxIdOk).sandboxId, 'sb-bare');
    });

    test('Missing sandbox_id maps to LookupSandboxIdMissing', () async {
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations', 200, {
        'items': [
          {
            'id': 'conv-1',
            'title': 'Booting',
            // sandbox_id omitted — sandbox still booting
          },
        ],
      });
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.lookupSandboxId(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
      );
      expect(r, isA<LookupSandboxIdMissing>());
    });

    test('Empty items list maps to NotFound', () async {
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations', 200, {'items': const <Object>[]});
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.lookupSandboxId(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
      );
      expect(r, isA<LookupSandboxIdNotFound>());
    });

    test('404 maps to NotFound with server-supplied detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations', 404, {'detail': 'no such conv'});
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.lookupSandboxId(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
      );
      expect(r, isA<LookupSandboxIdNotFound>());
      expect((r as LookupSandboxIdNotFound).message, 'no such conv');
    });

    test('401/403 map to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/app-conversations', code, const {});
        final service = SandboxActionsService(dio: _fakeDio(adapter));
        final r = await service.lookupSandboxId(
          baseUrl: 'https://example.com',
          conversationId: 'conv-1',
        );
        expect(r, isA<LookupSandboxIdUnauthorized>(), reason: 'status $code');
      }
    });

    test('5xx maps to Error', () async {
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations', 500, {'detail': 'kaboom'});
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.lookupSandboxId(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
      );
      expect(r, isA<LookupSandboxIdError>());
      expect((r as LookupSandboxIdError).message, 'kaboom');
    });

    test('empty conversation id rejected without HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.lookupSandboxId(
        baseUrl: 'https://example.com',
        conversationId: '   ',
      );
      expect(r, isA<LookupSandboxIdError>());
      expect(adapter.requests, isEmpty);
    });

    test('malformed base URL rejected without HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.lookupSandboxId(
        baseUrl: 'not a url',
        conversationId: 'conv-1',
      );
      expect(r, isA<LookupSandboxIdError>());
      expect(adapter.requests, isEmpty);
    });
  });

  group('SandboxActionsService.pause / resume', () {
    test('pause POSTs to /sandboxes/<id>/pause', () async {
      final adapter = _FakeAdapter();
      adapter.on('/pause', 200, const {});
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.pause(
        baseUrl: 'https://example.com',
        sandboxId: 'sb-abc',
      );
      expect(r, isA<SandboxActionOk>());
      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path, '/api/v1/sandboxes/sb-abc/pause');
    });

    test('resume POSTs to /sandboxes/<id>/resume', () async {
      final adapter = _FakeAdapter();
      adapter.on('/resume', 200, const {});
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.resume(
        baseUrl: 'https://example.com',
        sandboxId: 'sb-abc',
      );
      expect(r, isA<SandboxActionOk>());
      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path, '/api/v1/sandboxes/sb-abc/resume');
    });

    test('401/403 map to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/pause', code, const {});
        final service = SandboxActionsService(dio: _fakeDio(adapter));
        final r = await service.pause(
          baseUrl: 'https://example.com',
          sandboxId: 'sb-abc',
        );
        expect(r, isA<SandboxActionUnauthorized>(), reason: 'status $code');
      }
    });

    test('404 maps to NotFound', () async {
      final adapter = _FakeAdapter();
      adapter.on('/pause', 404, {'detail': 'no such sandbox'});
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.pause(
        baseUrl: 'https://example.com',
        sandboxId: 'sb-abc',
      );
      expect(r, isA<SandboxActionNotFound>());
      expect((r as SandboxActionNotFound).message, 'no such sandbox');
    });

    test('409 maps to Conflict with server detail when present', () async {
      final adapter = _FakeAdapter();
      adapter.on('/pause', 409, {'detail': 'already paused'});
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.pause(
        baseUrl: 'https://example.com',
        sandboxId: 'sb-abc',
      );
      expect(r, isA<SandboxActionConflict>());
      expect((r as SandboxActionConflict).message, 'already paused');
    });

    test('409 falls back to a friendly default when detail missing',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/resume', 409, const <String, Object>{});
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.resume(
        baseUrl: 'https://example.com',
        sandboxId: 'sb-abc',
      );
      expect(r, isA<SandboxActionConflict>());
      expect((r as SandboxActionConflict).message,
          contains('already running'));
    });

    test('5xx maps to Error', () async {
      final adapter = _FakeAdapter();
      adapter.on('/pause', 500, {'detail': 'kaboom'});
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.pause(
        baseUrl: 'https://example.com',
        sandboxId: 'sb-abc',
      );
      expect(r, isA<SandboxActionError>());
      expect((r as SandboxActionError).message, 'kaboom');
    });

    test('empty sandbox id rejected without HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = SandboxActionsService(dio: _fakeDio(adapter));
      final r = await service.pause(
        baseUrl: 'https://example.com',
        sandboxId: '   ',
      );
      expect(r, isA<SandboxActionError>());
      expect(adapter.requests, isEmpty);
    });
  });

  group('ChatOverflowMenu widget', () {
    testWidgets('renders in the chat app bar', (tester) async {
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

      expect(find.byKey(const ValueKey('chat-overflow-menu')),
          findsOneWidget);
    });

    testWidgets('hidden when the session is unauthorized', (tester) async {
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

      expect(find.byKey(const ValueKey('chat-overflow-menu')),
          findsNothing);
    });

    testWidgets(
        'tap → menu shows "Project settings" + "View rules" but NOT '
        'Pause/Resume (UX fix #10/#11)', (tester) async {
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

      await tester.tap(find.byKey(const ValueKey('chat-overflow-menu')));
      await tester.pumpAndSettle();

      // UX fix #11: the project-settings entry is reachable from the chat.
      // This harness chat has no resolved repo identity, so the row reads
      // "Project defaults (global)" (it would read "Project settings" + the
      // repo name when the conversation's repo identity is known).
      expect(find.byKey(const ValueKey('chat-overflow-project-settings')),
          findsOneWidget);
      expect(find.text('Project defaults (global)'), findsOneWidget);
      // UX fix #10: the manual Pause/Resume sandbox menu rows were removed.
      // Stopping is via the composer stop control; idle sandboxes are reaped
      // server-side. "View rules" remains.
      expect(find.text('View rules'), findsOneWidget);
      expect(find.text('Pause sandbox'), findsNothing);
      expect(find.text('Resume sandbox'), findsNothing);
      expect(find.byKey(const ValueKey('chat-overflow-pause')), findsNothing);
      expect(
          find.byKey(const ValueKey('chat-overflow-resume')), findsNothing);
    });
  });

  // The pause/resume verbs are no longer offered as menu items (UX fix #10)
  // but ChatOverflowController.pause()/resume() are STILL used by the inline
  // "Resume" SnackBar that recovers from a server-paused-sandbox send error.
  // These tests exercise that controller behaviour directly.
  group('ChatOverflowController (inline resume recovery path)', () {
    ProviderContainer makeContainer(_FakeAdapter adapter) {
      return ProviderContainer(
        overrides: [
          authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        ],
      );
    }

    // The controller's provider is autoDispose; without a live listener it
    // can be torn down across the first `await` (setting `_disposed = true`
    // → `_run` returns null). Hold a subscription so it stays alive for the
    // duration of the action, mirroring the chat screen which always has a
    // listener (the AppBar overflow menu / inline SnackBar) mounted.
    ChatOverflowController liveController(ProviderContainer container) {
      final sub = container.listen<ChatOverflowState>(
        chatOverflowControllerProvider('conv-1'),
        (prev, next) {},
      );
      addTearDown(sub.close);
      return container.read(chatOverflowControllerProvider('conv-1').notifier);
    }

    test(
        'pause() looks up sandbox_id then POSTs /pause and returns success',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations', 200, {
        'items': [
          {'id': 'conv-1', 'title': 'Test', 'sandbox_id': 'sb-xyz'},
        ],
      });
      adapter.on('/pause', 200, const {});
      final container = makeContainer(adapter);
      addTearDown(container.dispose);

      final controller = liveController(container);
      final outcome = await controller.pause();

      expect(outcome?.success, isTrue);
      expect(outcome?.message, 'Sandbox paused.');

      final lookupReqs = adapter.requests
          .where((r) =>
              r.method == 'GET' &&
              r.uri.path.endsWith('/app-conversations'))
          .toList();
      expect(lookupReqs, isNotEmpty);
      expect(lookupReqs.last.uri.queryParameters['ids'], 'conv-1');

      final pauseReqs = adapter.requests
          .where((r) => r.method == 'POST' && r.uri.path.endsWith('/pause'))
          .toList();
      expect(pauseReqs, hasLength(1));
      expect(pauseReqs.single.uri.path, '/api/v1/sandboxes/sb-xyz/pause');
    });

    test('resume() POSTs /resume and returns success', () async {
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations', 200, {
        'items': [
          {'id': 'conv-1', 'title': 'Test', 'sandbox_id': 'sb-xyz'},
        ],
      });
      adapter.on('/resume', 200, const {});
      final container = makeContainer(adapter);
      addTearDown(container.dispose);

      final controller = liveController(container);
      final outcome = await controller.resume();

      expect(outcome?.success, isTrue);
      expect(outcome?.message, 'Sandbox resumed.');

      final resumeReqs = adapter.requests
          .where((r) => r.method == 'POST' && r.uri.path.endsWith('/resume'))
          .toList();
      expect(resumeReqs, hasLength(1));
      expect(resumeReqs.single.uri.path, '/api/v1/sandboxes/sb-xyz/resume');
    });

    test('409 conflict surfaces friendly server message', () async {
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations', 200, {
        'items': [
          {'id': 'conv-1', 'title': 'Test', 'sandbox_id': 'sb-xyz'},
        ],
      });
      adapter.on('/pause', 409, {'detail': 'already paused'});
      final container = makeContainer(adapter);
      addTearDown(container.dispose);

      final outcome = await liveController(container).pause();

      expect(outcome?.success, isFalse);
      expect(outcome?.message, 'already paused');
    });

    test('sandbox still booting → no /pause POST, booting message',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations', 200, {
        'items': [
          {'id': 'conv-1', 'title': 'Booting'}, // no sandbox_id yet
        ],
      });
      final container = makeContainer(adapter);
      addTearDown(container.dispose);

      final outcome = await liveController(container).pause();

      final pauseReqs = adapter.requests
          .where((r) => r.method == 'POST' && r.uri.path.endsWith('/pause'))
          .toList();
      expect(pauseReqs, isEmpty);
      expect(outcome?.success, isFalse);
      expect(outcome?.message.toLowerCase(), contains('booting'));
    });

    test('5xx on pause surfaces server-supplied error', () async {
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations', 200, {
        'items': [
          {'id': 'conv-1', 'title': 'Test', 'sandbox_id': 'sb-xyz'},
        ],
      });
      adapter.on('/pause', 500, {'detail': 'kaboom'});
      final container = makeContainer(adapter);
      addTearDown(container.dispose);

      final outcome = await liveController(container).pause();

      expect(outcome?.success, isFalse);
      expect(outcome?.message, 'kaboom');
    });
  });
}
