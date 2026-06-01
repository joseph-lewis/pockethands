// Tests for the GoCode-funnel `loop_*` push kinds end-to-end on the client:
//
//   A) [decodeRemoteMessage] decodes the two funnel loop-event kinds
//      (snake_case AND camelCase aliases) from an FCM [RemoteMessage] `data`
//      block into the right [PushNotificationKind]. Missing `conversation_id` /
//      missing `kind` / unknown `kind` decode to null (dropped, never crash).
//      `data.title` / `data.body` override the OS `notification` block, which
//      in turn overrides the GoCode-branded client fallback copy. A data-only
//      `loop_*` push (no `data` copy AND no `notification` block) decodes to the
//      branded fallback title/body so the funnel push never shows empty.
//
//   B) [PushNotificationListener] routes the decoded `loop_*` kinds to the chat
//      conversation (the default path) — these external loops carry a synthetic
//      conversation id and have no Ralph dashboard to route to.
//
// Mirrors the harness idiom of `push_notification_ralph_decoder_test.dart`.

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
  // A) decodeRemoteMessage — the two loop_* kinds + their camelCase aliases
  // ----------------------------------------------------------------------
  group('decodeRemoteMessage loop_* kinds', () {
    const cases = <(String, PushNotificationKind)>[
      ('loop_completed', PushNotificationKind.loopCompleted),
      ('loopcompleted', PushNotificationKind.loopCompleted),
      ('loop_halted', PushNotificationKind.loopHalted),
      ('loophalted', PushNotificationKind.loopHalted),
    ];

    for (final (raw, expected) in cases) {
      test('decodes "$raw" → $expected with conversation id', () {
        final message = RemoteMessage(
          data: <String, dynamic>{
            'conversation_id': 'loop-c1',
            'kind': raw,
          },
        );
        final decoded = decodeRemoteMessage(message);
        expect(decoded, isNotNull);
        expect(decoded!.kind, equals(expected));
        expect(decoded.conversationId, equals('loop-c1'));
      });
    }

    test('missing conversation_id → null', () {
      final message = RemoteMessage(
        data: <String, dynamic>{'kind': 'loop_completed'},
      );
      expect(decodeRemoteMessage(message), isNull);
    });

    test('empty conversation_id → null', () {
      final message = RemoteMessage(
        data: <String, dynamic>{'conversation_id': '', 'kind': 'loop_halted'},
      );
      expect(decodeRemoteMessage(message), isNull);
    });

    test('unknown loop-ish kind → null', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'loop-c1',
          'kind': 'loop_paused',
        },
      );
      expect(decodeRemoteMessage(message), isNull);
    });

    test('data title/body override the branded fallback', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'loop-c1',
          'kind': 'loop_completed',
          'title': 'data-title',
          'body': 'data-body',
        },
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      expect(decoded!.title, equals('data-title'));
      expect(decoded.body, equals('data-body'));
    });

    test('notification block overrides the branded fallback', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'loop-c1',
          'kind': 'loop_halted',
        },
        notification: const RemoteNotification(
          title: 'notif-title',
          body: 'notif-body',
        ),
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      expect(decoded!.title, equals('notif-title'));
      expect(decoded.body, equals('notif-body'));
    });

    test(
        'data-only loop_completed (no copy anywhere) → GoCode-branded fallback',
        () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'loop-c1',
          'kind': 'loop_completed',
        },
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      expect(decoded!.title, equals('GoCode: loop completed'));
      expect(decoded.body, contains('finished'));
    });

    test('empty-string data title/body do NOT shadow the branded fallback',
        () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'loop-c1',
          'kind': 'loop_completed',
          'title': '',
          'body': '   ',
        },
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      expect(decoded!.title, equals('GoCode: loop completed'));
      expect(decoded.body, contains('finished'));
    });

    test('empty-string data title falls through to the notification block', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'loop-c1',
          'kind': 'loop_halted',
          'title': '',
        },
        notification: const RemoteNotification(title: 'notif-title'),
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      expect(decoded!.title, equals('notif-title'));
    });

    test('data-only loop_halted (no copy anywhere) → GoCode-branded fallback',
        () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'loop-c1',
          'kind': 'loop_halted',
        },
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      expect(decoded!.title, equals('GoCode: loop halted — needs you'));
      expect(decoded.body, contains('needs your input'));
    });
  });

  // ----------------------------------------------------------------------
  // B) PushNotificationListener routes the loop_* kinds to the chat
  // ----------------------------------------------------------------------
  group('PushNotificationListener routes loop_* kinds', () {
    Future<_Harness> pumpListenerHarness(
      WidgetTester tester, {
      required StubPushNotificationService service,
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
            path: '/conversations/:id',
            name: kChatRouteName,
            builder: (context, state) {
              final id = state.pathParameters['id'] ?? '';
              visited.chatIds.add(id);
              return Scaffold(body: Text('chat-$id'));
            },
          ),
          GoRoute(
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
            app_root.goRouterProvider.overrideWithValue(router),
          ],
          child: _TestApp(router: router),
        ),
      );
      await tester.pump();

      return _Harness(router: router, visited: visited);
    }

    testWidgets('loopCompleted routes to the chat conversation',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'done-loop',
          kind: PushNotificationKind.loopCompleted,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(harness.visited.chatIds, contains('done-loop'));
      expect(harness.visited.dashboardProjectIds, isEmpty);
      expect(find.text('chat-done-loop'), findsOneWidget);
    });

    testWidgets('loopHalted routes to the chat conversation (not the dashboard)',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'halt-loop',
          kind: PushNotificationKind.loopHalted,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(harness.visited.chatIds, contains('halt-loop'));
      expect(harness.visited.dashboardProjectIds, isEmpty);
      expect(find.text('chat-halt-loop'), findsOneWidget);
    });
  });
}

/// Side-effect bag for the harness's route builders.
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
/// `MaterialApp.router`.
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
