// Route + navigation tests for the Phase-1 Ralph wiring (PRD §6 Phase 1, T08).
//
// Covers the two route-level acceptance items from the tracker's "Tests:"
// task that the existing per-widget suites do NOT exercise:
//
//   1. Route tests for the 5 Ralph screens — drives the REAL `goRouterProvider`
//      from `app.dart` (not a hand-rolled router) and confirms each of the five
//      registered routes (`/ralph/dashboard`, `/ralph/stream`, `/ralph/progress`,
//      `/ralph/queue`, `/ralph/archives`) resolves, by name, to its screen with
//      the `projectId` path segment threaded through. Also pins the five
//      `routePath` constants `app.dart` references to their PRD-mandated values.
//   2. A test that the `/ralph-stream` slash command performs REAL navigation —
//      i.e. `_handleSlashCommand`'s `StreamOpened` branch (T05) pushes
//      `RalphStreamScreen` rather than only flashing a SnackBar.
//
// (The Phase-1 composer mode toggle was removed in the unified-chat work; its
// widget test was deleted along with `composer_mode_toggle.dart`. Routing is now
// driven by the classifier/heuristics — see `autopilot_routing_test.dart`.)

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
import 'package:pockethands/screens/ralph_archives_screen.dart';
import 'package:pockethands/screens/ralph_dashboard_screen.dart';
import 'package:pockethands/screens/ralph_progress_screen.dart';
import 'package:pockethands/screens/ralph_queue_screen.dart';
import 'package:pockethands/screens/ralph_stream_screen.dart';
import 'package:pockethands/widgets/ralph_status_tile.dart';

// ─── Scripted fake HTTP adapter (mirrors ralph_dashboard_screen_test) ──
//
// Every Ralph screen fetches on mount; the stream screen opens an SSE GET.
// We only need those calls to RESOLVE (not hang) so the screen widget mounts
// — the screens render an error/empty state on a bad body, which still mounts
// the widget, so `find.byType(...)` succeeds regardless of fixture fidelity.

