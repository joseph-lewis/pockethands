// Tests for ProjectDetailScreen (PRD §7.3, tracker M3).
//
// Covers:
//   - AppConversation.fromJson / listFromJson decode well-formed rows,
//     fall back to a default title, ignore malformed rows, and accept
//     both bare-array and `{items:[...]}` payloads.
//   - AppConversationsService hits the correct URL with
//     `selected_repository__eq=<full_name>` and maps 2xx / 401 / 5xx
//     to the right typed result.
//   - The screen renders the chats returned by the service, an empty
//     state, an unauthorized state, and an error state.
//   - Tapping a row surfaces the conversation id via a SnackBar (the
//     ChatScreen route is the next tracker item).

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
import 'package:pockethands/features/conversations/new_chat/new_chat_screen.dart';
import 'package:pockethands/features/conversations/repo_identity.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/projects/project_detail_screen.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter({
    this.statusCode = 200,
    this.body = const <Object>[],
  });

  int statusCode;
  Object body;
  final List<RequestOptions> requests = <RequestOptions>[];

  void reply({required int statusCode, Object body = const <Object>[]}) {
    this.statusCode = statusCode;
    this.body = body;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    // The screen also fires a background `GET /api/v1/ide-chats` request
    // (the "synced IDE chats" section, D2.3). This adapter's `body`/
    // `statusCode` configure the app-conversations response only — the
    // synced-IDE-chats fetch must fail safe to an empty list here so it
    // never echoes back the same conversation fixture (which previously
    // caused duplicate "Refactor login" widgets to render).
    if (options.path.contains('/api/v1/ide-chats')) {
      final bytes = utf8.encode(jsonEncode(const <Object>[]));
      return ResponseBody.fromBytes(
        bytes,
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    final bytes = utf8.encode(jsonEncode(body));
    return ResponseBody.fromBytes(
      bytes,
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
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
  required String fullName,
  DateTime? now,
}) {
  // Drop the user directly on the ProjectDetailScreen by overriding
  // the router's initial location. Keeps these tests focused on the
  // detail screen rather than re-asserting the full navigation chain.
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation:
              '/projects/repo?repo=${Uri.encodeQueryComponent(fullName)}',
          routes: [
            GoRoute(
              path: ProjectDetailScreen.routePath,
              name: ProjectDetailScreen.routeName,
              builder: (context, state) {
                final repo = state.uri.queryParameters['repo'] ?? '';
                return ProjectDetailScreen(fullName: repo);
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
            // Stub the new-chat destination so the FAB-path test can assert
            // the navigation + carried query params without spinning up
            // NewChatScreen's real branch-loading network work. The §2.7
            // home redesign removed the Projects *section* from the home
            // body but the old project→FAB→new-chat path must still work.
            GoRoute(
              path: NewChatScreen.routePath,
              name: NewChatScreen.routeName,
              builder: (context, state) {
                final repo = state.uri.queryParameters['repo'] ?? '';
                final provider =
                    state.uri.queryParameters['gitProvider'] ?? '';
                return Scaffold(
                  body: Center(child: Text('new-chat:$repo:$provider')),
                );
              },
            ),
          ],
        );
      }),
      // Tests don't want a 2s real-time poll cycle running. The
      // controller fires the first poll immediately regardless; this
      // just keeps subsequent polls from re-firing during the test.
      chatEventsPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      if (now != null) projectDetailNowProvider.overrideWithValue(() => now),
    ],
    child: const GoCodeApp(),
  );
}

