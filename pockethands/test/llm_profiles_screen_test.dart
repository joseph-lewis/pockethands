// Tests for the M6 "LLM Profiles tab" tracker line — PRD §4.1
// (settings/profiles endpoints) and §7.7 (Profiles tab UX).
//
// Covers:
//   - ProfilesService.getProfile / saveProfile / deleteProfile /
//     activateProfile hit the right URLs with the PRD bodies.
//   - 401/403 → Unauthorized, 404 on get/activate → NotFound,
//     404 on delete → Ok (idempotent per PRD §4.1).
//   - The list screen renders the list with the ★ on the active
//     profile.
//   - Tapping a row navigates to the edit screen with the existing
//     values pre-filled.
//   - The FAB opens the create screen with the AI2 base URL
//     pre-filled per PRD §7.7.
//   - Long-press → row menu (activate / edit / delete).
//   - Delete shows a confirmation dialog and refreshes the list.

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
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/settings/llm_profiles/llm_profiles_screen.dart';
import 'package:pockethands/features/settings/llm_profiles/provider_picker_screen.dart';

// ─── Fake HTTP adapter ──────────────────────────────────────────

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<List<int>> bodies = <List<int>>[];

  /// Suffix-keyed scripted replies. `_queue` takes priority over
  /// `_replies` and pops one entry per match.
  final Map<String, _ScriptedReply> _replies = <String, _ScriptedReply>{};
  final Map<String, List<_ScriptedReply>> _queue =
      <String, List<_ScriptedReply>>{};

  void on(String suffix, int statusCode, Object body) {
    _replies[suffix] = _ScriptedReply(statusCode, body);
  }

  void onMethod(String method, String suffix, int statusCode, Object body) {
    _replies['$method $suffix'] = _ScriptedReply(statusCode, body);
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
      final keyed = '${options.method} ${options.uri.path}';
      for (final entry in _replies.entries) {
        if (keyed.endsWith(entry.key)) {
          reply = entry.value;
          break;
        }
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
          initialLocation: LlmProfilesScreen.routePath,
          routes: [
            GoRoute(
              path: LlmProfilesScreen.routePath,
              name: LlmProfilesScreen.routeName,
              builder: (context, state) => const LlmProfilesScreen(),
            ),
            // T-LP-6: the FAB + empty-state CTA push the provider
            // picker by name, so the test router must know the route.
            GoRoute(
              path: ProviderPickerScreen.routePath,
              name: ProviderPickerScreen.routeName,
              builder: (context, state) => const ProviderPickerScreen(),
            ),
          ],
        );
      }),
    ],
    child: const PocketHandsApp(),
  );
}

/// Pumps [LlmProfileEditScreen] in create mode directly. Since T-LP-6 the
/// FAB no longer opens the editor (it pushes the provider picker), so the
/// create-mode editor behaviour is exercised on its own. A base route sits
/// beneath it so a successful save can `pop` back cleanly.
Future<void> _pumpCreateEditor(
  WidgetTester tester,
  _FakeAdapter adapter,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                key: const ValueKey('open-editor'),
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => const LlmProfileEditScreen(name: null),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('open-editor')));
  await tester.pumpAndSettle();
}

/// Pumps [LlmProfileEditScreen] in EDIT mode directly for [name]. The editor
/// fetches the existing profile on init, so the caller must script a GET reply
/// for `/settings/profiles/<name>` on [adapter]. A base route sits beneath so a
/// successful save can `pop` back cleanly (T-LP-12).
Future<void> _pumpEditEditor(
  WidgetTester tester,
  _FakeAdapter adapter, {
  required String name,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                key: const ValueKey('open-editor'),
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => LlmProfileEditScreen(name: name),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('open-editor')));
  await tester.pumpAndSettle();
}