class _FakeAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];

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
    final path = options.uri.path;
    // The live-stream GET must end promptly so the stream screen never hangs.
    if (path.endsWith('/ralph/stream')) {
      const sse = 'event: end\ndata: {"reason":"loop_completed"}\n\n';
      return ResponseBody.fromBytes(
        utf8.encode(sse),
        200,
        headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>['text/event-stream'],
        },
      );
    }
    // A benign JSON object for the Ralph REST surface, an empty array for
    // everything else (events/search, repos, linked-providers, …).
    final bool ralph = path.contains('/ralph/');
    final body = ralph ? '{}' : '[]';
    return ResponseBody.fromBytes(
      utf8.encode(body),
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _fakeDio(_FakeAdapter adapter) => Dio()..httpClientAdapter = adapter;

class _StubApiClient extends ApiClient {
  @override
  Future<PingResult> pingServer(String baseUrl) async =>
      const PingResult(ok: true, statusCode: 200);
}

class _StubGitHubOAuthService implements GitHubOAuthService {
  @override
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async =>
      const GitHubOAuthOutcome(kind: GitHubOAuthOutcomeKind.cancelled);
}

Future<InMemoryAccountStore> _seededStore() async {
  final store = InMemoryAccountStore();
  await store.upsert(
    const Account(
      userId: 'github:42',
      jwt: 'jwt.payload.sig',
      login: 'octocat',
    ),
  );
  return store;
}

List<Override> _commonOverrides(InMemoryAccountStore store, _FakeAdapter a) =>
    <Override>[
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      githubOAuthServiceProvider.overrideWithValue(_StubGitHubOAuthService()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(a)),
      // Pin every Ralph poll to "effectively never" so no background timer
      // races the harness into a pumpAndSettle timeout.
      ralphDashboardPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      ralphStatusTilePollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
    ];

/// Pumps a few bounded frames instead of `pumpAndSettle()` — the stream
/// screen keeps a heartbeat/connection timeline that `pumpAndSettle` could
/// wait on indefinitely. `find.byType` only needs the route to have built.
Future<void> _settleBounded(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  group('Ralph route registration (app.dart goRouterProvider)', () {
    // Pins the five route templates app.dart wires by reference to the
    // PRD §6 Phase 1 paths. A regression in any constant — which the router
    // depends on — fails here with a clear message.
    test('the 5 screens expose the PRD-mandated route paths', () {
      expect(RalphDashboardScreen.routePath, '/ralph/dashboard/:projectId');
      expect(RalphStreamScreen.routePath, '/ralph/stream/:projectId');
      expect(RalphProgressScreen.routePath, '/ralph/progress/:projectId');
      expect(RalphQueueScreen.routePath, '/ralph/queue/:projectId');
      expect(RalphArchivesScreen.routePath, '/ralph/archives/:projectId');
    });

    Future<GoRouter> pumpRealApp(
      WidgetTester tester,
      ProviderContainer container,
    ) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const GoCodeApp(),
        ),
      );
      await tester.pumpAndSettle();
      return container.read(goRouterProvider);
    }

    Future<void> expectRouteResolves<T extends Widget>(
      WidgetTester tester,
      String routeName, {
      bool boundedSettle = false,
    }) async {
      final store = await _seededStore();
      final container = ProviderContainer(
        overrides: _commonOverrides(store, _FakeAdapter()),
      );

      try {
        final router = await pumpRealApp(tester, container);
        router.goNamed(routeName, pathParameters: <String, String>{
          'projectId': 'conv-route-1',
        });
        // The stream screen holds an open SSE / connecting spinner, so it can
        // never `pumpAndSettle`; bounded pumps suffice to build the route.
        if (boundedSettle) {
          await _settleBounded(tester);
        } else {
          await tester.pumpAndSettle();
        }

        expect(find.byType(T), findsOneWidget,
            reason: 'route "$routeName" must resolve to a $T');
        // Every Ralph screen exposes a `projectId` field fed from the path
        // segment; confirm app.dart's builder threads it through.
        final dynamic screen = tester.widget(find.byType(T));
        expect(screen.projectId, 'conv-route-1',
            reason: 'route "$routeName" must pass the path projectId to the '
                'screen');
      } finally {
        // Unmount the tree (each screen's `dispose()` cancels its poll timer /
        // connecting animation), THEN dispose the container so container-level
        // timers (background polling) are cancelled too — both before the
        // framework's end-of-test pending-timer check. Using an explicitly
        // owned container (not addTearDown) keeps the disposal inside the test
        // body where the check runs.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        container.dispose();
      }
    }

    testWidgets('/ralph/dashboard resolves to RalphDashboardScreen',
        (tester) async {
      await expectRouteResolves<RalphDashboardScreen>(
          tester, RalphDashboardScreen.routeName);
    });

    testWidgets('/ralph/stream resolves to RalphStreamScreen', (tester) async {
      await expectRouteResolves<RalphStreamScreen>(
          tester, RalphStreamScreen.routeName,
          boundedSettle: true);
    });

    testWidgets('/ralph/progress resolves to RalphProgressScreen',
        (tester) async {
      await expectRouteResolves<RalphProgressScreen>(
          tester, RalphProgressScreen.routeName);
    });

    testWidgets('/ralph/queue resolves to RalphQueueScreen', (tester) async {
      await expectRouteResolves<RalphQueueScreen>(
          tester, RalphQueueScreen.routeName);
    });

    testWidgets('/ralph/archives resolves to RalphArchivesScreen',
        (tester) async {
      await expectRouteResolves<RalphArchivesScreen>(
          tester, RalphArchivesScreen.routeName);
    });
  });

  group('StreamOpened slash command navigates (T05)', () {
    testWidgets('/ralph-stream pushes RalphStreamScreen (real navigation)',
        (tester) async {
      final store = await _seededStore();
      final adapter = _FakeAdapter();
      const conversationId = 'conv-1';

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            ..._commonOverrides(store, adapter),
            chatEventsPollIntervalProvider
                .overrideWithValue(const Duration(days: 1)),
            // A minimal router carrying both the chat route (start here) and
            // the ralph-stream route the slash command must push.
            goRouterProvider.overrideWith((ref) {
              return GoRouter(
                initialLocation: '/conversations/$conversationId',
                routes: <RouteBase>[
                  GoRoute(
                    path: ChatScreen.routePath,
                    name: ChatScreen.routeName,
                    builder: (context, state) => ChatScreen(
                      conversationId: state.pathParameters['id'] ?? '',
                    ),
                  ),
                  GoRoute(
                    path: RalphStreamScreen.routePath,
                    name: RalphStreamScreen.routeName,
                    builder: (context, state) => RalphStreamScreen(
                      projectId: state.pathParameters['projectId'] ?? '',
                    ),
                  ),
                ],
              );
            }),
          ],
          child: const GoCodeApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Sanity: we start on the chat, not the stream screen.
      expect(find.byType(ChatScreen), findsOneWidget);
      expect(find.byType(RalphStreamScreen), findsNothing);

      // Type the live-stream command and send it.
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        '/ralph-stream',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));

      // dispatch() awaits RalphApi.stream (served by the fake adapter), then
      // _handleSlashCommand pushes the stream route.
      await _settleBounded(tester);

      expect(adapter.hit('/ralph/stream', 'GET'), isTrue,
          reason: 'the /ralph-stream command must open the SSE endpoint');
      expect(find.byType(RalphStreamScreen), findsOneWidget,
          reason: 'StreamOpened must push the dedicated stream screen');
    });
  });
}
