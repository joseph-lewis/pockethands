// T-D5 — the "Update / Redeploy" action on the web Open affordance
// (Web-Install Dedup + Update PRD §3.2). When a repo already has a live site,
// the Open affordance carries an overflow menu whose "Update" item re-runs the
// SAME deploy path against the EXISTING slug (server reuses it per §1) and, on
// success, invalidates `webSitesProvider` so the shown deployed-at/expiry
// refresh.
//
// These widget tests lock that contract with fakes (no live server/device):
//   - the Open affordance exposes an "Update" menu item;
//   - tapping Update drives the deploy with the deployed site's slug (NOT the
//     live detect's `slugSuggestion`), and on success re-fetches the site list.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_detect_service.dart';
import 'package:pockethands/features/apk_install/detect_cache_store.dart';
import 'package:pockethands/features/apk_install/install_app_bar_action.dart';
import 'package:pockethands/features/web_install/web_build_service.dart';
import 'package:pockethands/features/web_install/web_detect_service.dart';
import 'package:pockethands/features/web_install/web_opener.dart';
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

/// A [WebBuildService] that never touches the network: it records the slug the
/// deploy is started with and drives the sheet straight to a successful `ready`.
class _RecordingBuildService extends WebBuildService {
  _RecordingBuildService() : super(dio: Dio());

  String? capturedSlug;
  int startCalls = 0;

  static const _ready = <String, dynamic>{
    'deployId': 'd1',
    'status': 'ready',
    'slug': 'mysite',
    'url': 'https://mysite.jeltechsolutions.com',
  };

  @override
  Future<WebDeployHandle> startDeploy({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
    String? moduleDir,
    String? slug,
  }) async {
    startCalls++;
    capturedSlug = slug;
    return const WebDeployHandle(deployId: 'd1', slug: 'mysite');
  }

  @override
  Stream<WebDeployEvent> streamDeploy({
    required String baseUrl,
    required String deployId,
  }) async* {
    yield WebDeployEvent.fromSse('ready', _ready);
  }

  @override
  Future<WebDeployResult> getResult({
    required String baseUrl,
    required String deployId,
  }) async =>
      WebDeployResult.fromJson(_ready);
}

const _kAppName = 'me/site';

// The live detect carries a DIFFERENT slug suggestion than the deployed site, so
// the test can prove Update pins the existing slug rather than the suggestion.
const _webInstallable = WebDetectResult(
  installable: true,
  kind: 'vite',
  moduleDir: '',
  slugSuggestion: 'fresh-suggestion',
  candidates: [WebCandidate(kind: 'vite', moduleDir: '')],
);

WebSiteRecord _liveSite() => WebSiteRecord(
      slug: 'mysite',
      repo: _kAppName,
      url: 'https://mysite.jeltechsolutions.com',
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      // Far in the future → not expired → Open state.
      expiresAt: DateTime.now().add(const Duration(days: 80)),
    );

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

/// A persistent watcher of [webSitesProvider] so the test observes the
/// invalidate→refetch deterministically (the app-bar action stops watching the
/// list while a deploy is in flight, which otherwise defers the recompute).
class _SitesProbe extends ConsumerWidget {
  const _SitesProbe();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(webSitesProvider);
    return const SizedBox.shrink();
  }
}

void main() {
  const openKey = ValueKey('web-open-button');
  const menuKey = ValueKey('web-open-menu');
  const updateItemKey = ValueKey('web-update-action');

  testWidgets('a live site exposes an Update menu item next to Open',
      (tester) async {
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
        ],
        child: const MaterialApp(
          home: Scaffold(appBar: _TestAppBar(), body: SizedBox.shrink()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(openKey), findsOneWidget);
    expect(find.byKey(menuKey), findsOneWidget);

    // Open the overflow menu → the Update item is present.
    await tester.tap(find.byKey(menuKey));
    await tester.pumpAndSettle();
    expect(find.byKey(updateItemKey), findsOneWidget);
    expect(find.text('Update'), findsOneWidget);
    // The subtitle names the live slug so it's clear the redeploy overwrites it.
    expect(
      find.text('Redeploy latest code to mysite.jeltechsolutions.com'),
      findsOneWidget,
    );
  });

  testWidgets('Update redeploys with the existing slug and refreshes the list',
      (tester) async {
    final build = _RecordingBuildService();
    var siteFetches = 0;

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
          webBuildServiceProvider.overrideWithValue(build),
          webSitesProvider.overrideWith((ref) async {
            siteFetches++;
            return [_liveSite()];
          }),
          // Keep the post-deploy Add-to-Home-Screen coach offline + trivial.
          webSiteOpenerProvider.overrideWithValue((context, url) async => true),
        ],
        child: const MaterialApp(
          home: Scaffold(appBar: _TestAppBar(), body: _SitesProbe()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(siteFetches, 1);

    // Open the menu and pick Update.
    await tester.tap(find.byKey(menuKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(updateItemKey));

    // Let the menu close, the build sheet open, and the (fake) deploy reach
    // success. The sheet runs a 1s ticker, so step manually rather than settle.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // It started the deploy with the DEPLOYED slug, not the detect suggestion.
    expect(build.startCalls, 1);
    expect(build.capturedSlug, 'mysite');

    // Finish the sheet → onWebInstall invalidates webSitesProvider (refresh).
    await tester.tap(find.byKey(const ValueKey('web-build-done-button')));
    await tester.pumpAndSettle();
    expect(siteFetches, greaterThanOrEqualTo(2));

    // Tear down the A2HS coach so no route/timer outlives the test.
    final close = find.byKey(const ValueKey('web-a2hs-close-button'));
    if (close.evaluate().isNotEmpty) {
      await tester.tap(close);
      await tester.pumpAndSettle();
    }
  });
}
