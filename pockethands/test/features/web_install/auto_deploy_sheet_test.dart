// T-G8 — widget coverage for the "Auto-deploy on push…" connection sheet
// (Git-Push Auto-Deploy PRD §4). One test per state the acceptance calls for —
// not-connected (with/without a deployed site), connected ON, connected OFF,
// building, error/reconnect — plus the toggle + disconnect manage actions and
// the menu entry that opens the sheet. All driven with fakes (no live
// server/device); the live connect is the emulator/live E2E step (T-G11).

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_detect_service.dart';
import 'package:pockethands/features/apk_install/detect_cache_store.dart';
import 'package:pockethands/features/apk_install/install_app_bar_action.dart';
import 'package:pockethands/features/web_install/auto_deploy_sheet.dart';
import 'package:pockethands/features/web_install/git_connection_service.dart';
import 'package:pockethands/features/web_install/web_detect_service.dart';
import 'package:pockethands/features/web_install/web_sites_service.dart';

const _kRepo = 'me/site';

/// A [GitConnectionsService] that never touches the network: it records the
/// mutating calls and answers reads from in-memory canned data.
class _FakeGitConnectionsService extends GitConnectionsService {
  _FakeGitConnectionsService({
    this.installUrl,
    this.projects = const [],
  }) : super(dio: Dio());

  final String? installUrl;
  final List<GitProject> projects;

  int installUrlCalls = 0;
  int connectCalls = 0;
  bool? lastToggleEnabled;
  String? lastDisconnectId;

  @override
  Future<List<GitConnection>> listConnections({required String baseUrl}) async =>
      const <GitConnection>[];

  @override
  Future<String?> githubInstallUrl({required String baseUrl}) async {
    installUrlCalls++;
    return installUrl;
  }

  @override
  Future<List<GitProject>> gitlabProjects({required String baseUrl}) async =>
      projects;

  @override
  Future<GitConnection> gitlabConnect({
    required String baseUrl,
    required String repoId,
    required String repoFullName,
    required String branch,
    required String siteSlug,
  }) async {
    connectCalls++;
    return _conn(repoFullName: repoFullName, branch: branch, siteSlug: siteSlug);
  }

  @override
  Future<void> setAutoDeploy({
    required String baseUrl,
    required String provider,
    required String connectionId,
    required bool enabled,
  }) async {
    lastToggleEnabled = enabled;
  }

  @override
  Future<void> disconnect({
    required String baseUrl,
    required String provider,
    required String connectionId,
  }) async {
    lastDisconnectId = connectionId;
  }
}

GitConnection _conn({
  String repoFullName = _kRepo,
  String provider = 'gitlab',
  String branch = 'main',
  String siteSlug = 'mysite',
  bool enabled = true,
  String? lastDeployedCommit,
  String? lastDeployStatus,
  DateTime? lastEventAt,
}) =>
    GitConnection(
      connectionId: 'c1',
      provider: provider,
      repoFullName: repoFullName,
      repoId: '42',
      branch: branch,
      siteSlug: siteSlug,
      autoDeployEnabled: enabled,
      lastDeployedCommit: lastDeployedCommit,
      lastDeployStatus: lastDeployStatus,
      lastEventAt: lastEventAt,
    );

Widget _host({
  required List<GitConnection> connections,
  GitConnectionsService? service,
  String? siteSlug = 'mysite',
}) {
  return ProviderScope(
    overrides: [
      gitConnectionsProvider.overrideWith((ref) async => connections),
      if (service != null)
        gitConnectionsServiceProvider.overrideWithValue(service),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: AutoDeploySheet(repoFullName: _kRepo, siteSlug: siteSlug),
      ),
    ),
  );
}

