// Tests for ChatScreen + ConversationEvent + EventsService
// (PRD §4.3, tracker M3).
//
// Covers:
//   - ConversationEvent.fromJson / listFromJson decode well-formed
//     message events, fold `content` parts of `type=text` together,
//     drop malformed rows, and accept both bare-array and
//     `{items:[...]}` payloads.
//   - EventsService hits the correct URL with `sort_order=TIMESTAMP`,
//     advances `timestamp__gte` from the supplied cursor, and maps
//     2xx / 401 / 5xx to the right typed result.
//   - ChatScreen renders message bubbles, an empty state, an
//     unauthorized state, and an error state.
//   - Polling: a second poll uses the timestamp of the latest event
//     as the cursor, and de-duplicates events that come back twice.

import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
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
import 'package:pockethands/core/connectivity/connectivity_controller.dart';
import 'package:pockethands/features/conversations/autopilot_loop_active.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/event.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/features/conversations/message_bubble.dart';
import 'package:pockethands/features/conversations/question_card.dart';
import 'package:pockethands/features/conversations/repo_identity.dart';
import 'package:pockethands/features/conversations/status_pill.dart';
import 'package:pockethands/features/ide_chats/ide_chats_service.dart';
import 'package:pockethands/features/ide_chats/resume_seed.dart';
import 'package:pockethands/services/ralph_api.dart';
import 'package:pockethands/widgets/ralph_status_tile.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter({this.statusCode = 200, this.body = const <Object>[]});

  int statusCode;
  Object body;
  final List<RequestOptions> requests = <RequestOptions>[];

  /// Optional per-call override — when set, the i-th request returns
  /// this body instead of the default `body`. Lets a test simulate
  /// "first poll: backlog; second poll: one new event".
  final List<Object?> scriptedBodies = <Object?>[];

  void reply({required int statusCode, Object body = const <Object>[]}) {
    this.statusCode = statusCode;
    this.body = body;
  }

  void script(List<Object> bodies) {
    scriptedBodies
      ..clear()
      ..addAll(bodies);
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    Object responseBody = body;
    // Scripted bodies model the event-POLL sequence ("first poll: backlog;
    // second poll: one new event"), so only event-search requests consume the
    // script. Unrelated app-bar requests (e.g. the T-A7 branch chip's
    // `/notify/settings` load) fall through to the default `body` and never
    // shift the scripted poll order.
    final isEventPoll = options.uri.path.contains('/events/search');
    if (options.uri.path == '/api/v1/ralph/status') {
      responseBody = <String, Object?>{
        'status': 'running',
        'iter': 7,
        'tracker_done': 2,
        'tracker_total': 4,
      };
    } else if (isEventPoll && scriptedBodies.isNotEmpty) {
      final next = scriptedBodies.removeAt(0);
      if (next != null) responseBody = next;
    }
    final bytes = utf8.encode(jsonEncode(responseBody));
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

/// Fake Ralph API for the F7 roof-banner tests. The `_RoofBannerWrapper` polls
/// `ralphApiProvider.status()` and only renders `AutopilotRoofBanner` (key
/// `autopilot-roof-banner-collapsed`) when the status is "live" per
/// `ralphStripVisibleForStatus` (non-empty loopId + non-hidden status). A live
/// running status makes the banner render so F7 layout assertions can run.
class _FakeRalphApi extends RalphApi {
  _FakeRalphApi() : super(dio: Dio());

  @override
  Future<RalphStatus> status({
    required String baseUrl,
    required String projectId,
  }) async {
    return const RalphStatus(
      loopId: 'loop-1',
      status: 'running',
      iterCurrent: 3,
      iterTotalDone: 2,
      iterTotalFailed: 0,
      trackerDone: 2,
      trackerTotal: 5,
    );
  }
}

Dio _fakeDio(_FakeAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

/// T-C8 FOLLOW-UP: drives [ConnectivityController] without a platform channel.
/// [checkConnectivity] resolves the initial probe; [emit] simulates a runtime
/// transport change so a test can flip the device offline→online.
class _FakeConnectivitySource implements ConnectivitySource {
  _FakeConnectivitySource(this._initial);

  final List<ConnectivityResult> _initial;
  final StreamController<List<ConnectivityResult>> _controller =
      StreamController<List<ConnectivityResult>>.broadcast();

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => _initial;

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      _controller.stream;

  void emit(List<ConnectivityResult> results) => _controller.add(results);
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
  bool loopActive = false,
  ResumeSeed? resumeSeed,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider.overrideWithValue(_StubGitHubOAuthService()),
      chatEventsPollIntervalProvider.overrideWithValue(pollInterval),
      // Continue-in-GoCode resume: stage the imported transcript as a seed so
      // the chat renders read-only history bubbles (paginated) on open.
      if (resumeSeed != null)
        resumeSeedProvider(conversationId).overrideWith((ref) => resumeSeed),
      // Resolve the AppBar title synchronously to the fallback label so the
      // chat tests don't depend on (and aren't slowed by) the
      // `/app-conversations/search` round-trip the title FutureProvider would
      // otherwise make through the fake adapter.
      conversationTitleProvider(
        conversationId,
      ).overrideWith((ref) async => fallbackConversationLabel(conversationId)),
      autopilotLoopActiveProvider(
        conversationId,
      ).overrideWith((ref) => Stream<bool>.value(loopActive)),
      // F7: when a loop is active the `_RoofBannerWrapper` polls
      // `ralphApiProvider.status()`. Feed a live "running" status so the
      // collapsed roof banner actually renders (otherwise it `SizedBox.shrink`s
      // and the F7 ordering assertions can't find it). Slow the poll cadence so
      // the periodic timer doesn't churn during pumpAndSettle.
      if (loopActive) ...[
        ralphApiProvider.overrideWithValue(_FakeRalphApi()),
        ralphStatusTilePollIntervalProvider
            .overrideWithValue(const Duration(days: 1)),
      ],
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
  group('ConversationEvent.fromJson / listFromJson', () {
    test('decodes a well-formed message event with content parts', () {
      final e = ConversationEvent.fromJson({
        'id': 'evt-1',
        'kind': 'message',
        'role': 'assistant',
        'timestamp': '2024-01-02T03:04:05Z',
        'content': [
          {'type': 'text', 'text': 'Hello'},
          {'type': 'image', 'image_url': 'data:image/png;base64,...'},
          {'type': 'text', 'text': 'world'},
        ],
      });
      expect(e, isNotNull);
      expect(e!.id, 'evt-1');
      expect(e.kind, ConversationEventKind.message);
      expect(e.role, MessageRole.assistant);
      expect(e.text, 'Hello\nworld');
      expect(e.timestamp, isNotNull);
      expect(e.isRenderableMessage, isTrue);
    });

    test('accepts a bare-string content body', () {
      final e = ConversationEvent.fromJson({
        'id': 'evt-2',
        'kind': 'message',
        'role': 'user',
        'content': 'Plain text',
      });
      expect(e!.text, 'Plain text');
    });

    test('decodes agent_state_change events without dropping them', () {
      final e = ConversationEvent.fromJson({
        'id': 'evt-3',
        'kind': 'agent_state_change',
        'agent_state': 'RUNNING',
      });
      expect(e!.kind, ConversationEventKind.agentStateChange);
      expect(e.agentState, 'running');
      expect(e.isRenderableMessage, isFalse);
    });

    test('rejects rows missing the canonical id', () {
      expect(ConversationEvent.fromJson({'kind': 'message'}), isNull);
      expect(ConversationEvent.fromJson({'id': ''}), isNull);
      expect(ConversationEvent.fromJson('not-a-map'), isNull);
      expect(ConversationEvent.fromJson(null), isNull);
    });

    test('listFromJson accepts bare arrays and envelopes', () {
      final fromArray = ConversationEvent.listFromJson([
        {'id': 'a', 'kind': 'message', 'role': 'user', 'content': 'hi'},
        {'id': 'b', 'kind': 'message', 'role': 'assistant', 'content': 'hey'},
      ]);
      expect(fromArray.map((e) => e.id), ['a', 'b']);

      final fromEnvelope = ConversationEvent.listFromJson({
        'items': [
          {'id': 'a', 'kind': 'message', 'role': 'user', 'content': 'hi'},
        ],
      });
      expect(fromEnvelope.single.id, 'a');

      // Malformed rows are dropped, not thrown.
      final mixed = ConversationEvent.listFromJson([
        {'id': 'a', 'kind': 'message', 'role': 'user', 'content': 'x'},
        {'no_id': true},
        42,
      ]);
      expect(mixed.map((e) => e.id), ['a']);
    });

    test('isRenderableMessage is false for empty-text messages', () {
      final e = ConversationEvent.fromJson({
        'id': 'evt',
        'kind': 'message',
        'role': 'user',
        'content': '',
      });
      expect(e!.isRenderableMessage, isFalse);
    });
  });

  group('EventsService.fetch', () {
    test(
      'hits /api/v1/conversation/<id>/events/search with sort_order',
      () async {
        final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
        final service = EventsService(dio: _fakeDio(adapter));
        await service.fetch(
          baseUrl: 'https://example.com',
          conversationId: 'conv-xyz',
        );
        final req = adapter.requests.single;
        expect(req.uri.path, '/api/v1/conversation/conv-xyz/events/search');
        expect(req.uri.queryParameters['sort_order'], 'TIMESTAMP');
        expect(req.uri.queryParameters['limit'], '100');
        // First poll has no cursor.
        expect(req.uri.queryParameters.containsKey('timestamp__gte'), isFalse);
      },
    );

    test('sends timestamp__gte when a cursor is supplied', () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final service = EventsService(dio: _fakeDio(adapter));
      final cursor = DateTime.utc(2024, 1, 2, 3, 4, 5);
      await service.fetch(
        baseUrl: 'https://example.com',
        conversationId: 'conv-xyz',
        sinceTimestamp: cursor,
      );
      expect(
        adapter.requests.single.uri.queryParameters['timestamp__gte'],
        cursor.toIso8601String(),
      );
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter(statusCode: code, body: const {});
        final service = EventsService(dio: _fakeDio(adapter));
        final r = await service.fetch(
          baseUrl: 'https://example.com',
          conversationId: 'conv-xyz',
        );
        expect(r, isA<EventsUnauthorized>(), reason: 'status $code');
      }
    });

    test('maps non-2xx to an Error result', () async {
      final adapter = _FakeAdapter(statusCode: 500, body: const {});
      final service = EventsService(dio: _fakeDio(adapter));
      final r = await service.fetch(
        baseUrl: 'https://example.com',
        conversationId: 'conv-xyz',
      );
      expect(r, isA<EventsError>());
      expect((r as EventsError).message, contains('500'));
    });

    test('errors when the conversation id is empty', () async {
      final adapter = _FakeAdapter();
      final service = EventsService(dio: _fakeDio(adapter));
      final r = await service.fetch(
        baseUrl: 'https://example.com',
        conversationId: '',
      );
      expect(r, isA<EventsError>());
      expect(adapter.requests, isEmpty);
    });

    test('errors when the base URL is malformed', () async {
      final adapter = _FakeAdapter();
      final service = EventsService(dio: _fakeDio(adapter));
      final r = await service.fetch(
        baseUrl: 'not a url',
        conversationId: 'conv-xyz',
      );
      expect(r, isA<EventsError>());
      expect(adapter.requests, isEmpty);
    });
  });

  group('ChatScreen widget', () {
    testWidgets('renders message bubbles from the backlog', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'evt-1',
            'kind': 'message',
            'role': 'user',
            'content': 'Hello agent',
            'timestamp': '2024-01-02T03:04:05Z',
          },
          {
            'id': 'evt-2',
            'kind': 'message',
            'role': 'assistant',
            'content': 'Hello human',
            'timestamp': '2024-01-02T03:04:06Z',
          },
          // Non-renderable events are decoded but not shown today.
          {
            'id': 'evt-3',
            'kind': 'agent_state_change',
            'agent_state': 'running',
            'timestamp': '2024-01-02T03:04:07Z',
          },
        ],
      );
      await tester.pumpWidget(
        _harness(store: store, adapter: adapter, conversationId: 'conv-1'),
      );
      await tester.pumpAndSettle();

      expect(find.text('Hello agent'), findsOneWidget);
      expect(find.text('Hello human'), findsOneWidget);
      // App bar shows the fallback conversation label (the chat-title fix
      // swapped the old "Chat <id>" for "Conversation <5-char-prefix>" so
      // long UUIDs no longer overflow to "Chat d…").
      expect(find.text('Conversation conv-'), findsOneWidget);

      // First request fired immediately.
      final eventReqs = adapter.requests
          .where((r) => r.uri.path.contains('/events/search'))
          .toList();
      expect(eventReqs, isNotEmpty);
      expect(
        eventReqs.first.uri.path,
        '/api/v1/conversation/conv-1/events/search',
      );
    });

    testWidgets(
        'resume seed is paginated: shows the last page + "Load earlier", '
        'and tapping it reveals older turns', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      // Empty server backlog (brand-new resumed conversation, sandbox booting).
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);

      // A long imported transcript: 70 messages (> the 30 initial page). Each
      // is uniquely identifiable so we can assert which are rendered.
      final seed = ResumeSeed(
        sourceLabel: 'Cursor',
        title: 'Imported chat',
        messages: <IdeChatMessage>[
          for (var i = 0; i < 70; i++)
            IdeChatMessage(
              role: i.isEven ? 'user' : 'assistant',
              content: 'seedmsg-$i',
            ),
        ],
      );

      await tester.pumpWidget(
        _harness(
          store: store,
          adapter: adapter,
          conversationId: 'conv-1',
          resumeSeed: seed,
        ),
      );
      await tester.pumpAndSettle();

      // The OLDEST message (seedmsg-0) is NOT materialised — it's outside the
      // 30-message tail window, so it isn't in the model list at all (not merely
      // below/above the fold). This proves the transcript is paginated and not
      // fully laid out on open (the perf + "disappears on scroll" fix).
      expect(find.text('seedmsg-0'), findsNothing);

      // Scroll UP to the top to reach the "Load earlier messages" header (the
      // list opens anchored at the bottom, so the header starts off-screen).
      // Negative delta scrolls toward the top in a forward list.
      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('load-earlier-seeded')),
        -300,
        scrollable: scrollable,
      );
      expect(
        find.byKey(const ValueKey('load-earlier-seeded')),
        findsOneWidget,
      );

      // Tapping "Load earlier" reveals another 30-message page (60 of 70 now in
      // the model). seedmsg-10 (was hidden) is now materialised; seedmsg-0 (still
      // outside the 60 window: 70 - 60 = 10 hidden) remains absent.
      await tester.tap(find.byKey(const ValueKey('load-earlier-seeded')));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('seedmsg-10'),
        -300,
        scrollable: scrollable,
      );
      expect(find.text('seedmsg-10'), findsOneWidget);
      expect(find.text('seedmsg-0'), findsNothing);
    });

    testWidgets(
        'resume seed below the page size shows NO "Load earlier" header',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final seed = ResumeSeed(
        sourceLabel: 'Cursor',
        title: 'Short chat',
        messages: <IdeChatMessage>[
          for (var i = 0; i < 5; i++)
            IdeChatMessage(role: 'user', content: 'shortmsg-$i'),
        ],
      );
      await tester.pumpWidget(
        _harness(
          store: store,
          adapter: adapter,
          conversationId: 'conv-1',
          resumeSeed: seed,
        ),
      );
      await tester.pumpAndSettle();
      // All 5 fit in the first page → no pagination header.
      expect(find.byKey(const ValueKey('load-earlier-seeded')), findsNothing);
    });

    testWidgets('F7 renders chat sub-app-bar pills without clipping title', (
      tester,
    ) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      await tester.pumpWidget(
        _harness(
          store: store,
          adapter: _FakeAdapter(),
          conversationId: 'conv-1',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('chat-subappbar')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-branch-chip')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-model-badge')), findsOneWidget);
      expect(find.text('Conversation conv-'), findsOneWidget);
      expect(
        tester.getRect(find.text('Conversation conv-')).width,
        greaterThan(40),
      );
    });

    testWidgets('F7 keeps active roof banner below chat sub-app-bar', (
      tester,
    ) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      await tester.pumpWidget(
        _harness(
          store: store,
          adapter: _FakeAdapter(),
          conversationId: 'conv-1',
          loopActive: true,
        ),
      );
      await tester.pumpAndSettle();

      final subbar = find.byKey(const ValueKey('chat-subappbar'));
      final roof = find.byKey(
        const ValueKey('autopilot-roof-banner-collapsed'),
      );
      expect(subbar, findsOneWidget);
      expect(roof, findsOneWidget);
      expect(
        tester.getBottomLeft(subbar).dy,
        lessThanOrEqualTo(tester.getTopLeft(roof).dy),
      );
    });

    testWidgets('F7 keyboard inset does not dislodge slim sub-app-bar order', (
      tester,
    ) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      await tester.pumpWidget(
        _harness(
          store: store,
          adapter: _FakeAdapter(),
          conversationId: 'conv-1',
          loopActive: true,
        ),
      );
      await tester.pumpAndSettle();

      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      addTearDown(() => tester.view.resetViewInsets());
      await tester.pumpAndSettle();

      final subbar = find.byKey(const ValueKey('chat-subappbar'));
      final roof = find.byKey(
        const ValueKey('autopilot-roof-banner-collapsed'),
      );
      expect(subbar, findsOneWidget);
      expect(roof, findsOneWidget);
      expect(
        tester.getBottomLeft(subbar).dy,
        lessThanOrEqualTo(tester.getTopLeft(roof).dy),
      );
    });

    testWidgets(
      'opens an existing chat scrolled to the NEWEST message at the bottom '
      '(PRD §2.1 deliverable 1)',
      (tester) async {
        final store = InMemoryAccountStore();
        await _seedActiveAccount(store);
        // Seed enough messages to overflow the test viewport so "top" vs
        // "bottom" is observable: ListView builds lazily, so the OLDEST rows are
        // not in the tree when we open at the bottom, and the NEWEST are.
        final backlog = <Map<String, Object?>>[
          for (var i = 0; i < 40; i++)
            {
              'id': 'evt-$i',
              'kind': 'message',
              'role': i.isEven ? 'user' : 'assistant',
              'content': 'scroll line $i',
              'timestamp':
                  '2024-01-02T03:04:${(5 + i).toString().padLeft(2, '0')}Z',
            },
        ];
        final adapter = _FakeAdapter(statusCode: 200, body: backlog);
        await tester.pumpWidget(
          _harness(store: store, adapter: adapter, conversationId: 'conv-1'),
        );
        await tester.pumpAndSettle();

        // Newest message is visible at the bottom; oldest is scrolled off-screen
        // above (and thus not built by the lazy ListView). Opening at the TOP
        // would invert both expectations.
        expect(find.text('scroll line 39'), findsOneWidget);
        expect(find.text('scroll line 0'), findsNothing);
      },
    );

    testWidgets(
      'resuming an old chat whose history streams in AFTER the first frame '
      'still opens at the bottom (PRD §2.1 deliverable 1 — resume timing)',
      (tester) async {
        // PRD §1.1: an existing (synced OR resumed) chat is `newChatHandoff ==
        // null` and renders the same `_MessageList`, so the bottom-anchor fix is
        // shared. This test isolates the RESUME race the synchronous-backlog
        // test above does not: the screen mounts with an EMPTY list (the server
        // is still assembling the old transcript), then the multi-screen history
        // arrives on a later poll. The one-shot jump must fire via
        // `didUpdateWidget` when the backlog first fills, landing on the newest
        // message — not leaving the view stuck at the top.
        final store = InMemoryAccountStore();
        await _seedActiveAccount(store);
        final backlog = <Map<String, Object?>>[
          for (var i = 0; i < 40; i++)
            {
              'id': 'evt-$i',
              'kind': 'message',
              'role': i.isEven ? 'user' : 'assistant',
              'content': 'resume line $i',
              'timestamp':
                  '2024-01-02T03:04:${(5 + i).toString().padLeft(2, '0')}Z',
            },
        ];
        final adapter = _FakeAdapter();
        // First poll: empty (transcript not ready yet). Second poll: full
        // backlog — exercises the empty→filled `didUpdateWidget` re-jump.
        adapter.script([const <Object>[], backlog]);
        await tester.pumpWidget(
          _harness(
            store: store,
            adapter: adapter,
            conversationId: 'conv-1',
            pollInterval: const Duration(milliseconds: 50),
          ),
        );
        // A periodic poll timer stays pending, so `pumpAndSettle` would never
        // settle — pump bounded frames instead (drain first empty poll, let the
        // 50ms timer fire the backlog poll, then run the post-frame jump + its
        // resulting layout pass).
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump();

        // Anchored to the newest message at the bottom even though the history
        // arrived asynchronously after the first frame; oldest is scrolled off
        // the top (and thus not built by the lazy ListView).
        expect(find.text('resume line 39'), findsOneWidget);
        expect(find.text('resume line 0'), findsNothing);
      },
    );

    testWidgets('scrolling up to read history is NOT undone when a new message '
        'arrives on a poll (PRD §2.1 deliverable 1 — respect manual scroll)', (
      tester,
    ) async {
      // PRD §2.1: after the one-shot open-at-bottom anchor, a user who has
      // scrolled UP to read history must NOT be force-scrolled back to the
      // bottom when a new message lands on a poll. The `_didInitialJump`
      // guard means later poll-driven rebuilds never re-jump; this test
      // proves the scroll offset the user chose survives a new arrival.
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final backlog = <Map<String, Object?>>[
        for (var i = 0; i < 40; i++)
          {
            'id': 'evt-$i',
            'kind': 'message',
            'role': i.isEven ? 'user' : 'assistant',
            'content': 'history line $i',
            'timestamp':
                '2024-01-02T03:04:${(5 + i).toString().padLeft(2, '0')}Z',
          },
      ];
      // First poll: the full backlog (view anchors to newest at the bottom).
      // Second poll: a brand-new agent message arriving while the user is
      // reading history at the top.
      final adapter = _FakeAdapter();
      adapter.script([
        backlog,
        <Map<String, Object?>>[
          {
            'id': 'evt-new',
            'kind': 'message',
            'role': 'assistant',
            'content': 'brand new arrival',
            'timestamp': '2024-01-02T03:05:00Z',
          },
        ],
      ]);
      await tester.pumpWidget(
        _harness(
          store: store,
          adapter: adapter,
          conversationId: 'conv-1',
          pollInterval: const Duration(milliseconds: 50),
        ),
      );
      // Drain the first poll + run the one-shot bottom jump.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump();

      // The message list's scroll position. The ListView's own Scrollable is
      // the first in the tree (bubbles may nest their own horizontal code
      // scrollables further down, so we cannot match by descendant alone).
      ScrollPosition listPosition() =>
          tester.state<ScrollableState>(find.byType(Scrollable).first).position;

      // Anchored at the bottom: newest visible, oldest off the top.
      expect(find.text('history line 39'), findsOneWidget);
      expect(find.text('history line 0'), findsNothing);

      // User scrolls all the way UP to read the start of the conversation.
      listPosition().jumpTo(0);
      await tester.pump();
      expect(find.text('history line 0'), findsOneWidget);
      expect(listPosition().pixels, 0);

      // A new agent message lands on the next poll.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump();

      // The new arrival was appended (transcript grew)…
      expect(listPosition().maxScrollExtent, greaterThan(0));
      // …but the user is STILL parked at the top reading history — not yanked
      // to the bottom. Oldest line still on screen; the brand-new arrival
      // (appended below) is off-screen.
      expect(listPosition().pixels, 0);
      expect(find.text('history line 0'), findsOneWidget);
      expect(find.text('brand new arrival'), findsNothing);
    });

    testWidgets(
      'a user parked at the bottom is auto-stuck to the newest message '
      'when a new one arrives on a poll (PRD §2.1 — auto-stick to bottom)',
      (tester) async {
        // PRD §2.1: the converse of the manual-scroll guard above. When the
        // user has NOT scrolled away (they are sitting at the bottom on the
        // newest message), a fresh arrival on a poll should keep them pinned
        // to the bottom so the new message is visible without manual scrolling.
        final store = InMemoryAccountStore();
        await _seedActiveAccount(store);
        final backlog = <Map<String, Object?>>[
          for (var i = 0; i < 40; i++)
            {
              'id': 'evt-$i',
              'kind': 'message',
              'role': i.isEven ? 'user' : 'assistant',
              'content': 'history line $i',
              'timestamp':
                  '2024-01-02T03:04:${(5 + i).toString().padLeft(2, '0')}Z',
            },
        ];
        final adapter = _FakeAdapter();
        adapter.script([
          backlog,
          <Map<String, Object?>>[
            {
              'id': 'evt-new',
              'kind': 'message',
              'role': 'assistant',
              'content': 'brand new arrival',
              'timestamp': '2024-01-02T03:05:00Z',
            },
          ],
        ]);
        await tester.pumpWidget(
          _harness(
            store: store,
            adapter: adapter,
            conversationId: 'conv-1',
            pollInterval: const Duration(milliseconds: 50),
          ),
        );
        // Drain the first poll + run the one-shot bottom jump.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump();

        ScrollPosition listPosition() => tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;

        // Anchored at the bottom by the one-shot open jump — and we DON'T
        // scroll away. Newest visible, oldest off the top.
        expect(find.text('history line 39'), findsOneWidget);
        expect(find.text('history line 0'), findsNothing);
        expect(
          listPosition().pixels,
          greaterThanOrEqualTo(listPosition().maxScrollExtent - 1),
        );

        // A new agent message lands on the next poll.
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump();

        // The transcript grew AND the user got stuck to the new bottom: the
        // brand-new arrival is on screen and we are still pinned to (within the
        // auto-stick threshold of) the very bottom of the now-taller content.
        expect(find.text('brand new arrival'), findsOneWidget);
        expect(
          listPosition().pixels,
          greaterThanOrEqualTo(listPosition().maxScrollExtent - 1),
        );
      },
    );

    testWidgets('shows the empty state when the backlog is empty', (
      tester,
    ) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      await tester.pumpWidget(
        _harness(store: store, adapter: adapter, conversationId: 'conv-1'),
      );
      await tester.pumpAndSettle();
      expect(find.text('No messages yet'), findsOneWidget);
    });

    testWidgets(
      'a brand-new empty chat opens normally — no errors, no scroll jump '
      '(PRD §2.1 deliverable 1)',
      (tester) async {
        // PRD §2.1 acceptance: "A brand-new empty chat opens normally (no
        // errors, no jump)." With zero messages, `_ChatScreenState._body`
        // renders `_ChatEmpty` instead of `_MessageList`, so the bottom-anchor
        // ScrollController/post-frame `jumpTo` logic never mounts — there is
        // nothing to anchor and nothing to jump. This regression test pins that
        // behaviour so a future scroll tweak can't introduce an exception or a
        // spurious jump on the empty-chat path.
        final store = InMemoryAccountStore();
        await _seedActiveAccount(store);
        // First poll: empty (brand-new chat). Second poll: the very first
        // message arrives — the empty→single-message transition mounts
        // `_MessageList`, whose one-shot `jumpTo(maxScrollExtent == 0)` must be a
        // harmless no-op (one short message can't overflow the viewport).
        final adapter = _FakeAdapter();
        adapter.script([
          const <Object>[],
          <Map<String, Object?>>[
            {
              'id': 'evt-first',
              'kind': 'message',
              'role': 'user',
              'content': 'first message ever',
              'timestamp': '2024-01-02T03:04:05Z',
            },
          ],
        ]);
        await tester.pumpWidget(
          _harness(
            store: store,
            adapter: adapter,
            conversationId: 'conv-1',
            pollInterval: const Duration(milliseconds: 50),
          ),
        );
        // Drain the first (empty) poll and the post-frame callback window.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump();

        // Empty chat: the placeholder shows, NO message bubbles are mounted
        // (so the bottom-anchor `_MessageList` never built), and the
        // scroll-anchor logic stayed inert (nothing thrown).
        expect(find.text('No messages yet'), findsOneWidget);
        expect(find.byType(MessageBubble), findsNothing);
        expect(tester.takeException(), isNull);

        // The first message lands on the next poll: the list mounts and the
        // empty→single one-shot jump runs against a zero-extent viewport without
        // error or a visible jump.
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump();

        expect(find.text('first message ever'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('the bottom-anchor scroll refactor does NOT regress the inline '
        'question card, the pending bar, or the composer (PRD §2.1 acceptance)', (
      tester,
    ) async {
      // PRD §2.1 acceptance: "No regression to the question card, pending bar,
      // or composer." Deliverable 1 converted `_MessageList` into a stateful
      // ScrollController widget with a one-shot bottom anchor + auto-stick.
      // The QuestionCard is rendered INSIDE `_MessageList.itemBuilder` (the
      // most at-risk surface — it lives in the refactored list), while the
      // PendingMessagesBar and Composer are siblings mounted ABOVE the list in
      // the body Column. This regression test pins that all three still render
      // and behave after the scroll refactor.
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      // A small backlog: two plain messages bracketing an inline question
      // round. Few enough rows that none are culled by the lazy ListView, so
      // the question card is guaranteed in the tree regardless of where the
      // one-shot bottom anchor lands.
      final adapter = _FakeAdapter(
        statusCode: 200,
        body: <Map<String, Object?>>[
          {
            'id': 'evt-1',
            'kind': 'message',
            'role': 'user',
            'content': 'before the question',
            'timestamp': '2024-01-02T03:04:05Z',
          },
          {
            // Inline `pockethands.question.v1` round carried on the event row
            // itself — the direct-probe shape `_extractQuestionRound` detects.
            'id': 'evt-q',
            'kind': 'message',
            'timestamp': '2024-01-02T03:04:06Z',
            'schema': 'pockethands.question.v1',
            'round_id': 'qr_regression',
            'origin': 'agent_clarify',
            'conversation_id': 'conv-1',
            'questions': <Map<String, Object?>>[
              {
                'id': 'q1',
                'header': 'Pick',
                'prompt': 'Which path forward?',
                'multiSelect': false,
                'options': <Map<String, Object?>>[
                  {'id': 'a', 'label': 'Option A'},
                  {'id': 'b', 'label': 'Option B'},
                ],
              },
            ],
          },
          {
            'id': 'evt-2',
            'kind': 'message',
            'role': 'assistant',
            'content': 'after the question',
            'timestamp': '2024-01-02T03:04:07Z',
          },
        ],
      );
      await tester.pumpWidget(
        _harness(store: store, adapter: adapter, conversationId: 'conv-1'),
      );
      await tester.pumpAndSettle();

      // Question card still renders inline within the refactored _MessageList,
      // with its prompt + options + stable key intact.
      expect(find.byType(QuestionCard), findsOneWidget);
      expect(
        find.byKey(const ValueKey('question-card-qr_regression')),
        findsOneWidget,
      );
      expect(find.text('Which path forward?'), findsOneWidget);
      expect(find.text('Option A'), findsOneWidget);

      // Composer still renders below the list.
      expect(find.byType(Composer), findsOneWidget);

      // Pending bar: absent while the queue is empty (its documented
      // self-hide), then appears the moment a message is queued — proving the
      // sibling bar is untouched by the scroll refactor.
      expect(find.byType(PendingMessagesBar), findsNothing);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatScreen)),
      );
      container
          .read(chatEventsControllerProvider('conv-1').notifier)
          .addPendingMessage('queued while busy');
      await tester.pump();
      expect(find.byType(PendingMessagesBar), findsOneWidget);
      expect(find.text('1 queued — agent is busy'), findsOneWidget);

      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'an UNANSWERED question above later messages wins the open scroll '
      'target — it is brought into view instead of the bottom (PRD §2.2)',
      (tester) async {
        // PRD §2.2 acceptance: "An unanswered question card is scrolled into view
        // when the chat opens … the pending question wins the scroll target if
        // one is unanswered." The agent asked a question, then kept streaming
        // assistant messages BELOW it without the user answering. A plain
        // bottom-anchor (§2.1) would scroll the question off the top of the
        // viewport and hide it. The pending-question ensureVisible must override
        // that and land the unanswered card on screen.
        final store = InMemoryAccountStore();
        await _seedActiveAccount(store);
        final body = <Map<String, Object?>>[
          {
            'id': 'evt-q',
            'kind': 'message',
            'timestamp': '2024-01-02T03:04:00Z',
            'schema': 'pockethands.question.v1',
            'round_id': 'qr_pending',
            'origin': 'agent_clarify',
            'conversation_id': 'conv-1',
            'questions': <Map<String, Object?>>[
              {
                'id': 'q1',
                'header': 'Pick',
                'prompt': 'Which unanswered path?',
                'multiSelect': false,
                'options': <Map<String, Object?>>[
                  {'id': 'a', 'label': 'Option A'},
                  {'id': 'b', 'label': 'Option B'},
                ],
              },
            ],
          },
          // A wall of assistant chatter AFTER the question — none of it is a user
          // answer, so the round stays pending. Enough rows to overflow the test
          // viewport so a bottom-anchor would cull the question off the top.
          for (var i = 0; i < 40; i++)
            {
              'id': 'evt-$i',
              'kind': 'message',
              'role': 'assistant',
              'content': 'assistant follow-up $i',
              'timestamp':
                  '2024-01-02T03:05:${(5 + i).toString().padLeft(2, '0')}Z',
            },
        ];
        final adapter = _FakeAdapter(statusCode: 200, body: body);
        await tester.pumpWidget(
          _harness(store: store, adapter: adapter, conversationId: 'conv-1'),
        );
        await tester.pumpAndSettle();

        // The unanswered question is on screen (ensureVisible built + scrolled it
        // into view) even though 40 later messages sit below it.
        expect(find.byType(QuestionCard), findsOneWidget);
        expect(find.text('Which unanswered path?'), findsOneWidget);
        // It won over the bottom-anchor: the NEWEST assistant message is pushed
        // off-screen below (the lazy ListView has not built it).
        expect(find.text('assistant follow-up 39'), findsNothing);
      },
    );

    testWidgets(
      'an ANSWERED question does NOT win the scroll target — the chat still '
      'opens at the bottom (PRD §2.2 / §2.1)',
      (tester) async {
        // PRD §2.2: only an UNANSWERED round wins the scroll target. A question
        // the user already answered (a user bubble follows it — the echoed answer
        // summary) must not hijack the open; the chat anchors on the newest
        // message as usual (§2.1).
        final store = InMemoryAccountStore();
        await _seedActiveAccount(store);
        final body = <Map<String, Object?>>[
          {
            'id': 'evt-q',
            'kind': 'message',
            'timestamp': '2024-01-02T03:04:00Z',
            'schema': 'pockethands.question.v1',
            'round_id': 'qr_answered',
            'origin': 'agent_clarify',
            'conversation_id': 'conv-1',
            'questions': <Map<String, Object?>>[
              {
                'id': 'q1',
                'header': 'Pick',
                'prompt': 'Which answered path?',
                'multiSelect': false,
                'options': <Map<String, Object?>>[
                  {'id': 'a', 'label': 'Option A'},
                  {'id': 'b', 'label': 'Option B'},
                ],
              },
            ],
          },
          // The user's answer echo immediately after the round marks it answered.
          {
            'id': 'evt-answer',
            'kind': 'message',
            'role': 'user',
            'content': 'I chose Option A',
            'timestamp': '2024-01-02T03:04:30Z',
          },
          for (var i = 0; i < 40; i++)
            {
              'id': 'evt-$i',
              'kind': 'message',
              'role': 'assistant',
              'content': 'post-answer line $i',
              'timestamp':
                  '2024-01-02T03:05:${(5 + i).toString().padLeft(2, '0')}Z',
            },
        ];
        final adapter = _FakeAdapter(statusCode: 200, body: body);
        await tester.pumpWidget(
          _harness(store: store, adapter: adapter, conversationId: 'conv-1'),
        );
        await tester.pumpAndSettle();

        // Bottom-anchored on the newest message; the answered question is culled
        // off the top by the lazy ListView (it did NOT win the scroll target).
        expect(find.text('post-answer line 39'), findsOneWidget);
        expect(find.byType(QuestionCard), findsNothing);
      },
    );

    testWidgets(
      'a "pending question" indicator appears while a round is unanswered '
      '(PRD §2.2 deliverable 2)',
      (tester) async {
        // PRD §2.2 acceptance: "A pending question indicator appears while a round
        // is unanswered and clears once answered." Here the agent asked a
        // question and only assistant chatter follows — the round stays pending,
        // so the indicator strip is mounted under the status pill.
        final store = InMemoryAccountStore();
        await _seedActiveAccount(store);
        final body = <Map<String, Object?>>[
          {
            'id': 'evt-q',
            'kind': 'message',
            'timestamp': '2024-01-02T03:04:00Z',
            'schema': 'pockethands.question.v1',
            'round_id': 'qr_pending',
            'origin': 'agent_clarify',
            'conversation_id': 'conv-1',
            'questions': <Map<String, Object?>>[
              {
                'id': 'q1',
                'header': 'Pick',
                'prompt': 'Which unanswered path?',
                'multiSelect': false,
                'options': <Map<String, Object?>>[
                  {'id': 'a', 'label': 'Option A'},
                  {'id': 'b', 'label': 'Option B'},
                ],
              },
            ],
          },
          {
            'id': 'evt-chatter',
            'kind': 'message',
            'role': 'assistant',
            'content': 'still thinking it over',
            'timestamp': '2024-01-02T03:05:00Z',
          },
        ];
        final adapter = _FakeAdapter(statusCode: 200, body: body);
        await tester.pumpWidget(
          _harness(store: store, adapter: adapter, conversationId: 'conv-1'),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('chat-pending-question-indicator')),
          findsOneWidget,
        );
        expect(find.text('Question awaiting your answer'), findsOneWidget);
      },
    );

    testWidgets(
      'the "pending question" indicator clears once the round is answered '
      '(PRD §2.2 deliverable 2)',
      (tester) async {
        // PRD §2.2: the indicator must clear once answered. A user bubble follows
        // the round (the echoed answer summary), so the round is no longer
        // pending and the indicator is NOT mounted.
        final store = InMemoryAccountStore();
        await _seedActiveAccount(store);
        final body = <Map<String, Object?>>[
          {
            'id': 'evt-q',
            'kind': 'message',
            'timestamp': '2024-01-02T03:04:00Z',
            'schema': 'pockethands.question.v1',
            'round_id': 'qr_answered',
            'origin': 'agent_clarify',
            'conversation_id': 'conv-1',
            'questions': <Map<String, Object?>>[
              {
                'id': 'q1',
                'header': 'Pick',
                'prompt': 'Which answered path?',
                'multiSelect': false,
                'options': <Map<String, Object?>>[
                  {'id': 'a', 'label': 'Option A'},
                  {'id': 'b', 'label': 'Option B'},
                ],
              },
            ],
          },
          {
            'id': 'evt-answer',
            'kind': 'message',
            'role': 'user',
            'content': 'I chose Option A',
            'timestamp': '2024-01-02T03:04:30Z',
          },
        ];
        final adapter = _FakeAdapter(statusCode: 200, body: body);
        await tester.pumpWidget(
          _harness(store: store, adapter: adapter, conversationId: 'conv-1'),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('chat-pending-question-indicator')),
          findsNothing,
        );
        expect(find.text('Question awaiting your answer'), findsNothing);
      },
    );

    testWidgets('shows the unauthorized state on a 401', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 401, body: const {});
      await tester.pumpWidget(
        _harness(store: store, adapter: adapter, conversationId: 'conv-1'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sign-in required'), findsOneWidget);
    });

    testWidgets('shows the error state when the very first poll fails', (
      tester,
    ) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 500, body: const {});
      await tester.pumpWidget(
        _harness(store: store, adapter: adapter, conversationId: 'conv-1'),
      );
      await tester.pumpAndSettle();
      expect(find.text("Couldn't load messages"), findsOneWidget);
    });

    testWidgets('polls every interval and advances the timestamp cursor', (
      tester,
    ) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.script([
        // First poll: one user message.
        <Map<String, Object?>>[
          {
            'id': 'evt-1',
            'kind': 'message',
            'role': 'user',
            'content': 'first',
            'timestamp': '2024-01-02T03:04:05Z',
          },
        ],
        // Second poll: one new assistant message.
        <Map<String, Object?>>[
          {
            'id': 'evt-2',
            'kind': 'message',
            'role': 'assistant',
            'content': 'second',
            'timestamp': '2024-01-02T03:04:10Z',
          },
        ],
      ]);
      await tester.pumpWidget(
        _harness(
          store: store,
          adapter: adapter,
          conversationId: 'conv-1',
          // Use a very short interval and pump past it.
          pollInterval: const Duration(milliseconds: 50),
        ),
      );
      // NOTE: a periodic poll timer is always pending here, so `pumpAndSettle`
      // would never settle. Pump bounded frames instead (enough to drain the
      // first poll's async + paint).
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      expect(find.text('first'), findsOneWidget);

      // Let the 50ms timer fire and the second response paint.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 10));

      expect(find.text('first'), findsOneWidget);
      expect(find.text('second'), findsOneWidget);

      final eventReqs = adapter.requests
          .where((r) => r.uri.path.contains('/events/search'))
          .toList();
      expect(eventReqs.length, greaterThanOrEqualTo(2));
      // First poll: no cursor.
      expect(
        eventReqs[0].uri.queryParameters.containsKey('timestamp__gte'),
        isFalse,
      );
      // Second poll: cursor is the timestamp of evt-1.
      expect(
        eventReqs[1].uri.queryParameters['timestamp__gte'],
        DateTime.utc(2024, 1, 2, 3, 4, 5).toIso8601String(),
      );
    });

    testWidgets('de-duplicates events that come back on two polls', (
      tester,
    ) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // Both polls return the same event — the screen must show ONE
      // bubble, not two.
      final dupedRow = <Map<String, Object?>>[
        {
          'id': 'evt-dup',
          'kind': 'message',
          'role': 'user',
          'content': 'only once',
          'timestamp': '2024-01-02T03:04:05Z',
        },
      ];
      adapter.script([dupedRow, dupedRow]);
      await tester.pumpWidget(
        _harness(
          store: store,
          adapter: adapter,
          conversationId: 'conv-1',
          pollInterval: const Duration(milliseconds: 50),
        ),
      );
      // Periodic poll timer stays pending → use bounded pumps, not
      // pumpAndSettle (which would hang forever).
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 10));

      expect(find.text('only once'), findsOneWidget);
    });

    testWidgets('stops polling once the screen is disposed', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      await tester.pumpWidget(
        _harness(
          store: store,
          adapter: adapter,
          conversationId: 'conv-1',
          pollInterval: const Duration(milliseconds: 30),
        ),
      );
      // Periodic poll timer stays pending → bounded pumps, not pumpAndSettle.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // Confirm at least one poll happened.
      final before = adapter.requests.length;
      expect(before, greaterThanOrEqualTo(1));

      // Replace the widget tree — autoDispose should cancel the
      // controller and its scheduled timer.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 150));
      final after = adapter.requests.length;
      // No new requests should have been fired after disposal. Allow
      // for one in-flight request that hadn't returned yet when we
      // tore down — but the count should not grow unboundedly.
      expect(after - before, lessThanOrEqualTo(1));
    });
  });

  group('agentStatusFromRaw', () {
    test('maps known server states onto the right bucket', () {
      expect(agentStatusFromRaw('running'), AgentStatus.running);
      expect(agentStatusFromRaw('RUNNING'), AgentStatus.running);
      expect(agentStatusFromRaw('loop_running'), AgentStatus.running);
      expect(
        agentStatusFromRaw('awaiting_user_input'),
        AgentStatus.awaitingInput,
      );
      expect(
        agentStatusFromRaw('awaitingUserInput'),
        AgentStatus.awaitingInput,
      );
      expect(agentStatusFromRaw('error'), AgentStatus.error);
      expect(agentStatusFromRaw('failed'), AgentStatus.error);
      expect(agentStatusFromRaw('paused'), AgentStatus.paused);
      expect(agentStatusFromRaw('finished'), AgentStatus.idle);
      expect(agentStatusFromRaw('stopped'), AgentStatus.idle);
    });

    test('routes unknown / null values to idle (defensive default)', () {
      expect(agentStatusFromRaw(null), AgentStatus.idle);
      expect(agentStatusFromRaw(''), AgentStatus.idle);
      expect(
        agentStatusFromRaw('brand-new-state-we-dont-know-yet'),
        AgentStatus.idle,
      );
    });
  });

  group('latestAgentStatus', () {
    test('returns idle when there are no agent_state_change events', () {
      final events = [
        ConversationEvent.fromJson({
          'id': 'm1',
          'kind': 'message',
          'role': 'user',
          'content': 'hi',
        })!,
      ];
      expect(latestAgentStatus(events), AgentStatus.idle);
    });

    test('returns the status of the last agent_state_change event', () {
      final events = [
        ConversationEvent.fromJson({
          'id': 's1',
          'kind': 'agent_state_change',
          'agent_state': 'running',
        })!,
        ConversationEvent.fromJson({
          'id': 'm1',
          'kind': 'message',
          'role': 'assistant',
          'content': 'still here',
        })!,
        ConversationEvent.fromJson({
          'id': 's2',
          'kind': 'agent_state_change',
          'agent_state': 'awaiting_user_input',
        })!,
      ];
      expect(latestAgentStatus(events), AgentStatus.awaitingInput);
    });
  });

  group('StatusPill widget', () {
    Widget wrap(Widget child) {
      return MaterialApp(home: Scaffold(body: child));
    }

    testWidgets('renders nothing when idle and showWhenIdle is false', (
      tester,
    ) async {
      await tester.pumpWidget(wrap(const StatusPill(status: AgentStatus.idle)));
      expect(find.text('Idle'), findsNothing);
      expect(find.text('Running'), findsNothing);
    });

    testWidgets('renders the running label when status is running', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(const StatusPill(status: AgentStatus.running)),
      );
      expect(find.text('Running'), findsOneWidget);
    });

    testWidgets('renders the awaiting input label', (tester) async {
      await tester.pumpWidget(
        wrap(const StatusPill(status: AgentStatus.awaitingInput)),
      );
      expect(find.text('Awaiting input'), findsOneWidget);
    });

    testWidgets('renders the error label', (tester) async {
      await tester.pumpWidget(
        wrap(const StatusPill(status: AgentStatus.error)),
      );
      expect(find.text('Error'), findsOneWidget);
    });

    testWidgets('renders the paused label', (tester) async {
      await tester.pumpWidget(
        wrap(const StatusPill(status: AgentStatus.paused)),
      );
      expect(find.text('Paused'), findsOneWidget);
    });
  });

  group('ChatScreen status pill integration', () {
    testWidgets(
      'pill stays hidden when the backlog has no agent_state_change events',
      (tester) async {
        final store = InMemoryAccountStore();
        await _seedActiveAccount(store);
        final adapter = _FakeAdapter(
          statusCode: 200,
          body: <Map<String, Object?>>[
            {
              'id': 'evt-1',
              'kind': 'message',
              'role': 'user',
              'content': 'Hello',
              'timestamp': '2024-01-02T03:04:05Z',
            },
          ],
        );
        await tester.pumpWidget(
          _harness(store: store, adapter: adapter, conversationId: 'conv-1'),
        );
        await tester.pumpAndSettle();
        expect(find.text('Hello'), findsOneWidget);
        // No agent_state_change in the backlog → no pill visible.
        expect(find.text('Running'), findsNothing);
        expect(find.text('Awaiting input'), findsNothing);
        expect(find.text('Error'), findsNothing);
        expect(find.text('Paused'), findsNothing);
      },
    );

    testWidgets(
      'shows the running pill when the backlog ends with running state',
      (tester) async {
        final store = InMemoryAccountStore();
        await _seedActiveAccount(store);
        final adapter = _FakeAdapter(
          statusCode: 200,
          body: <Map<String, Object?>>[
            {
              'id': 'evt-1',
              'kind': 'message',
              'role': 'user',
              'content': 'Do a thing',
              'timestamp': '2024-01-02T03:04:05Z',
            },
            {
              'id': 'evt-2',
              'kind': 'agent_state_change',
              'agent_state': 'running',
              'timestamp': '2024-01-02T03:04:06Z',
            },
          ],
        );
        await tester.pumpWidget(
          _harness(store: store, adapter: adapter, conversationId: 'conv-1'),
        );
        await tester.pumpAndSettle();
        expect(find.text('Running'), findsOneWidget);
      },
    );

    testWidgets('pill transitions running → awaiting input across two polls', (
      tester,
    ) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.script([
        // First poll: agent starts running.
        <Map<String, Object?>>[
          {
            'id': 'evt-1',
            'kind': 'agent_state_change',
            'agent_state': 'running',
            'timestamp': '2024-01-02T03:04:05Z',
          },
        ],
        // Second poll: agent transitions to awaiting input.
        <Map<String, Object?>>[
          {
            'id': 'evt-2',
            'kind': 'agent_state_change',
            'agent_state': 'awaiting_user_input',
            'timestamp': '2024-01-02T03:04:10Z',
          },
        ],
      ]);
      // Use a long interval so the first pumpAndSettle only fires
      // the initial poll. Pumping past the interval below triggers
      // the second poll explicitly.
      await tester.pumpWidget(
        _harness(
          store: store,
          adapter: adapter,
          conversationId: 'conv-1',
          pollInterval: const Duration(seconds: 5),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Running'), findsOneWidget);
      expect(find.text('Awaiting input'), findsNothing);

      // Fire the next poll by advancing past the interval.
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();

      expect(find.text('Running'), findsNothing);
      expect(find.text('Awaiting input'), findsOneWidget);
    });

    testWidgets(
      'a poll with no agent_state_change events preserves the prior status',
      (tester) async {
        final store = InMemoryAccountStore();
        await _seedActiveAccount(store);
        final adapter = _FakeAdapter();
        adapter.script([
          // First poll: agent starts running.
          <Map<String, Object?>>[
            {
              'id': 'evt-1',
              'kind': 'agent_state_change',
              'agent_state': 'running',
              'timestamp': '2024-01-02T03:04:05Z',
            },
          ],
          // Second poll: only a message — no state change.
          <Map<String, Object?>>[
            {
              'id': 'evt-2',
              'kind': 'message',
              'role': 'assistant',
              'content': 'mid-stream chatter',
              'timestamp': '2024-01-02T03:04:10Z',
            },
          ],
        ]);
        await tester.pumpWidget(
          _harness(
            store: store,
            adapter: adapter,
            conversationId: 'conv-1',
            pollInterval: const Duration(seconds: 5),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Running'), findsOneWidget);

        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();

        // Pill must STILL say Running — the second poll didn't carry a
        // state transition, so the prior status is preserved.
        expect(find.text('Running'), findsOneWidget);
        expect(find.text('mid-stream chatter'), findsOneWidget);
      },
    );
  });

  group('ChatEventsController', () {
    test(
      'refresh fires an immediate poll regardless of the schedule',
      () async {
        final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
        final container = ProviderContainer(
          overrides: [
            authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
            chatEventsPollIntervalProvider.overrideWithValue(
              const Duration(days: 1),
            ),
          ],
        );
        addTearDown(container.dispose);
        // Hold a live subscription so AutoDispose doesn't immediately
        // tear the controller down after `read`.
        final sub = container.listen(
          chatEventsControllerProvider('conv-1'),
          (_, _) {},
        );
        addTearDown(sub.close);
        // Touching the provider boots the controller and fires poll #1.
        final notifier = container.read(
          chatEventsControllerProvider('conv-1').notifier,
        );
        // Wait for the initial poll to complete.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final before = adapter.requests.length;
        expect(
          before,
          greaterThanOrEqualTo(1),
          reason: 'initial poll should have fired',
        );
        await notifier.refresh();
        expect(adapter.requests.length, greaterThan(before));
      },
    );

    // ---- T-C8 FOLLOW-UP: gate the 2s poll on the connectivity signal ----

    int eventPolls(_FakeAdapter adapter) => adapter.requests
        .where((r) => r.uri.path.contains('/events/search'))
        .length;

    test('CONFIRMED offline skips the network poll entirely', () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final source = _FakeConnectivitySource(const [ConnectivityResult.none]);
      final container = ProviderContainer(
        overrides: [
          authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
          chatEventsPollIntervalProvider.overrideWithValue(
            const Duration(days: 1),
          ),
          connectivitySourceProvider.overrideWithValue(source),
        ],
      );
      addTearDown(container.dispose);
      // Let the connectivity controller's async probe settle to offline BEFORE
      // the chat controller boots — otherwise its first poll reads the
      // pre-probe `unknown` (which counts as online) and would fetch.
      final connSub = container.listen(
        connectivityControllerProvider,
        (_, _) {},
      );
      addTearDown(connSub.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(connectivityControllerProvider).isOffline, isTrue);

      final sub = container.listen(
        chatEventsControllerProvider('conv-offline'),
        (_, _) {},
      );
      addTearDown(sub.close);
      container.read(chatEventsControllerProvider('conv-offline').notifier);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        eventPolls(adapter),
        0,
        reason: 'no /events/search fetch should fire while offline',
      );
    });

    test('offline→online transition resumes the poll', () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final source = _FakeConnectivitySource(const [ConnectivityResult.none]);
      final container = ProviderContainer(
        overrides: [
          authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
          chatEventsPollIntervalProvider.overrideWithValue(
            const Duration(days: 1),
          ),
          connectivitySourceProvider.overrideWithValue(source),
        ],
      );
      addTearDown(container.dispose);
      final connSub = container.listen(
        connectivityControllerProvider,
        (_, _) {},
      );
      addTearDown(connSub.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final sub = container.listen(
        chatEventsControllerProvider('conv-resume'),
        (_, _) {},
      );
      addTearDown(sub.close);
      container.read(chatEventsControllerProvider('conv-resume').notifier);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(eventPolls(adapter), 0, reason: 'offline at boot → no poll');

      // Regained link → the controller's connectivity listener kicks a poll.
      source.emit(const [ConnectivityResult.wifi]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        eventPolls(adapter),
        greaterThanOrEqualTo(1),
        reason: 'reconnect should resume the poll',
      );
    });

    // ---- T13b: client send-timeout → Failed/Retry ----

    ProviderContainer t13bContainer(_FakeAdapter adapter) {
      final container = ProviderContainer(
        overrides: [
          authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
          chatEventsPollIntervalProvider.overrideWithValue(
            const Duration(days: 1),
          ),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    ChatEventsController bootController(
      ProviderContainer container,
      String id,
    ) {
      final sub = container.listen(chatEventsControllerProvider(id), (_, _) {});
      addTearDown(sub.close);
      return container.read(chatEventsControllerProvider(id).notifier);
    }

    int sendCount(_FakeAdapter adapter) => adapter.requests
        .where((r) => r.uri.path.contains('/send-message'))
        .length;

    Map<String, Object?> userEcho(String text) => <String, Object?>{
      'id': 'srv-$text',
      'kind': 'message',
      'role': 'user',
      'timestamp': '2024-01-02T03:04:05Z',
      'content': [
        {'type': 'text', 'text': text},
      ],
    };

    test(
      'armOptimisticTimeout flips the optimistic row to sendFailed',
      () async {
        final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
        final container = t13bContainer(adapter);
        final notifier = bootController(container, 'conv-t13b-1');
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final id = notifier.addOptimisticUserMessage('stuck message');
        notifier.armOptimisticTimeout(
          id,
          timeout: const Duration(milliseconds: 40),
        );
        // Before the timeout: in-flight, not failed.
        expect(notifier.state.optimistic.single.sendFailed, isFalse);

        await Future<void>.delayed(const Duration(milliseconds: 80));
        // After the timeout with no server echo: flipped to Failed.
        expect(notifier.state.optimistic, hasLength(1));
        expect(notifier.state.optimistic.single.sendFailed, isTrue);
      },
    );

    test('reconciliation cancels the timeout (no false failure)', () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final container = t13bContainer(adapter);
      final notifier = bootController(container, 'conv-t13b-2');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final id = notifier.addOptimisticUserMessage('echome');
      notifier.armOptimisticTimeout(
        id,
        timeout: const Duration(milliseconds: 40),
      );
      // The next poll echoes the user message — reconcile should drop the
      // optimistic row and cancel its armed timer.
      adapter.reply(statusCode: 200, body: <Object>[userEcho('echome')]);
      await notifier.refresh();
      expect(notifier.state.optimistic, isEmpty);

      // Waiting past the timeout must NOT resurrect a Failed bubble.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(notifier.state.optimistic, isEmpty);
    });

    test(
      'retryOptimistic re-sends exactly once and clears the failed flag',
      () async {
        final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
        final container = t13bContainer(adapter);
        final notifier = bootController(container, 'conv-t13b-3');
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final id = notifier.addOptimisticUserMessage('retry me');
        notifier.armOptimisticTimeout(
          id,
          timeout: const Duration(milliseconds: 20),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(notifier.state.optimistic.single.sendFailed, isTrue);
        expect(sendCount(adapter), 0, reason: 'arming alone never sends');

        // Double-tap Retry before the first re-POST resolves → exactly one send.
        final f1 = notifier.retryOptimistic(id);
        final f2 = notifier.retryOptimistic(id);
        await Future.wait(<Future<void>>[f1, f2]);

        expect(sendCount(adapter), 1, reason: 'Retry re-enqueues exactly once');
        // A 200 send clears the Failed flag — the bubble is in-flight again.
        expect(notifier.state.optimistic.single.sendFailed, isFalse);
      },
    );

    test('discardOptimistic removes a Failed bubble', () async {
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      final container = t13bContainer(adapter);
      final notifier = bootController(container, 'conv-t13b-4');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final id = notifier.addOptimisticUserMessage('discard me');
      notifier.armOptimisticTimeout(
        id,
        timeout: const Duration(milliseconds: 20),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(notifier.state.optimistic.single.sendFailed, isTrue);

      notifier.discardOptimistic(id);
      expect(notifier.state.optimistic, isEmpty);
    });
  });

  group('MessageBubble — T13b Failed send', () {
    testWidgets('a Failed optimistic row shows Retry + Discard', (
      tester,
    ) async {
      var retried = 0;
      var discarded = 0;
      final event = ConversationEvent.optimisticUserMessage(
        id: 'optimistic-x',
        text: 'did this send?',
      ).copyWith(sendFailed: true);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MessageBubble(
              event: event,
              onRetry: () => retried++,
              onDiscard: () => discarded++,
            ),
          ),
        ),
      );

      expect(find.text('Failed to send'), findsOneWidget);
      expect(find.byKey(const ValueKey('optimistic-retry')), findsOneWidget);
      expect(find.byKey(const ValueKey('optimistic-discard')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('optimistic-retry')));
      await tester.tap(find.byKey(const ValueKey('optimistic-discard')));
      expect(retried, 1);
      expect(discarded, 1);
    });

    testWidgets('an in-flight optimistic row shows no Failed affordance', (
      tester,
    ) async {
      final event = ConversationEvent.optimisticUserMessage(
        id: 'optimistic-y',
        text: 'still sending',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: MessageBubble(event: event)),
        ),
      );
      expect(find.text('Failed to send'), findsNothing);
      expect(find.byKey(const ValueKey('optimistic-retry')), findsNothing);
    });
  });
}
