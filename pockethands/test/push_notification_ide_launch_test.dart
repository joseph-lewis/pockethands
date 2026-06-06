// T12 — Remote Autopilot Launch: completion/halt push for a SERVER-SIDE loop
// launched from a desktop IDE deep-links into the launched loop's
// conversation / Autopilot view, and the banner reads
// "Autopilot (from <IDE>) — done/needs you".
//
// What this exercises:
//   A) decodeRemoteMessage — reads `origin` + `ide` off the FCM `data` block
//      into the PushNotification value type (legacy-safe when absent).
//   B) isIdeLaunchedLoop / isExternalIde — an `ide-launch` loop with a REAL
//      conversation id is NOT an external-funnel push, even when its `source`
//      is an IDE name; a synthetic id can never be an ide-launched loop.
//   C) decorateNotificationTitle — the "Autopilot (from <IDE>) — done/needs you"
//      banner copy for completion vs halt kinds, with graceful fallback when
//      the IDE label can't be resolved.
//   D) PushNotificationListener routing — an origin push routes to the
//      conversation (chat) and is NEVER bounced Home; a no-origin external
//      funnel push still routes Home (back-compat); a no-origin chat push
//      still routes to the chat (back-compat).
//
// Defines its own harness (does not import private members of sibling test
// files) — the same `pumpListenerHarness` idiom + a `host` route so the
// Home-bounce path is observable alongside the chat-routed path.

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pockethands/app.dart' as app_root;
import 'package:pockethands/services/firebase_push_notification_service.dart';
import 'package:pockethands/services/foreground_push_presenter.dart';
import 'package:pockethands/services/push_notification_service.dart';

