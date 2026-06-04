// Tests for the M6 "Rules tab — Project side (read-only via
// `/app-conversations/{id}/skills`)" tracker line — PRD §7.7
// "Rules tab (skills)".
//
// Covers:
//   - ConversationSkillsService.list hits
//     `GET /api/v1/app-conversations/{id}/skills`, parses
//     `[{name, content, triggers, source, ...}]` tolerantly, and
//     assigns each row a [SkillScope].
//   - 401/403 → Unauthorized, 404 → NotFound, 5xx → Error with the
//     server's `detail`.
//   - RulesProjectScreen renders the grouped list (repo section
//     headlines), the empty state, the Sign-in-required state and
//     the Not-found state.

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
import 'package:pockethands/features/settings/rules/conversation_skills_service.dart';
import 'package:pockethands/features/settings/rules/rules_project_screen.dart';

// ─── Fake HTTP adapter ──────────────────────────────────────────

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<List<int>> bodies = <List<int>>[];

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
  required String conversationId,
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
          initialLocation: '/conversations/$conversationId/rules',
          routes: [
            GoRoute(
              path: RulesProjectScreen.routePath,
              name: RulesProjectScreen.routeName,
              builder: (context, state) {
                final id = state.pathParameters['id'] ?? '';
                return RulesProjectScreen(conversationId: id);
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
  group('ConversationSkill.fromJson', () {
    test('parses a repo-scoped entry by source field', () {
      final s = ConversationSkill.fromJson({
        'name': 'style.md',
        'content': 'be concise',
        'source': 'repo',
        'triggers': ['flutter'],
        'source_path':
            '/workspace/myrepo/.openhands/microagents/style.md',
      });
      expect(s, isNotNull);
      expect(s!.name, 'style'); // .md stripped
      expect(s.scope, SkillScope.repo);
      expect(s.triggers, ['flutter']);
      expect(s.sourcePath,
          '/workspace/myrepo/.openhands/microagents/style.md');
    });

    test('parses a global entry by absolute /workspace-free path', () {
      final s = ConversationSkill.fromJson({
        'name': 'always-on',
        'content': 'x',
        'source_path': '/home/oh/.openhands/microagents/always-on.md',
      });
      expect(s!.scope, SkillScope.global);
    });

    test('classifies by /workspace/ even without explicit type', () {
      final s = ConversationSkill.fromJson({
        'name': 'repo-only',
        'content': 'x',
        'source_path':
            '/workspace/foo/.openhands/microagents/repo-only.md',
      });
      expect(s!.scope, SkillScope.repo);
    });

    test('falls back to "other" when nothing maps cleanly', () {
      final s = ConversationSkill.fromJson({
        'name': 'mystery',
        'content': 'x',
      });
      expect(s!.scope, SkillScope.other);
    });

    test('returns null for entries with no name', () {
      expect(ConversationSkill.fromJson({'content': 'x'}), isNull);
      expect(ConversationSkill.fromJson(const <String, Object>{}), isNull);
      expect(ConversationSkill.fromJson('garbage'), isNull);
    });
  });

  group('ConversationSkillsService.list', () {
    test('GETs the right URL and groups results', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/app-conversations/abc-123/skills', 200, [
        {
          'name': 'global-rule',
          'content': 'x',
          'source_path':
              '/home/oh/.openhands/microagents/global-rule.md',
        },
        {
          'name': 'repo-zeta',
          'content': 'z',
          'source':
              '/workspace/foo/.openhands/microagents/repo-zeta.md',
        },
        {
          'name': 'repo-alpha',
          'content': 'a',
          'source':
              '/workspace/foo/.openhands/microagents/repo-alpha.md',
        },
        // Drop: no name.
        {'content': 'orphan'},
      ]);
      final service = ConversationSkillsService(dio: _fakeDio(adapter));
      final r = await service.list(
        baseUrl: 'https://example.com',
        conversationId: 'abc-123',
      );
      expect(r, isA<ListConversationSkillsOk>());
      final ok = r as ListConversationSkillsOk;
      // repo entries first, alphabetical within group, then global.
      expect(ok.skills.map((s) => s.name).toList(),
          ['repo-alpha', 'repo-zeta', 'global-rule']);
      expect(adapter.requests.single.method, 'GET');
      expect(adapter.requests.single.uri.path,
          '/api/v1/app-conversations/abc-123/skills');
    });

    test('accepts a {skills: [...]} envelope', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/app-conversations/c1/skills', 200, {
        'skills': [
          {'name': 'one', 'content': 'x'},
        ],
      });
      final service = ConversationSkillsService(dio: _fakeDio(adapter));
      final r = await service.list(
        baseUrl: 'https://example.com',
        conversationId: 'c1',
      );
      expect(r, isA<ListConversationSkillsOk>());
      expect((r as ListConversationSkillsOk).skills.single.name, 'one');
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/api/v1/app-conversations/c1/skills', code, const {});
        final service = ConversationSkillsService(dio: _fakeDio(adapter));
        final r = await service.list(
          baseUrl: 'https://example.com',
          conversationId: 'c1',
        );
        expect(r, isA<ListConversationSkillsUnauthorized>(),
            reason: 'status $code');
      }
    });

    test('maps 404 to NotFound', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/app-conversations/gone/skills', 404, const {});
      final service = ConversationSkillsService(dio: _fakeDio(adapter));
      final r = await service.list(
        baseUrl: 'https://example.com',
        conversationId: 'gone',
      );
      expect(r, isA<ListConversationSkillsNotFound>());
    });

    test('maps 5xx to Error with the server detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/app-conversations/c1/skills', 500,
          {'detail': 'boom'});
      final service = ConversationSkillsService(dio: _fakeDio(adapter));
      final r = await service.list(
        baseUrl: 'https://example.com',
        conversationId: 'c1',
      );
      expect(r, isA<ListConversationSkillsError>());
      expect((r as ListConversationSkillsError).message, 'boom');
    });

    test('refuses an empty conversation id without an HTTP call',
        () async {
      final adapter = _FakeAdapter();
      final service = ConversationSkillsService(dio: _fakeDio(adapter));
      final r = await service.list(
        baseUrl: 'https://example.com',
        conversationId: '',
      );
      expect(r, isA<ListConversationSkillsError>());
      expect(adapter.requests, isEmpty);
    });
  });

  group('RulesProjectScreen', () {
    testWidgets('renders both repo and global sections with names',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/app-conversations/abc/skills', 200, [
        {
          'name': 'repo-style',
          'content': 'concise',
          'source_path':
              '/workspace/foo/.openhands/microagents/repo-style.md',
          'triggers': ['flutter'],
        },
        {
          'name': 'global-rule',
          'content': 'global x',
          'source_path':
              '/home/oh/.openhands/microagents/global-rule.md',
        },
      ]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'abc',
      ));
      await tester.pumpAndSettle();

      expect(find.text('repo-style'), findsOneWidget);
      expect(find.text('global-rule'), findsOneWidget);
      expect(find.text('In this repository'), findsOneWidget);
      expect(find.text('From your global rules'), findsOneWidget);
      expect(find.text('flutter'), findsOneWidget);
      // No edit/delete affordances — read-only.
      expect(find.byIcon(Icons.more_vert), findsNothing);
    });

    testWidgets('renders the empty state when the server returns []',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/app-conversations/abc/skills', 200,
          const <Object>[]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'abc',
      ));
      await tester.pumpAndSettle();

      expect(find.text('No rules loaded'), findsOneWidget);
    });

    testWidgets('401 renders the Sign-in required state', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/app-conversations/abc/skills', 401, const {});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'abc',
      ));
      await tester.pumpAndSettle();

      expect(find.text('Sign-in required'), findsOneWidget);
    });

    testWidgets('404 renders the Conversation-not-found state',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/app-conversations/abc/skills', 404, const {});
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'abc',
      ));
      await tester.pumpAndSettle();

      expect(find.text('Conversation not found'), findsOneWidget);
    });

    testWidgets('renders an empty-repo affordance when only global '
        'rules are loaded', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/app-conversations/abc/skills', 200, [
        {
          'name': 'global-rule',
          'content': 'x',
          'source_path':
              '/home/oh/.openhands/microagents/global-rule.md',
        },
      ]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'abc',
      ));
      await tester.pumpAndSettle();

      // Repo section header still shows, with the "this repo doesn't define
      // any of its own rules yet" affordance.
      expect(find.text('In this repository'), findsOneWidget);
      expect(
        find.textContaining("doesn't define any of its own rules"),
        findsOneWidget,
      );
      expect(find.text('global-rule'), findsOneWidget);
    });

    testWidgets('shows the read-only explainer header (UX #11)',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/app-conversations/abc/skills', 200, [
        {
          'name': 'repo-style',
          'content': 'x',
          'source_path':
              '/workspace/foo/.openhands/microagents/repo-style.md',
        },
      ]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'abc',
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('project-rules-explainer')),
          findsOneWidget);
      expect(find.text('What the agent follows in this chat'), findsOneWidget);
    });

    testWidgets(
        'Other (system/org) rules are collapsed by default and expand on tap',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/app-conversations/abc/skills', 200, [
        {
          'name': 'repo-style',
          'content': 'x',
          'source_path':
              '/workspace/foo/.openhands/microagents/repo-style.md',
        },
        {
          // No source_path / not under a microagents dir → SkillScope.other.
          'name': 'system-skill',
          'content': 'system body',
        },
      ]);
      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        conversationId: 'abc',
      ));
      await tester.pumpAndSettle();

      // Collapsible "Other" header is present; the system rule is hidden
      // until the section is expanded.
      expect(find.byKey(const ValueKey('project-rules-section-other')),
          findsOneWidget);
      expect(find.textContaining('System & org rules'), findsOneWidget);
      expect(find.text('system-skill'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('project-rules-other-toggle')));
      await tester.pumpAndSettle();

      expect(find.text('system-skill'), findsOneWidget);
    });
  });
}
