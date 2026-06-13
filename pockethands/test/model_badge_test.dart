// Tests for the chat-app-bar model badge (tracker line: "Model badge
// in chat app bar → bottom sheet → `switch_profile`"). PRD §4.1,
// §4.2, §7.4.
//
// Covers:
//   - ProfilesService.list hits `GET /api/v1/settings/profiles` and
//     parses `{ profiles: [...], active_profile: "..." }`.
//   - ProfilesService.switchProfile hits
//     `POST /api/v1/app-conversations/<id>/switch_profile` with the
//     PRD body `{ "profile_name": "<name>" }`.
//   - 401/403, 404, 5xx, malformed-input paths all map to typed
//     results.
//   - The ModelBadge widget renders in the ChatScreen app bar.
//   - Tapping the badge opens a bottom sheet that lists the
//     profiles, stars the active one, marks the "currently using"
//     row, and posts `switch_profile` on tap.
//   - Optimistic update + rollback on switch failure.
//   - Surfaced as SnackBar; bottom sheet dismisses after the POST.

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
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/local_models/local_model_enabled_provider.dart';
import 'package:pockethands/features/local_models/model_catalog.dart';
import 'package:drift/native.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<Uint8ListWrapper> bodies = <Uint8ListWrapper>[];

  final Map<String, _ScriptedReply> _replies = <String, _ScriptedReply>{};
  final Map<String, List<_ScriptedReply>> _queue =
      <String, List<_ScriptedReply>>{};

  void on(String suffix, int statusCode, Object body) {
    _replies[suffix] = _ScriptedReply(statusCode, body);
  }

  void queue(String suffix, int statusCode, Object body) {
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
      bodies.add(Uint8ListWrapper(chunks));
    } else {
      bodies.add(const Uint8ListWrapper(<int>[]));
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
    reply ??= _ScriptedReply(200, const <Object>[]);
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
}

class _ScriptedReply {
  _ScriptedReply(this.statusCode, this.body);
  final int statusCode;
  final Object body;
}

