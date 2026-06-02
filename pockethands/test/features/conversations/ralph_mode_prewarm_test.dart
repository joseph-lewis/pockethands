// F-A1 / F-A2 (PRD §2.1): a cold-launched chat that was in Ralph mode renders
// the orange chrome on its FIRST frame — no agent→orange flicker.
//
// The flicker came from `ComposerModeController._bootstrap()` being async
// fire-and-forget: the chat first built with the `agent` default, then flipped
// to `ralph` once the persisted prefs read resolved. The fix pre-warms the
// persisted mode into a process-wide cache BEFORE the chat route builds (at
// app startup via `prewarmAllComposerModes`, mirrored here with
// `prewarmComposerMode`); the controller seeds its frame-0 state from that
// cache, so the page is orange on its first build.
//
// This file proves the integration end-to-end against the REAL ChatScreen +
// `composerModeControllerProvider`. The decisive trick: the composer-mode store
// here NEVER resolves `load()`, so the async bootstrap can NEVER flip the mode.
// The only way the chat can be orange is the frame-0 pre-warm seed — exactly
// the no-flicker guarantee. The negative case (no pre-warm → never orange,
// because bootstrap is wedged) is asserted too, so the test can't pass
// vacuously.
//
// Harness mirrors `ralph_live_retheme_test.dart` (same `_FakeAdapter`, stubbed
// api/oauth, a one-route GoRouter, day-long poll intervals so `pumpAndSettle`
// only fires the initial backlog poll).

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

/// A composer-mode store whose [load]/[loadAll] never resolve. With this in
/// place, `ComposerModeController._bootstrap()` can NEVER reconcile to the
/// persisted value — so any orange on screen must come from the frame-0
/// pre-warm, never from a late bootstrap flip.
class _NeverResolvingComposerModeStore implements ComposerModeStore {
  @override
  Future<ComposerMode> load(String key) => Completer<ComposerMode>().future;

  @override
  Future<void> save(String key, ComposerMode mode) async {}

  @override
  Future<Map<String, ComposerMode>> loadAll() =>
      Completer<Map<String, ComposerMode>>().future;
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
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider.overrideWithValue(_StubGitHubOAuthService()),
      chatEventsPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      ralphStatusTilePollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      // The store NEVER resolves — bootstrap cannot flip the mode, isolating
      // the frame-0 pre-warm as the sole driver of the orange chrome.
      composerModeStoreProvider
          .overrideWithValue(_NeverResolvingComposerModeStore()),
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

  // The outline role resolved INSIDE the chat subtree — the exact role the
  // composer's borderSide-less OutlineInputBorder and the mode toggle derive
  // their colour from. This is the on-device truth of "the page is orange".
  Color liveOutline(WidgetTester tester) =>
      Theme.of(tester.element(find.byType(Composer))).colorScheme.outline;

  testWidgets(
      'cold-launch in Ralph mode is orange on the FIRST frame — the pre-warm '
      'drives it even though the async bootstrap is wedged', (tester) async {
    addTearDown(resetPrewarmedComposerModesForTest);
    final store = InMemoryAccountStore();
    await _seedActiveAccount(store);

    // Simulate the startup pre-warm (main.dart → prewarmAllComposerModes):
    // the persisted Ralph mode is in the cache before the chat route builds.
    prewarmComposerMode(conversationId, ComposerMode.ralph);

    await tester.pumpWidget(_harness(
      store: store,
      adapter: _FakeAdapter(),
      conversationId: conversationId,
    ));
    await tester.pumpAndSettle();

    // Orange chrome on the page — and since load() never resolves, this can
    // ONLY be the frame-0 pre-warm seed, never a post-bootstrap flip.
    expect(liveOutline(tester), kRalphOrange);
    expect(liveOutline(tester), isNot(baseOutline));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'without a pre-warm the wedged bootstrap leaves the page on the base '
      'theme — the test is not vacuous', (tester) async {
    addTearDown(resetPrewarmedComposerModesForTest);
    final store = InMemoryAccountStore();
    await _seedActiveAccount(store);

    // No prewarmComposerMode() here. With the store wedged, the controller is
    // stuck on its agent default → base (deep-purple) outline, never orange.
    await tester.pumpWidget(_harness(
      store: store,
      adapter: _FakeAdapter(),
      conversationId: conversationId,
    ));
    await tester.pumpAndSettle();

    expect(liveOutline(tester), baseOutline);
    expect(liveOutline(tester), isNot(kRalphOrange));
    expect(tester.takeException(), isNull);
  });
}
