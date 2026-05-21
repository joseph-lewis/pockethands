// Tests for T-AP2-FL2 — Settings → DBMCP "Your databases" sub-screen
// (PRD §6.4 / §4.4).
//
// Covers:
//   - DbmcpProjectsService.getProjects reads
//     `mcp_resources.dbmcp.projects` out of `GET /api/v1/settings` —
//     tolerantly: the block may sit at the top level or under
//     `agent_settings`. 401/403 → Unauthorized, 5xx → Error.
//   - DbmcpProjectsService.addProject POSTs the §6.4 form body to
//     `/api/users/me/mcp_opt_ins/dbmcp/projects`; a 400 carries the
//     server `detail` through verbatim (bad-creds path).
//   - DbmcpProjectsService.removeProject DELETEs the per-project route.
//   - The list screen renders the empty state + "Add database" button,
//     renders one tile per connected project, and shows the
//     Sign-in-required state on 401.
//   - The add form validates required inputs (no POST fires when the
//     form is blank), submits to the API on valid input, and shows an
//     inline error when the server rejects the credentials.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/settings/dbmcp_projects_screen.dart';
import 'package:pockethands/features/settings/dbmcp_projects_service.dart';

// ─── Fake HTTP adapter ──────────────────────────────────────────────

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<String> bodies = <String>[];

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
      bodies.add(utf8.decode(chunks));
    } else {
      bodies.add('');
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

Dio _fakeDio(_FakeAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

/// The list screen + the add form's many fields overflow the default
/// 800×600 test surface; a tall surface keeps every tile / field
/// realised so off-screen widgets can still be found and tapped.
void _setTallViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _harness(_FakeAdapter adapter, {Widget? home}) {
  return ProviderScope(
    overrides: [
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
    ],
    child: MaterialApp(home: home ?? const DbmcpProjectsScreen()),
  );
}

Map<String, Object?> _projectJson({
  required String name,
  String? friendly,
  String host = 'db.example.com',
  String database = 'sales',
  String authType = 'sql',
  int? port,
}) {
  return {
    'name': name,
    'friendly_name': ?friendly,
    'host': host,
    'database': database,
    'auth_type': authType,
    'container': 'oh-mcp-dbmcp-octocat_$name',
    'port': port,
  };
}

void main() {
  group('DbmcpProjectsService.getProjects', () {
    test('reads mcp_resources.dbmcp.projects at the top level', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'mcp_resources': {
          'dbmcp': {
            'projects': [
              _projectJson(name: 'alerc8', friendly: 'Alerc8 DB'),
            ],
          },
        },
      });
      final service = DbmcpProjectsService(dio: _fakeDio(adapter));
      final r = await service.getProjects(baseUrl: 'https://example.com');
      expect(r, isA<GetDbmcpProjectsOk>());
      final projects = (r as GetDbmcpProjectsOk).projects;
      expect(projects, hasLength(1));
      expect(projects.single.safeId, 'alerc8');
      expect(projects.single.friendlyName, 'Alerc8 DB');
      expect(adapter.requests.single.uri.path, '/api/v1/settings');
    });

    test('also reads the block under agent_settings', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'agent_settings': {
          'mcp_resources': {
            'dbmcp': {
              'projects': [_projectJson(name: 'mvrassist')],
            },
          },
        },
      });
      final service = DbmcpProjectsService(dio: _fakeDio(adapter));
      final r = await service.getProjects(baseUrl: 'https://example.com');
      expect(r, isA<GetDbmcpProjectsOk>());
      final projects = (r as GetDbmcpProjectsOk).projects;
      expect(projects.single.safeId, 'mvrassist');
      // Legacy entry with no friendly_name falls back to the safe id.
      expect(projects.single.friendlyName, 'mvrassist');
    });

    test('tolerates a payload with no dbmcp projects at all', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {'llm_api_key_set': true});
      final service = DbmcpProjectsService(dio: _fakeDio(adapter));
      final r = await service.getProjects(baseUrl: 'https://example.com');
      expect(r, isA<GetDbmcpProjectsOk>());
      expect((r as GetDbmcpProjectsOk).projects, isEmpty);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/api/v1/settings', code, const {});
        final service = DbmcpProjectsService(dio: _fakeDio(adapter));
        final r = await service.getProjects(baseUrl: 'https://example.com');
        expect(r, isA<GetDbmcpProjectsUnauthorized>(), reason: 'status $code');
      }
    });

    test('maps 5xx to Error with the server detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 500, {'detail': 'boom'});
      final service = DbmcpProjectsService(dio: _fakeDio(adapter));
      final r = await service.getProjects(baseUrl: 'https://example.com');
      expect(r, isA<GetDbmcpProjectsError>());
      expect((r as GetDbmcpProjectsError).message, 'boom');
    });
  });

  group('DbmcpProjectsService.addProject / removeProject', () {
    test('addProject POSTs the §6.4 form body', () async {
      final adapter = _FakeAdapter();
      adapter.on('/dbmcp/projects', 200, {'connection_ok': true},
          method: 'POST');
      final service = DbmcpProjectsService(dio: _fakeDio(adapter));
      final r = await service.addProject(
        baseUrl: 'https://example.com',
        name: 'Sales DB',
        host: 'db.example.com',
        database: 'sales',
        username: 'sa',
        password: 'p@ss',
        authType: 'sql',
      );
      expect(r, isA<DbmcpProjectMutationOk>());
      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path, '/api/users/me/mcp_opt_ins/dbmcp/projects');
      final sent = jsonDecode(adapter.bodies.single) as Map<String, dynamic>;
      expect(sent['name'], 'Sales DB');
      expect(sent['host'], 'db.example.com');
      expect(sent['database'], 'sales');
      expect(sent['username'], 'sa');
      expect(sent['password'], 'p@ss');
      expect(sent['auth_type'], 'sql');
    });

    test('addProject maps a 400 bad-creds reply to Error with the detail',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/dbmcp/projects', 400, {
        'detail': 'database connection test failed: Login failed for user',
      }, method: 'POST');
      final service = DbmcpProjectsService(dio: _fakeDio(adapter));
      final r = await service.addProject(
        baseUrl: 'https://example.com',
        name: 'Sales DB',
        host: 'db.example.com',
        database: 'sales',
        username: 'sa',
        password: 'wrong',
        authType: 'sql',
      );
      expect(r, isA<DbmcpProjectMutationError>());
      expect(
        (r as DbmcpProjectMutationError).message,
        'database connection test failed: Login failed for user',
      );
    });

    test('removeProject DELETEs the per-project route', () async {
      final adapter = _FakeAdapter();
      adapter.on('/dbmcp/projects/alerc8', 200, const {}, method: 'DELETE');
      final service = DbmcpProjectsService(dio: _fakeDio(adapter));
      final r = await service.removeProject(
        baseUrl: 'https://example.com',
        name: 'alerc8',
      );
      expect(r, isA<DbmcpProjectMutationOk>());
      final req = adapter.requests.single;
      expect(req.method, 'DELETE');
      expect(
        req.uri.path,
        '/api/users/me/mcp_opt_ins/dbmcp/projects/alerc8',
      );
    });

    test('removeProject maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/dbmcp/projects/alerc8', code, const {});
        final service = DbmcpProjectsService(dio: _fakeDio(adapter));
        final r = await service.removeProject(
          baseUrl: 'https://example.com',
          name: 'alerc8',
        );
        expect(r, isA<DbmcpProjectMutationUnauthorized>(),
            reason: 'status $code');
      }
    });
  });

  group('DbmcpProjectsScreen', () {
    testWidgets('renders the empty state and the Add database button',
        (tester) async {
      _setTallViewport(tester);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(_harness(adapter));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('dbmcp-empty-state')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('dbmcp-add-database-button')),
          findsOneWidget);
    });

    testWidgets('renders one tile per connected project', (tester) async {
      _setTallViewport(tester);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'agent_settings': {
          'mcp_resources': {
            'dbmcp': {
              'projects': [
                _projectJson(name: 'alerc8', friendly: 'Alerc8 DB'),
                _projectJson(name: 'mvrassist', friendly: 'MVR Assist'),
              ],
            },
          },
        },
      });
      await tester.pumpWidget(_harness(adapter));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('dbmcp-empty-state')),
          findsNothing);
      expect(find.text('Alerc8 DB'), findsOneWidget);
      expect(find.text('MVR Assist'), findsOneWidget);
      expect(find.byKey(const ValueKey('dbmcp-project-tile-alerc8')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('dbmcp-remove-mvrassist')),
          findsOneWidget);
    });

    testWidgets('401 on load renders the Sign-in required state',
        (tester) async {
      _setTallViewport(tester);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 401, const {});
      await tester.pumpWidget(_harness(adapter));
      await tester.pumpAndSettle();

      expect(find.text('Sign-in required'), findsOneWidget);
      expect(find.byKey(const ValueKey('dbmcp-add-database-button')),
          findsNothing);
    });
  });

  group('DbmcpAddProjectScreen', () {
    testWidgets('blank form shows validation errors and fires no POST',
        (tester) async {
      _setTallViewport(tester);
      final adapter = _FakeAdapter();
      await tester.pumpWidget(
        _harness(adapter, home: const DbmcpAddProjectScreen()),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('dbmcp-save-connect-button')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Friendly name is required'), findsOneWidget);
      expect(find.text('Server name / host is required'), findsOneWidget);
      expect(find.text('Database name is required'), findsOneWidget);
      expect(find.text('Username is required'), findsOneWidget);
      expect(find.text('Password is required'), findsOneWidget);
      expect(adapter.requests.where((r) => r.method == 'POST'), isEmpty);
    });

    testWidgets('a friendly name with no safe characters is rejected',
        (tester) async {
      _setTallViewport(tester);
      final adapter = _FakeAdapter();
      await tester.pumpWidget(
        _harness(adapter, home: const DbmcpAddProjectScreen()),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('dbmcp-field-name')), '@@@');
      await tester.tap(
        find.byKey(const ValueKey('dbmcp-save-connect-button')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Use at least one letter or number'), findsOneWidget);
      expect(adapter.requests.where((r) => r.method == 'POST'), isEmpty);
    });

    testWidgets('a valid form submits the project to the API',
        (tester) async {
      _setTallViewport(tester);
      final adapter = _FakeAdapter();
      adapter.on('/dbmcp/projects', 200, {'connection_ok': true},
          method: 'POST');
      await tester.pumpWidget(
        _harness(adapter, home: const DbmcpAddProjectScreen()),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('dbmcp-field-name')), 'Sales DB');
      await tester.enterText(
        find.byKey(const ValueKey('dbmcp-field-host')), 'db.example.com');
      await tester.enterText(
        find.byKey(const ValueKey('dbmcp-field-database')), 'sales');
      await tester.enterText(
        find.byKey(const ValueKey('dbmcp-field-username')), 'sa');
      await tester.enterText(
        find.byKey(const ValueKey('dbmcp-field-password')), 'p@ss');
      await tester.tap(
        find.byKey(const ValueKey('dbmcp-save-connect-button')),
      );
      await tester.pumpAndSettle();

      final post =
          adapter.requests.where((r) => r.method == 'POST').toList();
      expect(post, hasLength(1));
      expect(post.single.uri.path,
          '/api/users/me/mcp_opt_ins/dbmcp/projects');
      final sent = jsonDecode(adapter.bodies.single) as Map<String, dynamic>;
      expect(sent['name'], 'Sales DB');
      expect(sent['auth_type'], 'sql');
    });

    testWidgets('shows an inline error when the server rejects the creds',
        (tester) async {
      _setTallViewport(tester);
      final adapter = _FakeAdapter();
      adapter.on('/dbmcp/projects', 400, {
        'detail': 'database connection test failed: Login failed for user',
      }, method: 'POST');
      await tester.pumpWidget(
        _harness(adapter, home: const DbmcpAddProjectScreen()),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('dbmcp-field-name')), 'Sales DB');
      await tester.enterText(
        find.byKey(const ValueKey('dbmcp-field-host')), 'db.example.com');
      await tester.enterText(
        find.byKey(const ValueKey('dbmcp-field-database')), 'sales');
      await tester.enterText(
        find.byKey(const ValueKey('dbmcp-field-username')), 'sa');
      await tester.enterText(
        find.byKey(const ValueKey('dbmcp-field-password')), 'wrong');
      await tester.tap(
        find.byKey(const ValueKey('dbmcp-save-connect-button')),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('dbmcp-submit-error')),
          findsOneWidget);
      expect(
        find.textContaining('database connection test failed'),
        findsOneWidget,
      );
    });
  });
}
