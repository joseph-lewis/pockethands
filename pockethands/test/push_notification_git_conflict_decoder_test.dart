// Tests for the Phase 4 `git_conflict` push kind end-to-end on the client
// (PRD §3/§4/§6 — the auto-push pull-before-push conflict deep-link):
//
//   A) [decodeRemoteMessage] decodes the `git_conflict` kind (snake_case AND
//      camelCase alias) from an FCM [RemoteMessage] `data` block into
//      [PushNotificationKind.gitConflict], reading `conversation_id` + `kind`
//      from `data` (durable across iOS quirks). Missing `conversation_id` /
//      missing `kind` / unknown `kind` decode to null (dropped, never crash).
//      `data.title` / `data.body` override the OS-rendered `notification`
//      block. The extra conflict payload fields (`repo_key`, `branch`,
//      `remote`, `conflicting_files`) ride alongside without breaking decode.
//
//   B) [PushNotificationListener] routes a decoded `gitConflict` push to the
//      EXACT chat conversation (`conversation_id`) — opening the chat where
//      the `GitConflictBannerHost` (mounted in `ChatScreen`) fetches the
//      persisted `conversation_conflict` record and surfaces the
//      Acknowledge / AI-Solve banner inline. PRD §9 foreground-suppression
//      applies (if the user is already in that exact chat the banner is
//      already on screen, so there is nothing to route).
//
// This file defines its OWN harness (it does not import private members from
// sibling tests) — it copies the `pumpListenerHarness` + `_TestApp` +
// `_RoutedIds` idiom from `push_notification_ralph_decoder_test.dart` and adds
// a `ralph-dashboard` route so the test can assert `git_conflict` NEVER routes
// there (it always takes the chat path).

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pockethands/app.dart' as app_root;
import 'package:pockethands/services/firebase_push_notification_service.dart';
import 'package:pockethands/services/push_notification_service.dart';