void main() {
  group('not-connected state', () {
    testWidgets('with a deployed site → both Connect entries, no hint',
        (tester) async {
      await tester.pumpWidget(_host(connections: const []));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('auto-deploy-sheet')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('auto-deploy-connect-github')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('auto-deploy-connect-gitlab')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('auto-deploy-empty-hint')), findsNothing);

      // GitLab connect is enabled when a site exists.
      final gitlab = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('auto-deploy-connect-gitlab')),
      );
      expect(gitlab.onPressed, isNotNull);
    });

    testWidgets('without a deployed site → hint shown, GitLab disabled',
        (tester) async {
      await tester.pumpWidget(_host(connections: const [], siteSlug: null));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('auto-deploy-empty-hint')),
        findsOneWidget,
      );
      final gitlab = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('auto-deploy-connect-gitlab')),
      );
      expect(gitlab.onPressed, isNull);
      // GitHub install is account-level, so it stays enabled.
      final github = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('auto-deploy-connect-github')),
      );
      expect(github.onPressed, isNotNull);
    });

    testWidgets('tapping Connect GitLab connects via the service',
        (tester) async {
      final svc = _FakeGitConnectionsService(
        projects: const [
          GitProject(repoId: '42', repoFullName: _kRepo, defaultBranch: 'main'),
        ],
      );
      await tester.pumpWidget(_host(connections: const [], service: svc));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('auto-deploy-connect-gitlab')));
      await tester.pumpAndSettle();
      expect(svc.connectCalls, 1);
    });

    testWidgets('tapping Connect GitHub fetches the install URL',
        (tester) async {
      final svc = _FakeGitConnectionsService(
        installUrl: 'https://github.com/apps/gocode/installations/new',
      );
      await tester.pumpWidget(_host(connections: const [], service: svc));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('auto-deploy-connect-github')));
      await tester.pumpAndSettle();
      expect(svc.installUrlCalls, 1);
    });
  });

  group('connected state', () {
    testWidgets('ON → status reads ON + toggle is on + last deploy shown',
        (tester) async {
      await tester.pumpWidget(_host(
        connections: [
          _conn(lastDeployedCommit: 'abcdef0123', lastDeployStatus: 'ready'),
        ],
      ));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('auto-deploy-status')),
        findsOneWidget,
      );
      expect(find.text('Auto-deploy: ON (branch main)'), findsOneWidget);
      final toggle = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('auto-deploy-toggle')),
      );
      expect(toggle.value, isTrue);
      expect(find.byKey(const ValueKey('auto-deploy-last')), findsOneWidget);
      expect(find.textContaining('abcdef0'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('auto-deploy-disconnect')),
        findsOneWidget,
      );
    });

    testWidgets('OFF → status reads OFF + toggle is off', (tester) async {
      await tester.pumpWidget(_host(
        connections: [_conn(enabled: false)],
      ));
      await tester.pumpAndSettle();

      expect(find.text('Auto-deploy: OFF (branch main)'), findsOneWidget);
      final toggle = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('auto-deploy-toggle')),
      );
      expect(toggle.value, isFalse);
    });

    testWidgets('building → spinner + Deploying line', (tester) async {
      await tester.pumpWidget(_host(
        connections: [
          _conn(lastDeployedCommit: 'beef1234', lastDeployStatus: 'running'),
        ],
      ));
      await tester.pump();

      expect(
        find.byKey(const ValueKey('auto-deploy-building')),
        findsOneWidget,
      );
      expect(find.textContaining('Deploying'), findsOneWidget);
    });

    testWidgets('error → reconnect-needed line', (tester) async {
      await tester.pumpWidget(_host(
        connections: [_conn(lastDeployStatus: 'error')],
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('auto-deploy-error')), findsOneWidget);
      expect(find.textContaining('Reconnect needed'), findsOneWidget);
    });

    testWidgets('toggle drives setAutoDeploy with the new value',
        (tester) async {
      final svc = _FakeGitConnectionsService();
      await tester.pumpWidget(_host(
        connections: [_conn(enabled: true)],
        service: svc,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('auto-deploy-toggle')));
      await tester.pumpAndSettle();
      expect(svc.lastToggleEnabled, isFalse);
    });

    testWidgets('disconnect drives the service disconnect', (tester) async {
      final svc = _FakeGitConnectionsService();
      await tester.pumpWidget(_host(
        connections: [_conn()],
        service: svc,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('auto-deploy-disconnect')));
      await tester.pumpAndSettle();
      expect(svc.lastDisconnectId, 'c1');
    });
  });

  group('Open menu entry', () {
    testWidgets('the web Open menu exposes "Auto-deploy on push…"',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apkDetectServiceProvider.overrideWithValue(
              _FakeApkDetect(
                const ApkDetectResult.notInstallable('not android'),
              ),
            ),
            webDetectServiceProvider.overrideWithValue(
              _FakeWebDetect(const WebDetectResult(
                installable: true,
                kind: 'vite',
                moduleDir: '',
                slugSuggestion: 'x',
                candidates: [WebCandidate(kind: 'vite', moduleDir: '')],
              )),
            ),
            detectCacheStoreProvider
                .overrideWithValue(InMemoryDetectCacheStore()),
            webSitesProvider.overrideWith((ref) async => [
                  WebSiteRecord(
                    slug: 'mysite',
                    repo: _kRepo,
                    url: 'https://mysite.jeltechsolutions.com',
                    createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
                    expiresAt: DateTime.now().add(const Duration(days: 80)),
                  ),
                ]),
          ],
          child: const MaterialApp(
            home: Scaffold(
              appBar: _TestAppBar(),
              body: SizedBox.shrink(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('web-open-menu')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('web-auto-deploy-action')),
        findsOneWidget,
      );
      expect(find.text('Auto-deploy on push…'), findsOneWidget);
    });
  });
}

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

class _TestAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _TestAppBar();
  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);
  @override
  Widget build(BuildContext context) => AppBar(
        title: const Text(_kRepo),
        actions: const [
          InstallAppBarAction(fullName: _kRepo, gitProvider: 'github'),
        ],
      );
}
