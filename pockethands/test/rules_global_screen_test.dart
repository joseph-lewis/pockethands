// Tests for the M6 "Rules tab — Global side (after applying server
// patch §5.2)" tracker line — PRD §7.7 "Rules tab (skills)".
//
// Covers:
//   - UserSkillsService.list hits `GET /api/v1/user-skills` and
//     parses `[{name, content, triggers}]` rows tolerantly. 401 →
//     Unauthorized, 5xx → Error with the server's `detail`.
//   - UserSkillsService.save PUTs `{content: "..."}` to
//     `/api/v1/user-skills/<name>`; 404 on delete is treated as OK
//     (idempotent per PRD §5.2).
//   - UserSkillsService.isValidName accepts alphanumerics + `_-`,
//     rejects spaces/dots/slashes.
//   - The screen renders the list, an empty state when the server
//     returns `[]`, a Sign-in-required state on 401, the FAB opens
//     an editor, and Save PUTs.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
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
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/settings/rules/rules_global_screen.dart';
import 'package:pockethands/features/settings/rules/user_skills_service.dart';

// ─── Fake HTTP adapter ──────────────────────────────────────────

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<List<int>> bodies = <List<int>>[];

  // Path-suffix → (method? → reply). When `method` is null the
  // reply matches any method.
  final List<_Rule> _rules = <_Rule>[];

  void on(String suffix, int statusCode, Object body, {String? method}) {
    _rules.add(_Rule(suffix, method, _ScriptedReply(statusCode, body)));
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
    for (final r in _rules) {
      if (options.uri.path.endsWith(r.suffix) &&
          (r.method == null || r.method == options.method)) {
        reply = r.reply;
        break;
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

class _Rule {
  _Rule(this.suffix, this.method, this.reply);
  final String suffix;
  final String? method;
  final _ScriptedReply reply;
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
  required AppDatabase db,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      appDatabaseProvider.overrideWithValue(db),
      // Force the null-scope no-op branch of SettingsCacheRepository so
      // readBlob/writeBlob short-circuit (see settings_cache_repository.dart:
      // `if (scope == null) return`) and never spawn the `.timeout()` Timer
      // against the in-memory drift DAO. That trailing Timer was what wedged
      // pumpAndSettle on the save->refresh->writeBlob chain (iter-519/520).
      cacheScopeProvider.overrideWithValue(null),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: RulesGlobalScreen.routePath,
          routes: [
            GoRoute(
              path: RulesGlobalScreen.routePath,
              name: RulesGlobalScreen.routeName,
              builder: (context, state) => const RulesGlobalScreen(),
            ),
          ],
        );
      }),
    ],
    child: const GoCodeApp(),
  );
}

