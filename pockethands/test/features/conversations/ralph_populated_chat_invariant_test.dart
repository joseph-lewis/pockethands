// B-AC5 / B-Test-3 (PRD §12.5, §12.6): on a POPULATED chat (≥1 message), the
// ONLY Ralph-mode differentiation is the orange colour + the pre-existing
// `RalphComposerStatusStrip` / `_RalphDraftingBubble`. No new structural chrome
// is added to the message list, and the Ralph empty-state placeholder never
// bleeds into a chat that already has messages. (Guards B-G3.)
//
// The message list is mode-blind BY CONSTRUCTION: `_MessageList` /
// `MessageBubble` take no `isRalph` / `ComposerMode` argument — only the
// empty-state `_ChatEmpty` is mode-aware (B-AC4). This file locks that down with
//   1. a widget test that pumps the FULL `ChatScreen` with the SAME populated
//      backlog in both modes and asserts the rendered message chrome (bubble
//      count + keys) is IDENTICAL, only the resolved theme outline differs
//      (orange in Ralph, deep-purple base in Agent), the Ralph placeholder is
//      absent in both, and the ONLY Ralph-NAMED widget on the page is the
//      pre-existing `RalphComposerStatusStrip` (no new `RalphX` chrome); and
//   2. two source guards: `_MessageList`'s constructor never grows a Ralph/mode
//      parameter, AND in the populated build path `isRalph` gates nothing but
//      the scoped orange `Theme` wrap — so no future edit can add a Ralph-only
//      banner/badge/toolbar to a populated chat.
//
// The harness mirrors `test/chat_screen_test.dart` (same `_FakeAdapter`, stubbed
// api/oauth, a one-route GoRouter, a day-long poll interval so `pumpAndSettle`
// only fires the initial backlog poll) plus the composer-mode store override
// from `ralph_empty_state_test.dart` so the mode is deterministic on first
// settle. `ralphStatusTilePollIntervalProvider` is also stretched to a day so
// the (Ralph-only) status strip never schedules a live re-poll during settle.

import 'dart:convert';
import 'dart:io';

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
import 'package:pockethands/features/conversations/composer_mode.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/features/conversations/message_bubble.dart';
import 'package:pockethands/features/conversations/ralph_composer_status_strip.dart';
import 'package:pockethands/features/conversations/ralph_theme.dart';
import 'package:pockethands/widgets/ralph_status_tile.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter({this.statusCode = 200, this.body = const <Object>[]});

  int statusCode;
  Object body;
  final List<RequestOptions> requests = <RequestOptions>[];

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
    const Account(userId: 'github:42', jwt: 'jwt.payload.sig', login: 'octocat'),
  );
}

/// A two-message backlog (one user, one assistant) — enough to make the chat
/// "populated" so `_MessageList` renders instead of `_ChatEmpty`.
const List<Map<String, Object?>> _populatedBacklog = <Map<String, Object?>>[
  {
    'id': 'evt-1',
    'kind': 'message',
    'role': 'user',
    'content': 'Hello Ralph',
    'timestamp': '2024-01-02T03:04:05Z',
  },
  {
    'id': 'evt-2',
    'kind': 'message',
    'role': 'assistant',
    'content': 'Hello human',
    'timestamp': '2024-01-02T03:04:06Z',
  },
];

