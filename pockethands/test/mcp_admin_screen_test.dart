// Tests for T-AP2-FL3 — Settings → Global MCPs admin "Server
// resources" view (PRD §6.6).
//
// Covers:
//   - McpAdminService.getAdminState reads the T-AP2-API6 endpoint
//     `GET /api/admin/mcp_state.json` and maps each status: 200 → Ok
//     with a parsed McpAdminState, 403 → Forbidden (the definitive
//     `is_admin == false` verdict), 401 → Unauthorized, 5xx → Error
//     carrying the server `detail`. The body parse is tolerant of
//     missing / wrong-typed fields.
//   - McpAdminScreen renders the "Admin — Server resources" section
//     ONLY for an admin: a 200 response (is_admin == true) shows the
//     section card, its per-MCP rows and the disk meter; a 403
//     response (is_admin == false) HIDES it — the card is absent. A
//     401 hides it too; a 5xx shows an inline error.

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
import 'package:pockethands/features/settings/mcp_admin_screen.dart';
import 'package:pockethands/features/settings/mcp_admin_service.dart';

// ─── Fake HTTP adapter ──────────────────────────────────────────────

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];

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

/// A green admin payload mirroring the T-AP2-API6 response shape — the
/// PRD §6.6 mockup's single-admin-user fixture.
Map<String, Object?> _adminBody() => <String, Object?>{
      'generated_at': '2026-05-22T02:30:00Z',
      'total_users': 2,
      'mcps': <String, Object?>{
        'sentinel': {'users_opted_in': 1, 'user_ids': ['joseph-lewis']},
        'obsidian': {'users_opted_in': 1, 'user_ids': ['joseph-lewis']},
        'mempalace': {'users_opted_in': 1, 'user_ids': ['joseph-lewis']},
        'dbmcp': {
          'users_opted_in': 1,
          'user_ids': ['joseph-lewis'],
          'total_projects': 2,
        },
        'playwright': {'users_opted_in': 1, 'user_ids': ['joseph-lewis']},
        'marionette': {'users_opted_in': 0, 'user_ids': <String>[]},
      },
      'disk_usage_bytes': 1739461754,
      'disk_usage_human': '1.62 GB',
    };

/// The six MCP rows overflow the default 800×600 test surface, and
/// `ListView` only builds tiles near the viewport — a tall surface
/// keeps the whole admin card realised for the test.
void _setTallViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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
          initialLocation: McpAdminScreen.routePath,
          routes: [
            GoRoute(
              path: McpAdminScreen.routePath,
              name: McpAdminScreen.routeName,
              builder: (context, state) => const McpAdminScreen(),
            ),
          ],
        );
      }),
    ],
    child: const PocketHandsApp(),
  );
}

void main() {
  group('McpAdminService.getAdminState', () {
    test('200 → Ok with the parsed admin state', () async {
      final adapter = _FakeAdapter();
      adapter.on('/mcp_state.json', 200, _adminBody());
      final service = McpAdminService(dio: _fakeDio(adapter));
      final r = await service.getAdminState(baseUrl: 'https://example.com');
      expect(r, isA<AdminStateOk>());
      final state = (r as AdminStateOk).state;
      expect(state.totalUsers, 2);
      expect(state.diskUsageBytes, 1739461754);
      expect(state.diskUsageHuman, '1.62 GB');
      expect(state.mcps.map((m) => m.name).toList(), [
        'dbmcp', 'marionette', 'mempalace', 'obsidian', 'playwright',
        'sentinel',
      ]);
      final dbmcp = state.mcps.firstWhere((m) => m.name == 'dbmcp');
      expect(dbmcp.usersOptedIn, 1);
      expect(dbmcp.totalProjects, 2);
      expect(dbmcp.userIds, ['joseph-lewis']);
      final marionette = state.mcps.firstWhere((m) => m.name == 'marionette');
      expect(marionette.usersOptedIn, 0);
      expect(marionette.totalProjects, isNull);
      expect(adapter.requests.single.method, 'GET');
      expect(adapter.requests.single.uri.path, '/api/admin/mcp_state.json');
    });

    test('403 → Forbidden (the is_admin == false verdict)', () async {
      final adapter = _FakeAdapter();
      adapter.on('/mcp_state.json', 403, {'detail': 'admin access required'});
      final service = McpAdminService(dio: _fakeDio(adapter));
      final r = await service.getAdminState(baseUrl: 'https://example.com');
      expect(r, isA<AdminStateForbidden>());
    });

    test('401 → Unauthorized (distinct from Forbidden)', () async {
      final adapter = _FakeAdapter();
      adapter.on('/mcp_state.json', 401, const {});
      final service = McpAdminService(dio: _fakeDio(adapter));
      final r = await service.getAdminState(baseUrl: 'https://example.com');
      expect(r, isA<AdminStateUnauthorized>());
    });

    test('5xx → Error with the server detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/mcp_state.json', 500, {'detail': 'boom'});
      final service = McpAdminService(dio: _fakeDio(adapter));
      final r = await service.getAdminState(baseUrl: 'https://example.com');
      expect(r, isA<AdminStateError>());
      expect((r as AdminStateError).message, 'boom');
    });

    test('tolerates a payload with missing / wrong-typed fields',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/mcp_state.json', 200, {
        'total_users': 'not-a-number',
        'mcps': 'not-a-map',
      });
      final service = McpAdminService(dio: _fakeDio(adapter));
      final r = await service.getAdminState(baseUrl: 'https://example.com');
      expect(r, isA<AdminStateOk>());
      final state = (r as AdminStateOk).state;
      expect(state.totalUsers, 0);
      expect(state.mcps, isEmpty);
      expect(state.diskUsageBytes, 0);
      expect(state.diskUsageHuman, '0 B');
    });
  });

  group('McpAdminScreen', () {
    testWidgets('is_admin == true → shows the admin section',
        (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/mcp_state.json', 200, _adminBody());
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.byKey(McpAdminSection.cardKey), findsOneWidget);
      expect(find.text('Admin — Server resources'), findsOneWidget);
      // One row per MCP in the payload, plus the disk meter.
      for (final name in const [
        'sentinel', 'obsidian', 'mempalace', 'dbmcp', 'playwright',
        'marionette',
      ]) {
        expect(
          find.byKey(ValueKey('mcp-admin-row-$name')),
          findsOneWidget,
          reason: name,
        );
      }
      expect(find.byKey(const ValueKey('mcp-admin-disk-usage')),
          findsOneWidget);
      expect(find.text('1.62 GB'), findsOneWidget);
      // The DBMCP row folds in the project total (PRD §6.6).
      expect(find.text('1 user, 2 projects'), findsOneWidget);
      expect(find.text('0 users opted in'), findsOneWidget);
    });

    testWidgets('is_admin == false (403) → hides the admin section',
        (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/mcp_state.json', 403, {'detail': 'admin access required'});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.byKey(McpAdminSection.cardKey), findsNothing);
      expect(find.text('Admin — Server resources'), findsNothing);
      expect(find.byKey(const ValueKey('mcp-admin-error')), findsNothing);
    });

    testWidgets('401 → hides the admin section', (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/mcp_state.json', 401, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.byKey(McpAdminSection.cardKey), findsNothing);
      expect(find.text('Admin — Server resources'), findsNothing);
    });

    testWidgets('5xx → shows an inline error notice', (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/mcp_state.json', 500, {'detail': 'boom'});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.byKey(McpAdminSection.cardKey), findsNothing);
      expect(find.byKey(const ValueKey('mcp-admin-error')), findsOneWidget);
      expect(find.text("Couldn't load server resources"), findsOneWidget);
    });
  });
}
