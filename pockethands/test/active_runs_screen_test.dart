// Tests for ActiveRunsScreen (PRD §7.5, tracker M5).
//
// Covers:
//   - AppConversationsService.search forwards a `status__in=...` query
//     param (comma-joined) and drops the filter entirely when the list
//     is empty / whitespace-only.
//   - AppConversationsQuery is value-equal across identical statusIn
//     lists (so FutureProvider.family doesn't refetch on every build).
//   - The screen renders the running/awaiting-input chats returned by
//     the service, an empty state, an unauthorized state, and an
//     error state.
//   - The first poll fires `status__in=running,awaiting_user_input`.
//   - Pull-to-refresh hits the service again.
//   - Tapping a row navigates to the ChatScreen.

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
import 'package:pockethands/features/active_runs/active_runs_screen.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/screens/ralph_dashboard_screen.dart';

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

/// Path-aware fake adapter — replies a different JSON body per request
/// path. The Active Runs screen now fires TWO polls (the conversation
/// search AND `GET /ralph/active` discovery), so its tests need to drive
/// each endpoint independently. Any path with no registered reply gets an
/// empty 200 array (so a stray `/ralph/status` poll from a pushed
/// dashboard never crashes the test).
class _RoutingAdapter implements HttpClientAdapter {
  _RoutingAdapter(this.replies);