void main() {
  group('AppConversation.fromJson / listFromJson', () {
    test('decodes a well-formed row', () {
      final c = AppConversation.fromJson({
        'id': 'abc-123',
        'title': 'Refactor login',
        'status': 'running',
        'model': 'opus',
        'selected_repository': 'octocat/Hello-World',
        'sandbox_id': 'sandbox-1',
        'updated_at': '2024-01-02T03:04:05Z',
        'pending_message_count': 2,
      });
      expect(c, isNotNull);
      expect(c!.id, 'abc-123');
      expect(c.title, 'Refactor login');
      expect(c.status, AppConversationStatus.running);
      expect(c.model, 'opus');
      expect(c.selectedRepository, 'octocat/Hello-World');
      expect(c.sandboxId, 'sandbox-1');
      expect(c.lastUpdatedAt, isNotNull);
      expect(c.pendingMessageCount, 2);
    });

    test('falls back to "Untitled chat" when title is missing/empty', () {
      final c = AppConversation.fromJson({'id': 'a', 'title': ''});
      expect(c, isNotNull);
      expect(c!.title, 'Untitled chat');
    });

    test('rejects rows missing the canonical id', () {
      expect(AppConversation.fromJson({'title': 'no id'}), isNull);
      expect(AppConversation.fromJson({'id': ''}), isNull);
      expect(AppConversation.fromJson('not-a-map'), isNull);
      expect(AppConversation.fromJson(null), isNull);
    });

    test('maps known status strings to the enum', () {
      AppConversationStatus statusOf(String s) =>
          AppConversation.fromJson({'id': 'x', 'status': s})!.status;
      expect(statusOf('idle'), AppConversationStatus.idle);
      expect(statusOf('running'), AppConversationStatus.running);
      expect(statusOf('awaiting_user_input'),
          AppConversationStatus.awaitingInput);
      expect(statusOf('paused'), AppConversationStatus.paused);
      expect(statusOf('error'), AppConversationStatus.error);
      expect(statusOf('finished'), AppConversationStatus.idle);
      // Unknown values land in `.unknown` rather than throwing.
      expect(statusOf('martian'), AppConversationStatus.unknown);
    });

    test('listFromJson accepts bare arrays and {items:[...]} envelopes', () {
      final fromArray = AppConversation.listFromJson([
        {'id': 'a'},
        {'id': 'b'},
      ]);
      expect(fromArray.map((c) => c.id), ['a', 'b']);

      final fromEnvelope = AppConversation.listFromJson({
        'items': [
          {'id': 'a'},
        ],
      });
      expect(fromEnvelope.single.id, 'a');

      // Malformed rows are dropped, not thrown.
      final mixed = AppConversation.listFromJson([
        {'id': 'a'},
        {'no_id': true},
        42,
      ]);
      expect(mixed.map((c) => c.id), ['a']);
    });
  });

  group('AppConversationsService.search', () {
    test(
        'hits /api/v1/app-conversations/search with selected_repository__eq',
        () async {
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {'id': 'abc', 'title': 'Refactor login', 'status': 'running'},
        ],
      );
      final service = AppConversationsService(dio: _fakeDio(adapter));
      final result = await service.search(
        baseUrl: 'https://example.com',
        selectedRepository: 'octocat/Hello-World',
      );
      expect(result, isA<AppConversationsOk>());
      expect((result as AppConversationsOk).items.single.id, 'abc');
      final req = adapter.requests.single;
      expect(req.uri.path, '/api/v1/app-conversations/search');
      expect(req.uri.queryParameters['selected_repository__eq'],
          'octocat/Hello-World');
    });

    test('also accepts a sandbox_id filter for ActiveRunsScreen parity',
        () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final service = AppConversationsService(dio: _fakeDio(adapter));
      await service.search(
        baseUrl: 'https://example.com',
        sandboxId: 'sandbox-1',
      );
      expect(adapter.requests.single.uri.queryParameters['sandbox_id__eq'],
          'sandbox-1');
    });

    test('omits empty filters', () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final service = AppConversationsService(dio: _fakeDio(adapter));
      await service.search(
        baseUrl: 'https://example.com',
        selectedRepository: '   ',
      );
      expect(
        adapter.requests.single.uri.queryParameters
            .containsKey('selected_repository__eq'),
        isFalse,
      );
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter(statusCode: code, body: const {});
        final service = AppConversationsService(dio: _fakeDio(adapter));
        final r = await service.search(
          baseUrl: 'https://example.com',
          selectedRepository: 'a/b',
        );
        expect(r, isA<AppConversationsUnauthorized>(),
            reason: 'status $code should be Unauthorized');
      }
    });

    test('maps non-2xx to an Error result', () async {
      final adapter = _FakeAdapter(statusCode: 500, body: const {});
      final service = AppConversationsService(dio: _fakeDio(adapter));
      final r = await service.search(
        baseUrl: 'https://example.com',
        selectedRepository: 'a/b',
      );
      expect(r, isA<AppConversationsError>());
      expect((r as AppConversationsError).message, contains('500'));
    });

    test('errors when the base URL is not a valid http(s) URL', () async {
      final adapter = _FakeAdapter();
      final service = AppConversationsService(dio: _fakeDio(adapter));
      final r = await service.search(
        baseUrl: 'not a url',
        selectedRepository: 'a/b',
      );
      expect(r, isA<AppConversationsError>());
      expect(adapter.requests, isEmpty);
    });
  });

  group('ProjectDetailScreen widget', () {
    testWidgets('renders the chats returned by the service', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final now = DateTime.utc(2024, 1, 2, 10, 0, 0);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'conv-1',
            'title': 'Refactor login',
            'status': 'running',
            'model': 'opus',
            'selected_repository': 'octocat/Hello-World',
            'updated_at': '2024-01-02T09:30:00Z',
          },
          {
            'id': 'conv-2',
            'title': 'Add password reset',
            'status': 'awaiting_user_input',
            'model': 'sonnet',
            'selected_repository': 'octocat/Hello-World',
            'updated_at': '2024-01-01T10:00:00Z',
          },
        ],
      );
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
        now: now,
      ));
      await tester.pumpAndSettle();

      // Title in app bar.
      expect(find.text('octocat/Hello-World'), findsOneWidget);
      // Both chats appear.
      expect(find.text('Refactor login'), findsOneWidget);
      expect(find.text('Add password reset'), findsOneWidget);
      // Status labels render. The subtitle is a single ellipsised Text
      // (status · model · time) after the overflow fix, so match on a
      // substring rather than an exact standalone label.
      expect(find.textContaining('Running'), findsOneWidget);
      expect(find.textContaining('Awaiting input'), findsOneWidget);

      // Verify the service was called with the right filter.
      final searchRequests = adapter.requests
          .where((r) => r.uri.path == '/api/v1/app-conversations/search')
          .toList();
      expect(searchRequests, isNotEmpty);
      expect(
        searchRequests.last.uri.queryParameters['selected_repository__eq'],
        'octocat/Hello-World',
      );
    });

    testWidgets('shows the empty state when the server returns no chats',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
      ));
      await tester.pumpAndSettle();

      expect(find.text('No chats yet'), findsOneWidget);
    });

    testWidgets('shows the unauthorized state on a 401', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 401, body: const {});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
      ));
      await tester.pumpAndSettle();

      expect(find.text('Sign-in required'), findsOneWidget);
    });

    testWidgets('shows the error state on a 500', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 500, body: const {});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
      ));
      await tester.pumpAndSettle();

      expect(find.text("Couldn't load chats"), findsOneWidget);
    });

    testWidgets('tapping a row navigates to the ChatScreen',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      // The adapter is reused for BOTH the conversations list and the
      // ChatScreen's events poll — the second screen issues
      // `/api/v1/conversation/<id>/events/search`, which the
      // _FakeAdapter happily answers with the same `body`. Returning
      // an empty events array means the ChatScreen lands on the
      // "No messages yet" placeholder, which is enough to assert the
      // navigation happened without depending on chat-rendering
      // internals here.
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'conv-1',
            'title': 'Refactor login',
            'status': 'running',
            'selected_repository': 'octocat/Hello-World',
          },
        ],
      );
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
      ));
      await tester.pumpAndSettle();

      // Make the events poll return an empty list so the ChatScreen
      // shows the empty-state placeholder rather than rendering the
      // conversation-list payload as bubbles.
      adapter.reply(statusCode: 200, body: const <Object>[]);
      await tester.tap(find.text('Refactor login'));
      await tester.pumpAndSettle();
      expect(find.text('No messages yet'), findsOneWidget);
      // The ChatScreen AppBar resolves its title from
      // /app-conversations/search; with the empty reply above it falls
      // back to `fallbackConversationLabel(id)` (e.g. "Conversation conv-")
      // rather than the old raw "Chat <id>" format. Assert on the current
      // fallback so the check tracks the production label, not a stale one.
      expect(
        find.text(fallbackConversationLabel('conv-1')),
        findsOneWidget,
      );
    });

    testWidgets(
        'project→FAB path: FAB opens ChatScreen directly (no middle-man)',
        (tester) async {
      // 2026-06-17 redesign (open_fresh_chat.dart): tapping the FAB no
      // longer routes through a "Start new chat" launcher — it mints a
      // fresh conversation id client-side and pushes STRAIGHT to the real
      // ChatScreen (openFreshChat). This asserts the FAB lands on
      // ChatScreen; the fake adapter answers the events poll with an
      // empty array, so the screen settles on its empty-state placeholder.
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
      ));
      await tester.pumpAndSettle();

      final fab = find.byKey(const ValueKey('project-detail-new-chat-fab'));
      expect(fab, findsOneWidget);
      await tester.tap(fab);
      await tester.pumpAndSettle();

      // Landed directly on ChatScreen (no intermediate NewChatScreen).
      expect(find.byType(ChatScreen), findsOneWidget);
      expect(find.byType(NewChatScreen), findsNothing);
    });

    testWidgets('overflow menu → Delete chat → confirm fires a DELETE',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'conv-1',
            'title': 'Refactor login',
            'status': 'running',
            'selected_repository': 'octocat/Hello-World',
          },
        ],
      );
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
      ));
      await tester.pumpAndSettle();

      // Open the per-row overflow menu (the FAB uses Icons.add, so
      // more_vert is unique to the chat row's menu button).
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      expect(find.text('Delete chat'), findsOneWidget);

      // Select "Delete chat" → the confirmation dialog appears.
      await tester.tap(find.text('Delete chat'));
      await tester.pumpAndSettle();
      expect(find.text('Delete chat?'), findsOneWidget);

      // Confirm.
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      final deletes = adapter.requests
          .where((r) =>
              r.method == 'DELETE' &&
              r.uri.path == '/api/v1/app-conversations/conv-1')
          .toList();
      expect(deletes, isNotEmpty);

      // A successful delete pops a confirmation SnackBar, which arms a ~4s
      // auto-dismiss Timer. Let it fire and animate out so it doesn't leak
      // past the end of the test ("A Timer is still pending..." failure).
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('Delete chat dialog Cancel fires no DELETE', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'conv-1',
            'title': 'Refactor login',
            'status': 'running',
            'selected_repository': 'octocat/Hello-World',
          },
        ],
      );
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        fullName: 'octocat/Hello-World',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete chat'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      final deletes =
          adapter.requests.where((r) => r.method == 'DELETE').toList();
      expect(deletes, isEmpty);
    });
  });
}
