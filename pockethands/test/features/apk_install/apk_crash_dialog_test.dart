// T-RC4 — the runtime-crash "Send to AI" surface (GoCode Post-Install
// Runtime-Crash Self-Heal Sub-PRD §3.4/§3.5). These widget tests lock the
// dialog's contract (renders the exception class + log tail; soft copy for the
// unavailable case; both buttons resolve), and the "crashed — fix?" chip's
// visibility (shows only when a crash is recorded for the installed package,
// and clears when the provider is cleared on a new install). The full
// Open→crash→dialog→Send-to-AI loop on a real emulator is the deferred E2E step
// (T-RC6).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_crash.dart';
import 'package:pockethands/features/apk_install/apk_crash_dialog.dart';
import 'package:pockethands/features/apk_install/apk_crash_watcher.dart';
import 'package:pockethands/features/apk_install/apk_build_service.dart';
import 'package:pockethands/features/apk_install/apk_detect_service.dart';
import 'package:pockethands/features/apk_install/apk_installer.dart';
import 'package:pockethands/features/apk_install/install_app_bar_action.dart';
import 'package:pockethands/features/web_install/web_detect_service.dart';

ApkCrashReport _detected({
  String packageId = 'com.example.app',
  String exceptionClass = 'java.lang.IllegalStateException',
  List<String> frames = const ['at com.example.app.MainActivity.onCreate(MainActivity.kt:42)'],
  String logTail = 'FATAL EXCEPTION: main\njava.lang.IllegalStateException: boom',
}) {
  return ApkCrashReport(
    packageId: packageId,
    availability: ApkCrashAvailability.detected,
    capturedAt: DateTime.fromMillisecondsSinceEpoch(0),
    crashKind: ApkCrashKind.fatalException,
    exceptionClass: exceptionClass,
    topFrames: frames,
    fileLine: 'MainActivity.kt:42',
    logTail: logTail,
    pid: 1234,
  );
}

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

class _FakeInstaller implements ApkInstaller {
  @override
  Future<bool> canInstall() async => true;
  @override
  Future<void> requestInstallPermission() async {}
  @override
  Future<bool> installApk(String path) async => true;
  @override
  Future<bool> isInstalled(String packageId) async => true;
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

void main() {
  group('ApkCrashDialog', () {
    testWidgets('renders the exception class and the log tail', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ApkCrashDialog(crash: _detected())),
        ),
      );
      expect(find.byKey(const ValueKey('apk-crash-dialog')), findsOneWidget);
      expect(find.textContaining('IllegalStateException'), findsWidgets);
      expect(find.textContaining('FATAL EXCEPTION'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('apk-crash-send-to-ai-button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('apk-crash-close-button')),
        findsOneWidget,
      );
    });

    testWidgets('renders the soft copy for an unavailable (unconfirmed) crash',
        (tester) async {
      final crash = ApkCrashReport.unavailable(
        packageId: 'com.example.app',
        capturedAt: DateTime.fromMillisecondsSinceEpoch(0),
      );
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: ApkCrashDialog(crash: crash))),
      );
      expect(find.textContaining("couldn't read the crash log"), findsOneWidget);
      // Still offers Send to AI (the user asserting it crashed is enough).
      expect(
        find.byKey(const ValueKey('apk-crash-send-to-ai-button')),
        findsOneWidget,
      );
    });

    Future<bool?> pumpAndChoose(
      WidgetTester tester, {
      required ApkCrashReport crash,
      required Key tapKey,
    }) async {
      bool? choice;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  choice = await showApkCrashDialog(context, crash: crash);
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(tapKey));
      await tester.pumpAndSettle();
      return choice;
    }

    testWidgets('Send to AI resolves true', (tester) async {
      final choice = await pumpAndChoose(
        tester,
        crash: _detected(),
        tapKey: const ValueKey('apk-crash-send-to-ai-button'),
      );
      expect(choice, isTrue);
    });

    testWidgets('Close resolves false', (tester) async {
      final choice = await pumpAndChoose(
        tester,
        crash: _detected(),
        tapKey: const ValueKey('apk-crash-close-button'),
      );
      expect(choice, isFalse);
    });
  });

  group('buildApkCrashSeed (right repo + REBUILD framing)', () {
    test('stages the crash signature for the right repo and says rebuild', () {
      final seed = buildApkCrashSeed(
        repo: 'me/app',
        gitProvider: 'github',
        ref: 'main',
        crash: _detected(),
      );
      expect(seed, contains('me/app (github)'));
      expect(seed, contains('IllegalStateException'));
      expect(seed, contains('MainActivity.kt:42'));
      expect(seed.toLowerCase(), contains('rebuild'));
    });
  });

  group('crash chip visibility (InstallAppBarAction)', () {
    final chipKey = const ValueKey('apk-crash-chip');
    final openKey = const ValueKey('apk-open-button');
    const pkg = 'com.example.app';
    const detect = ApkDetectResult(
      installable: true,
      kind: 'flutter',
      moduleDir: '',
      packageId: pkg,
      candidates: [
        ApkCandidate(kind: 'flutter', moduleDir: '', packageId: pkg),
      ],
    );
    final crashKey = const ApkCrashKey(repo: 'me/app', packageId: pkg);

    Future<ProviderContainer> pump(
      WidgetTester tester, {
      bool seedCrash = false,
    }) async {
      final container = ProviderContainer(
        overrides: [
          apkDetectServiceProvider
              .overrideWithValue(_FakeDetectService(detect)),
          apkDetectProvider(
            const ApkDetectQuery(repo: 'me/app', gitProvider: 'github'),
          ).overrideWith((ref) async => detect),
          webDetectProvider(
            const WebDetectQuery(repo: 'me/app', gitProvider: 'github'),
          ).overrideWith(
            (ref) async => const WebDetectResult.notInstallable('android only'),
          ),
          apkInstallerProvider.overrideWithValue(_FakeInstaller()),
          apkInstalledProvider(pkg).overrideWith((ref) async => true),
          apkCrashChannelProvider.overrideWithValue(_FakeCrashChannel()),
        ],
      );
      if (seedCrash) {
        container.read(apkLastCrashProvider(crashKey).notifier).record(_detected());
      }
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(
              appBar: _TestAppBar(),
              body: SizedBox.shrink(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return container;
    }

    testWidgets('no chip when no crash recorded', (tester) async {
      await pump(tester);
      expect(find.byKey(openKey), findsOneWidget);
      expect(find.byKey(chipKey), findsNothing);
    });

    testWidgets('chip shows when a crash is recorded, clears when cleared',
        (tester) async {
      final container = await pump(tester, seedCrash: true);
      expect(find.byKey(chipKey), findsOneWidget);

      // A new install clears the recorded crash → the chip disappears.
      container.read(apkLastCrashProvider(crashKey).notifier).clear();
      await tester.pumpAndSettle();
      expect(find.byKey(chipKey), findsNothing);
      expect(find.byKey(openKey), findsOneWidget);
    });
  });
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
