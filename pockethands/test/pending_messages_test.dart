// Tests for the pending-messages queue UI + service (PRD §4.4,
// §7.4 — tracker line "Pending-messages queue UI (composer detects
// busy state, queues via `/pending-messages`)").
//
// What's covered:
//   - PendingMessagesService POSTs to the PRD §4.4 URL with the
//     documented body shape.
//   - 200 / 401 / 429 / 5xx / network failures all map to typed
//     results.
//   - Empty / missing-id / malformed base URL rejected before any
//     HTTP call.
//   - Composer routes to `/pending-messages` when the agent's
//     status is `running` (busy), keeps using `/send-message` when
//     idle / awaiting / paused / error / unknown.
//   - Tapping Send while busy:
//       * adds a pending chip to the PendingMessagesBar above the
//         composer,
//       * clears the composer field on 200,
//       * surfaces 429 + leaves the typed text intact.
//   - Pending chip reconciles out when the server echoes the
//     queued user-message in a later events poll.
//   - PendingMessagesBar shows the right "N queued" header text
//     (singular vs plural).
//   - Tapping the × on a chip removes it from local view.
//   - Local cap (kPendingMessagesLimit = 10) blocks the 11th
//     enqueue without an HTTP round-trip.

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
import 'package:pockethands/features/conversations/message_bubble.dart';
import 'package:pockethands/features/conversations/pending_messages_service.dart';

class _ScriptedReply {
  _ScriptedReply(this.statusCode, this.body);
  final int statusCode;
  final Object body;
}

class Uint8ListWrapper {
  const Uint8ListWrapper(this.bytes);
  final List<int> bytes;
  String get asString => utf8.decode(bytes);
  Object? get asJson => bytes.isEmpty ? null : jsonDecode(asString);
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<Uint8ListWrapper> bodies = <Uint8ListWrapper>[];

  final Map<String, _ScriptedReply> _replies = <String, _ScriptedReply>{};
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
    if (requestStream != null) {
      final chunks = <int>[];
      await for (final c in requestStream) {
        chunks.addAll(c);
      }
      bodies.add(Uint8ListWrapper(chunks));
    } else {
      bodies.add(const Uint8ListWrapper(<int>[]));
    }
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

/// Server event payload that flips the chat into the "running"
/// agent-state — used in widget tests to seed the busy condition
/// the composer must detect.
const Map<String, Object?> _runningStateEvent = {
  'id': 'state-1',
  'kind': 'agent_state_change',
  'agent_state': 'running',
  'timestamp': '2024-01-02T03:04:05Z',
};

const Map<String, Object?> _idleStateEvent = {
  'id': 'state-2',
  'kind': 'agent_state_change',
  'agent_state': 'finished',
  'timestamp': '2024-01-02T03:04:05Z',
};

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
    child: const GoCodeApp(),
  );
}

