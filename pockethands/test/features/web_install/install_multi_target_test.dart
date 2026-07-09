// T-W7 — the multi-target `InstallAppBarAction` (GoCode Web App
// Build→Host→Install Sub-PRD §3.6). These widget tests lock the generalized
// gate's state machine with fakes (no live server/device):
//   - web-only installable → a Web "Install" button,
//   - a deployed web app → "Open" (flips Install→Open),
//   - BOTH targets installable → a single Install that opens the
//     "Install as… [Android] [Web]" target picker,
//   - nothing installable → nothing rendered (the SOLID "err toward hiding").

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_crash.dart';
import 'package:pockethands/features/apk_install/apk_crash_watcher.dart';
import 'package:pockethands/features/apk_install/apk_detect_service.dart';
import 'package:pockethands/features/apk_install/apk_installer.dart';
import 'package:pockethands/features/apk_install/detect_cache_store.dart';
import 'package:pockethands/features/apk_install/install_app_bar_action.dart';
import 'package:pockethands/features/web_install/web_build_service.dart';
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

Future<void> _pump(
  WidgetTester tester, {
  required ApkDetectResult apk,
  required WebDetectResult web,
  List<Override> extra = const [],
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
        // Default: no persisted server sites (deterministic, no network). The
        // deployed-flip cases override webInstalledUrlProvider directly, which
        // short-circuits this. T-D3 made the URL derive from this list.
        webSitesProvider.overrideWith((ref) async => const <WebSiteRecord>[]),
        ...extra,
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
  packageId: 'com.example.app',
  candidates: [
    ApkCandidate(kind: 'flutter', moduleDir: '', packageId: 'com.example.app'),
  ],
);

void main() {
  const webInstallKey = ValueKey('web-install-button');
  const webOpenKey = ValueKey('web-open-button');
  const apkInstallKey = ValueKey('apk-install-button');
  const multiInstallKey = ValueKey('install-target-button');

  testWidgets('renders nothing when neither target is installable',
      (tester) async {
    await _pump(
      tester,
      apk: const ApkDetectResult.notInstallable('not android'),
      web: const WebDetectResult.notInstallable('not web'),
    );
    expect(find.byKey(webInstallKey), findsNothing);
    expect(find.byKey(apkInstallKey), findsNothing);
    expect(find.byKey(multiInstallKey), findsNothing);
  });

  testWidgets('web-only installable shows a Web Install button', (tester) async {
    await _pump(
      tester,
      apk: const ApkDetectResult.notInstallable('not android'),
      web: _webInstallable,
    );
    expect(find.byKey(webInstallKey), findsOneWidget);
    expect(find.byKey(apkInstallKey), findsNothing);
    expect(find.byKey(multiInstallKey), findsNothing);
  });

  testWidgets('a deployed web app shows Open (Install→Open flip)',
      (tester) async {
    await _pump(
      tester,
      apk: const ApkDetectResult.notInstallable('not android'),
      web: _webInstallable,
      extra: [
        webInstalledUrlProvider(_kAppName)
            .overrideWith((ref) => 'https://mysite.jeltechsolutions.com'),
      ],
    );
    expect(find.byKey(webOpenKey), findsOneWidget);
    expect(find.byKey(webInstallKey), findsNothing);
  });

  testWidgets('both targets installable → single Install opens the target picker',
      (tester) async {
    await _pump(tester, apk: _apkInstallable, web: _webInstallable);
    // A single, generic Install button (NOT the apk- or web-specific ones).
    expect(find.byKey(multiInstallKey), findsOneWidget);
    expect(find.byKey(apkInstallKey), findsNothing);
    expect(find.byKey(webInstallKey), findsNothing);

    await tester.tap(find.byKey(multiInstallKey));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('install-target-picker')), findsOneWidget);
    expect(find.byKey(const ValueKey('install-target-android')), findsOneWidget);
    expect(find.byKey(const ValueKey('install-target-web')), findsOneWidget);
  });

  testWidgets('both installable, web already deployed → Open + a remaining '
      'Install (no picker, straight to Android)', (tester) async {
    await _pump(
      tester,
      apk: _apkInstallable,
      web: _webInstallable,
      extra: [
        webInstalledUrlProvider(_kAppName)
            .overrideWith((ref) => 'https://mysite.jeltechsolutions.com'),
      ],
    );
    // Web is live → its Open shows; Android still needs installing → the
    // generic Install remains (only one target left).
    expect(find.byKey(webOpenKey), findsOneWidget);
    expect(find.byKey(multiInstallKey), findsOneWidget);

    // Only Android remains → tapping goes straight into the APK flow (no target
    // picker). It will try to open the APK build sheet; just assert no picker.
    await tester.tap(find.byKey(multiInstallKey));
    await tester.pump();
    expect(find.byKey(const ValueKey('install-target-picker')), findsNothing);

    // Tear down so the build sheet's timer doesn't outlive the test.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('a web monorepo offers a candidate picker on Install',
      (tester) async {
    await _pump(
      tester,
      apk: const ApkDetectResult.notInstallable('not android'),
      web: const WebDetectResult(
        installable: true,
        kind: 'vite',
        moduleDir: 'apps/web',
        slugSuggestion: 'mysite',
        candidates: [
          WebCandidate(kind: 'vite', moduleDir: 'apps/web'),
          WebCandidate(kind: 'static', moduleDir: 'sites/docs'),
        ],
      ),
    );
    await tester.tap(find.byKey(webInstallKey));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('web-candidate-picker')), findsOneWidget);
    expect(find.text('apps/web'), findsOneWidget);
    expect(find.text('sites/docs'), findsOneWidget);
  });
}
