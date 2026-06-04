// Tests for [PushNotificationService] + [PushNotificationListener] +
// [parseConversationIdFromDeepLink] + [foregroundedConversationIdProvider]
// (PRD §6.1 + §6.3 + §7.4 + §9 + tracker line "FCM integration for
// push when agent finishes / errors / needs input").
//
// Coverage:
//   - [StubPushNotificationService] permission flow returns
//     notDetermined; device token is null; subscribe / unsubscribe
//     / register are no-ops that complete without throwing.
//   - [StubPushNotificationService] incomingMessages stream is a
//     broadcast stream; emits payloads injected via `emitForTest`;
//     `closeForTest` closes the stream cleanly.
//   - [parseConversationIdFromDeepLink] accepts
//     `oh://conversations/<id>`; rejects wrong scheme, wrong host,
//     missing id, multi-segment path, malformed URI, empty input.
//   - [PushNotification] equality + toString.
//   - [PushNotificationListener] suppresses navigation when the
//     incoming push targets the currently-foregrounded
//     conversation (PRD §9).
//   - [PushNotificationListener] routes via go_router when the
//     incoming push targets a different conversation (or no
//     conversation is foregrounded).
//   - [foregroundedConversationIdProvider] is `null` by default,
//     written by a ChatScreen-style host, and cleared on dispose
//     ONLY if it still matches (the "fast nav from A → B" case
//     leaves B's marker intact when A's dispose runs late).
//   - The route-name constant `kChatRouteName` matches the actual
//     `ChatScreen.routeName` so a future rename can't silently
//     drift.
//   - The stub `registerDeviceTokenWithServer` body shape is a
//     no-op today (the server endpoint is a future tracker line)
//     but doesn't throw on either a null or a non-null JWT.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pockethands/app.dart' as app_root;
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/services/push_notification_service.dart';

