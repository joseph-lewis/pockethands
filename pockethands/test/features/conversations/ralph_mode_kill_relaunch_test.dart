// PRD §8 acceptance criterion 2: kill the app while in a Ralph-mode chat →
// relaunch → re-open the SAME chat → it is STILL orange (on the first frame).
//
// Where the durability lives
// ===========================
// Ralph mode is persisted per-conversation in `ComposerModeStore` (the
// production store is `shared_preferences`-backed — disk, so it survives a
// process kill). On EVERY launch `main()` calls `prewarmAllComposerModes(...)`,
// which `loadAll()`s the persisted modes into the process-wide frame-0 cache
// BEFORE the first chat route can build. The controller then seeds its frame-0
// state from that cache, so a relaunched Ralph chat is orange on its first
// build with no agent→orange flicker. (The cold-launch-with-cache-warm case is
// covered by `ralph_mode_prewarm_test.dart`; this file proves the FULL kill →
// relaunch chain: persisted store → relaunch prewarm → frame 0.)
//
// Why this test can't pass vacuously
// ==================================
// The store here `load()`s into a future that NEVER resolves, so the async
// `ComposerModeController._bootstrap()` can NEVER reconcile to the persisted
// value. Only `loadAll()` resolves. Therefore the ONLY way the relaunched chat
// can be orange is the relaunch-time `prewarmAllComposerModes` reading the
// persisted store — exactly the kill+relaunch guarantee. We model the kill by
// wiping the in-memory frame-0 cache (process death loses memory; the store
// does not), and assert that a relaunch WITHOUT the prewarm comes up on the
// base theme — proving the prewarm, not residual memory, is doing the work.
//
// Harness mirrors `ralph_mode_prewarm_test.dart` (same `_FakeAdapter`, stubbed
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

/// A durable composer-mode store standing in for `shared_preferences` on disk:
/// its contents SURVIVE the simulated app kill (the same instance is reused for
/// the relaunch). [loadAll] resolves — that is the production launch-time path
/// `prewarmAllComposerModes` uses — but [load] NEVER resolves, so the async
/// `_bootstrap` reconciliation can never be the thing that turns the chat
/// orange. That isolates the relaunch prewarm reading this persisted store as
/// the sole driver of the orange chrome, exactly the kill+relaunch guarantee.
class _PersistentRalphStore implements ComposerModeStore {
  _PersistentRalphStore(Map<String, ComposerMode> seed) : _data = {...seed};

  final Map<String, ComposerMode> _data;

  @override
  Future<ComposerMode> load(String key) => Completer<ComposerMode>().future;

  @override
  Future<void> save(String key, ComposerMode mode) async {
    if (mode == ComposerMode.agent) {
      _data.remove(key);
      return;
    }
    _data[key] = mode;
  }

  @override
  Future<Map<String, ComposerMode>> loadAll() async =>
      Map<String, ComposerMode>.from(_data);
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
  required AccountStore accountStore,
  required ComposerModeStore composerModeStore,
  required _FakeAdapter adapter,
  required String conversationId,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(accountStore),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider.overrideWithValue(_StubGitHubOAuthService()),
      chatEventsPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      ralphStatusTilePollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      composerModeStoreProvider.overrideWithValue(composerModeStore),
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
      'kill while in Ralph mode → relaunch the same chat → still orange on '
      'frame 0 (persisted store survives the kill; relaunch prewarm re-seeds '
      'frame 0)', (tester) async {
    addTearDown(resetPrewarmedComposerModesForTest);

    // The conversation was switched to Ralph and persisted to disk. The store
    // instance is reused across both "launches" — it is the durable layer that
    // survives a process kill.
    final persisted = _PersistentRalphStore(
      {composerModeKeyForConversation(conversationId): ComposerMode.ralph},
    );

    final accountStore = InMemoryAccountStore();
    await _seedActiveAccount(accountStore);

    // ---- Launch #1 (chat is in Ralph mode) -------------------------------
    // main() warms the frame-0 cache from the persisted store before the chat
    // route builds.
    await prewarmAllComposerModes(persisted);
    await tester.pumpWidget(_harness(
      accountStore: accountStore,
      composerModeStore: persisted,
      adapter: _FakeAdapter(),
      conversationId: conversationId,
    ));
    await tester.pumpAndSettle();
    expect(liveOutline(tester), kRalphOrange,
        reason: 'launch #1: Ralph chat should be orange on frame 0');
    expect(liveOutline(tester), isNot(baseOutline));

    // ---- KILL ------------------------------------------------------------
    // Process death tears the whole widget tree down (disposing the
    // ProviderScope's container + the AutoDispose mode controller) and loses
    // all in-memory state — including the frame-0 cache. Tearing the tree to a
    // bare placeholder forces Flutter to unmount the old ProviderScope (pumping
    // another same-typed root would instead REUSE the live container, so the
    // old `ralph` controller would survive — not a real kill). The persisted
    // store (disk) does NOT lose its contents.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    resetPrewarmedComposerModesForTest();

    // ---- Relaunch WITHOUT prewarm (non-vacuity guard) --------------------
    // If we relaunch but skip the launch-time prewarm, the wedged load() leaves
    // the controller on its agent default — proving the persisted store does
    // NOT flow to frame 0 on its own, and that memory was truly wiped.
    await tester.pumpWidget(_harness(
      accountStore: accountStore,
      composerModeStore: persisted,
      adapter: _FakeAdapter(),
      conversationId: conversationId,
    ));
    await tester.pumpAndSettle();
    expect(liveOutline(tester), baseOutline,
        reason: 'memory wiped + no prewarm: chat falls back to base theme — '
            'so the orange after a real relaunch must come from the prewarm');
    expect(liveOutline(tester), isNot(kRalphOrange));

    // ---- Kill again, then relaunch the REAL way (main() prewarms) --------
    // Same teardown so the next launch gets a fresh container, then the
    // launch-time prewarm runs. Same persisted store → loadAll re-populates the
    // frame-0 cache → the re-opened chat is orange again on frame 0.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    resetPrewarmedComposerModesForTest();
    await prewarmAllComposerModes(persisted);
    await tester.pumpWidget(_harness(
      accountStore: accountStore,
      composerModeStore: persisted,
      adapter: _FakeAdapter(),
      conversationId: conversationId,
    ));
    await tester.pumpAndSettle();
    expect(liveOutline(tester), kRalphOrange,
        reason: 'relaunch: persisted Ralph mode re-seeds frame 0 → still '
            'orange, no flicker');
    expect(liveOutline(tester), isNot(baseOutline));
    expect(tester.takeException(), isNull);
  });
}
