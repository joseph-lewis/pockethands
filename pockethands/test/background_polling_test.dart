// Tests for the M5 background polling service.
//
// Covers (PRD §7.4 "Background polling: When the app is backgrounded
// with a running conversation, a lightweight isolate polls every 30s
// and shows a notification when status changes to `awaiting_input` or
// `error` or when the agent stops with new content"):
//
//   1. The poller stays IDLE when the app is foregrounded — even if
//      a running chat is present (the foreground screens cover that
//      ground; doubling up would burn battery).
//   2. The poller stays IDLE when no chat is running, even after
//      backgrounding (the "only when there's a running chat" half of
//      the tracker line).
//   3. The poller STARTS when both conditions hold (backgrounded +
//      running chat) and STOPS again when either flips back.
//   4. Status transitions fire the NotificationSink:
//        - running → awaiting_user_input → awaitingInput notification
//        - running → error → error notification
//        - running → (no longer in live set) → stopped notification
//   5. Stable statuses (running across consecutive polls) do NOT
//      re-fire notifications.
//   6. An unauthorized poll result is silently absorbed — no spurious
//      "stopped" notifications get fired just because the JWT
//      expired mid-poll.
//   7. Switching the active account wipes the known-status map (no
//      cross-account leak — PRD §3.6 isolation invariant).

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/auth_controller.dart';
import 'package:pockethands/services/background_polling.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter({this.statusCode = 200, this.body = const <Object>[]});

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

class _RecordingSink implements NotificationSink {
  final List<BackgroundNotification> fired = <BackgroundNotification>[];
  @override
  Future<void> fire(BackgroundNotification n) async {
    fired.add(n);
  }
}

