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
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/settings/llm_profiles/capability_probe_service.dart';
import 'package:pockethands/features/settings/llm_profiles/autopilot_models_screen.dart';
import 'package:pockethands/features/settings/llm_profiles/llm_profiles_screen.dart';
import 'package:pockethands/features/settings/llm_profiles/llm_provider.dart';
import 'package:pockethands/features/settings/llm_profiles/model_discovery_service.dart';
import 'package:pockethands/features/settings/llm_profiles/provider_picker_screen.dart';
import 'package:pockethands/features/settings/llm_profiles/widgets/sentinel_sync_chip.dart';
import 'package:pockethands/features/settings/system_prompt/settings_service.dart';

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
      // Force the profiles cache repository onto its null-scope passthrough
      // (no AppDatabase, no cache timers). Without this, ProfilesRepository.read
      // takes the real cache path and its `.timeout(2s)` DAO calls leave a
      // pending Timer after the widget tree disposes ("A Timer is still pending
      // even after the widget tree was disposed") — this test file only cares
      // about the profiles list/CRUD/activate wiring, not the offline cache.
      cacheScopeProvider.overrideWithValue(null),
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
    child: const GoCodeApp(),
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

// ─── Sentinel-review tile test fakes (P3.3 / PRD §7.3) ──────────────
//
// The "Default Sentinel Review Model" tile (P3.1) is a sibling of the
// Ralph tile and shares the same picker, so these tests mirror the
// Ralph-tile group (default_ralph_runner_profile_tile_test.dart): thin
// fakes over the two services the screen's controllers read, plus a
// feature-flag override so the (dark-by-default, PRD §9.1) tile shows.

class _FakeSettingsService extends SettingsService {
  _FakeSettingsService({this.initial}) : super(dio: Dio());

  /// Value `GET /settings` reports for `default_sentinel_review_profile`.
  final String? initial;

  /// Records every updateField call so tests can assert the write.
  final List<({String field, Object? value})> updates =
      <({String field, Object? value})>[];

  /// Result the next updateField returns (default: success).
  SaveSettingsResult updateResult = const SaveSettingsOk();

  @override
  Future<GetSettingsResult> getSettings({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    return GetSettingsOk(
      UserSettings(defaultSentinelReviewProfile: initial),
    );
  }

  @override
  Future<SaveSettingsResult> updateField(
    String field,
    Object? value, {
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    updates.add((field: field, value: value));
    return updateResult;
  }
}

class _FakeProfilesService extends ProfilesService {
  _FakeProfilesService(this._profiles, {this.active}) : super(dio: Dio());

  final List<LlmProfile> _profiles;
  final String? active;

  @override
  Future<ListProfilesResult> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    return ListProfilesOk(profiles: _profiles, activeProfile: active);
  }
}

/// Pumps [LlmProfilesScreen] with the Sentinel tile surfaced. The
/// `feature.sentinel_review_profile_picker` flag now defaults true (T-10);
/// this harness still overrides it explicitly so the test is robust to the
/// default, and supplies thin fakes for the two services the tile reads.
Widget _sentinelHarness({
  required SettingsService settings,
  required ProfilesService profiles,
}) {
  return ProviderScope(
    overrides: [
      settingsServiceProvider.overrideWithValue(settings),
      profilesServiceProvider.overrideWithValue(profiles),
      featureSentinelReviewProfilePickerProvider.overrideWithValue(true),
    ],
    child: const MaterialApp(home: LlmProfilesScreen()),
  );
}

const _sentinelTestProfiles = <LlmProfile>[
  LlmProfile(name: 'opus', model: 'openai/cp/claude-opus-4-7'),
  LlmProfile(name: 'haiku', model: 'anthropic/claude-haiku'),
];

/// Hosts a [SentinelSyncChip] and models the screen's retry wiring (PRD
/// §7.2): the 🔴 chip's tap flips to 🟠 "pending", awaits the injected
/// retry call, then settles on 🟢 "synced". Lets the widget test drive the
/// 🔴 → 🟠 → 🟢 transition without the not-yet-wired admin API provider.
class _SentinelRetryHost extends StatefulWidget {
  const _SentinelRetryHost({required this.onRetry});
  final Future<void> Function() onRetry;
  @override
  State<_SentinelRetryHost> createState() => _SentinelRetryHostState();
}

class _SentinelRetryHostState extends State<_SentinelRetryHost> {
  // A fixed clock so the freshness window is deterministic.
  static final DateTime _clock = DateTime.utc(2026, 5, 28, 12, 0, 30);