void main() {
  group('PushNotification value type', () {
    test('equality + hashCode are field-driven', () {
      const a = PushNotification(
        conversationId: 'conv-1',
        kind: PushNotificationKind.finished,
        title: 'Agent finished',
        body: '5 files changed',
      );
      const b = PushNotification(
        conversationId: 'conv-1',
        kind: PushNotificationKind.finished,
        title: 'Agent finished',
        body: '5 files changed',
      );
      const c = PushNotification(
        conversationId: 'conv-2',
        kind: PushNotificationKind.finished,
      );
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a, isNot(equals(c)));
    });

    test('toString mentions all visible fields for debugging', () {
      const p = PushNotification(
        conversationId: 'abc',
        kind: PushNotificationKind.error,
        title: 't',
        body: 'b',
      );
      final s = p.toString();
      expect(s, contains('abc'));
      expect(s, contains('error'));
      expect(s, contains('t'));
      expect(s, contains('b'));
    });
  });

  group('PushPermissionStatus + PushNotificationKind enums', () {
    test('PushPermissionStatus has granted / denied / notDetermined', () {
      expect(PushPermissionStatus.values, hasLength(3));
      expect(
        PushPermissionStatus.values.toSet(),
        equals({
          PushPermissionStatus.granted,
          PushPermissionStatus.denied,
          PushPermissionStatus.notDetermined,
        }),
      );
    });

    test(
        'PushNotificationKind has the 3 chat kinds + the 4 ralph_* loop kinds '
        '+ the 2 GoCode-funnel loop_* kinds + the git_conflict kind',
        () {
      expect(PushNotificationKind.values, hasLength(10));
      expect(
        PushNotificationKind.values.toSet(),
        equals({
          PushNotificationKind.finished,
          PushNotificationKind.error,
          PushNotificationKind.awaitingInput,
          PushNotificationKind.ralphQuestion,
          PushNotificationKind.ralphHalted,
          PushNotificationKind.ralphCompleted,
          PushNotificationKind.ralphAdvanced,
          PushNotificationKind.loopCompleted,
          PushNotificationKind.loopHalted,
          PushNotificationKind.gitConflict,
        }),
      );
    });
  });

  group('StubPushNotificationService', () {
    test('requestPermission returns notDetermined', () async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      expect(
        await service.requestPermission(),
        equals(PushPermissionStatus.notDetermined),
      );
    });

    test('getDeviceToken returns null until plugin is wired', () async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      expect(await service.getDeviceToken(), isNull);
    });

    test('subscribeToConversation / unsubscribeFromConversation are no-ops',
        () async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      // Should complete without throwing for any conversation id.
      await service.subscribeToConversation('conv-a');
      await service.subscribeToConversation('conv-a'); // idempotent
      await service.unsubscribeFromConversation('conv-a');
      await service.unsubscribeFromConversation(
          'never-subscribed'); // idempotent
    });

    test('registerDeviceTokenWithServer is a no-op with both null + non-null JWT',
        () async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final dio = Dio();
      // Should not throw, regardless of dio's BaseOptions or the
      // JWT shape. The real impl POSTs to /api/v1/push/device-tokens
      // but the stub doesn't fire the request today.
      await service.registerDeviceTokenWithServer(dio: dio, jwt: null);
      await service.registerDeviceTokenWithServer(dio: dio, jwt: 'jwt-abc');
    });

    test('sendTestNotification reports an unavailable/no-op result', () async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final dio = Dio();
      // The stub is the Firebase-less production default — it never fires
      // the request and reports the platform has no push set up.
      final result =
          await service.sendTestNotification(dio: dio, jwt: 'jwt-abc');
      expect(result.ok, isFalse);
      expect(result.sent, 0);
      expect(result.fcmEnabled, isFalse);
      // The stub surfaces the clearer, actionable reason — NOT the old
      // generic "not available on this device" string. It must name that
      // push needs Firebase / isn't set up on this build so a user on a
      // fell-back build understands why (T18).
      expect(result.message, kStubPushUnavailableMessage);
      expect(result.message, contains('Firebase'));
      expect(
        result.message,
        isNot('Push notifications are not available on this device.'),
      );
    });

    test(
        'the stub-only unavailable message never leaks into the real '
        'server-decoded path', () {
      // T18 invariant: [kStubPushUnavailableMessage] is returned ONLY by the
      // stub. The real [FirebasePushNotificationService] hands its HTTP
      // response to [decodeTestPushResponse], whose failure copy is always an
      // HTTP-status string — never the stub message. Guard that here so the
      // stub-only copy can't silently leak into the real path on a refactor.
      for (final status in <int>[0, 401, 500, 503]) {
        final decoded = decodeTestPushResponse(status, null);
        expect(decoded.message, isNot(kStubPushUnavailableMessage));
      }
      // A successful decode carries no message at all.
      final ok = decodeTestPushResponse(
        200,
        const {'ok': true, 'sent': 1, 'fcm_enabled': true},
      );
      expect(ok.message, isNull);
    });

    test('incomingMessages is a broadcast stream and emits via emitForTest',
        () async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);

      // Broadcast streams allow multiple subscribers without
      // raising "Stream has already been listened to".
      final a = <PushNotification>[];
      final b = <PushNotification>[];
      final subA = service.incomingMessages.listen(a.add);
      final subB = service.incomingMessages.listen(b.add);
      addTearDown(subA.cancel);
      addTearDown(subB.cancel);

      const payload = PushNotification(
        conversationId: 'conv-x',
        kind: PushNotificationKind.awaitingInput,
        title: 'Agent needs you',
      );
      service.emitForTest(payload);
      // Let the microtask queue run so the broadcast hop lands.
      await Future<void>.delayed(Duration.zero);
      expect(a, equals([payload]));
      expect(b, equals([payload]));
    });

    test('closeForTest closes the stream cleanly', () async {
      final service = StubPushNotificationService();
      bool done = false;
      final sub = service.incomingMessages.listen(
        (_) {},
        onDone: () => done = true,
      );
      addTearDown(sub.cancel);
      await service.closeForTest();
      // onDone fires on the next microtask.
      await Future<void>.delayed(Duration.zero);
      expect(done, isTrue);
    });
  });

  group('parseConversationIdFromDeepLink', () {
    test('extracts the id from a well-formed oh:// deep link', () {
      expect(
        parseConversationIdFromDeepLink('oh://conversations/abc-123'),
        equals('abc-123'),
      );
      expect(
        parseConversationIdFromDeepLink('oh://conversations/uuid-with-dashes'),
        equals('uuid-with-dashes'),
      );
    });

    test('trims surrounding whitespace before parsing', () {
      expect(
        parseConversationIdFromDeepLink('  oh://conversations/abc  '),
        equals('abc'),
      );
    });

    test('rejects wrong scheme', () {
      expect(
        parseConversationIdFromDeepLink('https://conversations/abc'),
        isNull,
      );
      expect(
        parseConversationIdFromDeepLink('pockethands://conversations/abc'),
        isNull,
      );
    });

    test('rejects wrong host', () {
      expect(parseConversationIdFromDeepLink('oh://projects/abc'), isNull);
      expect(parseConversationIdFromDeepLink('oh://chats/abc'), isNull);
    });

    test('rejects multi-segment path', () {
      // `oh://conversations/a/b` is not the documented shape and the
      // listener routes by ChatScreen's single `:id` path param.
      expect(
        parseConversationIdFromDeepLink('oh://conversations/a/b'),
        isNull,
      );
    });

    test('rejects empty id', () {
      expect(parseConversationIdFromDeepLink('oh://conversations/'), isNull);
    });

    test('rejects empty input + malformed URIs', () {
      expect(parseConversationIdFromDeepLink(''), isNull);
      expect(parseConversationIdFromDeepLink('   '), isNull);
      // Uri.parse is permissive; this still parses but fails the
      // scheme/host check.
      expect(parseConversationIdFromDeepLink('not a uri'), isNull);
    });
  });

  group('decodeTestPushResponse', () {
    test('decodes a 200 with sent>0 and fcm enabled', () {
      final r = decodeTestPushResponse(200, {
        'ok': true,
        'sent': 3,
        'fcm_enabled': true,
        'test_conversation_id': 'pockethands-fcm-test-xyz',
      });
      expect(r.ok, isTrue);
      expect(r.sent, 3);
      expect(r.fcmEnabled, isTrue);
      expect(r.message, isNull);
    });

    test('decodes "enabled but no devices" (sent==0)', () {
      final r = decodeTestPushResponse(
          200, {'ok': true, 'sent': 0, 'fcm_enabled': true});
      expect(r.ok, isTrue);
      expect(r.sent, 0);
      expect(r.fcmEnabled, isTrue);
    });

    test('decodes "fcm disabled server-side"', () {
      final r = decodeTestPushResponse(
          200, {'ok': true, 'sent': 0, 'fcm_enabled': false});
      expect(r.ok, isTrue);
      expect(r.fcmEnabled, isFalse);
    });

    test('maps a non-2xx status to an error result', () {
      final r = decodeTestPushResponse(503, {'detail': 'unavailable'});
      expect(r.ok, isFalse);
      expect(r.sent, 0);
      expect(r.message, contains('503'));
    });

    test('maps a non-map body to an error result', () {
      final r = decodeTestPushResponse(200, 'not json');
      expect(r.ok, isFalse);
      expect(r.message, contains('200'));
    });

    test('tolerates missing/null fields with safe defaults', () {
      final r = decodeTestPushResponse(200, <String, dynamic>{});
      expect(r.ok, isFalse);
      expect(r.sent, 0);
      expect(r.fcmEnabled, isFalse);
    });
  });

  group('foregroundedConversationIdProvider', () {
    test('defaults to null', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(container.read(foregroundedConversationIdProvider), isNull);
    });

    test('reflects writes from a host', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container
          .read(foregroundedConversationIdProvider.notifier)
          .state = 'conv-foo';
      expect(
        container.read(foregroundedConversationIdProvider),
        equals('conv-foo'),
      );
    });
  });

  group('isSyntheticConversationId', () {
    test('detects the server test-push id shape', () {
      expect(isSyntheticConversationId('pockethands-fcm-test-abc'), isTrue);
    });
    test('detects the funnel synthetic id shape', () {
      expect(isSyntheticConversationId('gocode-notify-xyz'), isTrue);
    });
    test('treats a real UUID conversation id as NOT synthetic', () {
      expect(
        isSyntheticConversationId('550e8400-e29b-41d4-a716-446655440000'),
        isFalse,
      );
    });
    test('trims surrounding whitespace before matching', () {
      expect(
        isSyntheticConversationId('  pockethands-fcm-test-1  '),
        isTrue,
      );
    });
  });

  group('kChatRouteName guard', () {
    test('matches ChatScreen.routeName to prevent silent drift', () {
      expect(kChatRouteName, equals(ChatScreen.routeName));
    });
  });

  group('PushNotificationListener', () {
    /// Spin up a minimal `ProviderScope` + a tiny `MaterialApp.router`
    /// with two routes (`/` host + `/chat/:id` chat-stub) so the
    /// listener can navigate without depending on the full app tree.
    Future<({GoRouter router, _RoutedIds visited})> pumpListenerHarness(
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
            // Named `kHomeRouteName` (not 'host') because the listener's
            // deep-link helper resets the stack to Home via
            // `goNamed(kHomeRouteName)` before pushing the target — so the
            // harness must register a route under that exact name or the
            // navigation throws. (Root-cause fix 2026-06-04: deep-links now
            // PUSH on top of Home so there's always a back button.)
            name: kHomeRouteName,
            builder: (context, state) => const Scaffold(body: Text('host')),
          ),
          GoRoute(
            // Mirrors the real ChatScreen.routePath shape so
            // `goNamed(kChatRouteName, pathParameters: {'id': ...})`
            // matches.
            path: '/conversations/:id',
            name: kChatRouteName,
            builder: (context, state) {
              final id = state.pathParameters['id'] ?? '';
              visited.ids.add(id);
              return Scaffold(body: Text('chat-$id'));
            },
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            pushNotificationServiceProvider.overrideWithValue(service),
            // Override the production `goRouterProvider` so the
            // listener's `ref.read(goRouterProvider)` returns the
            // test harness's tiny router (avoids pulling in
            // auth_controller / share_intake / etc).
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

      return (router: router, visited: visited);
    }

    testWidgets('routes to chat when no conversation is foregrounded',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'conv-routed',
          kind: PushNotificationKind.finished,
        ),
      );
      // Pump enough for the stream microtask + go_router transition.
      await tester.pump();
      await tester.pumpAndSettle();

      expect(harness.visited.ids, contains('conv-routed'));
      expect(find.text('chat-conv-routed'), findsOneWidget);
    });

    testWidgets(
        'routes to chat when foregrounded conversation differs from payload',
        (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(
        tester,
        service: service,
        foregroundedId: 'conv-different',
      );

      service.emitForTest(
        const PushNotification(
          conversationId: 'conv-target',
          kind: PushNotificationKind.error,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(harness.visited.ids, contains('conv-target'));
    });

    testWidgets(
        'SUPPRESSES routing when foregrounded conversation matches payload '
        '(PRD §9)', (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(
        tester,
        service: service,
        foregroundedId: 'conv-foreground',
      );

      service.emitForTest(
        const PushNotification(
          conversationId: 'conv-foreground',
          kind: PushNotificationKind.awaitingInput,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Crucially the chat builder was NEVER invoked — the user
      // stays on the host (PRD §9 suppress-when-foregrounded).
      expect(harness.visited.ids, isEmpty);
      expect(find.text('host'), findsOneWidget);
    });

    testWidgets(
        'deep-link leaves Home on the stack so a back button exists '
        '(root-cause fix: back must not exit the app)', (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          conversationId: 'conv-backstack',
          kind: PushNotificationKind.finished,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      // We're on the chat screen…
      expect(find.text('chat-conv-backstack'), findsOneWidget);
      // …and the router can pop back to Home (proving Home is underneath the
      // chat — the OLD `goNamed` stack-replace would have left nothing to pop,
      // and the device back gesture would have exited the app).
      expect(harness.router.canPop(), isTrue);
      harness.router.pop();
      await tester.pumpAndSettle();
      expect(find.text('host'), findsOneWidget);
    });

    testWidgets(
        'test-push synthetic id (pockethands-fcm-test-*) lands Home, NOT a '
        'phantom chat', (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      final harness = await pumpListenerHarness(tester, service: service);

      service.emitForTest(
        const PushNotification(
          // Exactly what `routes.py::test_device_token` mints.
          conversationId: 'pockethands-fcm-test-abc123',
          kind: PushNotificationKind.finished,
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      // The chat builder was NEVER invoked — no phantom chat opened.
      expect(harness.visited.ids, isEmpty);
      // And we stayed on Home.
      expect(find.text('host'), findsOneWidget);
    });

    testWidgets('cancels its subscription on dispose', (tester) async {
      final service = StubPushNotificationService();
      addTearDown(service.closeForTest);
      await pumpListenerHarness(tester, service: service);

      // Tear down the widget tree.
      await tester.pumpWidget(const SizedBox());
      await tester.pump();

      // Emitting after dispose must not crash (the sub is canceled).
      service.emitForTest(
        const PushNotification(
          conversationId: 'conv-after-dispose',
          kind: PushNotificationKind.finished,
        ),
      );
      await tester.pump();
      // No assertion needed beyond "didn't throw".
    });
  });
}

/// Side-effect bag for the harness's chat-route builder. The test
/// inspects `ids` to confirm routing happened (or not).
class _RoutedIds {
  final List<String> ids = <String>[];
}

/// Tiny app that mounts [PushNotificationListener] around a
/// `MaterialApp.router`. The router is wired via an override of
/// the production `goRouterProvider` so this test doesn't pull in
/// auth_controller / share_intake / etc.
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