void main() {
  // In-memory DB for the RulesGlobalScreen widget tests below — the screen's
  // controller (RulesListController.refresh) writes through
  // [SettingsCacheRepository.writeBlob] on every successful GET/PUT, which
  // hits the real [appDatabaseProvider] unless overridden. Without an
  // override the write races an unresolvable `.timeout()` Timer against
  // `NativeDatabase` being unavailable in the widget-test environment,
  // leaving a "Timer is still pending" assertion when the tree disposes.
  // Wiring a real in-memory drift DB (same pattern as
  // rules_list_controller_test.dart) lets the write complete for real and
  // drain its timer before pumpAndSettle returns.
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  group('UserSkillsService.isValidName', () {
    test('accepts alphanumerics, underscores and hyphens', () {
      expect(UserSkillsService.isValidName('flutter-style'), isTrue);
      expect(UserSkillsService.isValidName('python_3'), isTrue);
      expect(UserSkillsService.isValidName('AAA'), isTrue);
    });
    test('rejects spaces, dots, slashes and empty', () {
      expect(UserSkillsService.isValidName(''), isFalse);
      expect(UserSkillsService.isValidName('foo bar'), isFalse);
      expect(UserSkillsService.isValidName('foo.md'), isFalse);
      expect(UserSkillsService.isValidName('foo/bar'), isFalse);
      expect(UserSkillsService.isValidName(r'foo\bar'), isFalse);
    });
  });

  group('UserSkillsService.list', () {
    test('GETs /api/v1/user-skills and parses rows', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/user-skills', 200, [
        {
          'name': 'flutter-style',
          'content': '---\ntriggers: [flutter]\n---\nbe concise',
          'triggers': ['flutter'],
        },
        {
          'name': 'always-on',
          'content': 'no frontmatter, always on',
        },
        {'name': '', 'content': 'invalid — dropped'},
      ]);
      final service = UserSkillsService(dio: _fakeDio(adapter));
      final r = await service.list(baseUrl: 'https://example.com');
      expect(r, isA<ListUserSkillsOk>());
      final ok = r as ListUserSkillsOk;
      expect(ok.skills.map((s) => s.name).toList(),
          ['always-on', 'flutter-style']); // alphabetical
      expect(ok.skills.firstWhere((s) => s.name == 'flutter-style').triggers,
          ['flutter']);
      expect(adapter.requests.single.method, 'GET');
      expect(adapter.requests.single.uri.path, '/api/v1/user-skills');
    });

    test('tolerates a body that is not a list', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/user-skills', 200, const <String, Object>{});
      final service = UserSkillsService(dio: _fakeDio(adapter));
      final r = await service.list(baseUrl: 'https://example.com');
      expect(r, isA<ListUserSkillsOk>());
      expect((r as ListUserSkillsOk).skills, isEmpty);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/api/v1/user-skills', code, const {});
        final service = UserSkillsService(dio: _fakeDio(adapter));
        final r = await service.list(baseUrl: 'https://example.com');
        expect(r, isA<ListUserSkillsUnauthorized>(),
            reason: 'status $code');
      }
    });

    test('maps 5xx to Error with the server detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/user-skills', 500, {'detail': 'boom'});
      final service = UserSkillsService(dio: _fakeDio(adapter));
      final r = await service.list(baseUrl: 'https://example.com');
      expect(r, isA<ListUserSkillsError>());
      expect((r as ListUserSkillsError).message, 'boom');
    });
  });

  group('UserSkillsService.save', () {
    test('PUTs {content: ...} to /api/v1/user-skills/<name>', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/user-skills/flutter-style', 200, const {});
      final service = UserSkillsService(dio: _fakeDio(adapter));
      final r = await service.save(
        baseUrl: 'https://example.com',
        name: 'flutter-style',
        content: '---\ntriggers: [flutter]\n---\nbe concise',
      );
      expect(r, isA<SaveUserSkillOk>());
      final req = adapter.requests.single;
      expect(req.method, 'PUT');
      expect(req.uri.path, '/api/v1/user-skills/flutter-style');
      final body = adapter.lastJsonBody() as Map<String, dynamic>;
      expect(body, {
        'content': '---\ntriggers: [flutter]\n---\nbe concise',
      });
    });

    test('rejects an invalid name client-side without an HTTP call',
        () async {
      final adapter = _FakeAdapter();
      final service = UserSkillsService(dio: _fakeDio(adapter));
      final r = await service.save(
        baseUrl: 'https://example.com',
        name: 'has space',
        content: 'x',
      );
      expect(r, isA<SaveUserSkillError>());
      expect(adapter.requests, isEmpty);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/api/v1/user-skills/x', code, const {});
        final service = UserSkillsService(dio: _fakeDio(adapter));
        final r = await service.save(
          baseUrl: 'https://example.com',
          name: 'x',
          content: 'y',
        );
        expect(r, isA<SaveUserSkillUnauthorized>(),
            reason: 'status $code');
      }
    });
  });

  group('UserSkillsService.delete', () {
    test('DELETEs /api/v1/user-skills/<name>', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/user-skills/flutter-style', 204, const {});
      final service = UserSkillsService(dio: _fakeDio(adapter));
      final r = await service.delete(
        baseUrl: 'https://example.com',
        name: 'flutter-style',
      );
      expect(r, isA<DeleteUserSkillOk>());
      final req = adapter.requests.single;
      expect(req.method, 'DELETE');
      expect(req.uri.path, '/api/v1/user-skills/flutter-style');
    });

    test('treats 404 as success (idempotent per PRD §5.2)', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/user-skills/gone', 404, const {});
      final service = UserSkillsService(dio: _fakeDio(adapter));
      final r = await service.delete(
        baseUrl: 'https://example.com',
        name: 'gone',
      );
      expect(r, isA<DeleteUserSkillOk>());
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/api/v1/user-skills/x', code, const {});
        final service = UserSkillsService(dio: _fakeDio(adapter));
        final r = await service.delete(
          baseUrl: 'https://example.com',
          name: 'x',
        );
        expect(r, isA<DeleteUserSkillUnauthorized>(),
            reason: 'status $code');
      }
    });
  });

  group('RulesGlobalScreen', () {
    testWidgets('renders the list with name and triggers', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/user-skills', 200, [
        {
          'name': 'flutter-style',
          'content': 'be concise',
          'triggers': ['flutter', 'dart'],
        },
        {
          'name': 'always-on',
          'content': 'always on',
        },
      ]);
      await tester.pumpWidget(_harness(store: store, adapter: adapter, db: db));
      await tester.pumpAndSettle();

      expect(find.text('flutter-style'), findsOneWidget);
      expect(find.text('always-on'), findsOneWidget);
      expect(find.text('flutter'), findsOneWidget);
      expect(find.text('dart'), findsOneWidget);
      // "Always-on" subtitle for rules with no triggers.
      expect(find.text('Always-on'), findsOneWidget);
    });

    testWidgets('renders the empty state when the server returns []',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/user-skills', 200, const <Object>[]);
      await tester.pumpWidget(_harness(store: store, adapter: adapter, db: db));
      await tester.pumpAndSettle();

      expect(find.text('No global rules yet'), findsOneWidget);
      // FAB still present so the user can create the first rule.
      expect(find.byKey(const ValueKey('rules-global-create-fab')),
          findsOneWidget);
    });

    testWidgets('401 on load renders the Sign-in required state',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/user-skills', 401, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter, db: db));
      await tester.pumpAndSettle();

      expect(find.text('Sign-in required'), findsOneWidget);
      // FAB is hidden in the unauthorized state.
      expect(find.byKey(const ValueKey('rules-global-create-fab')),
          findsNothing);
    });

    testWidgets('FAB opens editor; Save PUTs to /api/v1/user-skills/<name>',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // Empty list first, then accept the PUT, then return the new
      // entry on the refresh.
      adapter.on('/api/v1/user-skills', 200, const <Object>[],
          method: 'GET');
      adapter.on('/api/v1/user-skills/my-rule', 200, const {},
          method: 'PUT');
      await tester.pumpWidget(_harness(store: store, adapter: adapter, db: db));
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('rules-global-create-fab')));
      await tester.pumpAndSettle();

      // Save button is disabled while name/content are empty.
      final initialSave = tester.widget<TextButton>(
        find.byKey(const ValueKey('rule-editor-save')),
      );
      expect(initialSave.onPressed, isNull);

      await tester.enterText(
          find.byKey(const ValueKey('rule-editor-name')), 'my-rule');
      await tester.enterText(
          find.byKey(const ValueKey('rule-editor-content')),
          'always test edge cases');
      await tester.pumpAndSettle();

      final enabledSave = tester.widget<TextButton>(
        find.byKey(const ValueKey('rule-editor-save')),
      );
      expect(enabledSave.onPressed, isNotNull);

      // Tapping Save pops the editor route with an _EditorResult; the
      // caller then awaits saveSkill() -> service.save (PUT) -> refresh
      // (GET) -> SettingsCacheRepository.writeBlob into the in-memory
      // drift DB. That write completes on a real Timer, so an unbounded
      // `pumpAndSettle()` here can wedge waiting on the route-pop
      // transition racing the async cache write. Drive frames with a
      // bounded pump loop instead: pump a fixed number of short frames
      // (draining the pop transition + async microtasks/timers) until the
      // PUT lands, then stop. This is deterministic and never hangs.
      await tester.tap(find.byKey(const ValueKey('rule-editor-save')));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (adapter.requests.any((r) => r.method == 'PUT')) break;
      }
      // Let any trailing refresh GET + writeBlob timer drain so no
      // pending-Timer assertion fires on tree disposal.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      // Capture the PUT body by index — the controller fires a
      // refresh GET on save, so `lastJsonBody()` would point at the
      // refresh (empty body), not the PUT.
      final putIndex = adapter.requests
          .indexWhere((r) => r.method == 'PUT');
      expect(putIndex, isNonNegative);
      expect(adapter.requests[putIndex].uri.path,
          '/api/v1/user-skills/my-rule');
      final putBytes = adapter.bodies[putIndex];
      final body = jsonDecode(utf8.decode(putBytes))
          as Map<String, dynamic>;
      expect(body, {'content': 'always test edge cases'});
    });

    testWidgets('rejects an invalid name inline before PUT',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/user-skills', 200, const <Object>[],
          method: 'GET');
      await tester.pumpWidget(_harness(store: store, adapter: adapter, db: db));
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('rules-global-create-fab')));
      await tester.pumpAndSettle();

      await tester.enterText(
          find.byKey(const ValueKey('rule-editor-name')), 'bad name');
      await tester.enterText(
          find.byKey(const ValueKey('rule-editor-content')), 'x');
      await tester.pumpAndSettle();

      // Save stays disabled because the name has a space.
      final save = tester.widget<TextButton>(
        find.byKey(const ValueKey('rule-editor-save')),
      );
      expect(save.onPressed, isNull);
      expect(
        find.textContaining(
          'letters, numbers, underscores, or hyphens',
          findRichText: false,
        ),
        findsWidgets,
      );

      // No PUT was issued.
      expect(adapter.requests.where((r) => r.method == 'PUT'),
          isEmpty);
    });
  });
}
