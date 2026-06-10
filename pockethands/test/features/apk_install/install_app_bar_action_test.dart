// T-IA6 — the `InstallAppBarAction` is the SOLID install gate's UI (GoCode
// Build & Install APK Sub-PRD §3.2 / §3.5). These widget tests lock its state
// machine with fakes (no live server/device):
//   - hidden when the repo isn't installable (no false button — the SOLID ask),
//   - "Install" when installable and not yet installed,
//   - "Open" when the resolved package is already installed (and Open launches),
//   - a "which app?" picker for a real multi-app monorepo.
// The full build→download→install happy path is exercised by the service unit
// tests + the emulator E2E pass; here we keep the UI flow timer-free and stable.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_crash.dart';
import 'package:pockethands/features/apk_install/apk_crash_watcher.dart';
import 'package:pockethands/features/apk_install/apk_detect_service.dart';
import 'package:pockethands/features/apk_install/apk_installer.dart';
import 'package:pockethands/features/apk_install/detect_cache_store.dart';
import 'package:pockethands/features/apk_install/install_app_bar_action.dart';
import 'package:pockethands/features/web_install/web_detect_service.dart';

class _FakeDetectService implements ApkDetectService {
  _FakeDetectService(this.result);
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

/// A web detect that always reports NOT installable, so these APK-only tests
/// hit the single-target Android path (the original gate, T-W7 keeps it intact).
class _FakeWebDetectService implements WebDetectService {
  @override
  Future<WebDetectResult> detect({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
  }) async =>
      const WebDetectResult.notInstallable('not web');
}

class _FakeInstaller implements ApkInstaller {
  _FakeInstaller({this.installed = false});
  final bool installed;
  bool openCalled = false;

  @override
  Future<bool> canInstall() async => true;
  @override
  Future<void> requestInstallPermission() async {}
  @override
  Future<bool> installApk(String path) async => true;
  @override
  Future<bool> isInstalled(String packageId) async => installed;
  @override
  Future<InstalledVersion?> getInstalledVersion(String packageId) async => null;
  @override
  Future<bool> openApp(String packageId) async {
    openCalled = true;
    return true;
  }
}

/// No-op crash channel so the arm-before-launch path on Open (T-RC4) is
/// deterministic in widget tests — never confirms a crash and never leaves a
/// live native reader.
class _FakeCrashChannel implements ApkCrashChannel {
  @override
  Future<void> startCrashWatch(String packageId,
      {Duration window = kApkCrashWatchWindow}) async {}
  @override
  Future<void> stopCrashWatch() async {}
  @override
  Future<ApkCrashReport?> getLastCrash() async => null;
}

Future<void> _pump(
  WidgetTester tester, {
  required ApkDetectResult detect,
  _FakeInstaller? installer,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        apkDetectServiceProvider
            .overrideWithValue(_FakeDetectService(detect)),
        webDetectServiceProvider
            .overrideWithValue(_FakeWebDetectService()),
        apkInstallerProvider
            .overrideWithValue(installer ?? _FakeInstaller()),
        apkCrashChannelProvider.overrideWithValue(_FakeCrashChannel()),
        detectCacheStoreProvider
            .overrideWithValue(InMemoryDetectCacheStore()),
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
        title: const Text('me/app'),
        actions: const [
          InstallAppBarAction(fullName: 'me/app', gitProvider: 'github'),
        ],
      );
}

void main() {
  final installKey = const ValueKey('apk-install-button');
  final openKey = const ValueKey('apk-open-button');

  testWidgets('renders nothing when the repo is not installable',
      (tester) async {
    await _pump(
      tester,
      detect: const ApkDetectResult.notInstallable('Not an Android app.'),
    );
    expect(find.byKey(installKey), findsNothing);
    expect(find.byKey(openKey), findsNothing);
  });

  testWidgets('shows Install when installable but not installed',
      (tester) async {
    await _pump(
      tester,
      detect: const ApkDetectResult(
        installable: true,
        kind: 'flutter',
        moduleDir: '',
        packageId: 'com.example.app',
        candidates: [
          ApkCandidate(kind: 'flutter', moduleDir: '', packageId: 'com.example.app'),
        ],
      ),
      installer: _FakeInstaller(installed: false),
    );
    expect(find.byKey(installKey), findsOneWidget);
    expect(find.byKey(openKey), findsNothing);
  });

  testWidgets('shows Install when packageId is unknown', (tester) async {
    await _pump(
      tester,
      detect: const ApkDetectResult(
        installable: true,
        kind: 'gradle',
        moduleDir: 'app',
      ),
    );
    expect(find.byKey(installKey), findsOneWidget);
  });

  testWidgets('shows Open and launches when already installed', (tester) async {
    final installer = _FakeInstaller(installed: true);
    await _pump(
      tester,
      detect: const ApkDetectResult(
        installable: true,
        kind: 'flutter',
        moduleDir: '',
        packageId: 'com.example.app',
        candidates: [
          ApkCandidate(kind: 'flutter', moduleDir: '', packageId: 'com.example.app'),
        ],
      ),
      installer: installer,
    );
    expect(find.byKey(openKey), findsOneWidget);
    expect(find.byKey(installKey), findsNothing);

    await tester.tap(find.byKey(openKey));
    await tester.pumpAndSettle();
    expect(installer.openCalled, isTrue);

    // Open now arms a crash watcher (arm-before-launch, T-RC4). Dispose the
    // tree so the watcher's window timer is cancelled (no pending timer at
    // teardown).
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('multi-app monorepo offers a picker on Install', (tester) async {
    await _pump(
      tester,
      detect: const ApkDetectResult(
        installable: true,
        kind: 'flutter',
        moduleDir: 'apps/mobile',
        packageId: 'com.example.mobile',
        candidates: [
          ApkCandidate(kind: 'flutter', moduleDir: 'apps/mobile'),
          ApkCandidate(kind: 'gradle', moduleDir: 'apps/native'),
        ],
      ),
    );
    await tester.tap(find.byKey(installKey));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('apk-candidate-picker')), findsOneWidget);
    expect(find.text('apps/mobile'), findsOneWidget);
    expect(find.text('apps/native'), findsOneWidget);
  });
}