Dio _fakeDio(_FakeAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

Future<void> _seedAccount(InMemoryAccountStore store) async {
  await store.upsert(
    const Account(
      userId: 'github:42',
      jwt: 'jwt.payload.sig',
      login: 'octocat',
    ),
  );
}

ProviderContainer _container({
  required _FakeAdapter adapter,
  required InMemoryAccountStore store,
  _RecordingSink? sink,
}) {
  final container = ProviderContainer(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      notificationSinkProvider.overrideWithValue(sink ?? _RecordingSink()),
      backgroundPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
    ],
  );
  // Resolve the auth controller (loads the active account from the
  // store). Some tests assert against the active-account snapshot so
  // we want this future to have settled before we drive the poller.
  addTearDown(container.dispose);
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BackgroundChatPolling gate', () {
    test('stays idle while foregrounded even with a running chat',
        (() async {
      final adapter = _FakeAdapter();
      final store = InMemoryAccountStore();
      await _seedAccount(store);
      final container = _container(adapter: adapter, store: store);
      // Resolve initial auth state.
      await container.read(authControllerProvider.future);

      final notifier =
          container.read(backgroundChatPollingProvider.notifier);
      notifier.setHasRunningChat(true);
      // Lifecycle stays at `resumed` (the default). The poller must
      // not have scheduled a timer.
      expect(container.read(backgroundChatPollingProvider).isPolling, isFalse);
      // The poller fired no poll requests. (The boot-time JWT validation
      // probe from T-FR-2 hits /api/v1/web-client/config — a different
      // path — so we filter for the poll endpoint specifically.)
      expect(
        adapter.requests
            .where((r) => r.uri.path == '/api/v1/app-conversations/search'),
        isEmpty,
      );
    }));

    test('stays idle while backgrounded but with no running chat',
        (() async {
      final adapter = _FakeAdapter();
      final store = InMemoryAccountStore();
      await _seedAccount(store);
      final container = _container(adapter: adapter, store: store);
      await container.read(authControllerProvider.future);

      container.read(appLifecycleStateProvider.notifier).state =
          AppLifecycleState.paused;
      // Pump the microtask queue so the lifecycle listener runs.
      await Future<void>.value();
      expect(container.read(backgroundChatPollingProvider).isPolling, isFalse);
      // No poll requests fired (see note above re: the T-FR-2 boot probe
      // on /api/v1/web-client/config, which we filter out here).
      expect(
        adapter.requests
            .where((r) => r.uri.path == '/api/v1/app-conversations/search'),
        isEmpty,
      );
    }));

    test('starts polling when both conditions hold and stops when either flips',
        (() async {
      final adapter = _FakeAdapter();
      final store = InMemoryAccountStore();
      await _seedAccount(store);
      final container = _container(adapter: adapter, store: store);
      await container.read(authControllerProvider.future);

      final notifier =
          container.read(backgroundChatPollingProvider.notifier);
      // Background the app.
      container.read(appLifecycleStateProvider.notifier).state =
          AppLifecycleState.paused;
      // Tell the poller there's a running chat. This schedules the
      // first poll on a microtask; we drive it deterministically via
      // pollNow() so we don't race the microtask queue.
      notifier.setHasRunningChat(true);
      expect(container.read(backgroundChatPollingProvider).isPolling, isTrue);

      await notifier.pollNow();
      expect(
        adapter.requests.where(
          (r) => r.uri.path == '/api/v1/app-conversations/search',
        ),
        isNotEmpty,
      );

      // Foreground the app → timer should cancel.
      container.read(appLifecycleStateProvider.notifier).state =
          AppLifecycleState.resumed;
      expect(container.read(backgroundChatPollingProvider).isPolling, isFalse);

      // Background again → timer resumes; clear hasRunning → stops.
      container.read(appLifecycleStateProvider.notifier).state =
          AppLifecycleState.paused;
      expect(container.read(backgroundChatPollingProvider).isPolling, isTrue);
      notifier.setHasRunningChat(false);
      expect(container.read(backgroundChatPollingProvider).isPolling, isFalse);
    }));
  });

  group('BackgroundChatPolling transitions', () {
    test('running → awaiting_user_input fires an awaitingInput notification',
        (() async {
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
      final store = InMemoryAccountStore();
      await _seedAccount(store);
      final sink = _RecordingSink();
      final container =
          _container(adapter: adapter, store: store, sink: sink);
      await container.read(authControllerProvider.future);

      // Background + has running chat → schedule + run first poll.
      container.read(appLifecycleStateProvider.notifier).state =
          AppLifecycleState.paused;
      final notifier =
          container.read(backgroundChatPollingProvider.notifier);
      notifier.setHasRunningChat(true);
      await notifier.pollNow();
      // First poll sees `running` for the first time — no transition
      // notification yet (the chat *just appeared* in our window).
      expect(sink.fired, isEmpty);

      // Server reports the same chat now awaiting input.
      adapter.reply(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'conv-1',
            'title': 'Refactor login',
            'status': 'awaiting_user_input',
            'selected_repository': 'octocat/Hello-World',
          },
        ],
      );
      await notifier.pollNow();
      expect(sink.fired, hasLength(1));
      expect(sink.fired.single.conversationId, 'conv-1');
      expect(sink.fired.single.kind,
          BackgroundNotificationKind.awaitingInput);
      expect(sink.fired.single.title, 'Refactor login');
      expect(sink.fired.single.selectedRepository, 'octocat/Hello-World');
    }));

    test('running → error fires an error notification', (() async {
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'conv-2',
            'title': 'Add password reset',
            'status': 'running',
          },
        ],
      );
      final store = InMemoryAccountStore();
      await _seedAccount(store);
      final sink = _RecordingSink();
      final container =
          _container(adapter: adapter, store: store, sink: sink);
      await container.read(authControllerProvider.future);
      container.read(appLifecycleStateProvider.notifier).state =
          AppLifecycleState.paused;
      final notifier =
          container.read(backgroundChatPollingProvider.notifier);
      notifier.setHasRunningChat(true);
      await notifier.pollNow();
      adapter.reply(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'conv-2',
            'title': 'Add password reset',
            'status': 'error',
          },
        ],
      );
      await notifier.pollNow();
      expect(sink.fired, hasLength(1));
      expect(sink.fired.single.kind, BackgroundNotificationKind.error);
    }));

    test('a previously running chat that disappears fires a stopped notification',
        (() async {
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'conv-3',
            'title': 'Migrate to drift',
            'status': 'running',
          },
        ],
      );
      final store = InMemoryAccountStore();
      await _seedAccount(store);
      final sink = _RecordingSink();
      final container =
          _container(adapter: adapter, store: store, sink: sink);
      await container.read(authControllerProvider.future);
      container.read(appLifecycleStateProvider.notifier).state =
          AppLifecycleState.paused;
      final notifier =
          container.read(backgroundChatPollingProvider.notifier);
      notifier.setHasRunningChat(true);
      await notifier.pollNow();
      // The chat finished and dropped off the running list.
      adapter.reply(statusCode: 200, body: const <Object>[]);
      await notifier.pollNow();
      expect(sink.fired, hasLength(1));
      expect(sink.fired.single.kind, BackgroundNotificationKind.stopped);
      expect(sink.fired.single.conversationId, 'conv-3');
    }));

    test('stable running status across polls does not re-fire notifications',
        (() async {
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
      final store = InMemoryAccountStore();
      await _seedAccount(store);
      final sink = _RecordingSink();
      final container =
          _container(adapter: adapter, store: store, sink: sink);
      await container.read(authControllerProvider.future);
      container.read(appLifecycleStateProvider.notifier).state =
          AppLifecycleState.paused;
      final notifier =
          container.read(backgroundChatPollingProvider.notifier);
      notifier.setHasRunningChat(true);
      await notifier.pollNow();
      await notifier.pollNow();
      await notifier.pollNow();
      expect(sink.fired, isEmpty);
    }));

    test('awaiting_user_input → awaiting_user_input does not refire',
        (() async {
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
      final store = InMemoryAccountStore();
      await _seedAccount(store);
      final sink = _RecordingSink();
      final container =
          _container(adapter: adapter, store: store, sink: sink);
      await container.read(authControllerProvider.future);
      container.read(appLifecycleStateProvider.notifier).state =
          AppLifecycleState.paused;
      final notifier =
          container.read(backgroundChatPollingProvider.notifier);
      notifier.setHasRunningChat(true);
      await notifier.pollNow();
      adapter.reply(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'conv-1',
            'title': 'Refactor login',
            'status': 'awaiting_user_input',
          },
        ],
      );
      await notifier.pollNow();
      await notifier.pollNow();
      expect(sink.fired, hasLength(1));
      expect(sink.fired.single.kind,
          BackgroundNotificationKind.awaitingInput);
    }));
  });

  group('BackgroundChatPolling resilience', () {
    test('an unauthorized poll is silently absorbed — no stopped fired',
        (() async {
      // First poll sees the chat running and adds it to the known map.
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {'id': 'conv-1', 'title': 'X', 'status': 'running'},
        ],
      );
      final store = InMemoryAccountStore();
      await _seedAccount(store);
      final sink = _RecordingSink();
      final container =
          _container(adapter: adapter, store: store, sink: sink);
      await container.read(authControllerProvider.future);
      container.read(appLifecycleStateProvider.notifier).state =
          AppLifecycleState.paused;
      final notifier =
          container.read(backgroundChatPollingProvider.notifier);
      notifier.setHasRunningChat(true);
      await notifier.pollNow();
      // Now the JWT expires server-side.
      adapter.reply(statusCode: 401, body: const {});
      await notifier.pollNow();
      // The poller must NOT have inferred "stopped" from the empty
      // unauthorized result — that would spam a notification for
      // every chat the user had open.
      expect(sink.fired, isEmpty);
    }));

    test('switching active accounts wipes the known-status map',
        (() async {
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {'id': 'conv-1', 'title': 'X', 'status': 'running'},
        ],
      );
      final store = InMemoryAccountStore();
      await _seedAccount(store);
      final sink = _RecordingSink();
      final container =
          _container(adapter: adapter, store: store, sink: sink);
      await container.read(authControllerProvider.future);
      container.read(appLifecycleStateProvider.notifier).state =
          AppLifecycleState.paused;
      final notifier =
          container.read(backgroundChatPollingProvider.notifier);
      notifier.setHasRunningChat(true);
      await notifier.pollNow();
      expect(
        container
            .read(backgroundChatPollingProvider)
            .knownStatuses
            .containsKey('conv-1'),
        isTrue,
      );

      // Sign in as a different account.
      await store.upsert(
        const Account(
          userId: 'github:99',
          jwt: 'other.jwt.sig',
          login: 'second',
        ),
      );
      await container.read(authControllerProvider.notifier).refresh();
      // The known map must have been wiped — `conv-1` belonged to the
      // previous user; it would generate a spurious "stopped"
      // notification next poll if we kept it.
      expect(
        container.read(backgroundChatPollingProvider).knownStatuses,
        isEmpty,
      );
    }));
  });
}
