// Tests for T-DW2 — Dynamic Workflows per-user bridge-credentials wiring
// (Dynamic Workflows PRD §T-DW2 / §5 / §8).
//
// Covers:
//   - ClaudeWorkflowsCredsService.getStatus reads
//     `mcp_resources.claude-workflows` out of `GET /api/v1/settings` —
//     tolerantly (top-level OR under `agent_settings`), never exposing
//     the key; 401 → Unauthorized.
//   - saveCredentials POSTs `{endpoint, key}` to the per-user route and
//     the key is sent in the body (never in the URL / query); a 400
//     carries the server `detail` through verbatim.
//   - clearCredentials DELETEs the per-user route.
//   - The screen renders the not-configured / configured states, paints
//     the redacted `••••(redacted)` mask (never the real key) once
//     configured, validates required inputs (no POST when blank), and
//     saves on valid input.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/features/settings/claude_workflows_creds_screen.dart';
import 'package:pockethands/features/settings/claude_workflows_creds_service.dart';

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

void _setTallViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _harness(_FakeAdapter adapter) {
  return ProviderScope(
    overrides: [
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
    ],
    child: const MaterialApp(home: ClaudeWorkflowsCredsScreen()),
  );
}

const String _base = 'https://server.example.com';

void main() {
  group('ClaudeWorkflowsCredsService.getStatus', () {
    test('parses configured + endpoint from top-level mcp_resources', () async {
      final adapter = _FakeAdapter()
        ..on('/api/v1/settings', 200, {
          'mcp_resources': {
            'claude-workflows': {
              'configured': true,
              'endpoint': 'https://ai2.example.com',
            },
          },
        });
      final service = ClaudeWorkflowsCredsService(dio: _fakeDio(adapter));
      final r = await service.getStatus(baseUrl: _base);
      expect(r, isA<GetClaudeWorkflowsCredsOk>());
      final status = (r as GetClaudeWorkflowsCredsOk).status;
      expect(status.configured, isTrue);
      expect(status.endpoint, 'https://ai2.example.com');
      // The redacted mask is what the UI paints — never a real key.
      expect(status.keyPreview, kClaudeWorkflowsKeyRedacted);
    });

    test('reads block nested under agent_settings too', () async {
      final adapter = _FakeAdapter()
        ..on('/api/v1/settings', 200, {
          'agent_settings': {
            'mcp_resources': {
              'claude-workflows': {
                'configured': true,
                'endpoint': 'https://b.example.com',
              },
            },
          },
        });
      final service = ClaudeWorkflowsCredsService(dio: _fakeDio(adapter));
      final r = await service.getStatus(baseUrl: _base);
      final status = (r as GetClaudeWorkflowsCredsOk).status;
      expect(status.configured, isTrue);
      expect(status.endpoint, 'https://b.example.com');
    });

    test('absent block → not configured, no key preview', () async {
      final adapter = _FakeAdapter()..on('/api/v1/settings', 200, {});
      final service = ClaudeWorkflowsCredsService(dio: _fakeDio(adapter));
      final status =
          ((await service.getStatus(baseUrl: _base)) as GetClaudeWorkflowsCredsOk)
              .status;
      expect(status.configured, isFalse);
      expect(status.endpoint, isEmpty);
      expect(status.keyPreview, isEmpty);
    });

    test('401 → Unauthorized', () async {
      final adapter = _FakeAdapter()
        ..on('/api/v1/settings', 401, {'detail': 'nope'});
      final service = ClaudeWorkflowsCredsService(dio: _fakeDio(adapter));
      expect(await service.getStatus(baseUrl: _base),
          isA<GetClaudeWorkflowsCredsUnauthorized>());
    });
  });

  group('ClaudeWorkflowsCredsService.saveCredentials', () {
    test('POSTs endpoint + key in the body, never in the URL', () async {
      final adapter = _FakeAdapter()
        ..on('/credentials', 200, {'ok': true}, method: 'POST');
      final service = ClaudeWorkflowsCredsService(dio: _fakeDio(adapter));
      final r = await service.saveCredentials(
        baseUrl: _base,
        endpoint: 'https://ai2.example.com',
        key: 'super-secret-key',
      );
      expect(r, isA<ClaudeWorkflowsCredsMutationOk>());
      // Hits the per-user mcp_opt_ins credentials route.
      expect(adapter.requests.single.uri.path,
          endsWith('/api/users/me/mcp_opt_ins/claude-workflows/credentials'));
      // The key travels in the JSON body — NOT the URL / query string.
      expect(adapter.requests.single.uri.toString(),
          isNot(contains('super-secret-key')));
      final body = jsonDecode(adapter.bodies.single) as Map<String, Object?>;
      expect(body['endpoint'], 'https://ai2.example.com');
      expect(body['key'], 'super-secret-key');
    });

    test('400 surfaces the server detail verbatim', () async {
      final adapter = _FakeAdapter()
        ..on('/credentials', 400, {'detail': 'bridge unreachable'},
            method: 'POST');
      final service = ClaudeWorkflowsCredsService(dio: _fakeDio(adapter));
      final r = await service.saveCredentials(
        baseUrl: _base,
        endpoint: 'https://x',
        key: 'k',
      );
      expect(r, isA<ClaudeWorkflowsCredsMutationError>());
      expect((r as ClaudeWorkflowsCredsMutationError).message,
          'bridge unreachable');
    });
  });

  group('ClaudeWorkflowsCredsService.clearCredentials', () {
    test('DELETEs the per-user credentials route', () async {
      final adapter = _FakeAdapter()
        ..on('/credentials', 200, {'ok': true}, method: 'DELETE');
      final service = ClaudeWorkflowsCredsService(dio: _fakeDio(adapter));
      final r = await service.clearCredentials(baseUrl: _base);
      expect(r, isA<ClaudeWorkflowsCredsMutationOk>());
      expect(adapter.requests.single.method, 'DELETE');
      expect(adapter.requests.single.uri.path,
          endsWith('/api/users/me/mcp_opt_ins/claude-workflows/credentials'));
    });
  });

  group('ClaudeWorkflowsCredsScreen', () {
    testWidgets('not-configured state shows the empty status row',
        (tester) async {
      _setTallViewport(tester);
      final adapter = _FakeAdapter()..on('/api/v1/settings', 200, {});
      await tester.pumpWidget(_harness(adapter));
      await tester.pumpAndSettle();

      expect(find.text('Not configured'), findsOneWidget);
      // No Clear button until creds exist.
      expect(find.byKey(const ValueKey('claude-workflows-clear-button')),
          findsNothing);
      // The redacted mask must NOT appear when nothing is configured.
      expect(find.textContaining(kClaudeWorkflowsKeyRedacted), findsNothing);
    });

    testWidgets('configured state paints the redacted mask, never a key',
        (tester) async {
      _setTallViewport(tester);
      final adapter = _FakeAdapter()
        ..on('/api/v1/settings', 200, {
          'mcp_resources': {
            'claude-workflows': {
              'configured': true,
              'endpoint': 'https://ai2.example.com',
            },
          },
        });
      await tester.pumpWidget(_harness(adapter));
      await tester.pumpAndSettle();

      expect(find.text('Credentials configured'), findsOneWidget);
      expect(find.textContaining(kClaudeWorkflowsKeyRedacted), findsOneWidget);
      expect(find.byKey(const ValueKey('claude-workflows-clear-button')),
          findsOneWidget);
    });

    testWidgets('blank form does not POST', (tester) async {
      _setTallViewport(tester);
      final adapter = _FakeAdapter()..on('/api/v1/settings', 200, {});
      await tester.pumpWidget(_harness(adapter));
      await tester.pumpAndSettle();

      await tester.tap(
          find.byKey(const ValueKey('claude-workflows-save-button')));
      await tester.pumpAndSettle();

      // Only the initial GET fired — no credentials POST.
      expect(adapter.requests.where((r) => r.method == 'POST'), isEmpty);
      expect(find.text('Bridge endpoint is required'), findsOneWidget);
      expect(find.text('Bridge key is required'), findsOneWidget);
    });

    testWidgets('valid input POSTs the credentials', (tester) async {
      _setTallViewport(tester);
      final adapter = _FakeAdapter()
        ..on('/api/v1/settings', 200, {})
        ..on('/credentials', 200, {'ok': true}, method: 'POST');
      await tester.pumpWidget(_harness(adapter));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('claude-workflows-field-endpoint')),
        'https://ai2.example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('claude-workflows-field-key')),
        'my-key',
      );
      await tester.tap(
          find.byKey(const ValueKey('claude-workflows-save-button')));
      await tester.pumpAndSettle();

      final posts =
          adapter.requests.where((r) => r.method == 'POST').toList();
      expect(posts, hasLength(1));
      expect(posts.single.uri.path,
          endsWith('/api/users/me/mcp_opt_ins/claude-workflows/credentials'));
      expect(find.text('Bridge credentials saved'), findsOneWidget);
    });
  });
}