  /// Maps a substring of the request path → the JSON body to return.
  final Map<String, Object> replies;
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    Object body = const <Object>[];
    for (final entry in replies.entries) {
      if (options.uri.path.contains(entry.key)) {
        body = entry.value;
        break;
      }
    }
    final bytes = utf8.encode(jsonEncode(body));
    return ResponseBody.fromBytes(
      bytes,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Harness variant that also registers the Autopilot dashboard route (so
/// an IDE-launched row can tap through into it) and pins both poll
/// intervals to "effectively never".
ProviderScope _ideHarness({
  required AccountStore store,
  required _RoutingAdapter adapter,
}) {
  final dio = Dio()..httpClientAdapter = adapter;
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(dio),
      githubOAuthServiceProvider.overrideWithValue(_StubGitHubOAuthService()),
      activeRunsPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      ralphDashboardPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      chatEventsPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: ActiveRunsScreen.routePath,
          routes: [
            GoRoute(
              path: ActiveRunsScreen.routePath,
              name: ActiveRunsScreen.routeName,
              builder: (context, state) => const ActiveRunsScreen(),
            ),
            GoRoute(
              path: ChatScreen.routePath,
              name: ChatScreen.routeName,
              builder: (context, state) {
                final id = state.pathParameters['id'] ?? '';
                return ChatScreen(conversationId: id);
              },
            ),
            GoRoute(
              path: RalphDashboardScreen.routePath,
              name: RalphDashboardScreen.routeName,
              builder: (context, state) => RalphDashboardScreen(
                projectId: state.pathParameters['projectId'] ?? '',
                ideLabel: state.uri.queryParameters['ide'],
              ),
            ),
          ],
        );
      }),
    ],
    child: const GoCodeApp(),
  );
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
  DateTime? now,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      // Pin the poll interval to "effectively never" so the test only
      // observes the initial poll. We trigger subsequent fetches
      // explicitly via the controller's `refresh()` (i.e. the pull-
      // to-refresh handler).
      activeRunsPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      // Keep ChatScreen's poll loop dormant too — some tests navigate
      // to it after tapping a row.
      chatEventsPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      if (now != null) activeRunsNowProvider.overrideWithValue(() => now),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: ActiveRunsScreen.routePath,
          routes: [
            GoRoute(
              path: ActiveRunsScreen.routePath,
              name: ActiveRunsScreen.routeName,
              builder: (context, state) => const ActiveRunsScreen(),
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
  group('AppConversationsService.search statusIn filter', () {
    test(
        'forwards status__in as a comma-joined query param',
        () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final service = AppConversationsService(dio: _fakeDio(adapter));
      await service.search(
        baseUrl: 'https://example.com',
        statusIn: const ['running', 'awaiting_user_input'],
      );
      expect(
        adapter.requests.single.uri.queryParameters['status__in'],
        'running,awaiting_user_input',
      );
    });

    test('delete fires a DELETE to /app-conversations/{id}', () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final service = AppConversationsService(dio: _fakeDio(adapter));
      final result = await service.delete(
        baseUrl: 'https://example.com',
        id: 'conv-1',
      );
      expect(result, isA<AppConversationDeleteOk>());
      expect(adapter.requests.single.method, 'DELETE');
      expect(
        adapter.requests.single.uri.path,
        '/api/v1/app-conversations/conv-1',
      );
    });

    test('delete maps a 403 to Unauthorized', () async {
      final adapter = _FakeAdapter(statusCode: 403, body: const {});
      final service = AppConversationsService(dio: _fakeDio(adapter));
      final result = await service.delete(
        baseUrl: 'https://example.com',
        id: 'conv-1',
      );
      expect(result, isA<AppConversationDeleteUnauthorized>());
    });

    test('omits status__in when the list is empty', () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final service = AppConversationsService(dio: _fakeDio(adapter));
      await service.search(
        baseUrl: 'https://example.com',
        statusIn: const <String>[],
      );
      expect(
        adapter.requests.single.uri.queryParameters
            .containsKey('status__in'),
        isFalse,
      );
    });

    test(
        'drops empty/whitespace entries and omits the filter if all are blank',
        () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final service = AppConversationsService(dio: _fakeDio(adapter));
      await service.search(
        baseUrl: 'https://example.com',
        statusIn: const ['', '   '],
      );
      expect(
        adapter.requests.single.uri.queryParameters
            .containsKey('status__in'),
        isFalse,
      );
    });
  });

  group('AppConversationsQuery value equality', () {
    test('two queries with identical statusIn lists are equal', () {
      final a = AppConversationsQuery(
        baseUrl: 'https://example.com',
        statusIn: const ['running', 'awaiting_user_input'],
      );
      final b = AppConversationsQuery(
        baseUrl: 'https://example.com',
        statusIn: const ['running', 'awaiting_user_input'],
      );
      expect(a, equals(b));
      expect(a.hashCode, b.hashCode);
    });

    test('differing statusIn lists are unequal', () {
      final a = AppConversationsQuery(
        baseUrl: 'https://example.com',
        statusIn: const ['running'],
      );
      final b = AppConversationsQuery(
        baseUrl: 'https://example.com',
        statusIn: const ['running', 'awaiting_user_input'],
      );
      expect(a == b, isFalse);
    });
  });

  group('ActiveRunsScreen widget', () {
    testWidgets('renders the running chats returned by the service',
        (tester) async {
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
            'updated_at': '2024-01-02T09:55:00Z',
          },
          {
            'id': 'conv-2',
            'title': 'Add password reset',
            'status': 'awaiting_user_input',
            'model': 'sonnet',
            'selected_repository': 'octocat/Other',
            'updated_at': '2024-01-02T09:30:00Z',
          },
        ],
      );
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        now: now,
      ));
      await tester.pumpAndSettle();

      expect(find.text('Active runs'), findsOneWidget);
      expect(find.text('Refactor login'), findsOneWidget);
      expect(find.text('Add password reset'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);
      expect(find.text('Awaiting input'), findsOneWidget);

      // The poll fired with the active-runs status filter.
      final searchRequests = adapter.requests
          .where((r) => r.uri.path == '/api/v1/app-conversations/search')
          .toList();
      expect(searchRequests, isNotEmpty);
      expect(
        searchRequests.first.uri.queryParameters['status__in'],
        'running,awaiting_user_input',
      );
    });

    testWidgets('shows the empty state when no chats are running',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();
      expect(find.text('No active runs'), findsOneWidget);
      expect(
        find.textContaining('Start a chat or an Autopilot loop'),
        findsOneWidget,
      );
    });

    testWidgets(
        'row renders title, repo, model and relative time without overflow',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final now = DateTime.utc(2024, 1, 2, 10, 0, 0);
      // Deliberately long repo + model + title so the old Row-of-Texts
      // subtitle would overflow horizontally. The restyled single
      // ellipsised line must not throw a RenderFlex overflow.
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'conv-1',
            'title': 'A very long conversation title that would not fit '
                'on a single narrow row without ellipsizing nicely',
            'status': 'running',
            'model': 'claude-opus-4-7-extended-context-preview',
            'selected_repository':
                'some-very-long-org-name/an-even-longer-repository-name-here',
            'updated_at': '2024-01-02T09:55:00Z',
          },
        ],
      );
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        now: now,
      ));
      await tester.pumpAndSettle();

      // Title + status + repo + relative time are all present.
      expect(
        find.textContaining('A very long conversation title'),
        findsOneWidget,
      );
      expect(find.text('Running'), findsOneWidget);
      expect(
        find.textContaining('some-very-long-org-name'),
        findsOneWidget,
      );
      // Relative time (rendered via the meta line) shows up.
      expect(find.textContaining('5m ago'), findsOneWidget);
      // No RenderFlex overflow (or any other) was thrown while laying out
      // the row — the whole point of the restyle.
      expect(tester.takeException(), isNull);
    });

    testWidgets('app bar clarifies this surface is "running now"',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'Active runs'), findsOneWidget);
      expect(
        find.widgetWithText(AppBar, 'Running now · auto-refreshing'),
        findsOneWidget,
      );
    });

    testWidgets('shows the unauthorized state on a 401', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 401, body: const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();
      expect(find.text('Sign-in required'), findsOneWidget);
    });

    testWidgets('shows the error state on a 500', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 500, body: const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't load active runs"), findsOneWidget);
    });

    testWidgets('pull-to-refresh re-queries the service', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'conv-1',
            'title': 'Refactor login',
            'status': 'running',
          },
        ],
      );
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      final initialCount = adapter.requests
          .where((r) => r.uri.path == '/api/v1/app-conversations/search')
          .length;
      expect(initialCount, greaterThanOrEqualTo(1));

      // Drag the list down to trigger pull-to-refresh.
      await tester.fling(
        find.text('Refactor login'),
        const Offset(0, 400),
        1000,
      );
      await tester.pumpAndSettle();

      final afterCount = adapter.requests
          .where((r) => r.uri.path == '/api/v1/app-conversations/search')
          .length;
      expect(afterCount, greaterThan(initialCount));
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
          },
        ],
      );
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      // Open the per-row overflow menu.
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
    });

    testWidgets('Delete chat dialog Cancel fires no DELETE', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {'id': 'conv-1', 'title': 'Refactor login', 'status': 'running'},
        ],
      );
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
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

    testWidgets('tapping a row navigates to the ChatScreen',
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
          },
        ],
      );
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      // The ChatScreen will issue a follow-up
      // `/api/v1/conversation/<id>/events/search` request; reply with
      // an empty array so it lands on the "No messages yet"
      // placeholder.
      adapter.reply(statusCode: 200, body: const <Object>[]);
      await tester.tap(find.text('Refactor login'));
      await tester.pumpAndSettle();

      expect(find.text('No messages yet'), findsOneWidget);
      // We're on the ChatScreen for conv-1. The AppBar title resolves via
      // conversationTitleProvider (search-match by id → the row's real
      // server `title`), so it reads "Refactor login" — the seeded title —
      // NOT the old "Chat <id>" clip that this assertion used before the
      // 2-line-title AppBar refactor (commit 3240e218). Assert on the
      // ChatScreen widget itself to prove navigation, independent of the
      // async title resolution.
      expect(find.byType(ChatScreen), findsOneWidget);
    });
  });

  group('ActiveRunsScreen IDE-launch discovery (T11)', () {
    testWidgets(
        'an IDE-launched loop is discovered and appears with its badge',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      // The conversation search returns nothing — the loop is known ONLY
      // via the /ralph/active discovery projection (its conversation id
      // was generated server-side, so the app never knew it).
      final adapter = _RoutingAdapter({
        '/api/v1/app-conversations/search': const <Object>[],
        '/api/v1/ralph/active': const {
          'loops': [
            {
              'project_id': 'loop-1',
              'loop_id': 'lp1',
              'origin': 'ide-launch',
              'ide': 'cursor',
              'prd_title': 'Refactor the auth module',
              'status': 'running',
              'started_at': '2024-01-02T09:00:00Z',
            },
          ],
        },
      });
      await tester.pumpWidget(_ideHarness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      // The synthesized row (title from the PRD) shows up...
      expect(find.text('Refactor the auth module'), findsOneWidget);
      // ...badged "Launched from Cursor" from the origin metadata.
      expect(find.text('Launched from Cursor'), findsOneWidget);
      // It is NOT the empty state.
      expect(find.text('No active runs'), findsNothing);
      // Discovery actually hit the endpoint.
      expect(
        adapter.requests.any((r) => r.uri.path == '/api/v1/ralph/active'),
        isTrue,
      );
    });

    testWidgets(
        'badge is merged onto an existing conversation row (no duplicate)',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      // The SAME id is returned by BOTH the conversation search and the
      // discovery projection — the row must appear exactly once, badged.
      final adapter = _RoutingAdapter({
        '/api/v1/app-conversations/search': const <Object>[
          {
            'id': 'loop-1',
            'title': 'Refactor login',
            'status': 'running',
          },
        ],
        '/api/v1/ralph/active': const {
          'loops': [
            {
              'project_id': 'loop-1',
              'loop_id': 'lp1',
              'origin': 'ide-launch',
              'ide': 'claude_code',
              'prd_title': 'ignored — conversation title wins',
              'status': 'running',
            },
          ],
        },
      });
      await tester.pumpWidget(_ideHarness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      // Exactly one row, using the conversation's own title.
      expect(find.text('Refactor login'), findsOneWidget);
      expect(find.text('ignored — conversation title wins'), findsNothing);
      // Badged with the humanised IDE label.
      expect(find.text('Launched from Claude Code'), findsOneWidget);
    });

    testWidgets(
        'a non-IDE (app-launched) active loop does NOT get a badge',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      // A running loop with NO origin (app/JWT-launched) must not be
      // treated as IDE-launched — no badge, and the regular conversation
      // list governs whether it shows.
      final adapter = _RoutingAdapter({
        '/api/v1/app-conversations/search': const <Object>[
          {'id': 'conv-9', 'title': 'App loop', 'status': 'running'},
        ],
        '/api/v1/ralph/active': const {
          'loops': [
            {
              'project_id': 'conv-9',
              'loop_id': 'lp9',
              'origin': null,
              'ide': null,
              'status': 'running',
            },
          ],
        },
      });
      await tester.pumpWidget(_ideHarness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.text('App loop'), findsOneWidget);
      expect(find.textContaining('Launched from'), findsNothing);
    });

    testWidgets(
        'tapping an IDE-launched row opens the existing dashboard, badged',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _RoutingAdapter({
        '/api/v1/app-conversations/search': const <Object>[],
        '/api/v1/ralph/active': const {
          'loops': [
            {
              'project_id': 'loop-7',
              'loop_id': 'lp7',
              'origin': 'ide-launch',
              'ide': 'cursor',
              'prd_title': 'Build the thing',
              'status': 'running',
            },
          ],
        },
        // The dashboard's /ralph/status poll lands here.
        '/api/v1/ralph/status': const {
          'loop_id': 'lp7',
          'status': 'running',
        },
      });
      await tester.pumpWidget(_ideHarness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Build the thing'));
      await tester.pumpAndSettle();

      // We landed on the existing Autopilot dashboard for this loop...
      expect(find.textContaining('Autopilot: '), findsOneWidget);
      // ...and the IDE origin badge rode along into its header.
      expect(find.text('Launched from Cursor'), findsOneWidget);
    });
  });

  // ── T4.1-T4.4 Bug 4 tests ──────────────────────────────────────────────

  group('AppConversation.fromJson — execution_status / sandbox_status decode (T4.3)', () {
    test('maps execution_status=running to AppConversationStatus.running', () {
      final c = AppConversation.fromJson({
        'id': 'c1',
        'title': 'Test',
        'execution_status': 'running',
      });
      expect(c, isNotNull);
      expect(c!.status, AppConversationStatus.running);
    });

    test('maps sandbox_status=awaiting_user_input when execution_status absent', () {
      final c = AppConversation.fromJson({
        'id': 'c2',
        'title': 'Test',
        'sandbox_status': 'awaiting_user_input',
      });
      expect(c!.status, AppConversationStatus.awaitingInput);
    });

    test('execution_status takes priority over sandbox_status', () {
      final c = AppConversation.fromJson({
        'id': 'c3',
        'title': 'Test',
        'execution_status': 'running',
        'sandbox_status': 'stopped',
      });
      expect(c!.status, AppConversationStatus.running);
    });

    test('falls back to legacy status field when both execution/sandbox absent', () {
      final c = AppConversation.fromJson({
        'id': 'c4',
        'title': 'Test',
        'status': 'paused',
      });
      expect(c!.status, AppConversationStatus.paused);
    });

    test('returns unknown when all status fields absent', () {
      final c = AppConversation.fromJson({'id': 'c5', 'title': 'Test'});
      expect(c!.status, AppConversationStatus.unknown);
    });
  });

  group('AppConversation.fromJson — friendly title (T4.2)', () {
    test('replaces generic "Conversation <hex>" with repo name when available', () {
      final c = AppConversation.fromJson({
        'id': 'c6',
        'title': 'Conversation abc12',
        'selected_repository': 'octocat/Hello-World',
      });
      expect(c!.title, 'octocat/Hello-World');
    });

    test('replaces generic title with "Untitled run" when no repo', () {
      final c = AppConversation.fromJson({
        'id': 'c7',
        'title': 'Conversation 1a2b3c',
      });
      expect(c!.title, 'Untitled run');
    });

    test('preserves a real non-generic title unchanged', () {
      final c = AppConversation.fromJson({
        'id': 'c8',
        'title': 'My real task name',
      });
      expect(c!.title, 'My real task name');
    });
  });

  group('AppConversation.runType — run-type badge derive (T4.4)', () {
    test('agent_kind=ralph → autopilot', () {
      final c = AppConversation.fromJson({
        'id': 'r1', 'title': 'Loop', 'agent_kind': 'ralph',
      });
      expect(c!.runType, AppConversationRunType.autopilot);
    });

    test('acp_server=cursor → cursor', () {
      final c = AppConversation.fromJson({
        'id': 'r2', 'title': 'IDE', 'acp_server': 'cursor',
      });
      expect(c!.runType, AppConversationRunType.cursor);
    });

    test('acp_server=claude → claude', () {
      final c = AppConversation.fromJson({
        'id': 'r3', 'title': 'IDE', 'acp_server': 'claude',
      });
      expect(c!.runType, AppConversationRunType.claude);
    });

    test('agent_kind=openhands → gocode', () {
      final c = AppConversation.fromJson({
        'id': 'r4', 'title': 'Chat', 'agent_kind': 'openhands',
      });
      expect(c!.runType, AppConversationRunType.gocode);
    });
  });

  group('ActiveRunsScreen client-side filter (T4.1)', () {
    testWidgets('hides idle/stopped conversations, shows only running/awaiting',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          // Should show — running
          {
            'id': 'show-1',
            'title': 'Active task',
            'execution_status': 'running',
          },
          // Should show — awaiting
          {
            'id': 'show-2',
            'title': 'Waiting task',
            'execution_status': 'awaiting_user_input',
          },
          // Should NOT show — idle/stopped
          {
            'id': 'hide-1',
            'title': 'Old test chat',
            'execution_status': 'stopped',
          },
          {
            'id': 'hide-2',
            'title': 'Markdown Showcase',
            'status': 'idle',
          },
        ],
      );
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.text('Active task'), findsOneWidget);
      expect(find.text('Waiting task'), findsOneWidget);
      expect(find.text('Old test chat'), findsNothing);
      expect(find.text('Markdown Showcase'), findsNothing);
    });

    testWidgets('shows empty state when all conversations are idle',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {'id': 'idle-1', 'title': 'Done chat', 'execution_status': 'stopped'},
          {'id': 'idle-2', 'title': 'Test Chat', 'status': 'idle'},
        ],
      );
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.text('No active runs'), findsOneWidget);
    });
  });

  group('ActiveRunsScreen type badge + status pill (T4.4 / T4.3)', () {
    testWidgets('running row renders status pill key and type badge key',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'badge-1',
            'title': 'Running task',
            'execution_status': 'running',
            'agent_kind': 'openhands',
          },
        ],
      );
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('active-run-status-pill-badge-1')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('active-run-type-badge-badge-1')),
          findsOneWidget);
    });
  });
}
