// Phase 7 push-lifecycle tests (tracker line: "Flutter tests: sign-in
// triggers token registration (mock service); opening a conversation
// subscribes its topic; permission-denied-path widget test").
//
// These cover the three Phase 7 wiring points shipped in iters 065/066/067:
//   1. [FcmLifecycleCoordinator.onSignedIn] — sign-in asks for OS push
//      permission, surfaces the outcome, and registers the device token
//      with the live JWT; [onSignedOut] unregisters with the OUTGOING
//      JWT, but only if a prior sign-in actually registered.
//   2. [ChatScreen] — opening a conversation subscribes its per-conversation
//      FCM topic (`conversations.<id>`) and unsubscribes on close.
//   3. [PushPermissionBanner] — the denied-permission path renders the
//      "notifications are off" nudge; granted / never-asked collapse it;
//      "Enable" re-requests permission and "Not now" dismisses for the
//      session.
//
// All three use an in-memory [_RecordingPushService] fake injected via
// [pushNotificationServiceProvider] — no Firebase SDK, no platform
// plugins, no network (the chat harness uses a fake Dio adapter that
// returns an empty event backlog).

import 'dart:async';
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
import 'package:pockethands/services/fcm_lifecycle_coordinator.dart';
import 'package:pockethands/services/push_notification_service.dart';
import 'package:pockethands/services/push_permission_banner.dart';

/// Records every lifecycle call so the tests can assert the wiring
/// without a real Firebase SDK. Mirrors the `StubPushNotificationService`
/// contract but captures arguments instead of no-op'ing silently.
class _RecordingPushService implements PushNotificationService {
  _RecordingPushService({
    this.permissionResult = PushPermissionStatus.granted,
  });

  /// What [requestPermission] returns — flip to `denied` to drive the
  /// banner path.
  PushPermissionStatus permissionResult;

  int permissionRequests = 0;
  int tokenRefreshWired = 0;
  final List<String?> registerJwts = <String?>[];
  final List<String?> unregisterJwts = <String?>[];
  final List<String> subscribed = <String>[];
  final List<String> unsubscribed = <String>[];

  final StreamController<PushNotification> _controller =
      StreamController<PushNotification>.broadcast();

  @override
  Future<PushPermissionStatus> requestPermission() async {
    permissionRequests++;
    return permissionResult;
  }

  @override
  Future<String?> getDeviceToken() async => 'fake-device-token';

  @override
  Stream<PushNotification> get incomingMessages => _controller.stream;

  @override
  Future<void> subscribeToConversation(String conversationId) async {
    subscribed.add(conversationId);
  }

  @override
  Future<void> unsubscribeFromConversation(String conversationId) async {
    unsubscribed.add(conversationId);
  }

  @override
  Future<void> registerDeviceTokenWithServer({
    required Dio dio,
    required String? jwt,
  }) async {
    registerJwts.add(jwt);
  }

  @override
  Future<void> unregisterDeviceTokenFromServer({
    required Dio dio,
    required String? jwt,
  }) async {
    unregisterJwts.add(jwt);
  }

  @override
  StreamSubscription<String> wireTokenRefresh({
    required Dio Function() dioBuilder,
    required String? Function() jwtBuilder,
  }) {
    tokenRefreshWired++;
    return const Stream<String>.empty().listen((_) {});
  }

  @override
  Future<PushTestResult> sendTestNotification({
    required Dio dio,
    required String? jwt,
  }) async {
    return const PushTestResult(ok: true, sent: 1, fcmEnabled: true);
  }

  Future<void> dispose() => _controller.close();
}

/// Returns an empty event backlog for any request so [ChatScreen] can
/// mount + settle without touching the network.
class _EmptyEventsAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final bytes = utf8.encode(jsonEncode(const <Object>[]));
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

class _StubApiClient extends ApiClient {
  _StubApiClient();
  @override
  Future<PingResult> pingServer(String baseUrl) async =>
      const PingResult(ok: true, statusCode: 200);
}

class _StubGitHubOAuthService implements GitHubOAuthService {
  @override
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async =>
      const GitHubOAuthOutcome(kind: GitHubOAuthOutcomeKind.cancelled);
}

