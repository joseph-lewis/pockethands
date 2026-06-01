// B-AC6 (PRD §12.6) + B-Test-1's "toggling re-themes" clause: toggling a
// conversation Agent⇄Ralph live re-themes the chat page INSTANTLY, with no
// flicker and no navigation churn, and every existing composer-mode test stays
// green.
//
// The recolour is gated on a *watched* provider — `ChatScreen.build` computes
// `isRalph` from `ref.watch(composerModeControllerProvider(id))` and returns
// `isRalph ? Theme(data: ralphChatTheme(...), child: scaffold) : scaffold`
// (chat_screen.dart:499/:568). Because the mode is watched (not read), flipping
// the mode rebuilds ChatScreen in place — the SAME `_ChatScreenState` element
// stays mounted, no route is pushed, and the new theme is visible after a
// SINGLE frame (no animated transition). That is exactly what B-G4/B-AC6 mean
// by "instant, no flicker, no navigation churn".
//
// This file proves all three with the real ChatScreen + the real
// `composerModeControllerProvider` (driving the toggle through the actual
// provider, not a mirror), plus a source guard so a future edit that swaps the
// reactive `ref.watch` for a one-shot `ref.read` (which would NOT re-theme
// live) fails here immediately. The harness mirrors
// `ralph_populated_chat_invariant_test.dart` (same `_FakeAdapter`, stubbed
// api/oauth, a one-route GoRouter, day-long poll intervals so `pumpAndSettle`
// only fires the initial backlog poll and the Ralph strip never live-re-polls).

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
import 'package:pockethands/features/conversations/ralph_theme.dart';
import 'package:pockethands/widgets/ralph_status_tile.dart';

class _FakeAdapter implements HttpClientAdapter {
  // Always answers the backlog poll with an empty event list + 200 so the chat
  // mounts authorized (Composer present) on an empty, non-error backlog.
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
  required ComposerMode initialMode,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider.overrideWithValue(_StubGitHubOAuthService()),
      chatEventsPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      // The Ralph-only status strip polls on its own timer; stretch it so a
      // live toggle into Ralph mode doesn't race a re-poll during a pump.
      ralphStatusTilePollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      composerModeStoreProvider.overrideWithValue(
        InMemoryComposerModeStore(
          {composerModeKeyForConversation(conversationId): initialMode},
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
  const conversationId = 'conv-1';

  // The app's real base theme (app.dart): deep-purple-seeded, dark by default.
  final baseOutline = ColorScheme.fromSeed(
    seedColor: Colors.deepPurple,
    brightness: Brightness.dark,
  ).outline;

  // The mode provider's controller for the mounted conversation — toggling it
  // is exactly what the Agent⇄Ralph SegmentedButton does at runtime.
  ComposerModeController controllerFor(WidgetTester tester) {
    final container =
        ProviderScope.containerOf(tester.element(find.byType(ChatScreen)));
    return container
        .read(composerModeControllerProvider(conversationId).notifier);
  }

  // The outline role resolved INSIDE the chat subtree — the exact role the
  // composer's borderSide-less `OutlineInputBorder` (chat_screen.dart:1945)
  // and the mode toggle derive their colour from. Reading it from the live
  // `Composer` context is the on-device truth of "the page is orange".
  Color liveOutline(WidgetTester tester) =>
      Theme.of(tester.element(find.byType(Composer))).colorScheme.outline;

  testWidgets(
      'toggling Agent→Ralph→Agent re-themes the live chat in place — same '
      'ChatScreen state, instant after one frame, no exceptions', (
    tester,
  ) async {
    final store = InMemoryAccountStore();
    await _seedActiveAccount(store);
    await tester.pumpWidget(_harness(
      store: store,
      adapter: _FakeAdapter(),
      conversationId: conversationId,
      initialMode: ComposerMode.agent,
    ));
    await tester.pumpAndSettle();

    // Agent mode: the page wears the unchanged deep-purple base outline.
    expect(liveOutline(tester), baseOutline);
    expect(liveOutline(tester), isNot(kRalphOrange));

    // The ChatScreen element that must SURVIVE the toggle (proving the re-theme
    // is in-place and not a remount / route push → no navigation churn).
    final stateBefore = tester.state(find.byType(ChatScreen));

    // Flip to Ralph via the real provider, exactly as the toggle widget does.
    await controllerFor(tester).setMode(ComposerMode.ralph);
    // A SINGLE frame is enough — no animated transition, no settle needed.
    await tester.pump();

    // Instantly orange (B-G4 "re-themes instantly", B-AC6 "no flicker").
    expect(liveOutline(tester), kRalphOrange);
    // Same ChatScreen state object — the screen rebuilt in place, it was not
    // torn down and re-navigated (B-AC6 "no navigation churn").
    expect(tester.state(find.byType(ChatScreen)), same(stateBefore));
    expect(tester.takeException(), isNull);

    // Flip back to Agent — the orange override drops just as cleanly, again in
    // a single frame, same state still mounted.
    await controllerFor(tester).setMode(ComposerMode.agent);
    await tester.pump();

    expect(liveOutline(tester), baseOutline);
    expect(liveOutline(tester), isNot(kRalphOrange));
    expect(tester.state(find.byType(ChatScreen)), same(stateBefore));
    expect(tester.takeException(), isNull);

    // Settle so no scheduled work leaks past the test (ends in Agent mode, so
    // the Ralph strip's timer is unmounted).
    await tester.pumpAndSettle();
  });

  testWidgets(
      'starting in Ralph mode renders orange, and toggling to Agent live drops '
      'it — the gate is reactive in both directions', (tester) async {
    final store = InMemoryAccountStore();
    await _seedActiveAccount(store);
    await tester.pumpWidget(_harness(
      store: store,
      adapter: _FakeAdapter(),
      conversationId: conversationId,
      initialMode: ComposerMode.ralph,
    ));
    await tester.pumpAndSettle();

    expect(liveOutline(tester), kRalphOrange);
    final stateBefore = tester.state(find.byType(ChatScreen));

    await controllerFor(tester).setMode(ComposerMode.agent);
    await tester.pump();

    expect(liveOutline(tester), baseOutline);
    expect(tester.state(find.byType(ChatScreen)), same(stateBefore));
    expect(tester.takeException(), isNull);

    await tester.pumpAndSettle();
  });

  test(
      'the re-theme gate is driven by ref.watch (reactive) — not a one-shot '
      'ref.read that would never re-theme live', () {
    // B-AC6 hinges on the mode being WATCHED: a `ref.read` would compute
    // `isRalph` once and never rebuild on a toggle, so the page could never
    // re-theme live. Lock the reactive read at the source so a regression to
    // `ref.read` for the theme gate fails here immediately.
    final f = File('lib/features/conversations/chat_screen.dart');
    expect(
      f.existsSync(),
      isTrue,
      reason: 'chat_screen.dart not found — run from the pockethands package '
          'root. cwd=${Directory.current.path}',
    );
    final src = f.readAsStringSync();

    // The `isRalph` gate must be assigned from a WATCH of the mode provider.
    final reactiveGate = RegExp(
      r'final\s+isRalph\s*=\s*ref\.watch\(\s*composerModeControllerProvider\(',
      dotAll: true,
    );
    expect(
      reactiveGate.hasMatch(src),
      isTrue,
      reason: 'ChatScreen.build must derive `isRalph` from '
          '`ref.watch(composerModeControllerProvider(...))` so toggling the '
          'mode re-themes the page live (B-AC6). A `ref.read` here would break '
          'live re-theming.',
    );
  });
}
