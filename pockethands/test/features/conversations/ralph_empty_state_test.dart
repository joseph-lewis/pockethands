// B-AC4 / B-Test-2 (PRD §12.5, §12.6): the empty chat shows a Ralph-specific
// placeholder (distinct icon + title + body) when the conversation is in Ralph
// mode, and the original agent placeholder otherwise.
//
// `_ChatEmpty` (chat_screen.dart) is now mode-aware via an `isRalph` flag
// threaded from `ChatScreen.build` → `_body` → the empty-state widget. This
// test pumps the FULL `ChatScreen` with an empty backlog and flips the
// per-conversation composer mode by overriding `composerModeStoreProvider`
// with an `InMemoryComposerModeStore` seeded to the mode under test — exactly
// how the production controller would read it back from `shared_preferences`.
//
// The harness mirrors `test/chat_screen_test.dart` (same `_FakeAdapter`,
// stubbed api/oauth, a one-route GoRouter, and a long poll interval so
// `pumpAndSettle` only fires the initial empty poll). It adds the composer-mode
// store override so the mode is deterministic on first settle.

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
import 'package:pockethands/features/conversations/composer_mode.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/features/conversations/ralph_theme.dart';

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
      // Seed the per-conversation composer mode the same way the persisted
      // store would hand it back — the controller bootstraps from this on the
      // first tick, so by `pumpAndSettle` the page is in the requested mode.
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

void main() {
  group('B-AC4: Ralph-mode empty-state placeholder', () {
    testWidgets('Ralph mode shows the Ralph placeholder (autorenew + copy)',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
        mode: ComposerMode.ralph,
      ));
      await tester.pumpAndSettle();

      // Ralph copy renders; the agent copy does not.
      expect(find.text('Ralph mode'), findsOneWidget);
      expect(
        find.textContaining('Ralph will plan it into a PRD'),
        findsOneWidget,
      );
      expect(find.text('No messages yet'), findsNothing);

      // The 64px autorenew glyph tinted with the single brand token is the
      // empty-state icon (distinct from the mode-toggle's own smaller,
      // theme-coloured autorenew segment icon).
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Icon &&
              w.icon == Icons.autorenew &&
              w.size == 64 &&
              w.color == kRalphOrange,
        ),
        findsOneWidget,
      );
    });

    testWidgets('Agent mode shows the original placeholder unchanged',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter(statusCode: 200, body: const <Object>[]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
        mode: ComposerMode.agent,
      ));
      await tester.pumpAndSettle();

      // The original agent copy renders; no Ralph placeholder leaks in.
      expect(find.text('No messages yet'), findsOneWidget);
      expect(
        find.text(
          'Waiting for the agent. New events will appear here automatically.',
        ),
        findsOneWidget,
      );
      expect(find.text('Ralph mode'), findsNothing);

      // The 64px empty-state icon is the original chat bubble, NOT autorenew,
      // and is NOT tinted with the Ralph brand colour.
      expect(
        find.byWidgetPredicate(
          (w) => w is Icon && w.icon == Icons.chat_bubble_outline && w.size == 64,
        ),
        findsOneWidget,
      );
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
    });
  });
}