void main() {
  group('PendingMessagesService.enqueue', () {
    test('POSTs to /conversations/<id>/pending-messages with the PRD body',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/pending-messages', 200, {'ok': true});
      final service = PendingMessagesService(dio: _fakeDio(adapter));
      final r = await service.enqueue(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: 'queued line',
      );
      expect(r, isA<EnqueuePendingMessageOk>());
      expect(adapter.requests, hasLength(1));
      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path,
          '/api/v1/conversations/conv-1/pending-messages');
      final body = adapter.bodies.single.asJson as Map<String, dynamic>;
      expect(body['role'], 'user');
      // PRD §4.4 documents no `run` flag (that's a send-message only
      // field) — make sure we don't accidentally ship it.
      expect(body.containsKey('run'), isFalse,
          reason: 'pending-messages body must not carry `run`');
      final content = body['content'] as List<dynamic>;
      expect(content, hasLength(1));
      final part = content.single as Map<String, dynamic>;
      expect(part['type'], 'text');
      expect(part['text'], 'queued line');
    });

    test('trims the text before sending', () async {
      final adapter = _FakeAdapter();
      adapter.on('/pending-messages', 200, {'ok': true});
      final service = PendingMessagesService(dio: _fakeDio(adapter));
      await service.enqueue(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: '   padded  \n',
      );
      final body = adapter.bodies.single.asJson as Map<String, dynamic>;
      final content = body['content'] as List<dynamic>;
      expect((content.single as Map)['text'], 'padded');
    });

    test('rejects empty text without an HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = PendingMessagesService(dio: _fakeDio(adapter));
      final r = await service.enqueue(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: '   ',
      );
      expect(r, isA<EnqueuePendingMessageError>());
      expect(adapter.requests, isEmpty);
    });

    test('rejects empty conversation id without an HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = PendingMessagesService(dio: _fakeDio(adapter));
      final r = await service.enqueue(
        baseUrl: 'https://example.com',
        conversationId: '',
        text: 'hi',
      );
      expect(r, isA<EnqueuePendingMessageError>());
      expect(adapter.requests, isEmpty);
    });

    test('rejects malformed base URL without an HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = PendingMessagesService(dio: _fakeDio(adapter));
      final r = await service.enqueue(
        baseUrl: 'not a url',
        conversationId: 'conv-1',
        text: 'hi',
      );
      expect(r, isA<EnqueuePendingMessageError>());
      expect(adapter.requests, isEmpty);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/pending-messages', code, const {});
        final service = PendingMessagesService(dio: _fakeDio(adapter));
        final r = await service.enqueue(
          baseUrl: 'https://example.com',
          conversationId: 'conv-1',
          text: 'hi',
        );
        expect(r, isA<EnqueuePendingMessageUnauthorized>(),
            reason: 'status $code');
      }
    });

    test('maps 429 to Full with the server-supplied detail message',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/pending-messages', 429, {'detail': 'queue full'});
      final service = PendingMessagesService(dio: _fakeDio(adapter));
      final r = await service.enqueue(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: 'hi',
      );
      expect(r, isA<EnqueuePendingMessageFull>());
      expect((r as EnqueuePendingMessageFull).message, 'queue full');
    });

    test('maps 5xx to Error', () async {
      final adapter = _FakeAdapter();
      adapter.on('/pending-messages', 500, const {});
      final service = PendingMessagesService(dio: _fakeDio(adapter));
      final r = await service.enqueue(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: 'hi',
      );
      expect(r, isA<EnqueuePendingMessageError>());
      expect((r as EnqueuePendingMessageError).message, contains('500'));
    });
  });

  group('Composer routing (busy → /pending-messages)', () {
    testWidgets(
        'when agent is running, tapping Send POSTs to /pending-messages '
        '(not /send-message) and adds a chip to the PendingMessagesBar',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // First poll: a running state event so the composer detects
      // busy. Subsequent polls: empty (no echo yet — we want the
      // pending chip to stay on screen for the assertion).
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'queue me',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // /pending-messages was called exactly once.
      final pendingReqs = adapter.requests
          .where((r) => r.uri.path.contains('/pending-messages'))
          .toList();
      expect(pendingReqs, hasLength(1));
      expect(pendingReqs.single.method, 'POST');
      // /send-message was NOT called.
      final sendReqs = adapter.requests
          .where((r) => r.uri.path.contains('/send-message'))
          .toList();
      expect(sendReqs, isEmpty,
          reason: 'busy state must route the composer to /pending-messages, '
              'not /send-message');

      // The PendingMessagesBar is on screen with the right header.
      expect(find.byKey(const ValueKey('chat-pending-bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-pending-header')),
          findsOneWidget);
      expect(find.text('1 queued — agent is busy'), findsOneWidget);
      // Expand the slim count banner to reveal the chip list (PRD §2.3).
      await tester.tap(
          find.byKey(const ValueKey('chat-pending-banner-toggle')));
      await tester.pumpAndSettle();
      // The chip carries our text.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-pending-bar')),
          matching: find.text('queue me'),
        ),
        findsOneWidget,
      );
      // Composer field cleared.
      final tf = tester.widget<TextField>(
        find.byKey(const ValueKey('composer-text-field')),
      );
      expect(tf.controller!.text, isEmpty);
    });

    testWidgets(
        'when agent is idle the composer keeps using /send-message',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // First poll: a finished/idle state event. Subsequent polls
      // empty so the screen settles.
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _idleStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/send-message', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'hi',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // /send-message hit; /pending-messages NOT hit.
      expect(
        adapter.requests
            .where((r) => r.uri.path.contains('/send-message'))
            .length,
        1,
      );
      expect(
        adapter.requests
            .where((r) => r.uri.path.contains('/pending-messages'))
            .length,
        0,
      );
      // No pending bar.
      expect(find.byKey(const ValueKey('chat-pending-bar')), findsNothing);
    });

    testWidgets('429 from /pending-messages surfaces a SnackBar and '
        'preserves the typed text', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 429, {'detail': 'queue full'});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'overflow',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      expect(find.text('queue full'), findsOneWidget);
      // No pending chip stuck on screen.
      expect(find.byKey(const ValueKey('chat-pending-bar')), findsNothing);
      // The typed text stays so the user can retry.
      final tf = tester.widget<TextField>(
        find.byKey(const ValueKey('composer-text-field')),
      );
      expect(tf.controller!.text, 'overflow');
    });

    testWidgets(
        'pending chip reconciles out once the server echoes the message',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // 1) First poll: running state, no messages yet.
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      // 2) Refresh poll (triggered by composer.send completing):
      //    server has echoed the queued message back as a user msg.
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
        {
          'id': 'srv-1',
          'kind': 'message',
          'role': 'user',
          'content': 'queue me',
          'timestamp': '2024-01-02T03:04:06Z',
        },
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'queue me',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // After reconciliation: pending bar is gone, the message lives
      // in the main list as a real MessageBubble.
      expect(find.byKey(const ValueKey('chat-pending-bar')), findsNothing,
          reason: 'the pending chip must drop once the server echoes the '
              'queued user-message event');
      expect(find.byType(MessageBubble), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(MessageBubble),
          matching: find.text('queue me'),
        ),
        findsOneWidget,
      );
    });

    testWidgets(
        'tapping × on a pending chip removes it (T13c real delete)',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // Queue two messages so we can assert removal of one of them.
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'first',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'second',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // Header reads "2 queued — agent is busy".
      expect(find.text('2 queued — agent is busy'), findsOneWidget);

      // Expand the slim count banner to reveal the chips (PRD §2.3).
      await tester.tap(
          find.byKey(const ValueKey('chat-pending-banner-toggle')));
      await tester.pumpAndSettle();

      // Tap the × on the first chip. The chips share a tooltip we
      // can target with `find.byTooltip` — first match is the first
      // chip.
      final closeFinder = find.descendant(
        of: find.byKey(const ValueKey('chat-pending-bar')),
        matching: find.byTooltip('Delete from queue'),
      );
      expect(closeFinder, findsNWidgets(2));
      await tester.tap(closeFinder.first);
      await tester.pumpAndSettle();

      // Now only one chip and the header reflects it.
      expect(find.text('1 queued — agent is busy'), findsOneWidget);
    });

    testWidgets(
        'local cap blocks the 11th enqueue without an HTTP round-trip',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // Send 10 messages — all should hit the server.
      for (var i = 0; i < kPendingMessagesLimit; i++) {
        await tester.enterText(
          find.byKey(const ValueKey('composer-text-field')),
          'msg-$i',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('composer-send-button')));
        await tester.pumpAndSettle();
      }

      final beforeCap = adapter.requests
          .where((r) => r.uri.path.contains('/pending-messages'))
          .length;
      expect(beforeCap, kPendingMessagesLimit);

      // 11th attempt should NOT round-trip.
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'eleven',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      final afterCap = adapter.requests
          .where((r) => r.uri.path.contains('/pending-messages'))
          .length;
      expect(afterCap, beforeCap,
          reason: '11th enqueue must be refused locally without HTTP');
      // A "Queue is full" hint surfaces via SnackBar.
      expect(find.textContaining('Queue is full'), findsOneWidget);
      // The 11th typed text stays so the user can retry later.
      final tf = tester.widget<TextField>(
        find.byKey(const ValueKey('composer-text-field')),
      );
      expect(tf.controller!.text, 'eleven');
    });
  });

  // PRD §2.3 acceptance: "The banner remains visible and tappable while the
  // keyboard is open." The slim count banner is mounted in the chat body
  // Column directly ABOVE the Composer (which owns the viewInsets.bottom
  // padding), so the resizing Scaffold keeps it clear of the on-screen
  // keyboard. This locks that layout in — it fails if the banner is ever moved
  // below the Composer or into the keyboard-occluded region.
  group('queued banner keyboard-safety (PRD §2.3)', () {
    testWidgets(
        'the queued banner stays clear of the keyboard inset and remains '
        'tappable while the keyboard is open', (tester) async {
      // A tall surface with dpr 1 so the keyboard-inset math is in plain
      // logical pixels and there's ample vertical room (no flex overflow).
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // Queue a message so the slim count banner mounts above the composer.
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'queue me',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('chat-pending-banner-toggle')),
          findsOneWidget);

      // Simulate the on-screen keyboard by pushing a bottom view inset. The
      // banner is mounted ABOVE the Composer in the body Column, so the
      // resizing Scaffold must keep it clear of the keyboard region.
      const keyboardInset = 600.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboardInset);
      await tester.pumpAndSettle();

      final screenH =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      final bannerRect = tester.getRect(
        find.byKey(const ValueKey('chat-pending-banner-toggle')),
      );
      // The banner's bottom edge must sit at or above the top of the keyboard
      // inset — i.e. it is not hidden behind the keyboard.
      expect(
        bannerRect.bottom,
        lessThanOrEqualTo(screenH - keyboardInset + 1.0),
        reason: 'the queued banner must sit above the open keyboard, not '
            'behind it',
      );

      // Still tappable with the keyboard up: tapping expands the banner and
      // reveals the queued chip.
      await tester.tap(
          find.byKey(const ValueKey('chat-pending-banner-toggle')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-pending-bar')),
          matching: find.text('queue me'),
        ),
        findsOneWidget,
      );
    });
  });

  // PRD §2.3 / resolved O2: tapping the banner expands it upward. A single
  // queued message yields a small panel sized to its content; many messages
  // grow the panel until it hits the ~65%-of-screen cap, beyond which the
  // inner list scrolls. The expanded panel carries the key
  // 'chat-pending-expanded-panel' so we can measure its rendered height.
  group('queued banner expand sizing (PRD §2.3)', () {
    Future<void> queueMsg(WidgetTester tester, String text) async {
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        text,
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'one queued message expands to a small content-sized panel well '
        'under the cap', (tester) async {
      // A tall surface so the 65% cap is large (1300px) — a single short chip
      // must produce a panel much smaller than that, proving it sizes to
      // content rather than stretching to the cap.
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await queueMsg(tester, 'only one');
      await tester.tap(
          find.byKey(const ValueKey('chat-pending-banner-toggle')));
      await tester.pumpAndSettle();

      final panel = find.byKey(const ValueKey('chat-pending-expanded-panel'));
      expect(panel, findsOneWidget);
      final panelHeight = tester.getSize(panel).height;
      const cap = 2000 * 0.65;
      expect(panelHeight, lessThan(cap),
          reason: 'a single queued message must not stretch to the cap');
      expect(panelHeight, lessThan(200),
          reason: 'a single short chip should be a small panel');
    });

    testWidgets(
        'many queued messages grow the panel and it is capped at ~65% of '
        'the screen with a scrollable list', (tester) async {
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // One message first: small panel.
      await queueMsg(tester, 'first');
      await tester.tap(
          find.byKey(const ValueKey('chat-pending-banner-toggle')));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('chat-pending-expanded-panel'));
      final oneHeight = tester.getSize(panel).height;

      // Fill the queue up to the local cap (kPendingMessagesLimit = 10).
      for (var i = 1; i < 10; i++) {
        await queueMsg(tester, 'queued message number $i');
      }
      expect(find.text('10 queued — agent is busy'), findsOneWidget);
      await tester.pumpAndSettle();

      // The panel grows with the queue.
      final manyHeight = tester.getSize(panel).height;
      expect(manyHeight, greaterThan(oneHeight),
          reason: 'the expanded panel grows as more messages are queued');

      // The cap is wired: the ConstrainedBox limits the panel to ~65% of the
      // screen height, beyond which the inner list scrolls.
      const cap = 2000 * 0.65;
      final box = tester.widget<ConstrainedBox>(panel);
      expect(box.constraints.maxHeight, closeTo(cap, 0.5),
          reason: 'the expanded panel must be capped at ~65% of screen height');
      expect(manyHeight, lessThanOrEqualTo(cap + 1.0));

      // The expanded content is a real scroll view, so it scrolls once the
      // content exceeds the cap.
      expect(
        find.descendant(of: panel, matching: find.byType(Scrollable)),
        findsWidgets,
      );
    });
  });

  // PRD §2.3 acceptance: "Queuing another message while expanded appends it
  // live + increments the count." The banner keeps a stable ValueKey and stores
  // `_expanded` in its own State, while it watches `pending` reactively — so a
  // new enqueue made WHILE the panel is open must append a chip in place
  // (without re-tapping the toggle) and bump the header count. This locks that
  // in — it fails if the panel ever collapses on enqueue or the new row is not
  // rendered live.
  group('queued banner live-append while expanded (PRD §2.3)', () {
    Future<void> queueMsg(WidgetTester tester, String text) async {
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        text,
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'enqueuing while the panel is expanded appends the chip live and '
        'increments the count without re-tapping the toggle', (tester) async {
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // Queue one, then OPEN the panel.
      await queueMsg(tester, 'first');
      expect(find.text('1 queued — agent is busy'), findsOneWidget);
      await tester.tap(
          find.byKey(const ValueKey('chat-pending-banner-toggle')));
      await tester.pumpAndSettle();

      final panel = find.byKey(const ValueKey('chat-pending-expanded-panel'));
      expect(panel, findsOneWidget);
      // First chip is visible in the open panel.
      expect(
        find.descendant(of: panel, matching: find.text('first')),
        findsOneWidget,
      );

      // Enqueue a SECOND message while the panel is still open — DO NOT tap the
      // toggle again.
      await queueMsg(tester, 'second');

      // The panel stayed open (its key is still present, the arrow is still the
      // "expanded" down-chevron).
      expect(find.byKey(const ValueKey('chat-pending-expanded-panel')),
          findsOneWidget);
      // The count incremented live.
      expect(find.text('2 queued — agent is busy'), findsOneWidget);
      // BOTH chips are rendered in the expanded panel — the new one appended
      // live without re-expanding.
      final panelAfter =
          find.byKey(const ValueKey('chat-pending-expanded-panel'));
      expect(
        find.descendant(of: panelAfter, matching: find.text('first')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: panelAfter, matching: find.text('second')),
        findsOneWidget,
      );
    });
  });

  group('T13c pending queue mutations (edit + real delete)', () {
    Future<void> queueMsg(WidgetTester tester, String text) async {
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        text,
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();
    }

    testWidgets('tapping a chip opens the edit dialog and saves new text',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await queueMsg(tester, 'first');
      await queueMsg(tester, 'second');
      expect(find.text('2 queued — agent is busy'), findsOneWidget);

      // Expand the slim count banner to reveal the chips (PRD §2.3).
      await tester.tap(
          find.byKey(const ValueKey('chat-pending-banner-toggle')));
      await tester.pumpAndSettle();

      // Tap the first chip's text to open the edit dialog. Scope the
      // finder to the pending bar: the queued text now also renders as
      // an optimistic transcript bubble, so a bare find.text('first')
      // is ambiguous (chip preview + bubble).
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('chat-pending-bar')),
          matching: find.text('first'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-pending-edit-field')),
          findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('chat-pending-edit-field')),
        'first edited',
      );
      await tester.tap(find.byKey(const ValueKey('chat-pending-edit-save')));
      await tester.pumpAndSettle();

      // Chip now shows the edited text; old text is gone.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-pending-bar')),
          matching: find.text('first edited'),
        ),
        findsOneWidget,
      );
      // Old chip text is gone from the pending bar (the transcript bubble
      // for the queued turn is a separate widget and not asserted here).
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-pending-bar')),
          matching: find.text('first'),
        ),
        findsNothing,
      );
      // Still two queued (edit doesn't change the count).
      expect(find.text('2 queued — agent is busy'), findsOneWidget);
    });

    testWidgets(
        'tapping × re-syncs the server (DELETE + re-add survivors) so the '
        'deleted message is not delivered', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await queueMsg(tester, 'gone');
      await queueMsg(tester, 'stay');

      // Expand the slim count banner to reveal the chips (PRD §2.3).
      await tester.tap(
          find.byKey(const ValueKey('chat-pending-banner-toggle')));
      await tester.pumpAndSettle();

      final closeFinder = find.descendant(
        of: find.byKey(const ValueKey('chat-pending-bar')),
        matching: find.byTooltip('Delete from queue'),
      );
      await tester.tap(closeFinder.first);
      await tester.pumpAndSettle();

      // Local mirror: only 'stay' remains.
      expect(find.text('1 queued — agent is busy'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-pending-bar')),
          matching: find.text('gone'),
        ),
        findsNothing,
      );

      // Server re-sync: a DELETE on the collection fired...
      final deletes = adapter.requests
          .where((r) =>
              r.method == 'DELETE' &&
              r.uri.path.endsWith('/pending-messages'))
          .toList();
      expect(deletes, isNotEmpty,
          reason: 'real delete must clear the server queue');
      // ...and the survivor was re-added (POST after the DELETE).
      final lastDeleteIdx = adapter.requests.lastIndexWhere(
        (r) => r.method == 'DELETE',
      );
      final reAdds = adapter.bodies
          .asMap()
          .entries
          .where((e) =>
              e.key > lastDeleteIdx &&
              adapter.requests[e.key].method == 'POST');
      final reAddedTexts = reAdds
          .map((e) => ((e.value.asJson as Map)['content'] as List).first)
          .map((c) => (c as Map)['text'])
          .toList();
      expect(reAddedTexts, contains('stay'));
      expect(reAddedTexts, isNot(contains('gone')));
    });
  });

  // T-C9 follow-up (PRD §4.6): a prompt buffered to the offline outbox shows a
  // DISTINCT "⤴ queued offline" chip (not the normal "agent is busy" pending
  // look). We drive ChatEventsController.addPendingMessage directly so the test
  // exercises the bubble + bar rendering without the drift-backed outbox path
  // (avoids the runAsync/drift widget-test hazard called out in guardrails).
  group('T-C9 offline-queued chip label', () {
    ChatEventsController controllerOf(WidgetTester tester) {
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatScreen)),
      );
      return container.read(
        chatEventsControllerProvider('conv-1').notifier,
      );
    }

    testWidgets(
        'an offline-buffered pending row renders the "⤴ queued offline" '
        'label + offline header', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      controllerOf(tester).addPendingMessage('buffered while offline',
          isOffline: true);
      await tester.pump();

      // Distinct header + offline label + chip text are all on screen.
      expect(find.text('1 queued offline — will send on reconnect'),
          findsOneWidget);
      expect(find.text('1 queued — agent is busy'), findsNothing);
      // Expand the slim count banner to reveal the offline chip (PRD §2.3).
      await tester.tap(
          find.byKey(const ValueKey('chat-pending-banner-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-pending-offline-label-0')),
          findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-pending-bar')),
          matching: find.text('buffered while offline'),
        ),
        findsOneWidget,
      );
    });

    testWidgets(
        'a normal (online) pending row keeps the busy label and shows NO '
        'offline marker', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      controllerOf(tester).addPendingMessage('ordinary pending');
      await tester.pump();

      expect(find.text('1 queued — agent is busy'), findsOneWidget);
      expect(find.textContaining('queued offline'), findsNothing);
      expect(find.byKey(const ValueKey('chat-pending-offline-label-0')),
          findsNothing);
    });
  });

  // PRD §2.3 acceptance: "Offline-queued vs agent-busy-queued is
  // distinguishable in the header." The chip-label tests above prove the
  // per-row marker; this group locks the BANNER HEADER itself — the keyed
  // `chat-pending-header` Text plus its leading status icon (cloud_off for
  // offline vs schedule for busy) — so the collapsed banner alone tells the
  // two states apart without expanding. It also covers the MIXED queue (one
  // offline + one online) where the `pending.any(isOffline)` header semantics
  // must surface the offline wording so a buffered message is never hidden
  // behind a "busy" label. Fails if the header text/icon ever stops
  // reflecting the offline-vs-busy distinction.
  group('queued banner header distinguishes offline vs busy (PRD §2.3)', () {
    ChatEventsController controllerOf(WidgetTester tester) {
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatScreen)),
      );
      return container.read(
        chatEventsControllerProvider('conv-1').notifier,
      );
    }

    Text headerText(WidgetTester tester) => tester.widget<Text>(
          find.byKey(const ValueKey('chat-pending-header')),
        );

    testWidgets(
        'a busy (online) queue shows the busy header + schedule icon, no '
        'offline marker', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      controllerOf(tester).addPendingMessage('busy one');
      await tester.pump();

      // The keyed header itself carries the busy wording.
      expect(headerText(tester).data, '1 queued — agent is busy');
      // Busy → schedule glyph, never the offline cloud-off glyph.
      expect(find.byIcon(Icons.schedule), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off), findsNothing);
    });

    testWidgets(
        'an offline queue shows the offline header + cloud_off icon, no busy '
        'wording', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      controllerOf(tester).addPendingMessage('offline one', isOffline: true);
      await tester.pump();

      expect(
        headerText(tester).data,
        '1 queued offline — will send on reconnect',
      );
      // Offline → cloud-off glyph, never the busy schedule glyph.
      expect(find.byIcon(Icons.cloud_off), findsOneWidget);
      expect(find.byIcon(Icons.schedule), findsNothing);
    });

    testWidgets(
        'a MIXED queue (offline + online) surfaces the offline header so a '
        'buffered message is never hidden behind a busy label', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // One ordinary busy-queued row, one offline-buffered row.
      controllerOf(tester).addPendingMessage('busy row');
      controllerOf(tester).addPendingMessage('offline row', isOffline: true);
      await tester.pump();

      // `pending.any(isOffline)` wins: the header reflects the offline state
      // (with the plural count) rather than the busy wording.
      expect(
        headerText(tester).data,
        '2 queued offline — will send on reconnect',
      );
      expect(find.byIcon(Icons.cloud_off), findsOneWidget);
      expect(find.byIcon(Icons.schedule), findsNothing);
      expect(find.textContaining('agent is busy'), findsNothing);
    });
  });

  // PRD §2.3 acceptance: "Reorder / edit / delete of queued messages still
  // work from the expanded view." Edit + delete from the expanded panel are
  // exercised in the groups above; this locks in REORDER (the drag-handle
  // wiring) plus a single end-to-end pass that reorders, edits, then deletes
  // from the expanded panel — proving all three queue mutations remain
  // reachable once the slim banner is expanded. It fails if the expanded
  // panel's ReorderableListView is ever disconnected from
  // ChatEventsController.reorderPending or if the panel stops re-rendering the
  // queue after a mutation.
  group('queue reorder/edit/delete from the expanded view (PRD §2.3)', () {
    Future<void> queueMsg(WidgetTester tester, String text) async {
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        text,
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();
    }

    Future<void> expand(WidgetTester tester) async {
      await tester.tap(
          find.byKey(const ValueKey('chat-pending-banner-toggle')));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'reordering from the expanded panel updates the on-screen order and '
        're-syncs the server delivery order', (tester) async {
      // A tall surface so all three chips lay out without overflow.
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await queueMsg(tester, 'alpha');
      await queueMsg(tester, 'beta');
      await queueMsg(tester, 'gamma');
      expect(find.text('3 queued — agent is busy'), findsOneWidget);

      await expand(tester);
      final panel = find.byKey(const ValueKey('chat-pending-expanded-panel'));
      expect(panel, findsOneWidget);

      // Initial visual order is alpha → beta → gamma (top → bottom).
      // Scope to the panel: queued text also renders as a transcript
      // bubble, so a bare find.text is ambiguous.
      Finder chip(String t) =>
          find.descendant(of: panel, matching: find.text(t));
      expect(tester.getTopLeft(chip('alpha')).dy,
          lessThan(tester.getTopLeft(chip('beta')).dy));
      expect(tester.getTopLeft(chip('beta')).dy,
          lessThan(tester.getTopLeft(chip('gamma')).dy));

      // Drive the ReorderableListView's onReorder exactly as a drag would:
      // move the first chip (alpha, index 0) to the end. In the
      // ReorderableListView.onReorder convention newIndex is the pre-removal
      // insertion slot, so moving to the end uses newIndex == length.
      final rlv = tester.widget<ReorderableListView>(
        find.descendant(of: panel, matching: find.byType(ReorderableListView)),
      );
      // The production panel wires the (deprecated) onReorder callback to
      // ChatEventsController.reorderPending; invoking it is exactly what a
      // completed drag does, minus the flaky pointer choreography.
      // ignore: deprecated_member_use
      rlv.onReorder!(0, 3);
      await tester.pumpAndSettle();

      // The panel stayed open and now renders beta → gamma → alpha.
      final panelAfter =
          find.byKey(const ValueKey('chat-pending-expanded-panel'));
      expect(panelAfter, findsOneWidget);
      Finder chipAfter(String t) =>
          find.descendant(of: panelAfter, matching: find.text(t));
      expect(tester.getTopLeft(chipAfter('beta')).dy,
          lessThan(tester.getTopLeft(chipAfter('gamma')).dy));
      expect(tester.getTopLeft(chipAfter('gamma')).dy,
          lessThan(tester.getTopLeft(chipAfter('alpha')).dy));

      // The server delivery order is re-synced (DELETE + re-add survivors in
      // the new order) so the agent receives them as reordered on screen.
      final lastDeleteIdx = adapter.requests.lastIndexWhere(
        (r) => r.method == 'DELETE',
      );
      expect(lastDeleteIdx, greaterThanOrEqualTo(0),
          reason: 'a reorder must re-sync the server queue');
      final reAddedTexts = adapter.bodies
          .asMap()
          .entries
          .where((e) =>
              e.key > lastDeleteIdx &&
              adapter.requests[e.key].method == 'POST' &&
              adapter.requests[e.key].uri.path.endsWith('/pending-messages'))
          .map((e) => ((e.value.asJson as Map)['content'] as List).first)
          .map((c) => (c as Map)['text'])
          .toList();
      expect(reAddedTexts, ['beta', 'gamma', 'alpha'],
          reason: 'survivors must be re-added in the new on-screen order');
    });

    testWidgets(
        'edit then delete from the expanded panel both take effect live',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await queueMsg(tester, 'keep');
      await queueMsg(tester, 'remove');
      expect(find.text('2 queued — agent is busy'), findsOneWidget);

      await expand(tester);
      final panel = find.byKey(const ValueKey('chat-pending-expanded-panel'));

      // Edit 'keep' → 'kept' from the expanded panel. Scope to the panel:
      // queued text also renders as a transcript bubble.
      await tester.tap(
        find.descendant(of: panel, matching: find.text('keep')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('chat-pending-edit-field')),
        'kept',
      );
      await tester.tap(find.byKey(const ValueKey('chat-pending-edit-save')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-pending-bar')),
          matching: find.text('kept'),
        ),
        findsOneWidget,
      );
      // Edit does not change the count; both chips still present.
      expect(find.text('2 queued — agent is busy'), findsOneWidget);

      // Delete 'remove' from the expanded panel via its × handle. Scope
      // to the panel so the transcript bubble copy is not matched.
      final removeChip = find.ancestor(
        of: find.descendant(of: panel, matching: find.text('remove')),
        matching: find.byType(Row),
      );
      final closeFinder = find.descendant(
        of: removeChip.first,
        matching: find.byTooltip('Delete from queue'),
      );
      await tester.tap(closeFinder.first);
      await tester.pumpAndSettle();

      // Only the (edited) survivor remains; the count dropped.
      expect(find.text('1 queued — agent is busy'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-pending-bar')),
          matching: find.text('remove'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-pending-bar')),
          matching: find.text('kept'),
        ),
        findsOneWidget,
      );
    });
  });

  // PRD §2.3 final acceptance: "Empty queue → no banner. No layout jump when
  // the keyboard toggles." The slim banner self-hides on an empty queue (both
  // the mount guard `if (s.pending.isNotEmpty)` in the chat body Column AND
  // PendingMessagesBar.build's `if (pending.isEmpty) return SizedBox.shrink()`)
  // and, being mounted ABOVE the Composer that owns the viewInsets padding,
  // the empty-queue layout above the composer must not shift when the keyboard
  // opens/closes. These lock both halves of that criterion.
  group('queued banner empty-state + keyboard layout (PRD §2.3)', () {
    testWidgets('an empty queue renders no banner at all', (tester) async {
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // Idle agent, no events → nothing ever gets queued.
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _idleStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // With zero queued messages neither the banner host nor the collapsed
      // toggle pill is in the tree — the queue UI is completely absent.
      expect(find.byKey(const ValueKey('chat-pending-bar')), findsNothing);
      expect(find.byKey(const ValueKey('chat-pending-banner-toggle')),
          findsNothing);
      // The composer is still present and usable — only the banner is gone.
      expect(find.byKey(const ValueKey('composer-text-field')), findsOneWidget);
    });

    testWidgets(
        'draining the queue to empty makes the banner disappear again',
        (tester) async {
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _runningStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/pending-messages', 200, {'ok': true});

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // Queue one message → the banner appears.
      await tester.enterText(
        find.byKey(const ValueKey('composer-text-field')),
        'only one',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-pending-banner-toggle')),
          findsOneWidget);

      // Expand and delete the sole chip via its × handle → queue is now empty.
      await tester.tap(
          find.byKey(const ValueKey('chat-pending-banner-toggle')));
      await tester.pumpAndSettle();
      final chip = find.ancestor(
        of: find.text('only one'),
        matching: find.byType(Row),
      );
      await tester.tap(find.descendant(
        of: chip.first,
        matching: find.byTooltip('Delete from queue'),
      ).first);
      await tester.pumpAndSettle();

      // Empty queue → no banner (host gone AND no collapsed toggle).
      expect(find.byKey(const ValueKey('chat-pending-bar')), findsNothing);
      expect(find.byKey(const ValueKey('chat-pending-banner-toggle')),
          findsNothing);
    });

    testWidgets(
        'with an empty queue, toggling the keyboard introduces no banner and '
        'no layout jump above the composer', (tester) async {
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queue('/events/search', 200, <Map<String, Object?>>[
        _idleStateEvent,
      ]);
      adapter.on('/events/search', 200, const <Object>[]);

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      final composer = find.byKey(const ValueKey('composer-text-field'));
      final topBefore = tester.getRect(composer).top;
      expect(find.byKey(const ValueKey('chat-pending-bar')), findsNothing);

      // Open the keyboard. The resizing Scaffold lifts the composer clear of
      // the inset; no phantom banner may appear above it.
      const keyboardInset = 600.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboardInset);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-pending-bar')), findsNothing,
          reason: 'an empty queue must not grow a banner when the keyboard '
              'opens');
      final screenH =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      expect(
        tester.getRect(composer).bottom,
        lessThanOrEqualTo(screenH - keyboardInset + 1.0),
        reason: 'the composer must sit above the open keyboard',
      );

      // Close the keyboard. The composer returns to exactly where it started —
      // i.e. the keyboard toggle caused no residual layout jump.
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-pending-bar')), findsNothing);
      expect(
        tester.getRect(composer).top,
        closeTo(topBefore, 0.5),
        reason: 'closing the keyboard must restore the original layout with '
            'no jump',
      );
    });
  });
}