void main() {
  group('FcmLifecycleCoordinator (sign-in triggers token registration)', () {
    test(
        'onSignedIn requests permission, surfaces the outcome, and registers '
        'the live JWT', () async {
      final service =
          _RecordingPushService(permissionResult: PushPermissionStatus.granted);
      addTearDown(service.dispose);
      PushPermissionStatus? reported;
      final coordinator = FcmLifecycleCoordinator(
        service: service,
        dioBuilder: Dio.new,
        jwtBuilder: () => 'jwt-signed-in',
        onPermissionResult: (s) => reported = s,
      );
      addTearDown(coordinator.dispose);

      await coordinator.onSignedIn();

      // Gap #2 (PRD §6.3): the post-sign-in flow invokes all three FCM
      // wiring methods exactly once — requestPermission(),
      // registerDeviceTokenWithServer(), and wireTokenRefresh() — so the
      // phone token actually lands on the server.
      expect(service.permissionRequests, 1);
      expect(service.registerJwts, equals(<String?>['jwt-signed-in']));
      expect(service.tokenRefreshWired, 1);
      // Outcome routed to the banner sink.
      expect(reported, PushPermissionStatus.granted);

      // Idempotent: a second sign-in transition re-registers but does NOT
      // wire a second token-refresh listener (the first is still live).
      await coordinator.onSignedIn();
      expect(service.tokenRefreshWired, 1);
      expect(service.permissionRequests, 2);
    });

    test(
        'onSignedIn surfaces a DENIED permission to the banner sink and still '
        'registers', () async {
      final service =
          _RecordingPushService(permissionResult: PushPermissionStatus.denied);
      addTearDown(service.dispose);
      PushPermissionStatus? reported;
      final coordinator = FcmLifecycleCoordinator(
        service: service,
        dioBuilder: Dio.new,
        jwtBuilder: () => null,
        onPermissionResult: (s) => reported = s,
      );
      addTearDown(coordinator.dispose);

      await coordinator.onSignedIn();

      expect(reported, PushPermissionStatus.denied);
      // Null JWT is passed through verbatim (caller's responsibility).
      expect(service.registerJwts, equals(<String?>[null]));
    });

    test(
        'onSignedOut unregisters with the OUTGOING jwt — but only after a '
        'prior sign-in registered', () async {
      final service = _RecordingPushService();
      addTearDown(service.dispose);
      final coordinator = FcmLifecycleCoordinator(
        service: service,
        dioBuilder: Dio.new,
        jwtBuilder: () => 'live-jwt',
      );
      addTearDown(coordinator.dispose);

      // Sign-out with nothing registered yet must be a no-op (the device
      // was never registered, so there's nothing to forget).
      await coordinator.onSignedOut(jwt: 'outgoing-jwt');
      expect(service.unregisterJwts, isEmpty);

      // Now sign in (registers) then out — the outgoing JWT is forwarded.
      await coordinator.onSignedIn();
      await coordinator.onSignedOut(jwt: 'outgoing-jwt');
      expect(service.unregisterJwts, equals(<String?>['outgoing-jwt']));
    });
  });

  group('ChatScreen (opening a conversation subscribes its topic)', () {
    ProviderScope harness({
      required _RecordingPushService push,
      required AccountStore store,
      required Dio dio,
      required String conversationId,
    }) {
      return ProviderScope(
        overrides: [
          accountStoreProvider.overrideWithValue(store),
          apiClientProvider.overrideWithValue(_StubApiClient()),
          authenticatedDioProvider.overrideWithValue(dio),
          githubOAuthServiceProvider.overrideWithValue(_StubGitHubOAuthService()),
          // Long interval so only the initial poll fires during settle.
          chatEventsPollIntervalProvider.overrideWithValue(
            const Duration(days: 1),
          ),
          pushNotificationServiceProvider.overrideWithValue(push),
          goRouterProvider.overrideWith((ref) {
            return GoRouter(
              initialLocation: '/conversations/$conversationId',
              routes: [
                GoRoute(
                  path: ChatScreen.routePath,
                  name: ChatScreen.routeName,
                  builder: (context, state) =>
                      ChatScreen(conversationId: state.pathParameters['id'] ?? ''),
                ),
              ],
            );
          }),
        ],
        child: const GoCodeApp(),
      );
    }

    testWidgets(
        'subscribes the per-conversation FCM topic on open and unsubscribes '
        'on close', (tester) async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:42', jwt: 'jwt.x', login: 'octocat'),
      );
      final push = _RecordingPushService();
      addTearDown(push.dispose);
      final dio = Dio()..httpClientAdapter = _EmptyEventsAdapter();

      await tester.pumpWidget(harness(
        push: push,
        store: store,
        dio: dio,
        conversationId: 'conv-77',
      ));
      await tester.pumpAndSettle();

      // The post-frame callback in ChatScreen.initState subscribes the topic.
      expect(push.subscribed, contains('conv-77'));
      expect(push.unsubscribed, isEmpty);

      // Tearing the tree down disposes ChatScreen → mirror-unsubscribe.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      expect(push.unsubscribed, contains('conv-77'));
    });
  });

  group('PushPermissionBanner (permission-denied path)', () {
    Widget bannerHarness(
      _RecordingPushService push, {
      PushPermissionStatus? initial,
    }) {
      return ProviderScope(
        overrides: [
          pushNotificationServiceProvider.overrideWithValue(push),
          if (initial != null)
            pushPermissionStatusProvider.overrideWith((ref) => initial),
        ],
        child: const MaterialApp(
          home: Scaffold(body: PushPermissionBanner()),
        ),
      );
    }

    testWidgets('renders the off-copy banner when permission is DENIED',
        (tester) async {
      final push = _RecordingPushService();
      addTearDown(push.dispose);
      await tester.pumpWidget(
        bannerHarness(push, initial: PushPermissionStatus.denied),
      );
      await tester.pump();

      expect(find.byKey(PushPermissionBanner.bannerKey), findsOneWidget);
      expect(find.text(kPushPermissionDeniedBannerText), findsOneWidget);
    });

    testWidgets('collapses to nothing when permission is GRANTED',
        (tester) async {
      final push = _RecordingPushService();
      addTearDown(push.dispose);
      await tester.pumpWidget(
        bannerHarness(push, initial: PushPermissionStatus.granted),
      );
      await tester.pump();

      expect(find.byKey(PushPermissionBanner.bannerKey), findsNothing);
    });

    testWidgets('is hidden by default (permission never asked → null)',
        (tester) async {
      final push = _RecordingPushService();
      addTearDown(push.dispose);
      await tester.pumpWidget(bannerHarness(push));
      await tester.pump();

      expect(find.byKey(PushPermissionBanner.bannerKey), findsNothing);
    });

    testWidgets('tap "Enable" re-requests permission; granting self-dismisses',
        (tester) async {
      final push =
          _RecordingPushService(permissionResult: PushPermissionStatus.granted);
      addTearDown(push.dispose);
      await tester.pumpWidget(
        bannerHarness(push, initial: PushPermissionStatus.denied),
      );
      await tester.pump();
      expect(find.byKey(PushPermissionBanner.bannerKey), findsOneWidget);

      await tester.tap(find.byKey(PushPermissionBanner.enableKey));
      await tester.pumpAndSettle();

      // Re-requested exactly once; the granted result flips the banner off.
      expect(push.permissionRequests, 1);
      expect(find.byKey(PushPermissionBanner.bannerKey), findsNothing);
    });

    testWidgets('tap "Not now" dismisses for the session without re-requesting',
        (tester) async {
      final push = _RecordingPushService();
      addTearDown(push.dispose);
      await tester.pumpWidget(
        bannerHarness(push, initial: PushPermissionStatus.denied),
      );
      await tester.pump();

      await tester.tap(find.byKey(PushPermissionBanner.dismissKey));
      await tester.pumpAndSettle();

      expect(push.permissionRequests, 0);
      expect(find.byKey(PushPermissionBanner.bannerKey), findsNothing);
    });
  });
}
