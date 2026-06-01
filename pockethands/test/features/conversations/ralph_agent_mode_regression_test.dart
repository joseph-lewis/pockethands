// B-AC7 / B-Test-4 (PRD §12.5, §12.6): no agent-mode regression. In Agent mode
// the composer `OutlineInputBorder`, the mode toggle, and the empty-state must
// be visually identical to pre-change — their colour must derive from the
// unchanged default (deep-purple-seeded) theme, NOT from the Ralph orange
// override. The Ralph recolour is a scoped `Theme` override that wraps the
// chat `Scaffold` ONLY when `mode == ralph` (chat_screen.dart:568-570); in
// Agent mode that wrapper is absent, so every widget resolves its colour from
// the app's default theme exactly as it did before Deliverable B existed.
//
// This is the before/after contrast that B-Test-1..3 don't make directly:
// B-Test-1 checks the orange theme in isolation, B-Test-2 the empty-state copy,
// B-Test-3 the populated invariant. B-Test-4 pins the *Agent* baseline so a
// future edit that accidentally leaks the override into Agent mode (e.g. drops
// the `isRalph ?` guard) fails here immediately.
//
// The harness mirrors `ralph_empty_state_test.dart` (same `_FakeAdapter`,
// stubbed api/oauth, a one-route GoRouter, and a long poll interval so
// `pumpAndSettle` only fires the initial empty poll), seeding the per-conversation
// composer mode via an `InMemoryComposerModeStore`. The agent case asserts the
// baseline; a paired ralph case proves the probe actually flips (so the agent
// assertions aren't vacuously green).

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
import 'package:pockethands/features/conversations/composer_mode_toggle.dart';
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
  group('B-AC7 / B-Test-4: no agent-mode regression', () {
    testWidgets(
        'Agent mode: composer outline, toggle, and empty-state derive from the '
        'unchanged default theme (no Ralph orange override)', (tester) async {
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

      // The mode toggle resolves its colour from the surrounding theme. In Agent
      // mode no `Theme` override wraps the Scaffold, so the toggle's effective
      // scheme is the app default — its `outline`/`outlineVariant` must NOT be
      // the Ralph brand orange (which is what `ralphChatTheme` forces them to).
      final toggleCtx = tester.element(find.byKey(kComposerModeToggleKey));
      final scheme = Theme.of(toggleCtx).colorScheme;
      expect(scheme.outline, isNot(kRalphOrange));
      expect(scheme.outlineVariant, isNot(kRalphOrange));
      expect(scheme.primary, isNot(kRalphOrange));

      // The composer text field still renders its borderSide-less
      // `OutlineInputBorder` (unchanged structure), and its enclosing theme is
      // the same un-overridden default — no orange leaks onto the composer.
      final borderFinder = find.byWidgetPredicate(
        (w) => w is InputDecorator && w.decoration.border is OutlineInputBorder,
      );
      expect(borderFinder, findsWidgets);
      final composerCtx = tester.element(borderFinder.first);
      expect(Theme.of(composerCtx).colorScheme.outline, isNot(kRalphOrange));

      // The empty-state is the original agent placeholder — chat bubble glyph,
      // not the Ralph autorenew icon tinted orange.
      expect(find.text('No messages yet'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Icon && w.icon == Icons.chat_bubble_outline && w.size == 64,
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

    testWidgets(
        'Ralph mode (contrast): the same toggle context flips to Ralph orange',
        (tester) async {
      // Proves the Agent assertions above are not vacuously green — the probe
      // genuinely distinguishes the two modes.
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

      final toggleCtx = tester.element(find.byKey(kComposerModeToggleKey));
      expect(Theme.of(toggleCtx).colorScheme.outline, kRalphOrange);
    });
  });
}
