// SM-2 — App auto-fire smoke test (PRD §4.2 "SM-2 — App auto-fire path").
//
// The behaviour matrix (PRD §4.1) says: no matter which entry path starts a
// loop, the SAME shared synthesize/spawn spine must run. SM-1
// (`test_autopilot_shared_spine.py`, server) pins the `/synthesize` baseline;
// this is its Flutter counterpart for the auto-fire path. It asserts that a
// very-high-confidence (≥0.90) chat send:
//
//   1. drives the SAME shared synthesize API the manual / chip / `/synthesize`
//      paths use — `RalphApi.synthesize` — and NOT a bespoke spawn path, AND
//   2. fires the §3.3 "Building this on Autopilot — Undo" snackbar gate, but
//      ONLY when the loop actually started (a synthesis that stops to ask
//      clarifying questions must NOT offer an Undo for a loop that isn't
//      running).
//
// We pick a message that trips the pure Stage-1 heuristic straight to
// `AutopilotRoute.autopilotAuto` (≥2 big-job signals → confidence 0.95 ≥ 0.90,
// `skipLlm == true`), so the test exercises the real `_send` → auto-fire →
// `_startAutopilot` → `api.synthesize` wiring without a Stage-2 classifier
// round-trip. The shared synthesize call is observed via a spy `RalphApi`.
//
// Harness mirrors `chat_chrome_loop_active_test.dart`: the real app booted at
// the chat route with an empty backlog and a 1-day poll interval so only the
// initial poll fires during `pumpAndSettle`.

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
import 'package:pockethands/features/conversations/composer_draft_store.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/services/ralph_api.dart';

/// A message that trips ≥2 distinct big-job heuristic signals (e2e + overnight
/// + playwright) → Stage 1 short-circuits to `autopilotAuto` with confidence
/// 0.95 (≥ the 0.90 auto-fire threshold), no classifier call needed.
const String _highConfidenceMessage =
    'run the e2e suite overnight with playwright please';

const String _conversationId = 'conv-sm2';

/// Fake Dio adapter: every request → `[]` with 200 so the initial event poll
/// yields an empty backlog and the app-bar / git-bar sub-widgets settle without
/// real network.
class _FakeAdapter implements HttpClientAdapter {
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

/// Spy [RalphApi] that records every shared-spine `synthesize` call (the exact
/// method the `/synthesize` baseline uses) and returns a canned result, so the
/// test can prove the auto-fire path funnels through it — not a separate spawn
/// path. `stop` is recorded too (the Undo path force-stops via it), though this
/// test does not tap Undo.
class _SpyRalphApi extends RalphApi {
  _SpyRalphApi({required this.result}) : super(dio: Dio());

  final RalphSynthesisResult result;
  final List<({String message, String conversationId})> synthesizeCalls =
      <({String message, String conversationId})>[];
  int stopCalls = 0;

  @override
  Future<RalphSynthesisResult> synthesize({
    required String baseUrl,
    required String message,
    required String conversationId,
    String? selectedRepository,
  }) async {
    synthesizeCalls.add((message: message, conversationId: conversationId));
    return result;
  }

  @override
  Future<void> stop({
    required String baseUrl,
    required String projectId,
    bool graceful = true,
  }) async {
    stopCalls++;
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

/// Boots the real app at the chat route, overriding the loop-active signal (so
/// no real `/status` poll runs), the event poll interval (so only the initial
/// poll fires), the draft store (in-memory), and the Ralph API (the spy).
ProviderScope _harness({
  required AccountStore store,
  required _FakeAdapter adapter,
  required RalphApi ralphApi,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider.overrideWithValue(_StubGitHubOAuthService()),
      composerDraftStoreProvider
          .overrideWithValue(InMemoryComposerDraftStore()),
      ralphApiProvider.overrideWithValue(ralphApi),
      chatEventsPollIntervalProvider
          .overrideWithValue(const Duration(days: 1)),
      autopilotLoopActiveProvider
          .overrideWith((ref, id) => Stream<bool>.value(false)),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: '/conversations/$_conversationId',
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

/// Types [_highConfidenceMessage] into the composer and taps Send, then pumps
/// enough frames to flush the async `synthesize` round-trip and surface the
/// resulting snackbar.
Future<void> _sendHighConfidenceMessage(WidgetTester tester) async {
  await tester.enterText(
    find.byKey(const ValueKey('composer-text-field')),
    _highConfidenceMessage,
  );
  await tester.pump();

  await tester.tap(find.byKey(const ValueKey('composer-send-button')));
  // Flush: _send → _resolveAutopilotRoute (sync, skipLlm) → _autoFireAutopilot
  // → _startAutopilot → await api.synthesize → snackbar.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 750)); // settle snackbar entry
}

void main() {
  group('SM-2 — app auto-fire drives the shared synthesize spine (§4.2)', () {
    testWidgets(
        'a ≥0.90-confidence send calls the SAME RalphApi.synthesize and fires '
        'the Undo snackbar', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final spy = _SpyRalphApi(
        result: const RalphSynthesisResult(
          ralphProjectId: _conversationId,
          prdMarkdown: '# Plan\n- [ ] do the thing',
          askedQuestions: false,
        ),
      );

      await tester.pumpWidget(_harness(
        store: store,
        adapter: _FakeAdapter(),
        ralphApi: spy,
      ));
      await tester.pumpAndSettle();

      await _sendHighConfidenceMessage(tester);

      // (1) The auto-fire path went through the SHARED synthesize spine — the
      // identical API the `/synthesize` baseline (SM-1) uses — carrying the
      // user's raw message + the conversation id. Not a separate spawn path.
      expect(spy.synthesizeCalls.length, 1,
          reason: 'auto-fire must reach the shared RalphApi.synthesize once');
      expect(spy.synthesizeCalls.single.message, _highConfidenceMessage);
      expect(spy.synthesizeCalls.single.conversationId, _conversationId);

      // (2) The §3.3 Undo snackbar gate fired (loop actually started).
      expect(find.text(kAutopilotUndoMessage), findsOneWidget);
      expect(find.text(kAutopilotUndoActionLabel), findsOneWidget);

      // Drain the ~8s snackbar timer so none is pending at teardown.
      await tester.pump(kAutopilotUndoDuration);
      await tester.pumpAndSettle();
    });

    testWidgets(
        'when synthesis asks clarifying questions the loop has NOT started, so '
        'the Undo snackbar gate stays quiet', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      // Synthesis stopped to ask questions: no loop is running → no Undo.
      final spy = _SpyRalphApi(
        result: const RalphSynthesisResult(
          ralphProjectId: _conversationId,
          prdMarkdown: '',
          askedQuestions: true,
        ),
      );

      await tester.pumpWidget(_harness(
        store: store,
        adapter: _FakeAdapter(),
        ralphApi: spy,
      ));
      await tester.pumpAndSettle();

      await _sendHighConfidenceMessage(tester);

      // Still the SAME shared synthesize spine (the gate is downstream of it).
      expect(spy.synthesizeCalls.length, 1);

      // The gate held: no Undo snackbar for a loop that never started.
      expect(find.text(kAutopilotUndoMessage), findsNothing);
      expect(find.text(kAutopilotUndoActionLabel), findsNothing);

      // Drain the (default ~4s) "quick questions" snackbar timer.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  });
}
