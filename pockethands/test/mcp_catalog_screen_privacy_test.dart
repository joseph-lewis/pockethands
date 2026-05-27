// Privacy widget test for the MCP catalog row — MCP_PRIVACY_AND_ISOLATION
// T-MP-8 (catalog UI privacy, Phase 1).
//
// Guards the regression fixed by T-MP-6 / T-MP-7: a catalog row must NEVER
// surface the raw docker `{{.Status}}` string ("Up 4 hours (healthy)") or the
// internal container port (8901) to the user. Instead the row shows a curated
// `statusLabel` Chip ("Active"). This test stubs the admin catalog endpoint
// and asserts the rendered row honours that contract.
//
// Harness shape mirrors `mcp_global_screen_test.dart`: a fake Dio adapter
// scripts `GET /api/v1/admin/mcp-catalog`, the screen is mounted inside
// `PocketHandsApp` with a one-route GoRouter override, and we drive the
// real `McpCatalogController.refresh()` path so the parser + tile run exactly
// as they do in production.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/app.dart';
import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/github_oauth_service.dart';
import 'package:pockethands/features/settings/mcp_catalog/mcp_catalog_screen.dart';

// ─── Fake HTTP adapter ──────────────────────────────────────────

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
          initialLocation: McpCatalogScreen.routePath,
          routes: [
            GoRoute(
              path: McpCatalogScreen.routePath,
              name: McpCatalogScreen.routeName,
              builder: (context, state) => const McpCatalogScreen(),
            ),
          ],
        );
      }),
    ],
    child: const PocketHandsApp(),
  );
}

void main() {
  group('McpCatalogScreen row privacy (T-MP-8)', () {
    testWidgets(
        'shows curated "Active" chip, never the raw docker status or port',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // Server omits `status_label` → exercises the client-side fallback
      // (T-MP-6) which must derive "active" from "Up 4 hours (healthy)".
      adapter.on('/api/v1/admin/mcp-catalog', 200, [
        {
          'name': 'dbmcp',
          'image': 'ghcr.io/example/dbmcp:latest',
          'port': 8901,
          'description': 'SQL Server bridge — connect your own databases.',
          'status': 'Up 4 hours (healthy)',
          'disabled': false,
        },
      ]);

      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      // The row renders with the entry name and the curated chip.
      expect(find.text('dbmcp'), findsOneWidget);
      expect(find.text('Active'), findsOneWidget);

      // Privacy contract: the raw docker status string and the internal
      // port must never reach the UI.
      expect(find.textContaining('Up 4 hours'), findsNothing);
      expect(find.textContaining('healthy'), findsNothing);
      expect(find.textContaining('8901'), findsNothing);
    });

    testWidgets('prefers the server-supplied status_label over the raw status',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // Server sends a curated label; the raw status is still "Up …" but
      // the row must show the server's label, not a client re-derivation.
      adapter.on('/api/v1/admin/mcp-catalog', 200, [
        {
          'name': 'dbmcp',
          'image': 'ghcr.io/example/dbmcp:latest',
          'port': 8901,
          'description': 'SQL Server bridge — connect your own databases.',
          'status': 'Up 4 hours (healthy)',
          'status_label': 'active',
          'disabled': false,
        },
      ]);

      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.text('Active'), findsOneWidget);
      expect(find.textContaining('Up 4 hours'), findsNothing);
      expect(find.textContaining('8901'), findsNothing);
    });
  });
}
