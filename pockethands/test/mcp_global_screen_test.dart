// Tests for the M6 "MCP tab — Global side" tracker line — PRD §7.7
// "MCP tab" + PRD §4.8 "MCP (tools the agent can call)".
//
// Covers:
//   - McpService.getServers hits `GET /api/v1/settings` and pulls
//     `mcp_config.servers` (tolerantly — accepts the field at either
//     the top level or under `agent_settings`). 401 → Unauthorized,
//     5xx → Error with the server's `detail`.
//   - McpService.saveServers POSTs the deep-merge body
//     `{agent_settings_diff:{mcp_config:{servers:[...]}}}`.
//   - McpService.isValidName accepts alphanumerics + `_-`, rejects
//     spaces / dots / slashes.
//   - The screen renders the list, an empty state when no servers
//     are configured, a Sign-in-required state on 401, the FAB opens
//     an editor, and Save POSTs.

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
import 'package:pockethands/features/settings/mcp/mcp_global_screen.dart';
import 'package:pockethands/features/settings/mcp/mcp_service.dart';
import 'package:pockethands/features/settings/mcp/recommended_flag.dart';

// ─── Fake HTTP adapter ──────────────────────────────────────────

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<List<int>> bodies = <List<int>>[];

  /// Per-(suffix, method?) reply queue. The first matching entry is
  /// consumed if it's a one-shot, otherwise the last entry registered
  /// is reused. Keeps tests legible without spelling out every reply.
  final List<_Rule> _rules = <_Rule>[];

  void on(String suffix, int statusCode, Object body, {String? method}) {
    _rules.add(_Rule(suffix, method, _ScriptedReply(statusCode, body),
        oneShot: false));
  }

  void queue(String suffix, int statusCode, Object body, {String? method}) {
    _rules.add(_Rule(suffix, method, _ScriptedReply(statusCode, body),
        oneShot: true));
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
    for (var i = 0; i < _rules.length; i++) {
      final r = _rules[i];
      if (options.uri.path.endsWith(r.suffix) &&
          (r.method == null || r.method == options.method)) {
        reply = r.reply;
        if (r.oneShot) {
          _rules.removeAt(i);
        }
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

  /// JSON body of the [index]th request, or `null` when empty.
  Object? jsonBodyAt(int index) {
    if (index < 0 || index >= bodies.length) return null;
    final raw = bodies[index];
    if (raw.isEmpty) return null;
    return jsonDecode(utf8.decode(raw));
  }
}

class _Rule {
  _Rule(this.suffix, this.method, this.reply, {required this.oneShot});
  final String suffix;
  final String? method;
  final _ScriptedReply reply;
  final bool oneShot;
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
  bool recommendedEnabled = false,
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
          initialLocation: McpGlobalScreen.routePath,
          routes: [
            GoRoute(
              path: McpGlobalScreen.routePath,
              name: McpGlobalScreen.routeName,
              builder: (context, state) =>
                  McpGlobalScreen(recommendedEnabled: recommendedEnabled),
            ),
          ],
        );
      }),
    ],
    child: const GoCodeApp(),
  );
}

