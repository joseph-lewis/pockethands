// T-D7 — Multi-target regression check (Web-Install Dedup + Update PRD §3.4).
//
// The single-target web leg already hydrates "is-deployed?" from the persisted
// server list (T-D2/T-D3) and the existing `install_multi_target_test.dart`
// (T-W7) locks the multi-target picker behaviour. What was NOT yet proven is the
// §3.4 contract for a repo with BOTH an APK and a web target:
//
//   * the WEB leg of `_buildMultiTarget` flips Install→Open purely from the
//     durable server list (`webSitesProvider` → `deployedSiteForRepo`) — i.e. it
//     survives an app restart, exactly like the single-target leg, with NO
//     in-session deploy and NO direct `webInstalledUrlProvider` override, AND
//   * the ANDROID leg is unchanged — it still uses the device check
//     (`apkInstalledProvider`), independent of the web persistent path, so
//     neither target's state leaks into the other (no regression).
//
// These tests therefore drive the web leg through the REAL persistent providers
// (override `webSitesProvider` with records, let the derivation chain run) rather
// than short-circuiting `webInstalledUrlProvider` like the T-W7 cases do.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_build_service.dart';
import 'package:pockethands/features/apk_install/apk_crash.dart';
import 'package:pockethands/features/apk_install/apk_crash_watcher.dart';
import 'package:pockethands/features/apk_install/apk_detect_service.dart';
import 'package:pockethands/features/apk_install/apk_installer.dart';
import 'package:pockethands/features/apk_install/detect_cache_store.dart';
import 'package:pockethands/features/apk_install/install_app_bar_action.dart';
import 'package:pockethands/features/web_install/web_detect_service.dart';
import 'package:pockethands/features/web_install/git_connection_service.dart';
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

class _FakeInstaller implements ApkInstaller {
  @override
  Future<bool> canInstall() async => true;
  @override
  Future<void> requestInstallPermission() async {}
  @override
  Future<bool> installApk(String path) async => true;
  @override
  Future<bool> isInstalled(String packageId) async => false;
  @override
  Future<InstalledVersion?> getInstalledVersion(String packageId) async => null;
  @override
  Future<bool> openApp(String packageId) async => true;
}

class _FakeCrashChannel implements ApkCrashChannel {
  @override
  Future<void> startCrashWatch(String packageId,
      {Duration window = kApkCrashWatchWindow}) async {}
  @override
  Future<void> stopCrashWatch() async {}
  @override
  Future<ApkCrashReport?> getLastCrash() async => null;
}

const _kAppName = 'me/site';
const _kPackageId = 'com.example.app';

const _webInstallable = WebDetectResult(
  installable: true,
  kind: 'vite',
  moduleDir: '',
  slugSuggestion: 'mysite',
  candidates: [WebCandidate(kind: 'vite', moduleDir: '')],
);

const _apkInstallable = ApkDetectResult(
  installable: true,
  kind: 'flutter',
  moduleDir: '',
  packageId: _kPackageId,
  candidates: [
    ApkCandidate(kind: 'flutter', moduleDir: '', packageId: _kPackageId),
  ],
);

/// A live (non-expired) persisted site for [_kAppName] — the durable record the
/// server would return for an already-deployed repo. Built against the wall
/// clock so the derived "live URL" path is exercised end-to-end.
WebSiteRecord _liveSite() {
  final now = DateTime.now();
  return WebSiteRecord(
    slug: 'mysite',
    repo: _kAppName,
    url: 'https://mysite.jeltechsolutions.com',
    createdAt: now.subtract(const Duration(days: 1)),
    expiresAt: now.add(const Duration(days: 89)),
  );
}

