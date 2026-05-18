// Tests for the M6 "System prompt tab (after applying server patch
// §5.1)" tracker line — PRD §7.7 "System prompt tab".
//
// Covers:
//   - SettingsService.getSettings hits `GET /api/v1/settings` and
//     surfaces `global_system_prompt`. 401/403 → Unauthorized, 5xx →
//     Error with the server's `detail`.
//   - SettingsService.saveGlobalSystemPrompt POSTs the deep-merge
//     body `{agent_settings_diff: {global_system_prompt: "..."}}`.
//     Empty string is preserved (the "clear it" path) per PRD §7.7.
//   - The screen pre-fills the editor from the GET, renders the
//     "leave blank to skip" subtitle, enables the Save button only
//     when the editor is dirty, and POSTs on save.
//   - 401 on load renders the "Sign-in required" state and hides
//     the editor.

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
import 'package:pockethands/features/settings/system_prompt/settings_service.dart';
import 'package:pockethands/features/settings/system_prompt/system_prompt_screen.dart';

// ─── Fake HTTP adapter ──────────────────────────────────────────

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<List<int>> bodies = <List<int>>[];

  final Map<String, _ScriptedReply> _replies = <String, _ScriptedReply>{};
  final Map<String, List<_ScriptedReply>> _queue =
      <String, List<_ScriptedReply>>{};

  void on(String suffix, int statusCode, Object body) {
    _replies[suffix] = _ScriptedReply(statusCode, body);
  }

  void queueReply(String suffix, int statusCode, Object body) {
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
      bodies.add(chunks);
    } else {
      bodies.add(const <int>[]);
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
    reply ??= _ScriptedReply(200, const <String, Object>{});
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

  Object? lastJsonBody() {
    if (bodies.isEmpty) return null;
    final last = bodies.last;
    if (last.isEmpty) return null;
    return jsonDecode(utf8.decode(last));
  }
}

class _ScriptedReply {
  _ScriptedReply(this.statusCode, this.body);
  final int statusCode;
  final Object body;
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

ProviderScope _harness({
  required AccountStore store,
  required _FakeAdapter adapter,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: SystemPromptScreen.routePath,
          routes: [
            GoRoute(
              path: SystemPromptScreen.routePath,
              name: SystemPromptScreen.routeName,
              builder: (context, state) => const SystemPromptScreen(),
            ),
          ],
        );
      }),
    ],
    child: const PocketHandsApp(),
  );
}