void main() {
  group('McpService.isValidName', () {
    test('accepts alphanumerics, underscores and hyphens', () {
      expect(McpService.isValidName('github-mcp'), isTrue);
      expect(McpService.isValidName('python_tools'), isTrue);
      expect(McpService.isValidName('AAA'), isTrue);
    });
    test('rejects spaces, dots, slashes and empty', () {
      expect(McpService.isValidName(''), isFalse);
      expect(McpService.isValidName('foo bar'), isFalse);
      expect(McpService.isValidName('foo.bar'), isFalse);
      expect(McpService.isValidName('foo/bar'), isFalse);
    });
  });

  group('McpServerConfig.fromJson', () {
    test('parses a full entry', () {
      final s = McpServerConfig.fromJson({
        'name': 'fs',
        'command': 'npx',
        'args': ['-y', '@org/server-fs', '/tmp'],
        'env': {'LOG_LEVEL': 'info'},
      });
      expect(s, isNotNull);
      expect(s!.name, 'fs');
      expect(s.command, 'npx');
      expect(s.args, ['-y', '@org/server-fs', '/tmp']);
      expect(s.env, {'LOG_LEVEL': 'info'});
    });

    test('defaults missing args/env to empty collections', () {
      final s = McpServerConfig.fromJson({
        'name': 'minimal',
        'command': 'mcp',
      });
      expect(s, isNotNull);
      expect(s!.args, isEmpty);
      expect(s.env, isEmpty);
    });

    test('rejects entries without a name or command', () {
      expect(
          McpServerConfig.fromJson({'command': 'npx'}), isNull);
      expect(McpServerConfig.fromJson({'name': 'fs'}), isNull);
      expect(McpServerConfig.fromJson({'name': '', 'command': 'x'}),
          isNull);
      expect(
          McpServerConfig.fromJson({'name': 'x', 'command': ''}), isNull);
    });
  });

  group('McpService.getServers', () {
    test('reads mcp_config.servers at the top level of /settings',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'mcp_config': {
          'servers': [
            {
              'name': 'fs',
              'command': 'npx',
              'args': ['-y', '@org/server-fs'],
            },
            {
              'name': 'github',
              'command': 'mcp-github',
            },
          ],
        },
      });
      final service = McpService(dio: _fakeDio(adapter));
      final r = await service.getServers(baseUrl: 'https://example.com');
      expect(r, isA<GetMcpServersOk>());
      final ok = r as GetMcpServersOk;
      // Alphabetical.
      expect(ok.servers.map((s) => s.name).toList(), ['fs', 'github']);
      expect(adapter.requests.single.method, 'GET');
      expect(adapter.requests.single.uri.path, '/api/v1/settings');
    });

    test('also reads mcp_config.servers under agent_settings', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'agent_settings': {
          'mcp_config': {
            'servers': [
              {'name': 'fs', 'command': 'npx'},
            ],
          },
        },
      });
      final service = McpService(dio: _fakeDio(adapter));
      final r = await service.getServers(baseUrl: 'https://example.com');
      expect(r, isA<GetMcpServersOk>());
      expect((r as GetMcpServersOk).servers.single.name, 'fs');
    });

    test('tolerates a payload with no mcp_config at all', () async {
      final adapter = _FakeAdapter();
      adapter.on(
          '/api/v1/settings', 200, {'llm_api_key_set': true});
      final service = McpService(dio: _fakeDio(adapter));
      final r = await service.getServers(baseUrl: 'https://example.com');
      expect(r, isA<GetMcpServersOk>());
      expect((r as GetMcpServersOk).servers, isEmpty);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/api/v1/settings', code, const {});
        final service = McpService(dio: _fakeDio(adapter));
        final r = await service.getServers(baseUrl: 'https://example.com');
        expect(r, isA<GetMcpServersUnauthorized>(),
            reason: 'status $code');
      }
    });

    test('maps 5xx to Error with the server detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 500, {'detail': 'boom'});
      final service = McpService(dio: _fakeDio(adapter));
      final r = await service.getServers(baseUrl: 'https://example.com');
      expect(r, isA<GetMcpServersError>());
      expect((r as GetMcpServersError).message, 'boom');
    });
  });

  group('McpService.saveServers', () {
    test('POSTs the deep-merge body per PRD §4.8', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      final service = McpService(dio: _fakeDio(adapter));
      final r = await service.saveServers(
        baseUrl: 'https://example.com',
        servers: const [
          McpServerConfig(
            name: 'fs',
            command: 'npx',
            args: ['-y', '@org/server-fs'],
            env: {'LOG_LEVEL': 'info'},
          ),
        ],
      );
      expect(r, isA<SaveMcpServersOk>());
      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path, '/api/v1/settings');
      final body = adapter.jsonBodyAt(0) as Map<String, dynamic>;
      expect(body, {
        'agent_settings_diff': {
          'mcp_config': {
            'servers': [
              {
                'name': 'fs',
                'command': 'npx',
                'args': ['-y', '@org/server-fs'],
                'env': {'LOG_LEVEL': 'info'},
              },
            ],
          },
        },
      });
    });

    test('sends an empty list verbatim to clear the config', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      final service = McpService(dio: _fakeDio(adapter));
      final r = await service.saveServers(
        baseUrl: 'https://example.com',
        servers: const <McpServerConfig>[],
      );
      expect(r, isA<SaveMcpServersOk>());
      final body = adapter.jsonBodyAt(0) as Map<String, dynamic>;
      expect(body, {
        'agent_settings_diff': {
          'mcp_config': {'servers': <Object>[]},
        },
      });
    });

    test('rejects an invalid name client-side without an HTTP call',
        () async {
      final adapter = _FakeAdapter();
      final service = McpService(dio: _fakeDio(adapter));
      final r = await service.saveServers(
        baseUrl: 'https://example.com',
        servers: const [
          McpServerConfig(name: 'has space', command: 'mcp'),
        ],
      );
      expect(r, isA<SaveMcpServersError>());
      expect(adapter.requests, isEmpty);
    });

    test('rejects a duplicate name client-side without an HTTP call',
        () async {
      final adapter = _FakeAdapter();
      final service = McpService(dio: _fakeDio(adapter));
      final r = await service.saveServers(
        baseUrl: 'https://example.com',
        servers: const [
          McpServerConfig(name: 'fs', command: 'npx'),
          McpServerConfig(name: 'fs', command: 'mcp-fs'),
        ],
      );
      expect(r, isA<SaveMcpServersError>());
      expect(adapter.requests, isEmpty);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/api/v1/settings', code, const {});
        final service = McpService(dio: _fakeDio(adapter));
        final r = await service.saveServers(
          baseUrl: 'https://example.com',
          servers: const [
            McpServerConfig(name: 'fs', command: 'npx'),
          ],
        );
        expect(r, isA<SaveMcpServersUnauthorized>(),
            reason: 'status $code');
      }
    });
  });

  group('McpService.testConnection', () {
    test('stub resolves true without any HTTP call', () async {
      final adapter = _FakeAdapter();
      // The stub ignores dio entirely, but call through a real service to
      // mirror the production call site and confirm no request is issued.
      McpService(dio: _fakeDio(adapter));
      final ok = await McpService.testConnection(
        const McpServerConfig(name: 'fs', command: 'npx'),
      );
      expect(ok, isTrue);
      expect(adapter.requests, isEmpty);
    });
  });

  group('McpGlobalScreen', () {
    testWidgets('renders the list with name and argv',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'mcp_config': {
          'servers': [
            {
              'name': 'fs',
              'command': 'npx',
              'args': ['-y', '@org/server-fs'],
            },
            {
              'name': 'github',
              'command': 'mcp-github',
              'env': {'TOKEN': 'x'},
            },
          ],
        },
      });
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.text('fs'), findsOneWidget);
      expect(find.text('github'), findsOneWidget);
      expect(find.text('npx -y @org/server-fs'), findsOneWidget);
      expect(find.text('mcp-github'), findsOneWidget);
      expect(find.text('1 env var'), findsOneWidget);
    });

    testWidgets(
        'renders the empty state when the server returns no servers',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.text('No MCP servers yet'), findsOneWidget);
      // Primary "Add MCP server" CTA (T-RC-6 / AC-4) opens the same editor.
      expect(find.byKey(const ValueKey('mcp-empty-add')), findsOneWidget);
      expect(find.text('Add MCP server'), findsOneWidget);
      // FAB still present so the user can add their first server.
      expect(find.byKey(const ValueKey('mcp-global-create-fab')),
          findsOneWidget);
    });

    testWidgets('empty-state "Add MCP server" CTA opens the editor',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('mcp-empty-add')));
      await tester.pumpAndSettle();

      // The fullscreen editor page is now on top.
      expect(find.byKey(const ValueKey('mcp-editor-name')), findsOneWidget);
      expect(find.text('Add MCP server'), findsWidgets);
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
      // FAB is hidden in the unauthorized state.
      expect(find.byKey(const ValueKey('mcp-global-create-fab')),
          findsNothing);
    });

    testWidgets('FAB opens editor; Save POSTs the deep-merge body',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // Initial GET returns no servers; subsequent POST + refresh GET
      // both succeed.
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('mcp-global-create-fab')));
      await tester.pumpAndSettle();

      // Default mode is Remote (URL); the deep-merge save path this test
      // exercises is the Command (stdio) transport, so switch to it first.
      await tester.tap(find.text('Command'));
      await tester.pumpAndSettle();

      // Save is disabled while required fields are empty.
      final initialSave = tester.widget<TextButton>(
        find.byKey(const ValueKey('mcp-editor-save')),
      );
      expect(initialSave.onPressed, isNull);

      await tester.enterText(
          find.byKey(const ValueKey('mcp-editor-name')), 'fs');
      await tester.enterText(
          find.byKey(const ValueKey('mcp-editor-command')), 'npx');
      await tester.enterText(
          find.byKey(const ValueKey('mcp-editor-args')),
          '-y @org/server-fs');
      await tester.enterText(
          find.byKey(const ValueKey('mcp-editor-env')),
          'LOG_LEVEL=info\n');
      await tester.pumpAndSettle();

      final enabledSave = tester.widget<TextButton>(
        find.byKey(const ValueKey('mcp-editor-save')),
      );
      expect(enabledSave.onPressed, isNotNull);

      await tester.tap(find.byKey(const ValueKey('mcp-editor-save')));
      await tester.pumpAndSettle();

      // Find the POST and verify the deep-merge body.
      final postIndex =
          adapter.requests.indexWhere((r) => r.method == 'POST');
      expect(postIndex, isNonNegative);
      expect(adapter.requests[postIndex].uri.path, '/api/v1/settings');
      final body =
          adapter.jsonBodyAt(postIndex) as Map<String, dynamic>;
      expect(body, {
        'agent_settings_diff': {
          'mcp_config': {
            'servers': [
              {
                'name': 'fs',
                'command': 'npx',
                'args': ['-y', '@org/server-fs'],
                'env': {'LOG_LEVEL': 'info'},
              },
            ],
          },
        },
      });
    });

    testWidgets('rejects an invalid name inline before POST',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('mcp-global-create-fab')));
      await tester.pumpAndSettle();

      // Switch to the Command (stdio) tab whose name+command fields this
      // test exercises (Remote is the default tab).
      await tester.tap(find.text('Command'));
      await tester.pumpAndSettle();

      await tester.enterText(
          find.byKey(const ValueKey('mcp-editor-name')), 'bad name');
      await tester.enterText(
          find.byKey(const ValueKey('mcp-editor-command')), 'npx');
      await tester.pumpAndSettle();

      // Save stays disabled because the name has a space.
      final save = tester.widget<TextButton>(
        find.byKey(const ValueKey('mcp-editor-save')),
      );
      expect(save.onPressed, isNull);
      expect(
        find.textContaining(
          'letters, numbers, underscores, or hyphens',
          findRichText: false,
        ),
        findsWidgets,
      );

      // No POST was issued (the initial GET is the only request).
      expect(adapter.requests.where((r) => r.method == 'POST'),
          isEmpty);
    });

    // ── "My MCP servers" promotion + Browse-recommended gating (T-RC-6) ──

    testWidgets('AppBar title reads "My MCP servers"', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(AppBar, 'My MCP servers'), findsOneWidget);
    });

    testWidgets(
        'hides the "Browse recommended" action when the flag is off',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(
        _harness(store: store, adapter: adapter, recommendedEnabled: false),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('mcp-browse-recommended')),
          findsNothing);
    });

    testWidgets(
        'shows the "Browse recommended" action when the flag is on',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(
        _harness(store: store, adapter: adapter, recommendedEnabled: true),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('mcp-browse-recommended')),
          findsOneWidget);
      expect(find.byIcon(Icons.star_outline), findsOneWidget);
    });

    test(
        'production flag is ON and the default constructor wires it (AC-6)',
        () {
      // AC-6: kRecommendedMcpsEnabled == true (the §2 AC-GATE flip), and a
      // `const McpGlobalScreen()` with no override inherits that production
      // default, so the ★ "Browse recommended" entry point is exposed.
      expect(kRecommendedMcpsEnabled, isTrue);
      const screen = McpGlobalScreen();
      expect(screen.recommendedEnabled, kRecommendedMcpsEnabled);
      expect(screen.recommendedEnabled, isTrue);
    });

    testWidgets(
        'shows the "Browse recommended" action under the production flag (AC-6)',
        (tester) async {
      // Mount with the real production constant (not a hard-coded true) so
      // this test fails if the flag is ever flipped back off.
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(
        _harness(
          store: store,
          adapter: adapter,
          recommendedEnabled: kRecommendedMcpsEnabled,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('mcp-browse-recommended')),
          findsOneWidget);
      expect(find.byIcon(Icons.star_outline), findsOneWidget);
    });

    // ── Stub "Test connection" affordance (T-RC-7) ──

    testWidgets(
        'Test connection button is disabled until the form is valid',
        (tester) async {
      // Tall viewport so the Command-mode field set (now below the
      // transport picker) is fully built by the lazy ListView.
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('mcp-global-create-fab')));
      await tester.pumpAndSettle();

      // Test connection lives on the Command (stdio) tab; Remote is default.
      await tester.tap(find.text('Command'));
      await tester.pumpAndSettle();

      // Disabled while required fields are empty.
      final initial = tester.widget<TextButton>(
        find.byKey(const ValueKey('mcp-editor-test-connection')),
      );
      expect(initial.onPressed, isNull);

      await tester.enterText(
          find.byKey(const ValueKey('mcp-editor-name')), 'fs');
      await tester.enterText(
          find.byKey(const ValueKey('mcp-editor-command')), 'npx');
      await tester.pumpAndSettle();

      final enabled = tester.widget<TextButton>(
        find.byKey(const ValueKey('mcp-editor-test-connection')),
      );
      expect(enabled.onPressed, isNotNull);
    });

    testWidgets(
        'tapping Test connection shows the placeholder-result snackbar',
        (tester) async {
      // Tall viewport so the Command-mode field set (now below the
      // transport picker) is fully built by the lazy ListView.
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('mcp-global-create-fab')));
      await tester.pumpAndSettle();

      // Test connection lives on the Command (stdio) tab; Remote is default.
      await tester.tap(find.text('Command'));
      await tester.pumpAndSettle();

      await tester.enterText(
          find.byKey(const ValueKey('mcp-editor-name')), 'fs');
      await tester.enterText(
          find.byKey(const ValueKey('mcp-editor-command')), 'npx');
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('mcp-editor-test-connection')));
      // Drain the 1s stub delay, then let the snackbar animate in.
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(
        find.text('Test connection coming soon — placeholder result: OK'),
        findsOneWidget,
      );
      // The stub issues no HTTP call — only the initial settings GET ran.
      expect(adapter.requests.where((r) => r.method == 'POST'), isEmpty);
    });
  });

  // ── Add-MCP transport picker (T4 / PRD §4.1) ──
  //
  // The redesigned editor opens on a transport picker with three modes —
  // Remote (URL, default), Command (stdio), Paste JSON — and switching the
  // picker swaps the visible field set. These tests pin that contract.

  group('Add-MCP transport picker', () {
    Future<void> openEditor(WidgetTester tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('mcp-global-create-fab')));
      await tester.pumpAndSettle();
    }

    testWidgets('defaults to the Remote (URL) field set', (tester) async {
      await openEditor(tester);

      // Remote fields are visible…
      expect(find.byKey(const ValueKey('mcp-editor-name')), findsOneWidget);
      expect(find.byKey(const ValueKey('mcp-editor-url')), findsOneWidget);
      expect(find.byKey(const ValueKey('mcp-editor-apikey')), findsOneWidget);
      // …and neither the stdio nor the paste field sets are mounted.
      expect(find.byKey(const ValueKey('mcp-editor-command')), findsNothing);
      expect(find.byKey(const ValueKey('mcp-editor-paste')), findsNothing);
      // Remote save is gated in this iteration (persistence lands in T5).
      final save = tester.widget<TextButton>(
        find.byKey(const ValueKey('mcp-editor-save')),
      );
      expect(save.onPressed, isNull);
    });

    testWidgets('switching to Command swaps in the stdio field set',
        (tester) async {
      await openEditor(tester);

      await tester.tap(find.text('Command'));
      await tester.pumpAndSettle();

      // stdio fields appear…
      expect(find.byKey(const ValueKey('mcp-editor-command')), findsOneWidget);
      expect(find.byKey(const ValueKey('mcp-editor-args')), findsOneWidget);
      expect(find.byKey(const ValueKey('mcp-editor-env')), findsOneWidget);
      // …and the Remote-only fields are gone.
      expect(find.byKey(const ValueKey('mcp-editor-url')), findsNothing);
      expect(find.byKey(const ValueKey('mcp-editor-apikey')), findsNothing);
    });

    testWidgets('switching to Paste JSON swaps in the paste textarea',
        (tester) async {
      await openEditor(tester);

      await tester.tap(find.text('Paste JSON'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('mcp-editor-paste')), findsOneWidget);
      // The other modes' fields are not mounted.
      expect(find.byKey(const ValueKey('mcp-editor-url')), findsNothing);
      expect(find.byKey(const ValueKey('mcp-editor-command')), findsNothing);
    });

    // T6 / PRD §4.1 Mode B + §4.2: saving a non-portable stdio command is
    // BLOCKED — the §4.2 dialog is shown (with the "Request this MCP" CTA)
    // instead of popping the entry / issuing a POST.
    testWidgets('Command Save on a non-portable command shows the block dialog',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('mcp-global-create-fab')));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Command'));
      await tester.pumpAndSettle();

      // marionette_mcp is on the §4.2 local-only denylist → non-portable.
      await tester.enterText(
          find.byKey(const ValueKey('mcp-editor-name')), 'marionette');
      await tester.enterText(
          find.byKey(const ValueKey('mcp-editor-command')),
          'marionette_mcp');
      await tester.pumpAndSettle();

      // Save is enabled (form is valid) but tapping it blocks rather than saves.
      await tester.tap(find.byKey(const ValueKey('mcp-editor-save')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('mcp-block-dialog')), findsOneWidget);
      expect(find.text('Request this MCP'), findsOneWidget);
      // No POST was issued — only the initial settings GET ran.
      expect(adapter.requests.where((r) => r.method == 'POST'), isEmpty);
    });
  });
}
