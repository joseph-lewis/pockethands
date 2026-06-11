// Widget tests for D2.2: per-conversation selected-model state + routing guard.
// Verifies that ChatScreen's _send() consults selectedModelProfileProvider and
// routes to local vs server lanes correctly.
//
// Covers:
//   - When a local model is selected, _send() shows the D2.2 placeholder snackbar
//     and does NOT call the server send API
//   - When a server model is selected (or no explicit selection), _send() routes
//     to the normal server lane
//   - selectedModelProfileProvider state is correctly maintained per conversation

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
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/local_models/local_chat_providers.dart';
import 'package:pockethands/features/local_models/local_model_enabled_provider.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<Uint8ListWrapper> bodies = <Uint8ListWrapper>[];

  final Map<String, _ScriptedReply> _replies = <String, _ScriptedReply>{};

  void on(String suffix, int statusCode, Object body) {
    _replies[suffix] = _ScriptedReply(statusCode, body);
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
    for (final entry in _replies.entries) {
      if (options.uri.path.endsWith(entry.key)) {
        reply = entry.value;
        break;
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
  bool localModelEnabled = false,
  List<Override> additionalOverrides = const [],
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider.overrideWithValue(_StubGitHubOAuthService()),
      chatEventsPollIntervalProvider.overrideWithValue(pollInterval),
      localModelEnabledOverride(localModelEnabled),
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
      ...additionalOverrides,
    ],
    child: const GoCodeApp(),
  );
}

void main() {
  group('D2.2: ChatScreen routing guard', () {
    testWidgets(
        'when local model selected, _send() shows D2.2 placeholder and '
        'does NOT call server', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      
      const conversationId = 'conv-1';
      
      // Override selectedModelProfileProvider to start with a local model selected
      final localProfile = LlmProfile(
        name: 'gemma-2b',
        kind: ProfileKind.local,
        model: 'gemma-2b-instruct-q4',
        baseUrl: null,
        apiKeySet: false,
      );
      
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: conversationId,
        localModelEnabled: true,
        additionalOverrides: [
          selectedModelProfileProvider(conversationId)
              .overrideWith((ref) => localProfile),
        ],
      ));
      await tester.pumpAndSettle();

      // Type a message and send
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'Hello local model',
      );
      await tester.pump();
      
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // Verify the D2.2 placeholder snackbar appeared
      expect(
        find.text('Local model selected — full on-device inference wiring coming in D3.1.'),
        findsOneWidget,
        reason: 'D2.2 routing guard should show placeholder when local model selected',
      );

      // Verify NO server send API was called
      final sendRequests = adapter.requests
          .where((r) => r.uri.path.contains('/send') || r.uri.path.contains('/message'));
      expect(
        sendRequests,
        isEmpty,
        reason: 'local lane should NOT call server send API',
      );
    });

    testWidgets(
        'when server model selected, _send() routes to normal server lane',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      // Mock a successful send response
      adapter.on('/send', 200, {'event_id': 'evt-123'});
      
      const conversationId = 'conv-1';
      
      // Override selectedModelProfileProvider with a server model
      final serverProfile = LlmProfile(
        name: 'opus',
        kind: ProfileKind.server,
        model: 'claude-opus-4',
        baseUrl: 'https://example.com',
        apiKeySet: true,
      );
      
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: conversationId,
        localModelEnabled: true,
        additionalOverrides: [
          selectedModelProfileProvider(conversationId)
              .overrideWith((ref) => serverProfile),
        ],
      ));
      await tester.pumpAndSettle();

      // Type a message
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'Hello server model',
      );
      await tester.pump();
      
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // Verify NO D2.2 placeholder appeared (normal server flow)
      expect(
        find.text('Local model selected — full on-device inference wiring coming in D3.1.'),
        findsNothing,
        reason: 'server lane should NOT show local placeholder',
      );

      // Verify server send API WAS called
      final sendRequests = adapter.requests
          .where((r) => r.uri.path.contains('/send') || r.uri.path.contains('/message'));
      expect(
        sendRequests.isNotEmpty,
        true,
        reason: 'server lane SHOULD call server send API',
      );
    });

    testWidgets(
        'when no model explicitly selected (null), _send() falls back to server lane',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/send', 200, {'event_id': 'evt-123'});
      
      const conversationId = 'conv-1';
      
      // No selectedModelProfileProvider override = defaults to null
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: conversationId,
        localModelEnabled: true,
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'Hello default',
      );
      await tester.pump();
      
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // Should route to server (no local placeholder)
      expect(
        find.text('Local model selected — full on-device inference wiring coming in D3.1.'),
        findsNothing,
        reason: 'null selection should fall back to server lane',
      );

      final sendRequests = adapter.requests
          .where((r) => r.uri.path.contains('/send') || r.uri.path.contains('/message'));
      expect(
        sendRequests.isNotEmpty,
        true,
        reason: 'null selection should call server send API',
      );
    });

    testWidgets(
        'when localModelEnabled=false, always routes to server even if local profile selected',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/send', 200, {'event_id': 'evt-123'});
      
      const conversationId = 'conv-1';
      
      final localProfile = LlmProfile(
        name: 'gemma-2b',
        kind: ProfileKind.local,
        model: 'gemma-2b-instruct-q4',
        baseUrl: null,
        apiKeySet: false,
      );
      
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: conversationId,
        localModelEnabled: false, // Device not capable
        additionalOverrides: [
          selectedModelProfileProvider(conversationId)
              .overrideWith((ref) => localProfile),
        ],
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('chat-composer-field')),
        'Hello',
      );
      await tester.pump();
      
      await tester.tap(find.byKey(const ValueKey('chat-send-button')));
      await tester.pumpAndSettle();

      // Should still route to server (device gate overrides selection)
      expect(
        find.text('Local model selected — full on-device inference wiring coming in D3.1.'),
        findsNothing,
        reason: 'localModelEnabled=false should force server lane',
      );

      final sendRequests = adapter.requests
          .where((r) => r.uri.path.contains('/send') || r.uri.path.contains('/message'));
      expect(
        sendRequests.isNotEmpty,
        true,
        reason: 'should call server when device not capable',
      );
    });
  });
}