void main() {
  group('SettingsService.getSettings', () {
    test('GETs /api/v1/settings and surfaces global_system_prompt',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'global_system_prompt': 'be concise',
        // other GETSettingsModel fields the screen ignores
        'llm_api_key_set': true,
      });
      final service = SettingsService(dio: _fakeDio(adapter));
      final r =
          await service.getSettings(baseUrl: 'https://example.com');
      expect(r, isA<GetSettingsOk>());
      final ok = r as GetSettingsOk;
      expect(ok.settings.globalSystemPrompt, 'be concise');
      expect(adapter.requests.single.method, 'GET');
      expect(adapter.requests.single.uri.path, '/api/v1/settings');
    });

    test('tolerates a missing global_system_prompt field', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {'llm_api_key_set': false});
      final service = SettingsService(dio: _fakeDio(adapter));
      final r =
          await service.getSettings(baseUrl: 'https://example.com');
      expect(r, isA<GetSettingsOk>());
      expect((r as GetSettingsOk).settings.globalSystemPrompt, isNull);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/api/v1/settings', code, const {});
        final service = SettingsService(dio: _fakeDio(adapter));
        final r =
            await service.getSettings(baseUrl: 'https://example.com');
        expect(r, isA<GetSettingsUnauthorized>(), reason: 'status $code');
      }
    });

    test('maps 5xx to Error with the server detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 500, {'detail': 'boom'});
      final service = SettingsService(dio: _fakeDio(adapter));
      final r =
          await service.getSettings(baseUrl: 'https://example.com');
      expect(r, isA<GetSettingsError>());
      expect((r as GetSettingsError).message, 'boom');
    });

    test('rejects an unparseable base URL without an HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = SettingsService(dio: _fakeDio(adapter));
      final r = await service.getSettings(baseUrl: '  ');
      expect(r, isA<GetSettingsError>());
      expect(adapter.requests, isEmpty);
    });
  });

  group('SettingsService.saveGlobalSystemPrompt', () {
    test(
        'POSTs the deep-merge body to /api/v1/settings per PRD §4.1 + §5.1',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      final service = SettingsService(dio: _fakeDio(adapter));
      final r = await service.saveGlobalSystemPrompt(
        baseUrl: 'https://example.com',
        value: 'always explain trade-offs',
      );
      expect(r, isA<SaveSettingsOk>());
      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path, '/api/v1/settings');
      final body = adapter.lastJsonBody() as Map<String, dynamic>;
      expect(body, {
        'agent_settings_diff': {
          'global_system_prompt': 'always explain trade-offs',
        },
      });
    });

    test('sends an empty string verbatim to clear the prompt', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      final service = SettingsService(dio: _fakeDio(adapter));
      await service.saveGlobalSystemPrompt(
        baseUrl: 'https://example.com',
        value: '',
      );
      final body = adapter.lastJsonBody() as Map<String, dynamic>;
      expect(
        body,
        {
          'agent_settings_diff': {'global_system_prompt': ''},
        },
      );
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/api/v1/settings', code, const {});
        final service = SettingsService(dio: _fakeDio(adapter));
        final r = await service.saveGlobalSystemPrompt(
          baseUrl: 'https://example.com',
          value: 'x',
        );
        expect(r, isA<SaveSettingsUnauthorized>(), reason: 'status $code');
      }
    });

    test('maps 5xx to Error with the server detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 500, {'detail': 'oh no'});
      final service = SettingsService(dio: _fakeDio(adapter));
      final r = await service.saveGlobalSystemPrompt(
        baseUrl: 'https://example.com',
        value: 'x',
      );
      expect(r, isA<SaveSettingsError>());
      expect((r as SaveSettingsError).message, 'oh no');
    });
  });

  group('SystemPromptScreen', () {
    testWidgets('renders the subtitle and pre-fills the editor from GET',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'global_system_prompt': 'be concise',
      });
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      // Subtitle from PRD §7.7.
      expect(
        find.textContaining('leave blank to skip', findRichText: false),
        findsWidgets,
      );
      // Editor seeded from GET.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('system-prompt-editor')),
          matching: find.text('be concise'),
        ),
        findsOneWidget,
      );
      // Save is disabled when the editor is clean.
      final save = tester.widget<FilledButton>(
        find.byKey(const ValueKey('system-prompt-save')),
      );
      expect(save.onPressed, isNull);
    });

    testWidgets('typing enables Save; tapping POSTs the deep-merge body',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // Initial GET → empty prompt, then the POST, then a refresh
      // GET (not actually triggered by save, but stub it anyway).
      adapter.queueReply('/api/v1/settings', 200, {
        'global_system_prompt': '',
      });
      adapter.queueReply('/api/v1/settings', 200, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('system-prompt-editor')),
        'always test edge cases',
      );
      await tester.pumpAndSettle();

      // Now Save is enabled.
      final save = tester.widget<FilledButton>(
        find.byKey(const ValueKey('system-prompt-save')),
      );
      expect(save.onPressed, isNotNull);

      await tester.tap(find.byKey(const ValueKey('system-prompt-save')));
      await tester.pumpAndSettle();

      // The POST landed with the right body.
      final post = adapter.requests.firstWhere(
        (r) => r.method == 'POST' && r.uri.path == '/api/v1/settings',
      );
      expect(post, isNotNull);
      final body = adapter.lastJsonBody() as Map<String, dynamic>;
      expect(body, {
        'agent_settings_diff': {
          'global_system_prompt': 'always test edge cases',
        },
      });

      // After a successful save the Save button is disabled again
      // (editor matches savedValue).
      final saveAfter = tester.widget<FilledButton>(
        find.byKey(const ValueKey('system-prompt-save')),
      );
      expect(saveAfter.onPressed, isNull);
    });

    testWidgets('401 on load renders the Sign-in required state',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 401, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.text('Sign-in required'), findsOneWidget);
      // The editor is hidden in the unauthorized state.
      expect(find.byKey(const ValueKey('system-prompt-editor')),
          findsNothing);
      expect(find.byKey(const ValueKey('system-prompt-save')),
          findsNothing);
    });

    testWidgets('5xx on load renders the load-failed state', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 500, {'detail': 'broken'});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.text("Couldn't load settings"), findsOneWidget);
      expect(find.text('broken'), findsOneWidget);
    });
  });
}
