// T-G9 — the auto-deploy deploy-history surface on the web Open menu (Git-Push
// Auto-Deploy PRD §4 status surface: "the Open menu shows 'Auto-deploy: ON
// (branch `main`) — last deployed `<sha7>` `<relative time>`' or 'OFF'"). When a
// repo has an auto-deploy GitConnection, the Open overflow menu's "Auto-deploy
// on push…" item carries the live status as its subtitle so the user sees the
// last deployed commit + time + status WITHOUT opening the sheet. These tests
// lock:
//   - the pure GitConnection.openMenuStatusLabel helper against a fixed `now`
//     across ON/OFF/building/error/no-pushes states;
//   - the menu renders the status subtitle when connected, in each state;
//   - the menu shows NO status subtitle when the repo has no connection.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_detect_service.dart';
import 'package:pockethands/features/apk_install/detect_cache_store.dart';
import 'package:pockethands/features/apk_install/install_app_bar_action.dart';
import 'package:pockethands/features/web_install/git_connection_service.dart';
import 'package:pockethands/features/web_install/web_detect_service.dart';
import 'package:pockethands/features/web_install/web_sites_service.dart';

class _FakeApkDetect implements ApkDetectService {
  _FakeApkDetect(this.result);
  final ApkDetectResult result;
  @override
  Future<ApkDetectResult> detect({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
  }) async =>
      result;
}

class _FakeWebDetect implements WebDetectService {
  _FakeWebDetect(this.result);
  final WebDetectResult result;
  @override
  Future<WebDetectResult> detect({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
  }) async =>
      result;
}

const _kAppName = 'me/site';
const _kUrl = 'https://mysite.jeltechsolutions.com';

const _webInstallable = WebDetectResult(
  installable: true,
  kind: 'vite',
  moduleDir: '',
  slugSuggestion: 'mysite',
  candidates: [WebCandidate(kind: 'vite', moduleDir: '')],
);

WebSiteRecord _liveSite() {
  final now = DateTime.now();
  return WebSiteRecord(
    slug: 'mysite',
    repo: _kAppName,
    url: _kUrl,
    createdAt: now.subtract(const Duration(days: 2, hours: 1)),
    expiresAt: now.add(const Duration(days: 30, hours: 1)),
  );
}

/// A connection for [_kAppName], parameterized so each test can drive a state.
GitConnection _conn({
  bool enabled = true,
  String branch = 'main',
  String? commit,
  String? status,
  DateTime? lastEventAt,
}) {
  return GitConnection(
    connectionId: 'c1',
    provider: 'github',
    repoFullName: _kAppName,
    repoId: '42',
    branch: branch,
    siteSlug: 'mysite',
    autoDeployEnabled: enabled,
    lastDeployedCommit: commit,
    lastDeployStatus: status,
    lastEventAt: lastEventAt,
  );
}

class _TestAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _TestAppBar();
  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);
  @override
  Widget build(BuildContext context) => AppBar(
        title: const Text(_kAppName),
        actions: const [
          InstallAppBarAction(fullName: _kAppName, gitProvider: 'github'),
        ],
      );
}