class Uint8ListWrapper {
  const Uint8ListWrapper(this.bytes);
  final List<int> bytes;
  String get asString => utf8.decode(bytes);
  Object? get asJson => bytes.isEmpty ? null : jsonDecode(asString);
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
  required String conversationId,
  Duration pollInterval = const Duration(days: 1),
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      chatEventsPollIntervalProvider.overrideWithValue(pollInterval),
      // D2.1: the unified model sheet now resolves local-model availability
      // before rendering rows. With local OFF the picker shows cloud profiles
      // only and resolves synchronously (no real DB / path_provider needed).
      localModelEnabledOverride(false),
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

const _exampleProfilesBody = <String, Object>{
  'profiles': [
    {
      'name': 'opus',
      'model': 'openai/cp/claude-opus-4-7',
      'base_url': 'https://ai2.jeltechsolutions.com/v1',
      'api_key_set': true,
    },
    {
      'name': 'haiku',
      'model': 'openai/cp/claude-haiku-4-5',
      'base_url': 'https://ai2.jeltechsolutions.com/v1',
      'api_key_set': true,
    },
  ],
  'active_profile': 'opus',
};

void main() {
  group('ProfilesService.list', () {
    test('GETs /settings/profiles and parses the PRD shape', () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles', 200, _exampleProfilesBody);
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.list(baseUrl: 'https://example.com');
      expect(r, isA<ListProfilesOk>());
      final ok = r as ListProfilesOk;
      expect(ok.profiles, hasLength(2));
      expect(ok.profiles.map((p) => p.name), containsAll(['opus', 'haiku']));
      expect(ok.profiles.first.model, 'openai/cp/claude-opus-4-7');
      expect(ok.profiles.first.apiKeySet, true);
      expect(ok.activeProfile, 'opus');
      expect(adapter.requests.single.uri.path,
          '/api/v1/settings/profiles');
      expect(adapter.requests.single.method, 'GET');
    });

    test('tolerates a bare-list response with no active_profile',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles', 200, [
        {'name': 'opus', 'model': 'm'},
      ]);
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.list(baseUrl: 'https://example.com');
      expect(r, isA<ListProfilesOk>());
      final ok = r as ListProfilesOk;
      expect(ok.profiles, hasLength(1));
      expect(ok.activeProfile, isNull);
    });

    test('skips malformed entries instead of crashing', () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles', 200, {
        'profiles': [
          {'name': '   '},        // blank → skipped
          {'no_name_field': true}, // missing → skipped
          {'name': 'opus', 'model': 'm', 'api_key_set': true},
        ],
        'active_profile': 'opus',
      });
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.list(baseUrl: 'https://example.com');
      expect(r, isA<ListProfilesOk>());
      final ok = r as ListProfilesOk;
      expect(ok.profiles, hasLength(1));
      expect(ok.profiles.single.name, 'opus');
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/settings/profiles', code, const {});
        final service = ProfilesService(dio: _fakeDio(adapter));
        final r = await service.list(baseUrl: 'https://example.com');
        expect(r, isA<ListProfilesUnauthorized>(), reason: 'status $code');
      }
    });

    test('maps 5xx to Error with server-supplied detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles', 500, {'detail': 'kaboom'});
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.list(baseUrl: 'https://example.com');
      expect(r, isA<ListProfilesError>());
      expect((r as ListProfilesError).message, 'kaboom');
    });

    test('rejects malformed base URL without an HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.list(baseUrl: 'not a url');
      expect(r, isA<ListProfilesError>());
      expect(adapter.requests, isEmpty);
    });
  });

  group('ProfilesService.switchProfile', () {
    test('POSTs to switch_profile with the PRD body', () async {
      final adapter = _FakeAdapter();
      adapter.on('/switch_profile', 200, const {});
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.switchProfile(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        profileName: 'haiku',
      );
      expect(r, isA<SwitchProfileOk>());
      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path,
          '/api/v1/app-conversations/conv-1/switch_profile');
      final body = adapter.bodies.single.asJson as Map<String, dynamic>;
      expect(body, {'profile_name': 'haiku'});
    });

    test('trims the profile name before sending', () async {
      final adapter = _FakeAdapter();
      adapter.on('/switch_profile', 200, const {});
      final service = ProfilesService(dio: _fakeDio(adapter));
      await service.switchProfile(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        profileName: '   haiku  ',
      );
      final body = adapter.bodies.single.asJson as Map<String, dynamic>;
      expect(body['profile_name'], 'haiku');
    });

    test('rejects empty profile name without an HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.switchProfile(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        profileName: '   ',
      );
      expect(r, isA<SwitchProfileError>());
      expect(adapter.requests, isEmpty);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/switch_profile', code, const {});
        final service = ProfilesService(dio: _fakeDio(adapter));
        final r = await service.switchProfile(
          baseUrl: 'https://example.com',
          conversationId: 'conv-1',
          profileName: 'haiku',
        );
        expect(r, isA<SwitchProfileUnauthorized>(), reason: 'status $code');
      }
    });

    test('maps 404 to NotFound with the server-supplied detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/switch_profile', 404, {'detail': 'no such profile'});
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.switchProfile(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        profileName: 'ghost',
      );
      expect(r, isA<SwitchProfileNotFound>());
      expect((r as SwitchProfileNotFound).message, 'no such profile');
    });

    test('maps 5xx to Error', () async {
      final adapter = _FakeAdapter();
      adapter.on('/switch_profile', 500, const {});
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.switchProfile(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        profileName: 'haiku',
      );
      expect(r, isA<SwitchProfileError>());
      expect((r as SwitchProfileError).message, contains('500'));
    });
  });

  group('ModelBadge widget', () {
    testWidgets('renders in the chat app bar', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('chat-model-badge')),
          findsOneWidget);
    });

    testWidgets(
        'is hidden when the session is unauthorized', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 401, const {});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('chat-model-badge')),
          findsNothing);
    });

    testWidgets(
        'tap → bottom sheet → lists profiles, ★ on active, '
        '"Currently using" on bound row', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/settings/profiles', 200, _exampleProfilesBody);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chat-model-badge')));
      await tester.pumpAndSettle();

      // The fetch happened.
      expect(
        adapter.requests.where((r) => r.uri.path.endsWith('/settings/profiles')),
        hasLength(1),
      );

      // Both cloud rows rendered (D2.1 unified picker — kind=server, id=name).
      expect(find.byKey(const ValueKey('model-entry-server-opus')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('model-entry-server-haiku')),
          findsOneWidget);

      // The "opus" row is the currently-using one (since active_profile=opus
      // and we have no prior switch on this chat) — marked with the check glyph.
      expect(find.byKey(const ValueKey('model-entry-selected')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('model-entry-server-opus')),
          matching: find.byKey(const ValueKey('model-entry-selected')),
        ),
        findsOneWidget,
      );

      // The badge now shows "opus" — it adopted the active_profile.
      // (The sheet is open but the chip behind it is still in the tree.)
      expect(find.descendant(
        of: find.byKey(const ValueKey('chat-model-badge')),
        matching: find.text('opus'),
      ), findsOneWidget);
    });

    testWidgets(
        'tapping a non-current row POSTs switch_profile and '
        'updates the badge', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/settings/profiles', 200, _exampleProfilesBody);
      adapter.on('/switch_profile', 200, const {});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chat-model-badge')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('model-entry-server-haiku')));
      await tester.pumpAndSettle();

      // Sheet dismissed.
      expect(
          find.byKey(const ValueKey('unified-model-picker')), findsNothing);

      // The POST happened with the right body.
      final switchReqs = adapter.requests
          .where((r) => r.uri.path.endsWith('/switch_profile'))
          .toList();
      expect(switchReqs, hasLength(1));
      expect(switchReqs.single.method, 'POST');
      // The matching body is the LAST request body (requests + bodies
      // are appended in lock-step in our fake adapter).
      final body = adapter.bodies.last.asJson as Map<String, dynamic>;
      expect(body, {'profile_name': 'haiku'});

      // Badge now reads "haiku".
      expect(find.descendant(
        of: find.byKey(const ValueKey('chat-model-badge')),
        matching: find.text('haiku'),
      ), findsOneWidget);

      // SnackBar confirms the swap.
      expect(find.text('Switched to haiku'), findsOneWidget);
    });

    testWidgets(
        'switch failure rolls back the badge label and surfaces the error',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/settings/profiles', 200, _exampleProfilesBody);
      adapter.on('/switch_profile', 500, {'detail': 'kaboom'});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chat-model-badge')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('model-entry-server-haiku')));
      await tester.pumpAndSettle();

      // Badge rolled back to opus.
      expect(find.descendant(
        of: find.byKey(const ValueKey('chat-model-badge')),
        matching: find.text('opus'),
      ), findsOneWidget);
      expect(find.text('kaboom'), findsOneWidget);
    });

    testWidgets(
        'tapping the currently-using row closes the sheet and re-POSTs '
        'switch_profile (D2.1 unified picker re-binds on every tap)',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/settings/profiles', 200, _exampleProfilesBody);
      adapter.on('/switch_profile', 200, const {});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chat-model-badge')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('model-entry-server-opus')));
      await tester.pumpAndSettle();

      // Sheet dismissed.
      expect(
          find.byKey(const ValueKey('unified-model-picker')), findsNothing);
      // The unified picker rebinds the tapped entry every time (no
      // "already current" short-circuit), so a POST is expected.
      final switchReqs = adapter.requests
          .where((r) => r.uri.path.endsWith('/switch_profile'))
          .toList();
      expect(switchReqs, hasLength(1));
      final body = adapter.bodies.last.asJson as Map<String, dynamic>;
      expect(body, {'profile_name': 'opus'});
    });

    testWidgets('empty profiles list shows the "no profiles yet" placeholder',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/settings/profiles', 200, {
        'profiles': [],
        'active_profile': null,
      });
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-model-badge')));
      await tester.pumpAndSettle();
      expect(find.text('No profiles yet'), findsOneWidget);
    });

    testWidgets('5xx on list shows error + retry button', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.queue('/settings/profiles', 500, {'detail': 'kaboom'});
      adapter.queue('/settings/profiles', 200, _exampleProfilesBody);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-model-badge')));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't load profiles"), findsOneWidget);
      expect(find.text('kaboom'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('chat-model-sheet-retry')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('model-entry-server-opus')),
          findsOneWidget);
    });

    // D2.1 widget tests — ModelBadge lists downloaded local models
    testWidgets(
        'when capable + downloaded, badge lists both cloud + local sections',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/settings/profiles', 200, _exampleProfilesBody);

      // Create in-memory DB + seed a downloaded model
      final db = AppDatabase(NativeDatabase.memory());
      await db.localModelsDao.upsert(LocalModelsCompanion.insert(
        id: 'gemma-2b',
        path: '/tmp/gemma-2b.gguf',
        bytes: 1000000,
        sha256: 'abc123',
      ));

      final overrides = [
        accountStoreProvider.overrideWithValue(store),
        apiClientProvider.overrideWithValue(_StubApiClient()),
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        githubOAuthServiceProvider
            .overrideWithValue(_StubGitHubOAuthService()),
        chatEventsPollIntervalProvider
            .overrideWithValue(const Duration(days: 1)),
        localModelEnabledOverride(true),
        modelCatalogProvider.overrideWith((_) async => ModelCatalog([
              const LocalModelInfo(
                id: 'gemma-2b',
                displayName: 'Gemma 2B',
                company: 'Google',
                url: 'https://example.com/gemma.gguf',
                sizeBytes: 1000000,
                minRamMb: 2048,
                tools: ModelToolSupport.basic,
                tier: 'Recommended',
                sha256: 'abc123',
                recommended: true,
              ),
            ])),
        appDatabaseProvider.overrideWith((_) => db),
        goRouterProvider.overrideWith((ref) {
          return GoRouter(
            initialLocation: '/conversations/conv-1',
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
      ];

      await tester.pumpWidget(ProviderScope(
        overrides: overrides,
        child: const GoCodeApp(),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chat-model-badge')));
      await tester.pumpAndSettle();

      // Cloud section has 2 profiles
      expect(find.text('Cloud'), findsOneWidget);
      expect(find.byKey(const ValueKey('model-entry-server-opus')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('model-entry-server-haiku')),
          findsOneWidget);

      // On-device section has 1 local model
      expect(find.text('On-device (read-only)'), findsOneWidget);
      expect(find.byKey(const ValueKey('model-entry-local-gemma-2b')),
          findsOneWidget);

      await db.close();
    });

    testWidgets('tapping local model selects it WITHOUT switch_profile POST',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/settings/profiles', 200, _exampleProfilesBody);

      final db = AppDatabase(NativeDatabase.memory());
      await db.localModelsDao.upsert(LocalModelsCompanion.insert(
        id: 'gemma-2b',
        path: '/tmp/gemma-2b.gguf',
        bytes: 1000000,
        sha256: 'abc123',
      ));

      final overrides = [
        accountStoreProvider.overrideWithValue(store),
        apiClientProvider.overrideWithValue(_StubApiClient()),
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        githubOAuthServiceProvider
            .overrideWithValue(_StubGitHubOAuthService()),
        chatEventsPollIntervalProvider
            .overrideWithValue(const Duration(days: 1)),
        localModelEnabledOverride(true),
        modelCatalogProvider.overrideWith((_) async => ModelCatalog([
              const LocalModelInfo(
                id: 'gemma-2b',
                displayName: 'Gemma 2B',
                company: 'Google',
                url: 'https://example.com/gemma.gguf',
                sizeBytes: 1000000,
                minRamMb: 2048,
                tools: ModelToolSupport.basic,
                tier: 'Recommended',
                sha256: 'abc123',
                recommended: true,
              ),
            ])),
        appDatabaseProvider.overrideWith((_) => db),
        goRouterProvider.overrideWith((ref) {
          return GoRouter(
            initialLocation: '/conversations/conv-1',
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
      ];

      await tester.pumpWidget(ProviderScope(
        overrides: overrides,
        child: const GoCodeApp(),
      ));
      await tester.pumpAndSettle();

      // Open the sheet and tap the local model
      await tester.tap(find.byKey(const ValueKey('chat-model-badge')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('model-entry-local-gemma-2b')));
      await tester.pumpAndSettle();

      // Verify NO switch_profile POST was made
      final switchRequests = adapter.requests
          .where((r) => r.uri.path.endsWith('/switch_profile'));
      expect(switchRequests, isEmpty,
          reason: 'local model should NOT call switch_profile');

      // Verify the badge now shows the local model with 🟢 glyph
      expect(
          find.descendant(
            of: find.byKey(const ValueKey('chat-model-badge')),
            matching: find.textContaining('🟢'),
          ),
          findsOneWidget);
      expect(
          find.descendant(
            of: find.byKey(const ValueKey('chat-model-badge')),
            matching: find.textContaining('Gemma 2B'),
          ),
          findsOneWidget);

      await db.close();
    });

    testWidgets('tapping server model calls switch_profile', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/settings/profiles', 200, _exampleProfilesBody);
      adapter.on('/switch_profile', 200, const {});

      final db = AppDatabase(NativeDatabase.memory());
      await db.localModelsDao.upsert(LocalModelsCompanion.insert(
        id: 'gemma-2b',
        path: '/tmp/gemma-2b.gguf',
        bytes: 1000000,
        sha256: 'abc123',
      ));

      final overrides = [
        accountStoreProvider.overrideWithValue(store),
        apiClientProvider.overrideWithValue(_StubApiClient()),
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        githubOAuthServiceProvider
            .overrideWithValue(_StubGitHubOAuthService()),
        chatEventsPollIntervalProvider
            .overrideWithValue(const Duration(days: 1)),
        localModelEnabledOverride(true),
        modelCatalogProvider.overrideWith((_) async => ModelCatalog([
              const LocalModelInfo(
                id: 'gemma-2b',
                displayName: 'Gemma 2B',
                company: 'Google',
                url: 'https://example.com/gemma.gguf',
                sizeBytes: 1000000,
                minRamMb: 2048,
                tools: ModelToolSupport.basic,
                tier: 'Recommended',
                sha256: 'abc123',
                recommended: true,
              ),
            ])),
        appDatabaseProvider.overrideWith((_) => db),
        goRouterProvider.overrideWith((ref) {
          return GoRouter(
            initialLocation: '/conversations/conv-1',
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
      ];

      await tester.pumpWidget(ProviderScope(
        overrides: overrides,
        child: const GoCodeApp(),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chat-model-badge')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('model-entry-server-haiku')));
      await tester.pumpAndSettle();

      // Verify switch_profile WAS called
      final switchRequests = adapter.requests
          .where((r) => r.uri.path.endsWith('/switch_profile'));
      expect(switchRequests, hasLength(1),
          reason: 'server model SHOULD call switch_profile');

      await db.close();
    });

    testWidgets('when not capable, only server models shown',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/settings/profiles', 200, _exampleProfilesBody);

      final overrides = [
        accountStoreProvider.overrideWithValue(store),
        apiClientProvider.overrideWithValue(_StubApiClient()),
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
        githubOAuthServiceProvider
            .overrideWithValue(_StubGitHubOAuthService()),
        chatEventsPollIntervalProvider
            .overrideWithValue(const Duration(days: 1)),
        // Local models NOT enabled
        localModelEnabledOverride(false),
        goRouterProvider.overrideWith((ref) {
          return GoRouter(
            initialLocation: '/conversations/conv-1',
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
      ];

      await tester.pumpWidget(ProviderScope(
        overrides: overrides,
        child: const GoCodeApp(),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chat-model-badge')));
      await tester.pumpAndSettle();

      // Only Cloud section, no On-device
      expect(find.text('Cloud'), findsOneWidget);
      expect(find.text('On-device (read-only)'), findsNothing);
      expect(find.byKey(const ValueKey('model-entry-server-opus')),
          findsOneWidget);
    });
  });
}
