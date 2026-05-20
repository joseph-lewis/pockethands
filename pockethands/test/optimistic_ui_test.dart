// Tests for the optimistic-UI behaviour of the chat composer
// (PRD §7.4, tracker line "Optimistic UI: user bubble appears
// instantly, then reconciles with the server event").
//
// What's covered:
//   - Tapping Send drops a user bubble into the chat list BEFORE
//     the next events poll has run, so the user never sees their
//     own message lag behind the round trip.
//   - The bubble carries the `isOptimistic` flag and renders with
//     reduced opacity so the user can tell it's pending.
//   - When the next events poll returns a server `kind=message` /
//     `role=user` event whose trimmed text matches, the optimistic
//     placeholder is dropped from state — no duplicate bubble.
//   - When the POST fails (4xx, 5xx, network), the optimistic
//     placeholder is revoked so a failed send doesn't leave a
//     ghost in the list.
//   - 401 (Unauthorized) also revokes the placeholder, since the
//     server never accepted the message.
//   - Sending the same text twice produces two optimistic rows
//     that each pair off against the two server events
//     one-for-one (no greedy collapse).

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
import 'package:pockethands/features/conversations/event.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/features/conversations/message_bubble.dart';

class _ScriptedReply {
  _ScriptedReply(this.statusCode, this.body);
  final int statusCode;
  final Object body;
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];

  /// Default reply per url-suffix.
  final Map<String, _ScriptedReply> _replies = <String, _ScriptedReply>{};

  /// Multi-shot reply queue per suffix (FIFO). When non-empty, takes
  /// precedence over the default reply for that suffix.
  final Map<String, List<_ScriptedReply>> _queue =
      <String, List<_ScriptedReply>>{};

  void on(String suffix, int statusCode, Object body) {
    _replies[suffix] = _ScriptedReply(statusCode, body);
  }

  void queue(String suffix, int statusCode, Object body) {
    _queue
        .putIfAbsent(suffix, () => <_ScriptedReply>[])
        .add(_ScriptedReply(statusCode, body));
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    // Drain a queued reply if one matches; otherwise fall back to
    // the default.
    _ScriptedReply? reply;
    for (final entry in _queue.entries) {
      if (options.uri.path.endsWith(entry.key) && entry.value.isNotEmpty) {
        reply = entry.value.removeAt(0);
        break;
      }
    }
    if (reply == null) {
      for (final entry in _replies.entries) {
        if (options.uri.path.endsWith(entry.key)) {
          reply = entry.value;
          break;
        }
      }
    }
    reply ??= _ScriptedReply(200, const <Object>[]);
    final bytes = utf8.encode(jsonEncode(reply.body));
    return ResponseBody.fromBytes(
      bytes,
      reply.statusCode,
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
  required String conversationId,
  Duration pollInterval = const Duration(days: 1),
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      chatEventsPollIntervalProvider.overrideWithValue(pollInterval),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: '/conversations/$conversationId',
          routes: [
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
    child: const PocketHandsApp(),
  );
}

void main() {
  group('ConversationEvent.optimisticUserMessage', () {
    test('builds a user message marked as optimistic', () {
      final e = ConversationEvent.optimisticUserMessage(
        id: 'optimistic-conv-0',
        text: 'hello',
      );
      expect(e.id, 'optimistic-conv-0');
      expect(e.kind, ConversationEventKind.message);
      expect(e.role, MessageRole.user);
      expect(e.text, 'hello');
      expect(e.isOptimistic, isTrue);
      expect(e.isRenderableMessage, isTrue);
    });

    test('non-optimistic events default isOptimistic=false', () {
      final e = ConversationEvent.fromJson({
        'id': 'evt-1',
        'kind': 'message',
        'role': 'user',
        'content': 'hello',
      });
      expect(e!.isOptimistic, isFalse);
    });
  });

  group('Optimistic-UI integration in ChatScreen + Composer', () {
    testWidgets(
        'tapping Send drops a faded user bubble before the server '
        'event arrives, then reconciles when the poll returns it',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // First poll: empty backlog. Second poll (triggered by Send's
      // refresh()): the server echoes the message back.
      adapter.queue('/events/search', 200, const <Object>[]);
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        {
          'id': 'srv-1',
          'kind': 'message',
          'role': 'user',
          'content': 'hello agent',
          'timestamp': '2024-01-02T03:04:05Z',
        },
      ]);
      adapter.on('/send-message', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // Empty state to start.
      expect(find.text('No messages yet'), findsOneWidget);

      // Type and tap Send — do NOT pumpAndSettle, we want to see the
      // optimistic bubble before the POST completes.
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'hello agent',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      // One pump frame so the optimistic state propagates.
      await tester.pump();

      // Exactly one MessageBubble is rendered and it carries our
      // text. We can't use `find.text` here because the composer's
      // TextField also contains the same string until the POST
      // completes and clears it.
      expect(find.byType(MessageBubble), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(MessageBubble),
          matching: find.text('hello agent'),
        ),
        findsOneWidget,
      );
      // The bubble is wrapped in an Opacity (the "pending" cue).
      final opacityFinder = find.descendant(
        of: find.byType(MessageBubble),
        matching: find.byType(Opacity),
      );
      expect(opacityFinder, findsWidgets,
          reason: 'optimistic bubbles should render faded');
      final opacity = tester.widgetList<Opacity>(opacityFinder).first;
      expect(opacity.opacity, lessThan(1.0),
          reason: 'optimistic bubbles should render faded');

      // Let the POST + refresh poll complete.
      await tester.pumpAndSettle();

      // After reconciliation: still exactly one MessageBubble with
      // "hello agent" (the optimistic one was dropped in favour of
      // the server's echoed event), and it no longer wraps an
      // Opacity (real bubbles render at full opacity).
      expect(find.byType(MessageBubble), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(MessageBubble),
          matching: find.text('hello agent'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(MessageBubble),
          matching: find.byType(Opacity),
        ),
        findsNothing,
        reason: 'reconciled (real) bubbles render at full opacity',
      );
    });

    testWidgets(
        'a 5xx send revokes the optimistic bubble so failed sends '
        "don't leave a ghost in the list", (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/send-message', 500, {'detail': 'kaboom'});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'will fail',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      // Optimistic bubble appears immediately.
      await tester.pump();
      expect(find.byType(MessageBubble), findsOneWidget,
          reason: 'optimistic bubble appears before the POST resolves');
      expect(
        find.descendant(
          of: find.byType(MessageBubble),
          matching: find.text('will fail'),
        ),
        findsOneWidget,
      );

      // Drain the POST → 500.
      await tester.pumpAndSettle();

      // The bubble is gone — the failed send did not echo back from
      // the server, so the placeholder was revoked.
      expect(find.byType(MessageBubble), findsNothing,
          reason: 'failed sends must not leave an optimistic ghost');
      // The error surfaces via the existing SnackBar path.
      expect(find.text('kaboom'), findsOneWidget);
    });

    testWidgets(
        'a 401 send revokes the optimistic bubble (no server echo to '
        'reconcile against)', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // First events poll succeeds so the screen renders with the
      // composer visible. Send returns 401.
      adapter.queue('/events/search', 200, const <Object>[]);
      adapter.on('/send-message', 401, const {});
      // Any later poll keeps returning empty so we don't accidentally
      // surface the unauthorized placeholder before we assert.
      adapter.on('/events/search', 200, const <Object>[]);

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'auth gone',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pump();
      // Optimistic bubble visible before await resolves.
      expect(find.byType(MessageBubble), findsOneWidget,
          reason: 'optimistic bubble appears the moment Send is tapped');
      expect(
        find.descendant(
          of: find.byType(MessageBubble),
          matching: find.text('auth gone'),
        ),
        findsOneWidget,
      );

      await tester.pumpAndSettle();

      // The 401 path revokes the optimistic bubble.
      expect(find.byType(MessageBubble), findsNothing,
          reason: '401 sends must revoke the optimistic bubble');
    });

    testWidgets(
        'sending the same text twice produces two bubbles that pair off '
        'against two server events one-for-one', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // Initial poll: empty. Subsequent polls: progressively fuller
      // backlog.
      adapter.queue('/events/search', 200, const <Object>[]);
      // After first Send + refresh: server has one echoed event.
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        {
          'id': 'srv-1',
          'kind': 'message',
          'role': 'user',
          'content': 'ping',
          'timestamp': '2024-01-02T03:04:05Z',
        },
      ]);
      // After second Send + refresh: server has both echoed events.
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        {
          'id': 'srv-1',
          'kind': 'message',
          'role': 'user',
          'content': 'ping',
          'timestamp': '2024-01-02T03:04:05Z',
        },
        {
          'id': 'srv-2',
          'kind': 'message',
          'role': 'user',
          'content': 'ping',
          'timestamp': '2024-01-02T03:04:06Z',
        },
      ]);
      adapter.on('/send-message', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // Send "ping" twice.
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'ping',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'ping',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // After both reconcile against srv-1 + srv-2, we end up with
      // exactly two "ping" bubbles — no duplication, no missing rows.
      expect(find.byType(MessageBubble), findsNWidgets(2));
      expect(
        find.descendant(
          of: find.byType(MessageBubble),
          matching: find.text('ping'),
        ),
        findsNWidgets(2),
      );
    });
  });
}
