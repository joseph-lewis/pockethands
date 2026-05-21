// Tests for T-AP2-FL1 — Settings → Global MCPs opt-in screen
// (PRD §6.2 / §6.3 / §6.5).
//
// Covers:
//   - GlobalMcpsService.getOptIns reads `mcp_opt_ins` out of
//     `GET /api/v1/settings` — tolerantly: the array may sit at the
//     top level or under `agent_settings`, and its elements may be
//     plain strings or T-AP2-RC2 `{name,status}` objects. 401/403 →
//     Unauthorized, 5xx → Error with the server `detail`.
//   - GlobalMcpsService.optIn POSTs and optOut DELETEs the
//     `/api/users/me/mcp_opt_ins/{name}` route.
//   - The screen renders all six catalog rows, reflects the caller's
//     current opt-ins on the switches, shows a Sign-in-required state
//     on 401, and fires the correct toggle route (POST on → / DELETE
//     off) when a switch is flipped.
//   - T-AP2-FL5: the per-toggle status dot transitions across all
//     four states (off → provisioning → active → failed → off) as
//     `mcp.opt_in.status_change` events arrive on a stub stream.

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
import 'package:pockethands/features/settings/global_mcps_screen.dart';
import 'package:pockethands/features/settings/global_mcps_service.dart';

// ─── Fake HTTP adapter ──────────────────────────────────────────────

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

/// The six catalog cards overflow the default 800×600 test surface,
/// and `ListView` only builds tiles near the viewport — so off-screen
/// switches can't be found or tapped. A tall surface keeps all six
/// rows realised for the duration of the test.
void _setTallViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

ProviderScope _harness({
  required AccountStore store,
  required _FakeAdapter adapter,
  Stream<McpOptInStatusEvent>? statusStream,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      // T-AP2-FL5: the realtime status feed. By default a no-op empty
      // stream (so the production 10s settings-poll timer never fires
      // in a widget test); the FL5 transition test injects a stub
      // stream it can drive event-by-event.
      mcpOptInStatusEventsProvider.overrideWith(
        (ref) => statusStream ?? const Stream<McpOptInStatusEvent>.empty(),
      ),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: GlobalMcpsScreen.routePath,
          routes: [
            GoRoute(
              path: GlobalMcpsScreen.routePath,
              name: GlobalMcpsScreen.routeName,
              builder: (context, state) => const GlobalMcpsScreen(),
            ),
          ],
        );
      }),
    ],
    child: const PocketHandsApp(),
  );
}