ProviderScope _harness({
  required AccountStore store,
  required _FakeAdapter adapter,
  required String conversationId,
  required ComposerMode mode,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider.overrideWithValue(_StubGitHubOAuthService()),
      chatEventsPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      // The Ralph-only status strip polls on its own timer; stretch it so the
      // initial settle doesn't race a live re-poll (mirrors the strip test).
      ralphStatusTilePollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      composerModeStoreProvider.overrideWithValue(
        InMemoryComposerModeStore(
          {composerModeKeyForConversation(conversationId): mode},
        ),
      ),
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

/// One populated-chat render in [mode]. Captures everything B-AC5 cares about:
/// the message-bubble keys (in tree order), the theme outline resolved INSIDE
/// the message list, and the distinct set of Ralph-NAMED widget runtimeTypes
/// present anywhere on the page.
typedef _Rendered = ({
  List<String> bubbleKeys,
  Color outline,
  Set<String> ralphNamedTypes,
});

Future<_Rendered> _pumpPopulated(
  WidgetTester tester, {
  required ComposerMode mode,
}) async {
  final store = InMemoryAccountStore();
  await _seedActiveAccount(store);
  final adapter = _FakeAdapter(statusCode: 200, body: _populatedBacklog);
  await tester.pumpWidget(_harness(
    store: store,
    adapter: adapter,
    conversationId: 'conv-1',
    mode: mode,
  ));
  await tester.pumpAndSettle();

  // The bubbles rendered — collect their ValueKeys in tree order.
  final bubbleKeys = tester
      .widgetList<MessageBubble>(find.byType(MessageBubble))
      .map((w) => (w.key! as ValueKey<String>).value)
      .toList();

  // Resolve the theme outline from a context INSIDE the message list (the
  // user-message Text is a descendant of `_MessageList`, which sits under the
  // Ralph `Theme` override in Ralph mode). This is exactly the role the
  // borderSide-less composer `OutlineInputBorder` derives its colour from.
  final outline = Theme.of(tester.element(find.text('Hello Ralph')))
      .colorScheme
      .outline;

  // Any widget whose runtimeType name mentions "Ralph" is Ralph-specific
  // chrome. On a populated chat the only allowed one is the pre-existing strip;
  // a new RalphBanner/RalphBadge/etc. would surface here and fail B-AC5.
  final ralphNamedTypes = <String>{
    for (final w in tester.allWidgets)
      if (w.runtimeType.toString().contains('Ralph'))
        w.runtimeType.toString(),
  };

  return (
    bubbleKeys: bubbleKeys,
    outline: outline,
    ralphNamedTypes: ralphNamedTypes,
  );
}

void main() {
  // The app's real base theme (app.dart): deep-purple-seeded, dark by default.
  final baseOutline = ColorScheme.fromSeed(
    seedColor: Colors.deepPurple,
    brightness: Brightness.dark,
  ).outline;

  group('B-AC5: populated chat adds no chrome beyond colour + existing strip',
      () {
    testWidgets(
        'Ralph mode recolours the populated chat orange, mounts only the '
        'pre-existing strip, and adds no empty-state / per-message chrome',
        (tester) async {
      final r = await _pumpPopulated(tester, mode: ComposerMode.ralph);

      // Both message bubbles render — the chat is populated, not empty.
      expect(find.text('Hello Ralph'), findsOneWidget);
      expect(find.text('Hello human'), findsOneWidget);
      expect(r.bubbleKeys, <String>['event-evt-1', 'event-evt-2']);

      // The orange theme is in effect on the populated chat (B-G1): the outline
      // role the composer's OutlineInputBorder reads is the single brand token.
      expect(r.outline, kRalphOrange);

      // The pre-existing Ralph status strip is the allowed differentiator …
      expect(find.byType(RalphComposerStatusStrip), findsOneWidget);
      // … and it is the ONLY Ralph-NAMED widget on the page. A new Ralph-only
      // banner/badge/toolbar would add another `RalphX` type here and fail.
      // (`RalphStatusTile`, the strip's own child, may or may not have surfaced
      // depending on the stubbed loop status — both are pre-existing strip
      // internals, so the allowed set is bounded to those two.)
      expect(
        r.ralphNamedTypes.difference(
          <String>{'RalphComposerStatusStrip', 'RalphStatusTile'},
        ),
        isEmpty,
        reason: 'Unexpected Ralph-only widget(s) on a populated chat: '
            '${r.ralphNamedTypes}. B-AC5 allows only the pre-existing strip.',
      );

      // The Ralph EMPTY-STATE placeholder must NOT bleed into a populated chat
      // (B-G3: once there is text, the only differentiation is the colour).
      expect(find.text('Ralph mode'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Icon &&
              w.icon == Icons.autorenew &&
              w.size == 64 &&
              w.color == kRalphOrange,
        ),
        findsNothing,
      );

      // No drafting bubble is fabricated just because we're in Ralph mode — it
      // only appears mid-draft, which this idle backlog is not.
      expect(find.byKey(const ValueKey('ralph-drafting-bubble')), findsNothing);
    });

    testWidgets(
        'the message chrome is IDENTICAL across modes — Agent mode mounts no '
        'Ralph chrome and keeps the base outline', (tester) async {
      final agent = await _pumpPopulated(tester, mode: ComposerMode.agent);
      // Agent mode renders the same bubbles in the same order …
      expect(agent.bubbleKeys, <String>['event-evt-1', 'event-evt-2']);
      // … keeps the unchanged deep-purple base outline (no orange leak) …
      expect(agent.outline, baseOutline);
      expect(agent.outline, isNot(kRalphOrange));
      // … mounts NO Ralph-named chrome at all (strip is Ralph-mode-only) …
      expect(agent.ralphNamedTypes, isEmpty);
      expect(find.byType(RalphComposerStatusStrip), findsNothing);
      // … and the Ralph placeholder never appears in Agent mode either.
      expect(find.text('Ralph mode'), findsNothing);

      final ralph = await _pumpPopulated(tester, mode: ComposerMode.ralph);

      // The ONLY differences between the two populated renders are (a) the
      // theme outline (colour) and (b) the pre-existing strip. The structural
      // message chrome — bubble count, keys, order — is byte-for-byte
      // identical, proving Ralph mode adds no new per-message chrome (B-AC5).
      expect(ralph.bubbleKeys, agent.bubbleKeys);
      expect(
        find.byType(MessageBubble),
        findsNWidgets(agent.bubbleKeys.length),
      );
      expect(ralph.outline, isNot(agent.outline));
      expect(ralph.outline, kRalphOrange);
    });
  });

  group('B-AC5 source guards (no per-message / populated-chat Ralph chrome)',
      () {
    File chatScreenSrc() {
      final f = File('lib/features/conversations/chat_screen.dart');
      expect(
        f.existsSync(),
        isTrue,
        reason: 'chat_screen.dart not found — run from the pockethands '
            'package root. cwd=${Directory.current.path}',
      );
      return f;
    }

    test('the populated message list is mode-blind by construction', () {
      // `_MessageList` / `MessageBubble` must never gain a Ralph/mode parameter
      // — that is what keeps the populated chat free of per-message Ralph
      // chrome (B-AC5). Only `_ChatEmpty` is mode-aware (B-AC4). If a future
      // edit threads `isRalph` / `ComposerMode` into the message-rendering
      // path, this fails.
      final src = chatScreenSrc().readAsStringSync();
      final classStart = src.indexOf('class _MessageList');
      expect(classStart, greaterThanOrEqualTo(0),
          reason: '_MessageList not found — re-locate by symbol (line numbers '
              'drift, PRD §12.8).');
      final ctor = RegExp(
        r'const _MessageList\(\{([^}]*)\}\)',
        dotAll: true,
      ).firstMatch(src.substring(classStart));
      expect(ctor, isNotNull,
          reason: '_MessageList constructor shape changed unexpectedly.');
      final params = ctor!.group(1)!;
      expect(params.contains('required this.messages'), isTrue);
      expect(params.contains('required this.conversationId'), isTrue);
      for (final banned in const ['isRalph', 'ComposerMode', 'ralph']) {
        expect(
          params.contains(banned),
          isFalse,
          reason: '_MessageList constructor must stay mode-blind, but it '
              'references "$banned". The populated chat may only differ from '
              'Agent mode by the scoped orange theme — no per-message Ralph '
              'chrome (B-AC5 / B-G3).',
        );
      }
    });

    test('in the populated build path, isRalph gates ONLY the orange Theme', () {
      // On a populated chat the empty-state widget never renders, so the only
      // way new Ralph-only chrome could appear is an `isRalph ? Widget(...)`
      // conditional somewhere in the ChatScreen build region (everything before
      // the `_ChatEmpty` class). Lock that region down: the sole `isRalph ?`
      // ternary there must be the scoped `ralphChatTheme` Theme wrap (B-AC1).
      // Any second `isRalph ?` is new populated-chat chrome → fails B-AC5.
      final src = chatScreenSrc().readAsStringSync();
      final emptyAt = src.indexOf('class _ChatEmpty');
      expect(emptyAt, greaterThanOrEqualTo(0),
          reason: '_ChatEmpty not found — re-locate by symbol (PRD §12.8).');
      final buildRegion = src.substring(0, emptyAt);

      final ternaries = RegExp(r'isRalph\s*\?').allMatches(buildRegion).length;
      expect(
        ternaries,
        1,
        reason: 'Exactly one `isRalph ?` conditional is allowed in the '
            'ChatScreen build path (the orange Theme wrap). Found $ternaries '
            '— a second one is new Ralph-only chrome on a populated chat '
            '(B-AC5 / B-G3).',
      );
      expect(
        buildRegion.contains(
          RegExp(r'isRalph\s*\?\s*Theme\(\s*data:\s*ralphChatTheme', dotAll: true),
        ),
        isTrue,
        reason: 'The single populated-path `isRalph ?` must be the '
            '`ralphChatTheme` Theme wrap (colour only).',
      );
    });
  });
}