void main() {
  // ----------------------------------------------------------------------
  // A) decodeRemoteMessage — the git_conflict kind + its camelCase alias
  // ----------------------------------------------------------------------
  group('decodeRemoteMessage git_conflict kind', () {
    // (wire string, expected PushNotificationKind). Both the canonical
    // snake_case the server emits AND the defensive camelCase alias the
    // decoder accepts (`_parseKind` lower-cases + matches both).
    const cases = <(String, PushNotificationKind)>[
      ('git_conflict', PushNotificationKind.gitConflict),
      ('gitconflict', PushNotificationKind.gitConflict),
      ('GIT_CONFLICT', PushNotificationKind.gitConflict),
    ];

    for (final (raw, expected) in cases) {
      test('decodes "$raw" → $expected with conversation id', () {
        final message = RemoteMessage(
          data: <String, dynamic>{
            'conversation_id': 'c1',
            'kind': raw,
          },
        );
        final decoded = decodeRemoteMessage(message);
        expect(decoded, isNotNull);
        expect(decoded!.kind, equals(expected));
        expect(decoded.conversationId, equals('c1'));
      });
    }

    test('decodes the full §4 conflict payload (extra fields ride along)', () {
      // The server fires `{conversation_id, repo_key, branch, remote,
      // conflicting_files[]}`. The decoder only needs conversation_id + kind;
      // the extra fields must not break the decode (they surface via the
      // server-side persisted record + the OS notification copy).
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'conv-9',
          'kind': 'git_conflict',
          'repo_key': 'acme/widgets',
          'branch': 'main',
          'remote': 'origin',
          'conflicting_files': 'lib/a.dart,lib/b.dart',
        },
        notification: const RemoteNotification(
          title: 'Push needs a merge',
          body: 'acme/widgets · main — remote changed. Tap to resolve.',
        ),
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      expect(decoded!.kind, equals(PushNotificationKind.gitConflict));
      expect(decoded.conversationId, equals('conv-9'));
      // decode now decorates the title with the per-kind status emoji
      // (🔀 for gitConflict) — no source/autopilot prefix here, so the
      // shape is "<emoji> <raw title>".
      expect(decoded.title, equals('🔀 Push needs a merge'));
      expect(
        decoded.body,
        equals('acme/widgets · main — remote changed. Tap to resolve.'),
      );
    });

    test('missing conversation_id → null', () {
      final message = RemoteMessage(
        data: <String, dynamic>{'kind': 'git_conflict'},
      );
      expect(decodeRemoteMessage(message), isNull);
    });

    test('empty conversation_id → null', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': '',
          'kind': 'git_conflict',
        },
      );
      expect(decodeRemoteMessage(message), isNull);
    });

    test('data title/body override the notification block', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'c1',
          'kind': 'git_conflict',
          'title': 'data-title',
          'body': 'data-body',
        },
        notification: const RemoteNotification(
          title: 'notif-title',
          body: 'notif-body',
        ),
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      // `data.title` wins over the notification block, then gets the
      // gitConflict status-emoji prefix; `body` is never decorated.
      expect(decoded!.title, equals('🔀 data-title'));
      expect(decoded.body, equals('data-body'));
    });
  });

  // ----------------------------------------------------------------------
  // B) PushNotificationListener routes the git_conflict kind to the chat
  // ----------------------------------------------------------------------
  group('PushNotificationListener routes git_conflict to the chat', () {
    /// Spin up a minimal `ProviderScope` + a `MaterialApp.router` with three
    /// routes: `/` host, `/conversations/:id` chat, and
    /// `/ralph/dashboard/:projectId` ralph-dashboard. Records the visited
    /// chat ids AND dashboard projectIds so we can assert `git_conflict`
    /// takes the chat path and NEVER the dashboard.
    Future<_Harness> pumpListenerHarness(
      WidgetTester tester, {
      required StubPushNotificationService service,
      String? foregroundedId,
    }) async {
      final visited = _RoutedIds();
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            name: 'host',
            builder: (context, state) => const Scaffold(body: Text('host')),
          ),
          GoRoute(
            // `_deepLinkPush` resets the stack to Home before PUSHing the
            // target on top, so every deep-link needs a `home` route to land
            // on first. Mirrors `kHomeRouteName` (see push_notification_service).
            path: '/home',
            name: kHomeRouteName,
            builder: (context, state) => const Scaffold(body: Text('home')),
          ),
          GoRoute(
            // Mirrors the real ChatScreen.routePath shape so
            // `goNamed(kChatRouteName, pathParameters: {'id': ...})` matches.
            path: '/conversations/:id',
            name: kChatRouteName,
            builder: (context, state) {
              final id = state.pathParameters['id'] ?? '';
              visited.chatIds.add(id);
              return Scaffold(body: Text('chat-$id'));
            },
          ),
          GoRoute(
            // Mirrors the real RalphDashboardScreen.routePath shape; present
            // only so the test can assert git_conflict does NOT route here.
            path: '/ralph/dashboard/:projectId',
            name: kRalphDashboardRouteName,
            builder: (context, state) {
              final projectId = state.pathParameters['projectId'] ?? '';
              visited.dashboardProjectIds.add(projectId);
              return Scaffold(body: Text('dashboard-$projectId'));
            },
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            pushNotificationServiceProvider.overrideWithValue(service),
            // Override the production `goRouterProvider` so the listener's
            // `ref.read(goRouterProvider)` returns the test harness's router.
            app_root.goRouterProvider.overrideWithValue(router),
            if (foregroundedId != null)
              foregroundedConversationIdProvider.overrideWith(
                (ref) => foregroundedId,
              ),
          ],
          child: _TestApp(router: router),
        ),
      );
      // Allow the listener to mount + subscribe.
      await tester.pump();

      return _Harness(router: router, visited: visited);
    }

    testWidgets('gitConflict routes to the exact chat conversation',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'conflict-conv',
          kind: PushNotificationKind.gitConflict,
          title: 'Push needs a merge',
          body: 'acme/widgets · main — remote changed. Tap to resolve.',
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      // Opens the chat (where the banner host surfaces the conflict); never
      // the Ralph dashboard.
      expect(harness.visited.chatIds, contains('conflict-conv'));
      expect(harness.visited.dashboardProjectIds, isEmpty);
      expect(find.text('chat-conflict-conv'), findsOneWidget);
    });

    testWidgets(
        'gitConflict is suppressed when the conflict chat is already '
        'foregrounded (PRD §9 — the banner is already on screen)',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      // The foregrounded chat equals the conflict conversation — the banner
      // host is already mounted + showing, so the route is suppressed to
      // avoid churning the user's scroll/composer.
      final harness = await pumpListenerHarness(
        tester,
        service: service,
        foregroundedId: 'conflict-conv',
      );

      service.emitForTest(
        const PushNotification(
          conversationId: 'conflict-conv',
          kind: PushNotificationKind.gitConflict,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(harness.visited.chatIds, isEmpty);
      expect(harness.visited.dashboardProjectIds, isEmpty);
    });

    testWidgets(
        'gitConflict still routes when a DIFFERENT chat is foregrounded',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      // A different chat is foregrounded — the conflict push must still open
      // the conflict conversation.
      final harness = await pumpListenerHarness(
        tester,
        service: service,
        foregroundedId: 'some-other-chat',
      );

      service.emitForTest(
        const PushNotification(
          conversationId: 'conflict-conv',
          kind: PushNotificationKind.gitConflict,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(harness.visited.chatIds, contains('conflict-conv'));
      expect(harness.visited.dashboardProjectIds, isEmpty);
      expect(find.text('chat-conflict-conv'), findsOneWidget);
    });
  });
}

/// Side-effect bag for the harness's route builders. The tests inspect
/// `chatIds` / `dashboardProjectIds` to confirm which target was routed to.
class _RoutedIds {
  final List<String> chatIds = <String>[];
  final List<String> dashboardProjectIds = <String>[];
}

/// Harness handle returned by `pumpListenerHarness`.
class _Harness {
  _Harness({required this.router, required this.visited});
  final GoRouter router;
  final _RoutedIds visited;
}

/// Tiny app that mounts [PushNotificationListener] around a
/// `MaterialApp.router`. The router is wired via an override of the production
/// `goRouterProvider` so this test doesn't pull in auth_controller /
/// share_intake / etc.
class _TestApp extends ConsumerWidget {
  const _TestApp({required this.router});
  final GoRouter router;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PushNotificationListener(
      child: MaterialApp.router(routerConfig: router),
    );
  }
}
