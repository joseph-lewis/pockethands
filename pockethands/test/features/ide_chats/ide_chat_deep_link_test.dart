// Tests that an external-IDE push carrying a linked `ide_chat_id`
// (FUTURE_PRD_IDE_CHAT_LINK) deep-links to the read-only synced-transcript
// viewer, while one WITHOUT it still falls back to Home. Mirrors the harness
// idiom of push_notification_loop_decoder_test.dart.

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pockethands/app.dart' as app_root;
import 'package:pockethands/features/ide_chats/external_ide_chat_screen.dart';
import 'package:pockethands/services/firebase_push_notification_service.dart';
import 'package:pockethands/services/push_notification_service.dart';

void main() {
  group('kIdeChatRouteName guard', () {
    test('matches ExternalIdeChatScreen.routeName to prevent silent drift', () {
      expect(kIdeChatRouteName, equals(ExternalIdeChatScreen.routeName));
    });
  });

  group('decodeRemoteMessage ide_chat_id', () {
    test('decodes the linked transcript id from data', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'gocode-notify-x',
          'kind': 'finished',
          'source': 'cursor',
          'ide_chat_id': 'abc123def456',
        },
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded, isNotNull);
      expect(decoded!.ideChatId, 'abc123def456');
      expect(decoded.isExternalIde, isTrue);
    });

    test('absent ide_chat_id stays null (legacy-safe)', () {
      final message = RemoteMessage(
        data: <String, dynamic>{
          'conversation_id': 'gocode-notify-x',
          'kind': 'finished',
          'source': 'claude_code',
        },
      );
      final decoded = decodeRemoteMessage(message);
      expect(decoded!.ideChatId, isNull);
    });
  });

  group('PushNotificationListener routes ide_chat_id pushes', () {
    Future<_Routed> pump(WidgetTester tester, StubPushNotificationService service) async {
      final routed = _Routed();
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(path: '/', name: 'host', builder: (c, s) => const Scaffold(body: Text('host'))),
          GoRoute(
            path: '/home',
            name: kHomeRouteName,
            builder: (c, s) {
              routed.homeVisits += 1;
              return const Scaffold(body: Text('home-screen'));
            },
          ),
          GoRoute(
            path: '/ide-chat/:id',
            name: kIdeChatRouteName,
            builder: (c, s) {
              routed.ideChatIds.add(s.pathParameters['id'] ?? '');
              return const Scaffold(body: Text('ide-chat-screen'));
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
      return routed;
    }

    testWidgets('external IDE push WITH ide_chat_id opens the viewer', (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final routed = await pump(tester, service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'gocode-notify-ext',
          kind: PushNotificationKind.finished,
          source: 'cursor',
          ideChatId: 'linked-chat-9',
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(routed.ideChatIds, contains('linked-chat-9'));
      // Root-cause fix (2026-06-04): the deep-link now resets the stack to
      // Home FIRST and PUSHES the viewer on top, so Home is visited exactly
      // once and sits underneath the viewer — giving a real back button. The
      // old code used `goNamed` (stack-replace), leaving NO back affordance
      // (`homeVisits == 0`), so device-back exited the app.
      expect(routed.homeVisits, 1);
      expect(find.text('ide-chat-screen'), findsOneWidget);
    });

    testWidgets('external IDE push WITHOUT ide_chat_id falls back HOME', (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final routed = await pump(tester, service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'gocode-notify-ext',
          kind: PushNotificationKind.finished,
          source: 'cursor',
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(routed.ideChatIds, isEmpty);
      expect(routed.homeVisits, 1);
    });
  });
}

class _Routed {
  final List<String> ideChatIds = <String>[];
  int homeVisits = 0;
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