void main() {
  // ----------------------------------------------------------------------
  // A) decodeRemoteMessage reads origin + ide
  // ----------------------------------------------------------------------
  group('decodeRemoteMessage origin/ide', () {
    test('decodes origin + ide off the data block', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'loop-9',
          'kind': 'ralph_completed',
          'source': 'gocode',
          'origin': 'ide-launch',
          'ide': 'cursor',
        },
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      expect(decoded!.origin, equals('ide-launch'));
      expect(decoded.ide, equals('cursor'));
      expect(decoded.ideLabel, equals('Cursor'));
      expect(decoded.isIdeLaunchedLoop, isTrue);
    });

    test('absent origin/ide → null fields (legacy-safe)', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'loop-9',
          'kind': 'ralph_completed',
        },
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      expect(decoded!.origin, isNull);
      expect(decoded.ide, isNull);
      expect(decoded.isIdeLaunchedLoop, isFalse);
    });

    test('blank origin/ide treated as absent', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'loop-9',
          'kind': 'ralph_completed',
          'origin': '   ',
          'ide': '',
        },
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded!.origin, isNull);
      expect(decoded.ide, isNull);
    });
  });

  // ----------------------------------------------------------------------
  // B) isIdeLaunchedLoop / isExternalIde classification
  // ----------------------------------------------------------------------
  group('ide-launch classification', () {
    test('ide-launch loop with a real id is NOT external (source = IDE name)',
        () {
      const push = PushNotification(
        conversationId: 'real-conv-1',
        kind: PushNotificationKind.ralphCompleted,
        source: 'cursor', // would normally trip isExternalIde
        origin: 'ide-launch',
        ide: 'cursor',
      );
      expect(push.isIdeLaunchedLoop, isTrue);
      // The crux: a real ide-launched loop must NOT be mistaken for a phantom
      // funnel push and bounced Home.
      expect(push.isExternalIde, isFalse);
    });

    test('synthetic id with ide-launch origin is NOT an ide-launched loop', () {
      const push = PushNotification(
        conversationId: 'gocode-notify-abc',
        kind: PushNotificationKind.loopCompleted,
        origin: 'ide-launch',
        ide: 'cursor',
      );
      // Synthetic id can never be a real conversation → not ide-launched.
      expect(push.isIdeLaunchedLoop, isFalse);
      // Still external (loop_* kind / synthetic) → routes Home as before.
      expect(push.isExternalIde, isTrue);
    });

    test('no-origin external funnel push stays external (back-compat)', () {
      const push = PushNotification(
        conversationId: 'gocode-notify-xyz',
        kind: PushNotificationKind.loopHalted,
        source: 'cursor',
      );
      expect(push.isIdeLaunchedLoop, isFalse);
      expect(push.isExternalIde, isTrue);
    });
  });

  // ----------------------------------------------------------------------
  // C) banner copy: "Autopilot (from <IDE>) — done/needs you"
  // ----------------------------------------------------------------------
  group('decorateNotificationTitle ide-launch copy', () {
    test('completion reads "Autopilot (from Cursor) — done"', () {
      final title = decorateNotificationTitle(
        rawTitle: 'Loop completed',
        kind: PushNotificationKind.ralphCompleted,
        source: 'gocode',
        autopilot: true,
        origin: 'ide-launch',
        ide: 'cursor',
      );
      expect(title, equals('✅ Autopilot (from Cursor) — done'));
    });

    test('halt reads "Autopilot (from Claude) — needs you"', () {
      final title = decorateNotificationTitle(
        rawTitle: 'Loop halted',
        kind: PushNotificationKind.ralphHalted,
        source: 'gocode',
        autopilot: true,
        origin: 'ide-launch',
        ide: 'claude_code',
      );
      expect(title, equals('⚠️ Autopilot (from Claude) — needs you'));
    });

    test('question reads "needs you" too', () {
      final title = decorateNotificationTitle(
        rawTitle: 'Needs an answer',
        kind: PushNotificationKind.ralphQuestion,
        source: 'gocode',
        autopilot: true,
        origin: 'ide-launch',
        ide: 'opencode',
      );
      expect(title, equals('❓ Autopilot (from OpenCode) — needs you'));
    });

    test('ide-launch with an unresolvable label falls back to generic copy',
        () {
      // origin is ide-launch but no ide label → must NOT render
      // "Autopilot (from null)"; falls through to the generic decoration.
      final title = decorateNotificationTitle(
        rawTitle: 'Loop completed',
        kind: PushNotificationKind.ralphCompleted,
        source: 'gocode',
        autopilot: true,
        origin: 'ide-launch',
        ide: null,
      );
      expect(title, isNot(contains('(from')));
      expect(title, contains('Loop completed'));
    });

    test('no origin → unchanged generic decoration (back-compat)', () {
      final title = decorateNotificationTitle(
        rawTitle: 'Agent finished',
        kind: PushNotificationKind.finished,
        source: 'gocode',
        autopilot: false,
      );
      expect(title, equals('✅ GoCode — Agent finished'));
    });
  });

  // ----------------------------------------------------------------------
  // D) routing — origin push → conversation; back-compat preserved
  // ----------------------------------------------------------------------
  group('PushNotificationListener ide-launch routing', () {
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
            name: kHomeRouteName,
            builder: (context, state) {
              visited.homeVisits++;
              return const Scaffold(body: Text('host'));
            },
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

    testWidgets(
        'ide-launch completion push routes to the conversation, not Home '
        '(even when source is an IDE name)', (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'ide-loop-conv',
          kind: PushNotificationKind.ralphCompleted,
          source: 'cursor',
          origin: 'ide-launch',
          ide: 'cursor',
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      // Deep-linked into the launched loop's conversation.
      expect(harness.visited.chatIds, contains('ide-loop-conv'));
      expect(find.text('chat-ide-loop-conv'), findsOneWidget);
    });

    testWidgets(
        'no-origin external funnel push still routes Home (back-compat)',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'gocode-notify-legacy',
          kind: PushNotificationKind.loopHalted,
          source: 'cursor',
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      // No phantom chat opened — stayed Home.
      expect(harness.visited.chatIds, isEmpty);
      expect(find.text('host'), findsOneWidget);
    });

    testWidgets('no-origin in-app chat push still routes to the chat '
        '(back-compat)', (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'plain-conv',
          kind: PushNotificationKind.finished,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(harness.visited.chatIds, contains('plain-conv'));
      expect(find.text('chat-plain-conv'), findsOneWidget);
    });
  });

  // ----------------------------------------------------------------------
  // E) foreground banner payload round-trips origin/ide (tap parity)
  // ----------------------------------------------------------------------
  group('foreground payload preserves origin/ide', () {
    test('round-trips an ide-launch push', () {
      const push = PushNotification(
        conversationId: 'ide-loop-conv',
        kind: PushNotificationKind.ralphCompleted,
        title: '✅ Autopilot (from Cursor) — done',
        source: 'gocode',
        autopilot: true,
        origin: 'ide-launch',
        ide: 'cursor',
      );
      final decoded = decodeForegroundPayload(encodeForegroundPayload(push));
      expect(decoded, isNotNull);
      expect(decoded!.origin, equals('ide-launch'));
      expect(decoded.ide, equals('cursor'));
      expect(decoded.isIdeLaunchedLoop, isTrue);
    });

    test('omits origin/ide keys when absent', () {
      const push = PushNotification(
        conversationId: 'plain-conv',
        kind: PushNotificationKind.finished,
      );
      final map = encodeForegroundPayload(push);
      expect(map.containsKey('origin'), isFalse);
      expect(map.containsKey('ide'), isFalse);
    });
  });
}

class _RoutedIds {
  final List<String> chatIds = <String>[];
  int homeVisits = 0;
}

class _Harness {
  _Harness({required this.router, required this.visited});
  final GoRouter router;
  final _RoutedIds visited;
}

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