void main() {
  // -------------------------------------------------------------------------
  // Pure label helper (deterministic against a fixed `now`).
  // -------------------------------------------------------------------------
  group('GitConnection.openMenuStatusLabel', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1_700_000_000 * 1000);

    test('ON surfaces branch + last commit + relative time', () {
      final c = _conn(
        commit: 'abcdef1234567890',
        status: 'ready',
        lastEventAt: now.subtract(const Duration(minutes: 5)),
      );
      expect(c.openMenuStatusLabel(now),
          'ON (branch main) · abcdef1 · 5 minutes ago');
    });

    test('ON with no pushes yet says so', () {
      final c = _conn(commit: null, status: null);
      expect(c.openMenuStatusLabel(now), 'ON (branch main) · no pushes yet');
    });

    test('OFF surfaces only the paused branch', () {
      final c = _conn(enabled: false, commit: 'abcdef1', status: 'ready');
      expect(c.openMenuStatusLabel(now), 'OFF (branch main)');
    });

    test('building wins with the in-flight commit', () {
      final c = _conn(commit: 'beadfeed999', status: 'building');
      expect(c.openMenuStatusLabel(now), 'Deploying beadfee…');
    });

    test('building with no commit degrades to a bare spinner label', () {
      final c = _conn(commit: null, status: 'running');
      expect(c.openMenuStatusLabel(now), 'Deploying…');
    });

    test('error wins over ON/OFF with a reconnect hint', () {
      final c = _conn(commit: 'abcdef1', status: 'failed');
      expect(c.openMenuStatusLabel(now),
          'Last deploy failed — reconnect needed');
    });
  });

  // -------------------------------------------------------------------------
  // The Open menu status subtitle.
  // -------------------------------------------------------------------------
  const menuKey = ValueKey('web-open-menu');
  const statusKey = ValueKey('web-auto-deploy-status');

  Future<void> pumpBar(
    WidgetTester tester, {
    List<GitConnection> connections = const [],
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apkDetectServiceProvider.overrideWithValue(
            _FakeApkDetect(const ApkDetectResult.notInstallable('not android')),
          ),
          webDetectServiceProvider
              .overrideWithValue(_FakeWebDetect(_webInstallable)),
          detectCacheStoreProvider
              .overrideWithValue(InMemoryDetectCacheStore()),
          webSitesProvider.overrideWith((ref) async => [_liveSite()]),
          gitConnectionsProvider.overrideWith((ref) async => connections),
        ],
        child: const MaterialApp(
          home: Scaffold(appBar: _TestAppBar(), body: SizedBox.shrink()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('connected ON surfaces the deploy-history status line',
      (tester) async {
    await pumpBar(tester, connections: [
      _conn(
        commit: 'abcdef1234',
        status: 'ready',
        lastEventAt: DateTime.now().subtract(const Duration(hours: 2)),
      ),
    ]);

    await tester.tap(find.byKey(menuKey));
    await tester.pumpAndSettle();

    expect(find.byKey(statusKey), findsOneWidget);
    expect(find.text('ON (branch main) · abcdef1 · 2 hours ago'),
        findsOneWidget);
  });

  testWidgets('connected OFF surfaces the paused status line', (tester) async {
    await pumpBar(tester, connections: [
      _conn(enabled: false, commit: 'abcdef1', status: 'ready'),
    ]);

    await tester.tap(find.byKey(menuKey));
    await tester.pumpAndSettle();

    expect(find.byKey(statusKey), findsOneWidget);
    expect(find.text('OFF (branch main)'), findsOneWidget);
  });

  testWidgets('an in-flight push deploy shows the Deploying line',
      (tester) async {
    await pumpBar(tester, connections: [
      _conn(commit: 'beadfeed999', status: 'building'),
    ]);

    await tester.tap(find.byKey(menuKey));
    await tester.pumpAndSettle();

    expect(find.text('Deploying beadfee…'), findsOneWidget);
  });

  testWidgets('a failed push deploy shows the reconnect hint', (tester) async {
    await pumpBar(tester, connections: [
      _conn(commit: 'abcdef1', status: 'failed'),
    ]);

    await tester.tap(find.byKey(menuKey));
    await tester.pumpAndSettle();

    expect(
        find.text('Last deploy failed — reconnect needed'), findsOneWidget);
  });

  testWidgets('no connection → no auto-deploy status subtitle', (tester) async {
    await pumpBar(tester); // no connections

    await tester.tap(find.byKey(menuKey));
    await tester.pumpAndSettle();

    // The action itself stays available (you can still open the connect sheet)…
    expect(find.byKey(const ValueKey('web-auto-deploy-action')), findsOneWidget);
    // …but with no live status line.
    expect(find.byKey(statusKey), findsNothing);
  });
}
