// Tests for the Phase 7 `ralph_*` push kinds end-to-end on the client:
//
//   A) [decodeRemoteMessage] decodes the four canonical ralph loop-event
//      kinds (snake_case AND camelCase aliases) from an FCM [RemoteMessage]
//      `data` block into the right [PushNotificationKind], reading
//      `conversation_id` + `kind` from `data` (durable across iOS quirks).
//      Missing `conversation_id` / missing `kind` / unknown `kind` decode to
//      null (dropped, never crash). `data.title` / `data.body` override the
//      OS-rendered `notification` block.
//
//   B) [PushNotificationListener] routes the decoded ralph kinds:
//        * `ralphHalted`   → the Ralph dashboard (the user needs the
//          queue/stop/PRD affordances, not the chat). PRD §9
//          foreground-suppression is keyed on the *chat* conversation and so
//          does NOT apply — a halted loop must always surface, even when the
//          foregrounded conversation matches the loop id.
//        * `ralphQuestion` / `ralphCompleted` / `ralphAdvanced` → the chat
//          conversation (the pending-question card / finished run render
//          inline there).
//
// This file defines its OWN harness (it does not import private members from
// the sibling `push_notification_service_test.dart`) — it copies the
// `pumpListenerHarness` + `_TestApp` + `_RoutedIds` idiom and ADDS a
// `ralph-dashboard` route so the dashboard-routed `ralph_halted` path is
// observable alongside the chat-routed kinds.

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
  // A) decodeRemoteMessage — the four ralph_* kinds + their camelCase aliases
  // ----------------------------------------------------------------------
  group('decodeRemoteMessage ralph_* kinds', () {
    // (wire string, expected PushNotificationKind). Both the canonical
    // snake_case the server emits AND the defensive camelCase alias the
    // decoder accepts (`_parseKind` lower-cases + matches both).
    const cases = <(String, PushNotificationKind)>[
      ('ralph_question', PushNotificationKind.ralphQuestion),
      ('ralphquestion', PushNotificationKind.ralphQuestion),
      ('ralph_halted', PushNotificationKind.ralphHalted),
      ('ralphhalted', PushNotificationKind.ralphHalted),
      ('ralph_completed', PushNotificationKind.ralphCompleted),
      ('ralphcompleted', PushNotificationKind.ralphCompleted),
      ('ralph_advanced', PushNotificationKind.ralphAdvanced),
      ('ralphadvanced', PushNotificationKind.ralphAdvanced),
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

    test('missing conversation_id → null', () {
      final message = RemoteMessage(
        data: <String, dynamic>{'kind': 'ralph_halted'},
      );
      expect(decodeRemoteMessage(message), isNull);
    });

    test('empty conversation_id → null', () {
      final message = RemoteMessage(
        data: <String, dynamic>{'conversation_id': '', 'kind': 'ralph_halted'},
      );
      expect(decodeRemoteMessage(message), isNull);
    });

    test('missing kind → null', () {
      final message = RemoteMessage(
        data: <String, dynamic>{'conversation_id': 'c1'},
      );
      expect(decodeRemoteMessage(message), isNull);
    });

    test('unknown kind → null', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'c1',
          'kind': 'ralph_exploded',
        },
      );
      expect(decodeRemoteMessage(message), isNull);
    });

    test('data title/body override the notification block', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'c1',
          'kind': 'ralph_question',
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
      // decode now prefixes the title with the per-kind status emoji
      // (❓ for ralphQuestion); `body` is never decorated.
      expect(decoded!.title, equals('❓ data-title'));
      expect(decoded.body, equals('data-body'));
    });

    test('falls back to the notification block when data omits title/body', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'c1',
          'kind': 'ralph_completed',
        },
        notification: const RemoteNotification(
          title: 'notif-title',
          body: 'notif-body',
        ),
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      // ✅ for ralphCompleted, prefixed onto the notification-block title.
      expect(decoded!.title, equals('✅ notif-title'));
      expect(decoded.body, equals('notif-body'));
    });
  });

  // ----------------------------------------------------------------------
  // B) PushNotificationListener routes the ralph_* kinds
  // ----------------------------------------------------------------------
  group('PushNotificationListener routes ralph_* kinds', () {
    /// Spin up a minimal `ProviderScope` + a `MaterialApp.router` with three
    /// routes: `/` host, `/conversations/:id` chat, and
    /// `/ralph/dashboard/:projectId` ralph-dashboard. Records the visited
    /// chat ids AND dashboard projectIds so each routing target is
    /// independently observable.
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
            // chat/dashboard target on top, so the harness needs a `home`
            // route to land on first (mirrors `kHomeRouteName`).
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
            // Mirrors the real RalphDashboardScreen.routePath shape so
            // `goNamed(kRalphDashboardRouteName,
            //   pathParameters: {'projectId': ...})` matches.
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

    testWidgets('ralphHalted routes to the Ralph dashboard (not the chat)',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'loop-1',
          kind: PushNotificationKind.ralphHalted,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(harness.visited.dashboardProjectIds, contains('loop-1'));
      expect(harness.visited.chatIds, isEmpty);
      expect(find.text('dashboard-loop-1'), findsOneWidget);
    });

    testWidgets('ralphQuestion routes to the chat conversation',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'q-conv',
          kind: PushNotificationKind.ralphQuestion,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(harness.visited.chatIds, contains('q-conv'));
      expect(harness.visited.dashboardProjectIds, isEmpty);
      expect(find.text('chat-q-conv'), findsOneWidget);
    });

    testWidgets('ralphCompleted routes to the chat conversation',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'done-conv',
          kind: PushNotificationKind.ralphCompleted,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(harness.visited.chatIds, contains('done-conv'));
      expect(harness.visited.dashboardProjectIds, isEmpty);
      expect(find.text('chat-done-conv'), findsOneWidget);
    });

    testWidgets('ralphAdvanced routes to the chat conversation',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'adv-conv',
          kind: PushNotificationKind.ralphAdvanced,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(harness.visited.chatIds, contains('adv-conv'));
      expect(harness.visited.dashboardProjectIds, isEmpty);
      expect(find.text('chat-adv-conv'), findsOneWidget);
    });

    testWidgets(
        'ralphHalted still routes to the dashboard even when the foregrounded '
        'conversation matches (no suppression on the dashboard path)',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      // The foregrounded chat id equals the loop id — PRD §9 suppression is
      // keyed on the chat conversation and so must NOT suppress the
      // dashboard-routed halted push.
      final harness = await pumpListenerHarness(
        tester,
        service: service,
        foregroundedId: 'loop-foreground',
      );

      service.emitForTest(
        const PushNotification(
          conversationId: 'loop-foreground',
          kind: PushNotificationKind.ralphHalted,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      // A halted loop must always surface — dashboard visited despite the
      // matching foreground conversation; chat never visited.
      expect(harness.visited.dashboardProjectIds, contains('loop-foreground'));
      expect(harness.visited.chatIds, isEmpty);
      expect(find.text('dashboard-loop-foreground'), findsOneWidget);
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