const _twoProfiles = <String, Object>{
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
  group('ProfilesService.getProfile', () {
    test('GETs /settings/profiles/<name> and returns Ok with the profile',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/opus', 200, {
        'name': 'opus',
        'model': 'openai/cp/claude-opus-4-7',
        'base_url': 'https://ai2.jeltechsolutions.com/v1',
        'api_key_set': true,
      });
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.getProfile(
          baseUrl: 'https://example.com', name: 'opus');
      expect(r, isA<GetProfileOk>());
      final ok = r as GetProfileOk;
      expect(ok.profile.name, 'opus');
      expect(ok.profile.model, 'openai/cp/claude-opus-4-7');
      expect(ok.profile.apiKeySet, true);
      expect(adapter.requests.single.method, 'GET');
      expect(adapter.requests.single.uri.path,
          '/api/v1/settings/profiles/opus');
    });

    test('tolerates wrapped {profile: {...}} body', () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/opus', 200, {
        'profile': {
          'name': 'opus',
          'model': 'x',
          'api_key_set': false,
        },
      });
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.getProfile(
          baseUrl: 'https://example.com', name: 'opus');
      expect(r, isA<GetProfileOk>());
      expect((r as GetProfileOk).profile.model, 'x');
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/settings/profiles/opus', code, const {});
        final service = ProfilesService(dio: _fakeDio(adapter));
        final r = await service.getProfile(
            baseUrl: 'https://example.com', name: 'opus');
        expect(r, isA<GetProfileUnauthorized>(), reason: 'status $code');
      }
    });

    test('maps 404 to NotFound', () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/ghost', 404, {'detail': 'nope'});
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.getProfile(
          baseUrl: 'https://example.com', name: 'ghost');
      expect(r, isA<GetProfileNotFound>());
      expect((r as GetProfileNotFound).message, 'nope');
    });

    test('URL-encodes the name', () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/', 200, {'name': 'space y'});
      final service = ProfilesService(dio: _fakeDio(adapter));
      await service.getProfile(
          baseUrl: 'https://example.com', name: 'space y');
      expect(adapter.requests.single.uri.path,
          '/api/v1/settings/profiles/space%20y');
    });

    test('rejects empty name without an HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.getProfile(
          baseUrl: 'https://example.com', name: '   ');
      expect(r, isA<GetProfileError>());
      expect(adapter.requests, isEmpty);
    });
  });

  group('ProfilesService.saveProfile', () {
    test('POSTs to /settings/profiles/<name> with the PRD body', () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/opus', 200, const {});
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.saveProfile(
        baseUrl: 'https://example.com',
        name: 'opus',
        model: 'openai/cp/claude-opus-4-7',
        profileBaseUrl: 'https://ai2.jeltechsolutions.com/v1',
        apiKey: 'sk-test',
      );
      expect(r, isA<SaveProfileOk>());
      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path, '/api/v1/settings/profiles/opus');
      final body = adapter.lastJsonBody() as Map<String, dynamic>;
      expect(body, {
        'llm': {
          'model': 'openai/cp/claude-opus-4-7',
          'base_url': 'https://ai2.jeltechsolutions.com/v1',
          'api_key': 'sk-test',
        },
      });
    });

    test('omits api_key when null (PRD: preserve existing)', () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/opus', 200, const {});
      final service = ProfilesService(dio: _fakeDio(adapter));
      await service.saveProfile(
        baseUrl: 'https://example.com',
        name: 'opus',
        model: 'm',
        profileBaseUrl: 'https://b',
        apiKey: null,
      );
      final body = adapter.lastJsonBody() as Map<String, dynamic>;
      expect((body['llm'] as Map).containsKey('api_key'), isFalse);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/settings/profiles/opus', code, const {});
        final service = ProfilesService(dio: _fakeDio(adapter));
        final r = await service.saveProfile(
          baseUrl: 'https://example.com',
          name: 'opus',
          model: 'm',
          profileBaseUrl: 'https://b',
          apiKey: 'k',
        );
        expect(r, isA<SaveProfileUnauthorized>(), reason: 'status $code');
      }
    });

    test('maps 5xx to Error with detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/opus', 500, {'detail': 'boom'});
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.saveProfile(
        baseUrl: 'https://example.com',
        name: 'opus',
        model: 'm',
        profileBaseUrl: 'https://b',
        apiKey: 'k',
      );
      expect(r, isA<SaveProfileError>());
      expect((r as SaveProfileError).message, 'boom');
    });

    test('rejects empty name without an HTTP call', () async {
      final adapter = _FakeAdapter();
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.saveProfile(
        baseUrl: 'https://example.com',
        name: '   ',
        model: 'm',
        profileBaseUrl: 'https://b',
        apiKey: 'k',
      );
      expect(r, isA<SaveProfileError>());
      expect(adapter.requests, isEmpty);
    });
  });

  group('ProfilesService.deleteProfile', () {
    test('DELETEs /settings/profiles/<name>', () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/opus', 204, const {});
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.deleteProfile(
          baseUrl: 'https://example.com', name: 'opus');
      expect(r, isA<DeleteProfileOk>());
      expect(adapter.requests.single.method, 'DELETE');
    });

    test('treats 404 as Ok (idempotent per PRD §4.1)', () async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/ghost', 404, const {});
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.deleteProfile(
          baseUrl: 'https://example.com', name: 'ghost');
      expect(r, isA<DeleteProfileOk>());
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/settings/profiles/opus', code, const {});
        final service = ProfilesService(dio: _fakeDio(adapter));
        final r = await service.deleteProfile(
            baseUrl: 'https://example.com', name: 'opus');
        expect(r, isA<DeleteProfileUnauthorized>(), reason: 'status $code');
      }
    });
  });

  group('ProfilesService.activateProfile', () {
    test('POSTs to /settings/profiles/<name>/activate', () async {
      final adapter = _FakeAdapter();
      adapter.on('/activate', 200, const {});
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.activateProfile(
          baseUrl: 'https://example.com', name: 'haiku');
      expect(r, isA<ActivateProfileOk>());
      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path,
          '/api/v1/settings/profiles/haiku/activate');
    });

    test('maps 404 to NotFound with detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/activate', 404, {'detail': 'no such'});
      final service = ProfilesService(dio: _fakeDio(adapter));
      final r = await service.activateProfile(
          baseUrl: 'https://example.com', name: 'ghost');
      expect(r, isA<ActivateProfileNotFound>());
      expect((r as ActivateProfileNotFound).message, 'no such');
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/activate', code, const {});
        final service = ProfilesService(dio: _fakeDio(adapter));
        final r = await service.activateProfile(
            baseUrl: 'https://example.com', name: 'haiku');
        expect(r, isA<ActivateProfileUnauthorized>(),
            reason: 'status $code');
      }
    });
  });

  group('LlmProfilesScreen — list', () {
    testWidgets('lists profiles with the ★ on the active one',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles', 200, _twoProfiles);
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('llm-profiles-row-opus')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('llm-profiles-row-haiku')),
          findsOneWidget);
      // The active profile gets the ★ icon.
      expect(find.byIcon(Icons.star), findsOneWidget);
    });

    testWidgets('shows an empty state when the server returns no profiles',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles', 200, {
        'profiles': <Object>[],
        'active_profile': null,
      });
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.text('No profiles yet'), findsOneWidget);
    });

    testWidgets('shows an unauthorized state on 401', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles', 401, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.text('Sign-in required'), findsOneWidget);
      // The FAB hides in the unauthorized state.
      expect(find.byKey(const ValueKey('llm-profiles-fab-create')),
          findsNothing);
    });
  });

  group('LlmProfilesScreen — create flow entry (T-LP-6)', () {
    testWidgets('FAB pushes the provider picker', (tester) async {
      // Since T-LP-6 the FAB starts the create flow on the provider
      // picker instead of dropping straight into the editor dialog.
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles', 200, {
        'profiles': <Object>[],
        'active_profile': null,
      });
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('llm-profiles-fab-create')));
      await tester.pumpAndSettle();

      // Landed on the provider picker — NOT the old create form.
      expect(
          find.widgetWithText(AppBar, 'Add LLM provider'), findsOneWidget);
      expect(find.text('New profile'), findsNothing);
      expect(
        find.byKey(const ValueKey('provider-tile-openai')),
        findsOneWidget,
      );
    });

    testWidgets('empty-state CTA pushes the provider picker', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles', 200, {
        'profiles': <Object>[],
        'active_profile': null,
      });
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.text('No profiles yet'), findsOneWidget);
      await tester
          .tap(find.byKey(const ValueKey('llm-profiles-empty-connect')));
      await tester.pumpAndSettle();

      expect(
          find.widgetWithText(AppBar, 'Add LLM provider'), findsOneWidget);
    });
  });

  // The editor dialog stays reachable for create (via the T-LP-7 fallback)
  // and edit. These exercise its create-mode behaviour directly now that
  // the FAB no longer opens it.
  group('LlmProfileEditScreen — create mode', () {
    testWidgets('starts with an EMPTY Base URL (no AI2 hard-code)',
        (tester) async {
      // Per user direction 2026-05-27: the Base URL field must NOT start
      // pre-populated. Hard-coding AI2 surprised non-AI2 users.
      final adapter = _FakeAdapter();
      await _pumpCreateEditor(tester, adapter);

      expect(find.text('New profile'), findsOneWidget);
      final baseUrlField = tester.widget<TextFormField>(
        find.byKey(const ValueKey('llm-profile-edit-base-url')),
      );
      expect(baseUrlField.controller!.text, isEmpty,
          reason: 'Base URL must start empty — no AI2 hard-code.');
      expect(find.text('https://ai2.jeltechsolutions.com/v1'), findsNothing);
    });

    testWidgets(
        'no Name field; Save POSTs the PRD body with the auto-derived name '
        '(T-LP-11 / AC-6)', (tester) async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/gpt-4o', 200, const {});
      await _pumpCreateEditor(tester, adapter);

      // T-LP-11 / AC-6: the Name field is hidden from the create flow.
      expect(find.byKey(const ValueKey('llm-profile-edit-name')),
          findsNothing);

      await tester.enterText(
          find.byKey(const ValueKey('llm-profile-edit-model')), 'gpt-4o');
      await tester.enterText(
          find.byKey(const ValueKey('llm-profile-edit-base-url')),
          'https://api.example.com/v1');
      await tester.enterText(
          find.byKey(const ValueKey('llm-profile-edit-api-key')),
          'sk-secret');

      await tester.tap(find.byKey(const ValueKey('llm-profile-edit-save')));
      await tester.pumpAndSettle();

      // Name auto-derived from the model id → POST path is the model id.
      final post = adapter.requests.firstWhere(
        (r) =>
            r.method == 'POST' &&
            r.uri.path == '/api/v1/settings/profiles/gpt-4o',
      );
      final llm = (post.data as Map)['llm'] as Map;
      expect(llm, {
        'model': 'gpt-4o',
        'base_url': 'https://api.example.com/v1',
        'api_key': 'sk-secret',
      });
    });

    testWidgets(
        'validation: blank Model OR blank Base URL blocks submit '
        '(Name + API Key are optional)',
        (tester) async {
      // Name → optional (auto-derived), Model → required,
      // Base URL → required, API Key → optional.
      final adapter = _FakeAdapter();
      await _pumpCreateEditor(tester, adapter);

      await tester.tap(find.byKey(const ValueKey('llm-profile-edit-save')));
      await tester.pumpAndSettle();

      expect(find.text('New profile'), findsOneWidget);
      expect(adapter.requests.where((r) => r.method == 'POST'), isEmpty);
      expect(find.text('Model is required'), findsOneWidget);
      expect(find.text('Base URL is required'), findsOneWidget);
      expect(find.text('Name is required'), findsNothing);
      expect(find.text('API key is required'), findsNothing);
    });

    testWidgets('name auto-derives from a slashed Model id on save',
        (tester) async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/claude-opus-4-7', 200, const {});
      await _pumpCreateEditor(tester, adapter);

      await tester.enterText(
        find.byKey(const ValueKey('llm-profile-edit-model')),
        'openai/cp/claude-opus-4-7',
      );
      await tester.enterText(
        find.byKey(const ValueKey('llm-profile-edit-base-url')),
        'https://api.example.com/v1',
      );
      await tester.tap(find.byKey(const ValueKey('llm-profile-edit-save')));
      await tester.pumpAndSettle();

      // POST landed at the auto-derived path — last segment of the model
      // id, slashes stripped.
      final post = adapter.requests.firstWhere(
        (r) =>
            r.method == 'POST' &&
            r.uri.path == '/api/v1/settings/profiles/claude-opus-4-7',
      );
      final llm = (post.data as Map)['llm'] as Map;
      expect(llm.containsKey('api_key'), isFalse,
          reason: 'Blank API key in create mode must be OMITTED.');
      expect(llm['model'], 'openai/cp/claude-opus-4-7');
      expect(llm['base_url'], 'https://api.example.com/v1');
    });
  });

  group('LlmProfilesScreen — edit flow', () {
    testWidgets(
        'tapping a row opens edit with the existing values pre-filled',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles', 200, _twoProfiles);
      adapter.on('/settings/profiles/opus', 200, {
        'name': 'opus',
        'model': 'openai/cp/claude-opus-4-7',
        'base_url': 'https://ai2.jeltechsolutions.com/v1',
        'api_key_set': true,
      });
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('llm-profiles-row-opus')));
      await tester.pumpAndSettle();

      expect(find.text('Edit profile'), findsOneWidget);
      // Name is read-only in edit mode but still shows the name.
      final nameField = find.byKey(const ValueKey('llm-profile-edit-name'));
      expect(nameField, findsOneWidget);
      expect(
        find.descendant(
          of: nameField,
          matching: find.text('opus'),
        ),
        findsOneWidget,
      );
      // Model pre-filled from the GET.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('llm-profile-edit-model')),
          matching: find.text('openai/cp/claude-opus-4-7'),
        ),
        findsOneWidget,
      );
    });
  });

  group('LlmProfileEditScreen — edit mode locked name (T-LP-12)', () {
    testWidgets(
        'renders the Name as a non-editable Chip with the auto-managed tooltip',
        (tester) async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/opus', 200, {
        'name': 'opus',
        'model': 'openai/cp/claude-opus-4-7',
        'base_url': 'https://api.example.com/v1',
        'api_key_set': true,
      });
      await _pumpEditEditor(tester, adapter, name: 'opus');

      // The name slot is a Chip, NOT an (even disabled) text field.
      final nameFinder = find.byKey(const ValueKey('llm-profile-edit-name'));
      expect(nameFinder, findsOneWidget);
      expect(tester.widget(nameFinder), isA<Chip>());
      expect(
        find.descendant(of: nameFinder, matching: find.text('opus')),
        findsOneWidget,
      );

      // The exact AC-6 tooltip wraps the Chip.
      final tooltip = tester.widget<Tooltip>(
        find.ancestor(of: nameFinder, matching: find.byType(Tooltip)),
      );
      expect(tooltip.message,
          'Name is auto-managed; create a new profile to change it.');
    });

    testWidgets(
        'Model stays editable; saving keeps the locked name as the POST path',
        (tester) async {
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/opus', 200, {
        'name': 'opus',
        'model': 'openai/cp/claude-opus-4-7',
        'base_url': 'https://api.example.com/v1',
        'api_key_set': true,
      });
      await _pumpEditEditor(tester, adapter, name: 'opus');

      // The Model field is a real, enabled TextFormField.
      final modelField = tester.widget<TextFormField>(
        find.byKey(const ValueKey('llm-profile-edit-model')),
      );
      expect(modelField.enabled, isTrue);

      // Fix a typo'd model id (AC-7) and save.
      await tester.enterText(
        find.byKey(const ValueKey('llm-profile-edit-model')),
        'openai/cp/claude-opus-4-7-fixed',
      );
      await tester.tap(find.byKey(const ValueKey('llm-profile-edit-save')));
      await tester.pumpAndSettle();

      // The POST still targets the ORIGINAL name path (no re-derivation from
      // the edited model id), and carries the new model.
      final post = adapter.requests.firstWhere(
        (r) =>
            r.method == 'POST' &&
            r.uri.path == '/api/v1/settings/profiles/opus',
      );
      final llm = (post.data as Map)['llm'] as Map;
      expect(llm['model'], 'openai/cp/claude-opus-4-7-fixed');
    });

    testWidgets(
        'legacy profile (hand-typed name) renders and edits via the same name',
        (tester) async {
      // A profile created before this PRD: its name is NOT derivable from the
      // model id (AC-7). It must still render in the Chip and edit in place.
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles/my-favorite', 200, {
        'name': 'my-favorite',
        'model': 'gpt-4o',
        'base_url': 'https://api.example.com/v1',
        'api_key_set': false,
      });
      await _pumpEditEditor(tester, adapter, name: 'my-favorite');

      // Legacy name shown verbatim in the locked Chip.
      final nameFinder = find.byKey(const ValueKey('llm-profile-edit-name'));
      expect(tester.widget(nameFinder), isA<Chip>());
      expect(
        find.descendant(of: nameFinder, matching: find.text('my-favorite')),
        findsOneWidget,
      );

      // Saving (even after editing the model) keeps the legacy name path.
      await tester.enterText(
        find.byKey(const ValueKey('llm-profile-edit-model')),
        'gpt-4o-mini',
      );
      await tester.tap(find.byKey(const ValueKey('llm-profile-edit-save')));
      await tester.pumpAndSettle();

      final post = adapter.requests.firstWhere(
        (r) =>
            r.method == 'POST' &&
            r.uri.path == '/api/v1/settings/profiles/my-favorite',
      );
      final llm = (post.data as Map)['llm'] as Map;
      expect(llm['model'], 'gpt-4o-mini');
    });
  });

  group('LlmProfilesScreen — row menu (long-press)', () {
    testWidgets(
        'long-press → Delete → confirm dialog → DELETE fires and list refreshes',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // Initial list with two rows, post-delete list with one row.
      adapter.queueReply('/settings/profiles', 200, _twoProfiles);
      adapter.queueReply('/settings/profiles/haiku', 204, const {});
      adapter.queueReply('/settings/profiles', 200, {
        'profiles': [
          {
            'name': 'opus',
            'model': 'openai/cp/claude-opus-4-7',
            'api_key_set': true,
          },
        ],
        'active_profile': 'opus',
      });
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester.longPress(
          find.byKey(const ValueKey('llm-profiles-row-haiku')));
      await tester.pumpAndSettle();

      await tester.tap(
          find.byKey(const ValueKey('llm-profiles-row-menu-delete')));
      await tester.pumpAndSettle();

      // Confirmation dialog.
      expect(find.text('Delete profile?'), findsOneWidget);
      await tester
          .tap(find.byKey(const ValueKey('llm-profiles-delete-confirm')));
      await tester.pumpAndSettle();

      // DELETE landed.
      final del = adapter.requests.where(
        (r) =>
            r.method == 'DELETE' &&
            r.uri.path == '/api/v1/settings/profiles/haiku',
      );
      expect(del, isNotEmpty);

      // List refreshed: haiku gone.
      expect(find.byKey(const ValueKey('llm-profiles-row-haiku')),
          findsNothing);
      expect(find.byKey(const ValueKey('llm-profiles-row-opus')),
          findsOneWidget);
    });

    testWidgets(
        'long-press a non-active row → "Set as default" fires activate',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.queueReply('/settings/profiles', 200, _twoProfiles);
      adapter.queueReply('/activate', 200, const {});
      adapter.queueReply('/settings/profiles', 200, {
        'profiles': _twoProfiles['profiles'],
        'active_profile': 'haiku',
      });
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester.longPress(
          find.byKey(const ValueKey('llm-profiles-row-haiku')));
      await tester.pumpAndSettle();

      await tester.tap(
          find.byKey(const ValueKey('llm-profiles-row-menu-activate')));
      await tester.pumpAndSettle();

      // POST to /activate landed.
      final post = adapter.requests.where(
        (r) =>
            r.method == 'POST' &&
            r.uri.path ==
                '/api/v1/settings/profiles/haiku/activate',
      );
      expect(post, isNotEmpty);
    });
  });
}