/// An expired persisted record — past its 90-day TTL — which must degrade the
/// web leg back to Install (PRD §3.2 row 4) even in the multi-target row.
WebSiteRecord _expiredSite() {
  final now = DateTime.now();
  return WebSiteRecord(
    slug: 'mysite',
    repo: _kAppName,
    url: 'https://mysite.jeltechsolutions.com',
    createdAt: now.subtract(const Duration(days: 91)),
    expiresAt: now.subtract(const Duration(days: 1)),
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required ApkDetectResult apk,
  required WebDetectResult web,
  List<WebSiteRecord> sites = const <WebSiteRecord>[],
  bool apkDeviceInstalled = false,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        apkDetectServiceProvider.overrideWithValue(_FakeApkDetect(apk)),
        webDetectServiceProvider.overrideWithValue(_FakeWebDetect(web)),
        apkInstallerProvider.overrideWithValue(_FakeInstaller()),
        apkCrashChannelProvider.overrideWithValue(_FakeCrashChannel()),
        // In-memory detect cache so apkDetectProvider/webDetectProvider don't
        // touch the disk-backed PrefsDetectCacheStore (which errors/hangs in a
        // bare widget-test sandbox → the FutureProvider errors → the gate
        // renders nothing). Mirrors install_app_bar_action_test.dart.
        detectCacheStoreProvider.overrideWithValue(InMemoryDetectCacheStore()),
        // The durable web source of truth (T-D3): the multi-target web leg must
        // derive Install↔Open from THIS list, not an in-session flag.
        webSitesProvider.overrideWith((ref) async => sites),
        // The web Open menu now reads auto-deploy status (T-G9); stub it offline.
        gitConnectionsProvider
            .overrideWith((ref) async => const <GitConnection>[]),
        // The Android device check — overridden directly to model "the OS says
        // this package is (not) installed", independent of the web path.
        apkInstalledProvider(_kPackageId)
            .overrideWith((ref) async => apkDeviceInstalled),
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
  const webOpenKey = ValueKey('web-open-button');
  const apkOpenKey = ValueKey('apk-open-button');
  const multiInstallKey = ValueKey('install-target-button');
  const webInstallKey = ValueKey('web-install-button');
  const apkInstallKey = ValueKey('apk-install-button');

  testWidgets(
      'both targets, web persisted on the server (no in-session deploy) → '
      'web Open from the durable list + Android still installable', (tester) async {
    await _pump(
      tester,
      apk: _apkInstallable,
      web: _webInstallable,
      sites: [_liveSite()], // hydrated from /web/sites, survives a restart
      apkDeviceInstalled: false,
    );

    // Web leg flipped to Open purely from the persisted list.
    expect(find.byKey(webOpenKey), findsOneWidget);
    // Android leg unchanged: device says not installed → no Android Open, and the
    // single remaining target (Android) keeps the generic Install button.
    expect(find.byKey(apkOpenKey), findsNothing);
    expect(find.byKey(multiInstallKey), findsOneWidget);
    // The single-target Install buttons never appear in the multi-target row.
    expect(find.byKey(webInstallKey), findsNothing);
    expect(find.byKey(apkInstallKey), findsNothing);
  });

  testWidgets(
      'both targets, Android device-installed but web NOT persisted → '
      'Android Open from the device check + web still installable', (tester) async {
    await _pump(
      tester,
      apk: _apkInstallable,
      web: _webInstallable,
      sites: const <WebSiteRecord>[], // server has no site for this repo
      apkDeviceInstalled: true,
    );

    // Android leg uses the device check (unchanged) → Open.
    expect(find.byKey(apkOpenKey), findsOneWidget);
    // Web leg: nothing persisted → not Open; the remaining (web) Install shows.
    expect(find.byKey(webOpenKey), findsNothing);
    expect(find.byKey(multiInstallKey), findsOneWidget);
  });

  testWidgets(
      'both targets installed/persisted → both Opens, no Install left',
      (tester) async {
    await _pump(
      tester,
      apk: _apkInstallable,
      web: _webInstallable,
      sites: [_liveSite()],
      apkDeviceInstalled: true,
    );

    expect(find.byKey(apkOpenKey), findsOneWidget);
    expect(find.byKey(webOpenKey), findsOneWidget);
    // Nothing left to install → the multi-target Install button is gone.
    expect(find.byKey(multiInstallKey), findsNothing);
  });

  testWidgets(
      'both targets, web record EXPIRED → web degrades to Install (no false '
      'Open); Android device check independent', (tester) async {
    await _pump(
      tester,
      apk: _apkInstallable,
      web: _webInstallable,
      sites: [_expiredSite()], // past TTL → treated as gone
      apkDeviceInstalled: false,
    );

    // An expired persisted record must NOT surface a web Open in the multi row.
    expect(find.byKey(webOpenKey), findsNothing);
    expect(find.byKey(apkOpenKey), findsNothing);
    // Both targets still installable → the picker-backed Install remains.
    expect(find.byKey(multiInstallKey), findsOneWidget);

    await tester.tap(find.byKey(multiInstallKey));
    await tester.pumpAndSettle();
    // Both targets offered (expired web counts as installable again).
    expect(find.byKey(const ValueKey('install-target-picker')), findsOneWidget);
    expect(find.byKey(const ValueKey('install-target-android')), findsOneWidget);
    expect(find.byKey(const ValueKey('install-target-web')), findsOneWidget);
  });

  testWidgets(
      'web persisted for a DIFFERENT repo only → this repo shows no web Open '
      '(owner/repo join is exact)', (tester) async {
    await _pump(
      tester,
      apk: _apkInstallable,
      web: _webInstallable,
      sites: const [
        WebSiteRecord(
          slug: 'other',
          repo: 'someone/else',
          url: 'https://other.jeltechsolutions.com',
        ),
      ],
      apkDeviceInstalled: false,
    );

    // The join is by exact `owner/repo`; a record for another repo must not leak
    // into this repo's web leg.
    expect(find.byKey(webOpenKey), findsNothing);
    expect(find.byKey(multiInstallKey), findsOneWidget);
  });
}