  SentinelSyncStatus? _status = SentinelSyncStatus(
    ok: false,
    lastAt: DateTime.utc(2026, 5, 28, 12),
    error: 'profile_not_found:gpt-4o',
  );
  bool _pending = false;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SentinelSyncChip(
            status: _status,
            profileConfigured: _pending,
            now: _clock,
            onRetry: () async {
              setState(() {
                _status = null; // never-synced + profile set → 🟠 pending
                _pending = true;
              });
              await widget.onRetry();
              if (!mounted) return;
              setState(() {
                _status = SentinelSyncStatus(ok: true, lastAt: _clock);
                _pending = false;
              });
            },
          ),
        ),
      ),
    );
  }
}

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

      // The "Ralph loop models" tile group sits above the scrollable body, so
      // the empty-state copy can land below the fold on the default 800×600
      // test surface — scroll it into view before asserting (iter-013).
      final emptyTitle = find.text('No profiles yet');
      await tester.scrollUntilVisible(
        emptyTitle,
        120,
        scrollable: find.byType(Scrollable).last,
      );
      expect(emptyTitle, findsOneWidget);
    });

    testWidgets('shows an unauthorized state on 401', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/settings/profiles', 401, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      // Same below-the-fold layout as the empty state — scroll the
      // unauthorized copy into view before asserting (iter-013).
      final signInTitle = find.text('Sign-in required');
      await tester.scrollUntilVisible(
        signInTitle,
        120,
        scrollable: find.byType(Scrollable).last,
      );
      expect(signInTitle, findsOneWidget);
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
      // Since T-F2 the picker is grouped into three labelled sections
      // (free BYO-key first, then premium frontier, then compatible), so the
      // OpenAI tile sits in the second group below the fold on the default
      // 800×600 test surface and is lazily built — scroll it into view before
      // asserting (same below-the-fold pattern as iter-013 above).
      final openAiTile =
          find.byKey(const ValueKey('provider-tile-openai'));
      await tester.scrollUntilVisible(
        openAiTile,
        120,
        scrollable: find.byType(Scrollable).last,
      );
      expect(openAiTile, findsOneWidget);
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

      // The "Ralph loop models" group (worker + oracle tiles + §5.3 tip) sits
      // above the scrollable body, so the empty-state copy + CTA can land below
      // the fold on the default 800×600 test surface — scroll each into view
      // before asserting (iter-013).
      final emptyTitle = find.text('No profiles yet');
      await tester.scrollUntilVisible(
        emptyTitle,
        120,
        scrollable: find.byType(Scrollable).last,
      );
      expect(emptyTitle, findsOneWidget);
      final connectCta =
          find.byKey(const ValueKey('llm-profiles-empty-connect'));
      await tester.scrollUntilVisible(
        connectCta,
        120,
        scrollable: find.byType(Scrollable).last,
      );
      // scrollUntilVisible stops once the CTA is laid out — which can leave its
      // tap centre clipped at the viewport's bottom edge. ensureVisible scrolls
      // it fully on-screen so the tap hit-tests (iter-013).
      await tester.ensureVisible(connectCta);
      await tester.pumpAndSettle();
      await tester.tap(connectCta);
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

  // ─── P3.3 / PRD §7.3 — "Default Sentinel Review Model" tile + chip ──
  //
  // Mirrors the Ralph-tile group (T-D1..T-D4 in
  // default_ralph_runner_profile_tile_test.dart). The tile shares the
  // picker with the Ralph tile but writes the `default_sentinel_review_
  // profile` field; the chip (P3.2) is a self-contained widget, so its
  // states are exercised directly.

  group('DefaultSentinelReviewProfileTile (P3.3 / PRD §7.3)', () {
    testWidgets(
        'T-10: the tile is visible by default (flag defaults true) without any '
        'override — the v22 deploy verified the Sentinel core', (tester) async {
      // NO featureSentinelReviewProfilePickerProvider override here: this
      // asserts the production default surfaces the tile.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsServiceProvider
                .overrideWithValue(_FakeSettingsService(initial: null)),
            profilesServiceProvider.overrideWithValue(
              _FakeProfilesService(_sentinelTestProfiles),
            ),
          ],
          child: const MaterialApp(home: LlmProfilesScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('default_sentinel_review_profile_tile')),
        findsOneWidget,
      );
      expect(find.text('Default Sentinel Review Model'), findsOneWidget);
    });

    testWidgets(
        'renders the exact label + "Not configured" subtitle when unset, '
        'and tapping it opens the shared picker', (tester) async {
      await tester.pumpWidget(
        _sentinelHarness(
          settings: _FakeSettingsService(initial: null),
          profiles: _FakeProfilesService(_sentinelTestProfiles),
        ),
      );
      await tester.pumpAndSettle();

      // Exact label string — the user named the feature (§7.1). Checked
      // before opening the picker (the picker header reuses the label).
      expect(find.text('Default Sentinel Review Model'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('default_sentinel_review_profile_tile')),
        findsOneWidget,
      );
      expect(
        find.text(
          'Not configured — Sentinel will fall back to the operator '
          'default.',
        ),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('default_sentinel_review_profile_tile')),
      );
      await tester.pumpAndSettle();

      // The shared picker opens with the sentinel-namespaced rows + the
      // "use my active profile" escape hatch, headed by the tile's helper.
      expect(
        find.byKey(const ValueKey('sentinel-profile-pick-active')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('sentinel-profile-pick-opus')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('sentinel-profile-pick-haiku')),
        findsOneWidget,
      );
      expect(
        find.text(
          'Sentinel will use this model when reviewing your code. '
          'Defaults to your active profile.',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'picking a profile calls updateField(default_sentinel_review_profile) '
        'and re-renders the subtitle as "Currently: X"', (tester) async {
      final settings = _FakeSettingsService(initial: null);
      await tester.pumpWidget(
        _sentinelHarness(
          settings: settings,
          profiles:
              _FakeProfilesService(_sentinelTestProfiles, active: 'opus'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('default_sentinel_review_profile_tile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('sentinel-profile-pick-haiku')),
      );
      await tester.pumpAndSettle();

      // The write went out under the sentinel field name. Underneath,
      // SettingsService.updateField POSTs the deep-merge diff to
      // /api/v1/settings (PRD §3.1 sketches a PUT; the real overlay route
      // is the existing POST deep-merge path the Ralph tile also uses).
      expect(settings.updates, hasLength(1));
      expect(
        settings.updates.single.field,
        'default_sentinel_review_profile',
      );
      expect(settings.updates.single.value, 'haiku');

      // Subtitle updated optimistically.
      expect(find.text('Currently: haiku'), findsOneWidget);
    });

    testWidgets(
        'picking "Use my active profile" writes null and the subtitle falls '
        'back to the operator-default copy', (tester) async {
      final settings = _FakeSettingsService(initial: 'opus');
      await tester.pumpWidget(
        _sentinelHarness(
          settings: settings,
          profiles:
              _FakeProfilesService(_sentinelTestProfiles, active: 'opus'),
        ),
      );
      await tester.pumpAndSettle();

      // Seeded value renders first.
      expect(find.text('Currently: opus'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('default_sentinel_review_profile_tile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('sentinel-profile-pick-active')),
      );
      await tester.pumpAndSettle();

      expect(settings.updates, hasLength(1));
      expect(
        settings.updates.single.field,
        'default_sentinel_review_profile',
      );
      expect(settings.updates.single.value, isNull);
      expect(
        find.text(
          'Not configured — Sentinel will fall back to the operator '
          'default.',
        ),
        findsOneWidget,
      );
    });
  });

  group('SentinelSyncChip (P3.3 / PRD §7.2 state table)', () {
    testWidgets('shows the 🟢 synced state when the last sync is ok + recent',
        (tester) async {
      final now = DateTime.utc(2026, 5, 28, 12, 0, 0);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SentinelSyncChip(
                status: SentinelSyncStatus(
                  ok: true,
                  lastAt: now.subtract(const Duration(minutes: 2)),
                ),
                now: now,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('sentinel_sync_chip')),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(find.textContaining('Synced'), findsOneWidget);
      // Not the failure variant — the success chip is inert (no ActionChip).
      expect(find.byIcon(Icons.error_outline), findsNothing);
      expect(find.byType(ActionChip), findsNothing);
    });

    testWidgets('shows the 🔴 failed state with the error in the tooltip',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SentinelSyncChip(
                status: SentinelSyncStatus(
                  ok: false,
                  lastAt: DateTime.utc(2026, 5, 28, 12),
                  error: 'profile_not_found:gpt-4o',
                ),
                onRetry: () async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('sentinel_sync_chip')),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
      expect(find.textContaining('Sync failed'), findsOneWidget);
      expect(find.textContaining('Tap to retry'), findsOneWidget);
      // The raw error rides along as the tooltip (PRD §7.2 row 4).
      final chip = tester.widget<ActionChip>(find.byType(ActionChip));
      expect(chip.tooltip, 'profile_not_found:gpt-4o');
    });

    testWidgets('tapping the 🔴 chip retries and transitions 🟠 → 🟢',
        (tester) async {
      final gate = Completer<void>();
      var retryCalls = 0;
      await tester.pumpWidget(
        _SentinelRetryHost(
          onRetry: () async {
            retryCalls++;
            await gate.future;
          },
        ),
      );
      await tester.pumpAndSettle();

      // Starts 🔴.
      expect(find.byIcon(Icons.error_outline), findsOneWidget);

      // Tap to retry → onRetry fires and the chip flips to 🟠 pending.
      await tester.tap(find.byKey(const ValueKey('sentinel_sync_chip')));
      await tester.pump();
      expect(retryCalls, 1);
      expect(find.byIcon(Icons.sync), findsOneWidget);
      expect(find.text('Sync pending'), findsOneWidget);

      // Retry resolves → 🟢 synced.
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(find.textContaining('Synced'), findsOneWidget);
    });
  });

  // ─── Capability gate (Agentic-Capability Gate PRD §3, tracker T3) ───────
  //
  // GATE 2: a probe-failing model is BLOCKED on the agentic Worker/Prime
  // tiles (Cancel keeps the old value; "Use anyway" writes the field + the
  // `_force` flag), and WARNED-but-saved on the reasoning-only Oracle tile.
  group('LlmProfilesScreen — capability gate (T3 / PRD §3)', () {
    // A Sonnet-class verdict: replied, no tool call → deterministic hard fail.
    const failVerdict = CapabilityProbeOk(
      CapabilityProbeVerdict(
        agenticCapable: false,
        reason: CapabilityProbeReason.modelReturnedNoToolCall,
        model: 'cp/claude-sonnet-4-7',
      ),
    );
    // An Opus-class verdict: emitted a tool call → passes.
    const okVerdict = CapabilityProbeOk(
      CapabilityProbeVerdict(
        agenticCapable: true,
        reason: CapabilityProbeReason.ok,
        model: 'cp/claude-opus-4-8',
      ),
    );

    Widget harness({
      required _FakeSettingsService settings,
      required _FakeCapabilityProbeService probe,
    }) {
      return ProviderScope(
        overrides: [
          settingsServiceProvider.overrideWithValue(settings),
          profilesServiceProvider.overrideWithValue(
            _FakeProfilesService(_sentinelTestProfiles, active: 'opus'),
          ),
          capabilityProbeServiceProvider.overrideWithValue(probe),
        ],
        // The three Ralph/Autopilot tiles moved out of LlmProfilesScreen into
        // AutopilotModelsScreen (Five-Bug Fix PRD §2.3 T1.4). Pump that screen
        // so the capability-gate tiles (worker/oracle/oracle-prime) render.
        child: const MaterialApp(home: AutopilotModelsScreen()),
      );
    }

    // SNAPPY-SAVE FIX: the capability probe no longer BLOCKS the save. The
    // pick is persisted instantly; the probe runs in the background and, on a
    // deterministic hard-fail, surfaces a DEFERRED "Keep it / Switch back"
    // dialog (Worker / Oracle Prime) or a warning snackbar (Oracle). This
    // sidesteps the 8–28 s reasoning-model probe latency that used to freeze
    // the picker. The old pre-save BLOCK dialog (`capability-block-dialog`) is
    // gone — these tests assert the new contract.

    testWidgets(
        'Worker pick of a probe-failing model SAVES instantly, then shows the '
        'deferred dialog; Switch back reverts to the previous value',
        (tester) async {
      final settings = _FakeSettingsService(initial: null);
      final probe = _FakeCapabilityProbeService(failVerdict);
      await tester.pumpWidget(harness(settings: settings, probe: probe));
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: in-place picker moved to long-press (tap navigates).
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-runner-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ralph-profile-pick-haiku')));
      await tester.pumpAndSettle();

      // The pick saved IMMEDIATELY (snappy) — no pre-save block.
      expect(
        find.byKey(const ValueKey('capability-block-dialog')),
        findsNothing,
      );
      expect(
        settings.updates,
        contains((field: 'default_ralph_runner_profile', value: 'haiku')),
      );
      // The background probe then ran and surfaced the DEFERRED dialog.
      expect(probe.probed, <String>['haiku']);
      expect(
        find.byKey(const ValueKey('capability-deferred-dialog')),
        findsOneWidget,
      );

      // Switch back → revert to the previous value (null = "use active").
      await tester
          .tap(find.byKey(const ValueKey('capability-deferred-revert')));
      await tester.pumpAndSettle();
      // A second write reverted the profile to the previous (null) value.
      expect(
        settings.updates,
        contains((field: 'default_ralph_runner_profile', value: null)),
      );
      // No force flag was set (we reverted, didn't keep).
      expect(
        settings.updates.where(
          (u) => u.field == 'default_ralph_runner_profile_force' &&
              u.value == true,
        ),
        isEmpty,
      );
    });

    testWidgets(
        'Worker "Keep it" on the deferred dialog leaves the save AND sets '
        'the _force flag', (tester) async {
      final settings = _FakeSettingsService(initial: null);
      final probe = _FakeCapabilityProbeService(failVerdict);
      await tester.pumpWidget(harness(settings: settings, probe: probe));
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: in-place picker moved to long-press (tap navigates).
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-runner-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ralph-profile-pick-haiku')));
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('capability-deferred-keep')));
      await tester.pumpAndSettle();

      // The profile field AND the sibling force flag were written (§3.6).
      expect(
        settings.updates,
        contains((field: 'default_ralph_runner_profile', value: 'haiku')),
      );
      expect(
        settings.updates,
        contains(
          (field: 'default_ralph_runner_profile_force', value: true),
        ),
      );
      expect(find.text('Currently: haiku'), findsOneWidget);
    });

    testWidgets(
        'Worker pick of a capable model saves with no dialog and clears '
        'the _force flag', (tester) async {
      final settings = _FakeSettingsService(initial: null);
      final probe = _FakeCapabilityProbeService(okVerdict);
      await tester.pumpWidget(harness(settings: settings, probe: probe));
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: in-place picker moved to long-press (tap navigates).
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-runner-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ralph-profile-pick-opus')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('capability-deferred-dialog')),
        findsNothing,
      );
      expect(
        settings.updates,
        contains((field: 'default_ralph_runner_profile', value: 'opus')),
      );
      expect(
        settings.updates,
        contains(
          (field: 'default_ralph_runner_profile_force', value: false),
        ),
      );
    });

    testWidgets(
        'Oracle Prime pick of a probe-failing model saves then shows the '
        'deferred dialog just like the Worker', (tester) async {
      final settings = _FakeSettingsService(initial: null);
      final probe = _FakeCapabilityProbeService(failVerdict);
      await tester.pumpWidget(harness(settings: settings, probe: probe));
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: in-place picker moved to long-press (tap navigates).
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-oracle-prime-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('oracle-prime-profile-pick-haiku')),
      );
      await tester.pumpAndSettle();

      // Saved instantly, deferred dialog (not a pre-save block).
      expect(
        settings.updates,
        contains(
          (field: 'default_ralph_oracle_prime_profile', value: 'haiku'),
        ),
      );
      expect(
        find.byKey(const ValueKey('capability-deferred-dialog')),
        findsOneWidget,
      );
      await tester
          .tap(find.byKey(const ValueKey('capability-deferred-keep')));
      await tester.pumpAndSettle();
      expect(
        settings.updates,
        contains(
          (field: 'default_ralph_oracle_prime_profile_force', value: true),
        ),
      );
    });

    testWidgets(
        'Oracle pick of a probe-failing model WARNS but saves (never blocks)',
        (tester) async {
      final settings = _FakeSettingsService(initial: null);
      final probe = _FakeCapabilityProbeService(failVerdict);
      await tester.pumpWidget(harness(settings: settings, probe: probe));
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: in-place picker moved to long-press (tap navigates).
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-oracle-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('oracle-profile-pick-haiku')),
      );
      await tester.pumpAndSettle();

      // No deferred dialog (Oracle never blocks/reverts) ...
      expect(
        find.byKey(const ValueKey('capability-deferred-dialog')),
        findsNothing,
      );
      // ... a non-blocking warning banner appeared ...
      expect(
        find.byKey(const ValueKey('oracle-capability-warning')),
        findsOneWidget,
      );
      // ... and the save went through.
      expect(
        settings.updates,
        contains((field: 'default_ralph_oracle_profile', value: 'haiku')),
      );
    });

    testWidgets(
        'an inconclusive probe (provider_error) does NOT nag the Worker',
        (tester) async {
      final settings = _FakeSettingsService(initial: null);
      final probe = _FakeCapabilityProbeService(
        const CapabilityProbeUnreachable('server unreachable'),
      );
      await tester.pumpWidget(harness(settings: settings, probe: probe));
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: in-place picker moved to long-press (tap navigates).
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-runner-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ralph-profile-pick-haiku')));
      await tester.pumpAndSettle();

      // Saved, and NO deferred dialog (unreachable must never nag, §3.5).
      expect(
        find.byKey(const ValueKey('capability-deferred-dialog')),
        findsNothing,
      );
      expect(
        settings.updates,
        contains(
          (field: 'default_ralph_runner_profile', value: 'haiku'),
        ),
      );
    });
  });

  // ─── DiscoveredModel.contextWindow population (PRD §3.4) ────────────────
  group('ModelDiscoveryService.contextWindow (T3 / PRD §3.4)', () {
    test('OpenAI-compatible rows surface a reported context window', () async {
      final adapter = _FakeAdapter()
        ..on('/models', 200, {
          'data': [
            {'id': 'gpt-5', 'context_window': 400000},
            {
              'id': 'litellm-model',
              'model_info': {'max_input_tokens': 200000},
            },
            {'id': 'no-window'},
          ],
        });
      final service = ModelDiscoveryService(dio: _fakeDio(adapter));
      final result = await service.discover(
        provider: LlmProvider.openai,
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-test',
      );
      expect(result, isA<ModelDiscoveryOk>());
      final models = (result as ModelDiscoveryOk).models;
      expect(models[0].contextWindow, 400000);
      expect(models[1].contextWindow, 200000);
      expect(models[2].contextWindow, isNull);
    });
  });
}

/// Fake [CapabilityProbeService] returning a canned outcome and recording
/// every probed profile name (T3 / PRD §3).
class _FakeCapabilityProbeService extends CapabilityProbeService {
  _FakeCapabilityProbeService(this._outcome) : super(dio: Dio());

  final CapabilityProbeOutcome _outcome;
  final List<String> probed = <String>[];

  @override
  Future<CapabilityProbeOutcome> probe({
    required String profileName,
    required String baseUrl,
    AutopilotRole? role,
    CancelToken? cancelToken,
  }) async {
    probed.add(profileName);
    return _outcome;
  }
}