void main() {
  group('GlobalMcpsService.getOptIns', () {
    test('reads mcp_opt_ins at the top level of /settings', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'mcp_opt_ins': ['sentinel', 'obsidian'],
      });
      final service = GlobalMcpsService(dio: _fakeDio(adapter));
      final r = await service.getOptIns(baseUrl: 'https://example.com');
      expect(r, isA<GetMcpOptInsOk>());
      expect(
        (r as GetMcpOptInsOk).optedIn,
        {'sentinel', 'obsidian'},
      );
      expect(adapter.requests.single.method, 'GET');
      expect(adapter.requests.single.uri.path, '/api/v1/settings');
    });

    test('also reads mcp_opt_ins under agent_settings', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'agent_settings': {
          'mcp_opt_ins': ['mempalace'],
        },
      });
      final service = GlobalMcpsService(dio: _fakeDio(adapter));
      final r = await service.getOptIns(baseUrl: 'https://example.com');
      expect(r, isA<GetMcpOptInsOk>());
      expect((r as GetMcpOptInsOk).optedIn, {'mempalace'});
    });

    test('parses the T-AP2-RC2 object form {name,status}', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'mcp_opt_ins': [
          {'name': 'sentinel', 'status': 'active'},
          {'name': 'playwright', 'status': 'provisioning'},
          'obsidian',
        ],
      });
      final service = GlobalMcpsService(dio: _fakeDio(adapter));
      final r = await service.getOptIns(baseUrl: 'https://example.com');
      expect(r, isA<GetMcpOptInsOk>());
      expect(
        (r as GetMcpOptInsOk).optedIn,
        {'sentinel', 'playwright', 'obsidian'},
      );
    });

    test('tolerates a payload with no mcp_opt_ins at all', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {'llm_api_key_set': true});
      final service = GlobalMcpsService(dio: _fakeDio(adapter));
      final r = await service.getOptIns(baseUrl: 'https://example.com');
      expect(r, isA<GetMcpOptInsOk>());
      expect((r as GetMcpOptInsOk).optedIn, isEmpty);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/api/v1/settings', code, const {});
        final service = GlobalMcpsService(dio: _fakeDio(adapter));
        final r = await service.getOptIns(baseUrl: 'https://example.com');
        expect(r, isA<GetMcpOptInsUnauthorized>(), reason: 'status $code');
      }
    });

    test('maps 5xx to Error with the server detail', () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 500, {'detail': 'boom'});
      final service = GlobalMcpsService(dio: _fakeDio(adapter));
      final r = await service.getOptIns(baseUrl: 'https://example.com');
      expect(r, isA<GetMcpOptInsError>());
      expect((r as GetMcpOptInsError).message, 'boom');
    });
  });

  group('GlobalMcpsService.optIn / optOut', () {
    test('optIn POSTs /api/users/me/mcp_opt_ins/{name}', () async {
      final adapter = _FakeAdapter();
      adapter.on('/mcp_opt_ins/sentinel', 200, const {}, method: 'POST');
      final service = GlobalMcpsService(dio: _fakeDio(adapter));
      final r = await service.optIn(
        baseUrl: 'https://example.com',
        name: 'sentinel',
      );
      expect(r, isA<ToggleMcpOptInOk>());
      final req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path, '/api/users/me/mcp_opt_ins/sentinel');
    });

    test('optOut DELETEs /api/users/me/mcp_opt_ins/{name}', () async {
      final adapter = _FakeAdapter();
      adapter.on('/mcp_opt_ins/obsidian', 200, const {}, method: 'DELETE');
      final service = GlobalMcpsService(dio: _fakeDio(adapter));
      final r = await service.optOut(
        baseUrl: 'https://example.com',
        name: 'obsidian',
      );
      expect(r, isA<ToggleMcpOptInOk>());
      final req = adapter.requests.single;
      expect(req.method, 'DELETE');
      expect(req.uri.path, '/api/users/me/mcp_opt_ins/obsidian');
    });

    test('maps 401/403 on a toggle to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _FakeAdapter();
        adapter.on('/mcp_opt_ins/sentinel', code, const {});
        final service = GlobalMcpsService(dio: _fakeDio(adapter));
        final r = await service.optIn(
          baseUrl: 'https://example.com',
          name: 'sentinel',
        );
        expect(r, isA<ToggleMcpOptInUnauthorized>(), reason: 'status $code');
      }
    });

    test('maps a 404 unknown-MCP to Error with the server detail',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/mcp_opt_ins/bogus', 404, {'detail': "unknown MCP 'bogus'"});
      final service = GlobalMcpsService(dio: _fakeDio(adapter));
      final r = await service.optIn(
        baseUrl: 'https://example.com',
        name: 'bogus',
      );
      expect(r, isA<ToggleMcpOptInError>());
      expect((r as ToggleMcpOptInError).message, "unknown MCP 'bogus'");
    });
  });

  group('kGlobalMcpCatalog', () {
    test('is the fixed 6-entry Part-2 set in mockup order', () {
      expect(
        kGlobalMcpCatalog.map((e) => e.name).toList(),
        ['sentinel', 'obsidian', 'mempalace', 'dbmcp', 'playwright',
            'marionette'],
      );
    });
  });

  group('GlobalMcpsScreen', () {
    testWidgets('renders all six catalog entries with toggles',
        (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      for (final entry in kGlobalMcpCatalog) {
        expect(find.text(entry.displayName), findsOneWidget,
            reason: entry.name);
        expect(
          find.byKey(ValueKey('global-mcp-toggle-${entry.name}')),
          findsOneWidget,
          reason: entry.name,
        );
      }
      expect(find.byType(Switch), findsNWidgets(6));
    });

    testWidgets('reflects the caller current opt-ins on the switches',
        (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'mcp_opt_ins': ['obsidian'],
      });
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      final obsidian = tester.widget<Switch>(
        find.byKey(const ValueKey('global-mcp-toggle-obsidian')),
      );
      expect(obsidian.value, isTrue);
      final sentinel = tester.widget<Switch>(
        find.byKey(const ValueKey('global-mcp-toggle-sentinel')),
      );
      expect(sentinel.value, isFalse);
    });

    testWidgets('401 on load renders the Sign-in required state',
        (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 401, const {});
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(find.text('Sign-in required'), findsOneWidget);
      expect(find.byType(Switch), findsNothing);
    });

    testWidgets('flipping a toggle ON POSTs the opt-in route',
        (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, const {});
      adapter.on('/mcp_opt_ins/sentinel', 200, const {}, method: 'POST');
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('global-mcp-toggle-sentinel')),
      );
      await tester.pumpAndSettle();

      final post =
          adapter.requests.where((r) => r.method == 'POST').toList();
      expect(post, hasLength(1));
      expect(post.single.uri.path, '/api/users/me/mcp_opt_ins/sentinel');

      // The switch settles in the ON position after a successful toggle.
      final sentinel = tester.widget<Switch>(
        find.byKey(const ValueKey('global-mcp-toggle-sentinel')),
      );
      expect(sentinel.value, isTrue);
    });

    testWidgets(
        'flipping a toggle OFF DELETEs the opt-in route after confirm',
        (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'mcp_opt_ins': ['playwright'],
      });
      adapter.on('/mcp_opt_ins/playwright', 200, const {}, method: 'DELETE');
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('global-mcp-toggle-playwright')),
      );
      await tester.pumpAndSettle();

      // FL4: the opt-out is gated by the §6.5 confirmation dialog — no
      // DELETE fires until the destructive button is tapped.
      expect(
        find.byKey(const ValueKey('mcp-optout-dialog-playwright')),
        findsOneWidget,
      );
      expect(
        adapter.requests.where((r) => r.method == 'DELETE'),
        isEmpty,
      );
      await tester.tap(
        find.byKey(const ValueKey('mcp-optout-confirm-playwright')),
      );
      await tester.pumpAndSettle();

      final del =
          adapter.requests.where((r) => r.method == 'DELETE').toList();
      expect(del, hasLength(1));
      expect(del.single.uri.path, '/api/users/me/mcp_opt_ins/playwright');

      final playwright = tester.widget<Switch>(
        find.byKey(const ValueKey('global-mcp-toggle-playwright')),
      );
      expect(playwright.value, isFalse);
    });

    testWidgets('cancelling the opt-out dialog fires no DELETE and '
        'leaves the toggle ON', (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'mcp_opt_ins': ['playwright'],
      });
      adapter.on('/mcp_opt_ins/playwright', 200, const {}, method: 'DELETE');
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('global-mcp-toggle-playwright')),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('mcp-optout-cancel-playwright')),
      );
      await tester.pumpAndSettle();

      expect(adapter.requests.where((r) => r.method == 'DELETE'), isEmpty);
      final playwright = tester.widget<Switch>(
        find.byKey(const ValueKey('global-mcp-toggle-playwright')),
      );
      expect(playwright.value, isTrue);
    });
  });

  // ─── T-AP2-FL5 — per-toggle status indicators ─────────────────────

  group('McpOptInStatus parsing (T-AP2-FL5)', () {
    test('mcpOptInStatusFromWire maps the T-AP2-RC2 status strings', () {
      expect(mcpOptInStatusFromWire('active'), McpOptInStatus.active);
      expect(
        mcpOptInStatusFromWire('provisioning'),
        McpOptInStatus.provisioning,
      );
      expect(
        mcpOptInStatusFromWire('provisioning_failed'),
        McpOptInStatus.failed,
      );
      // `archiving` is an in-flight tear-down — painted busy (orange).
      expect(
        mcpOptInStatusFromWire('archiving'),
        McpOptInStatus.provisioning,
      );
      // A legacy string-form opt-in carries no status → active.
      expect(mcpOptInStatusFromWire(null), McpOptInStatus.active);
      expect(mcpOptInStatusFromWire(''), McpOptInStatus.active);
      // An unknown value degrades to active rather than throwing.
      expect(mcpOptInStatusFromWire('weird'), McpOptInStatus.active);
    });

    test('mcpOptInStatusColor is the PRD §6.2 literal mapping', () {
      expect(mcpOptInStatusColor(McpOptInStatus.active), Colors.green);
      expect(
        mcpOptInStatusColor(McpOptInStatus.provisioning),
        Colors.orange,
      );
      expect(mcpOptInStatusColor(McpOptInStatus.failed), Colors.red);
      expect(mcpOptInStatusColor(McpOptInStatus.off), Colors.grey);
    });

    test('getOptIns surfaces per-MCP status from the object form',
        () async {
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'mcp_opt_ins': [
          {'name': 'sentinel', 'status': 'active'},
          {'name': 'playwright', 'status': 'provisioning'},
          {'name': 'dbmcp', 'status': 'provisioning_failed'},
          'obsidian',
        ],
      });
      final service = GlobalMcpsService(dio: _fakeDio(adapter));
      final r = await service.getOptIns(baseUrl: 'https://example.com');
      expect(r, isA<GetMcpOptInsOk>());
      final ok = r as GetMcpOptInsOk;
      expect(ok.statuses['sentinel'], McpOptInStatus.active);
      expect(ok.statuses['playwright'], McpOptInStatus.provisioning);
      expect(ok.statuses['dbmcp'], McpOptInStatus.failed);
      // Legacy string form → active.
      expect(ok.statuses['obsidian'], McpOptInStatus.active);
    });
  });

  group('GlobalMcpsScreen status dot (T-AP2-FL5)', () {
    /// Reads the fill colour of catalog row [mcp]'s status dot.
    Color? dotColor(WidgetTester tester, String mcp) {
      final container = tester.widget<Container>(
        find.byKey(ValueKey('global-mcp-status-$mcp')),
      );
      return (container.decoration! as BoxDecoration).color;
    }

    testWidgets('initial load paints opted-in / off rows correctly',
        (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'mcp_opt_ins': [
          {'name': 'sentinel', 'status': 'active'},
          {'name': 'obsidian', 'status': 'provisioning'},
          {'name': 'mempalace', 'status': 'provisioning_failed'},
        ],
      });
      await tester.pumpWidget(_harness(store: store, adapter: adapter));
      await tester.pumpAndSettle();

      expect(dotColor(tester, 'sentinel'), Colors.green);
      expect(dotColor(tester, 'obsidian'), Colors.orange);
      expect(dotColor(tester, 'mempalace'), Colors.red);
      // Not opted in → gray.
      expect(dotColor(tester, 'playwright'), Colors.grey);
    });

    testWidgets(
        'realtime events transition the dot across all four states',
        (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      // Stub server: caller starts opted into nothing.
      adapter.on('/api/v1/settings', 200, const {});
      final events = StreamController<McpOptInStatusEvent>.broadcast();
      addTearDown(events.close);

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        statusStream: events.stream,
      ));
      await tester.pumpAndSettle();

      // State 1 — off (gray): never opted in.
      expect(dotColor(tester, 'sentinel'), Colors.grey);
      final offSwitch = tester.widget<Switch>(
        find.byKey(const ValueKey('global-mcp-toggle-sentinel')),
      );
      expect(offSwitch.value, isFalse);

      // State 2 — provisioning (orange).
      events.add(
        const McpOptInStatusEvent('sentinel', McpOptInStatus.provisioning),
      );
      await tester.pumpAndSettle();
      expect(dotColor(tester, 'sentinel'), Colors.orange);
      expect(
        tester
            .widget<Switch>(find.byKey(
                const ValueKey('global-mcp-toggle-sentinel')))
            .value,
        isTrue,
      );

      // State 3 — active (green).
      events.add(
        const McpOptInStatusEvent('sentinel', McpOptInStatus.active),
      );
      await tester.pumpAndSettle();
      expect(dotColor(tester, 'sentinel'), Colors.green);

      // State 4 — failed (red).
      events.add(
        const McpOptInStatusEvent('sentinel', McpOptInStatus.failed),
      );
      await tester.pumpAndSettle();
      expect(dotColor(tester, 'sentinel'), Colors.red);
      // A failed MCP is still opted in — the switch stays ON.
      expect(
        tester
            .widget<Switch>(find.byKey(
                const ValueKey('global-mcp-toggle-sentinel')))
            .value,
        isTrue,
      );

      // Back to off (gray) — leaving the opt-in set flips the switch.
      events.add(
        const McpOptInStatusEvent('sentinel', McpOptInStatus.off),
      );
      await tester.pumpAndSettle();
      expect(dotColor(tester, 'sentinel'), Colors.grey);
      expect(
        tester
            .widget<Switch>(find.byKey(
                const ValueKey('global-mcp-toggle-sentinel')))
            .value,
        isFalse,
      );
    });

    testWidgets('a realtime event for one MCP leaves the others alone',
        (tester) async {
      _setTallViewport(tester);
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/api/v1/settings', 200, {
        'mcp_opt_ins': [
          {'name': 'obsidian', 'status': 'active'},
        ],
      });
      final events = StreamController<McpOptInStatusEvent>.broadcast();
      addTearDown(events.close);

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        statusStream: events.stream,
      ));
      await tester.pumpAndSettle();

      expect(dotColor(tester, 'obsidian'), Colors.green);
      expect(dotColor(tester, 'sentinel'), Colors.grey);

      events.add(
        const McpOptInStatusEvent('sentinel', McpOptInStatus.failed),
      );
      await tester.pumpAndSettle();

      expect(dotColor(tester, 'sentinel'), Colors.red);
      // Obsidian is untouched by a sentinel-scoped event.
      expect(dotColor(tester, 'obsidian'), Colors.green);
    });
  });
}
