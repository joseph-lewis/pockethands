// FOLLOW-UP coverage (PRD §6.4): the chat page's orange Autopilot chrome +
// `_ChatEmpty` empty-state are re-keyed off `autopilotLoopActiveProvider`, NOT
// the removed Agent⇄Autopilot toggle (deleted with composer_mode.dart in
// Phase 5). The 9 old toggle-driven retheme/empty-state tests went away with
// the toggle; these re-add the equivalent coverage by driving the new signal.
//
// What this pins down:
//   - loop ACTIVE  → the whole chat subtree re-themes to `ralphChatTheme`
//     (colorScheme.outline == kRalphOrange) AND the empty-state reads as
//     Autopilot mode (autorenew icon tinted kRalphOrange + "Autopilot mode").
//   - loop INACTIVE → the chat subtree keeps the neutral base theme
//     (outline != kRalphOrange) AND the empty-state shows the default
//     "No messages yet" copy with the neutral chat-bubble icon.
//
// The driver is `autopilotLoopActiveProvider`, overridden with a controllable
// `Stream<bool>` exactly as git_bar_host_test.dart does — so this exercises the
// real `ChatScreen.build` ternary (`loopActive ? Theme(ralphChatTheme...) :
// scaffold`) and the real `_ChatEmpty(isRalph: loopActive)` wiring, not a
// stand-in. Empty backlog → the empty-state is what renders.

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
import 'package:pockethands/features/conversations/autopilot_loop_active.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/features/conversations/ralph_theme.dart';

/// Fake Dio adapter: every request resolves to `[]` with a 200 so the event
/// poll yields an empty backlog (→ the empty-state) and the various app-bar /
/// git-bar sub-widgets settle without real network.
class _FakeAdapter implements HttpClientAdapter {
  final int statusCode = 200;
  final Object body = const <Object>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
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

/// Boots the real app at the chat route with an empty backlog, overriding only
/// the loop-active signal so we control the orange-chrome trigger.
ProviderScope _harness({
  required AccountStore store,
  required _FakeAdapter adapter,
  required String conversationId,
  required Stream<bool> loopActive,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider.overrideWithValue(_StubGitHubOAuthService()),
      // Long interval → only the initial poll fires during pumpAndSettle.
      chatEventsPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      // The signal under test — replaces the real /ralph/status poll loop.
      autopilotLoopActiveProvider.overrideWith((ref, id) => loopActive),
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

void main() {
  group('ChatScreen orange chrome + empty-state, keyed off loop-active', () {
    testWidgets(
        'loop ACTIVE → orange chrome + Autopilot empty-state copy/icon',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: _FakeAdapter(),
        conversationId: 'conv-1',
        loopActive: Stream<bool>.value(true),
      ));
      await tester.pumpAndSettle();

      // Empty-state reads as Autopilot mode (not the agent default).
      expect(find.text('Autopilot mode'), findsOneWidget);
      expect(find.text('No messages yet'), findsNothing);

      // The empty-state glyph is the autorenew icon tinted with the single
      // Autopilot brand token (kRalphOrange).
      expect(
        find.byWidgetPredicate((w) =>
            w is Icon && w.icon == Icons.autorenew && w.color == kRalphOrange),
        findsOneWidget,
      );

      // The whole chat subtree is re-themed: a widget inside it resolves the
      // orange outline from `ralphChatTheme` (the composer border, accent text
      // and icon all read from this).
      final inside = Theme.of(tester.element(find.text('Autopilot mode')));
      expect(inside.colorScheme.outline, kRalphOrange);
    });

    testWidgets(
        'loop INACTIVE → neutral chrome + default empty-state copy/icon',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: _FakeAdapter(),
        conversationId: 'conv-1',
        loopActive: Stream<bool>.value(false),
      ));
      await tester.pumpAndSettle();

      // Default agent empty-state — no Autopilot copy.
      expect(find.text('No messages yet'), findsOneWidget);
      expect(find.text('Autopilot mode'), findsNothing);

      // The neutral chat-bubble icon, not the orange autorenew glyph.
      expect(
        find.byWidgetPredicate(
            (w) => w is Icon && w.icon == Icons.chat_bubble_outline),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate((w) =>
            w is Icon && w.icon == Icons.autorenew && w.color == kRalphOrange),
        findsNothing,
      );

      // The chat subtree keeps the base (deep-purple) theme — no orange leak.
      final outline =
          Theme.of(tester.element(find.text('No messages yet'))).colorScheme.outline;
      expect(outline, isNot(kRalphOrange));
    });
  });
}
