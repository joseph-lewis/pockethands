// T-RC3 — the Dart-side `ApkCrashWatcher` + provider state (GoCode Post-Install
// Runtime-Crash Self-Heal Sub-PRD §3.2/§3.4). Drives the watcher against a fake
// crash channel + fake installer (no emulator) and asserts the arm-before-launch
// ordering, that a fatal surfaces via the provider, that window-expiry disposes
// and tears down the native reader, and that an app-resume re-polls. The native
// round-trip (real `logcat` capture on `emulator-5554`) is the deferred E2E in
// T-RC6; these tests lock the Dart contract so native + Dart can't drift.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_crash.dart';
import 'package:pockethands/features/apk_install/apk_crash_watcher.dart';
import 'package:pockethands/features/apk_install/apk_installer.dart';

/// Records calls into a shared ordered log so tests can assert arm-before-launch.
class _FakeInstaller implements ApkInstaller {
  _FakeInstaller(this.log, {this.openResult = true});

  final List<String> log;
  final bool openResult;

  @override
  Future<bool> openApp(String packageId) async {
    log.add('openApp:$packageId');
    return openResult;
  }

  // Unused by the watcher — fail loudly if a test path touches them.
  @override
  Future<bool> canInstall() => throw UnimplementedError();
  @override
  Future<void> requestInstallPermission() => throw UnimplementedError();
  @override
  Future<bool> installApk(String path) => throw UnimplementedError();
  @override
  Future<bool> isInstalled(String packageId) => throw UnimplementedError();
  @override
  Future<InstalledVersion?> getInstalledVersion(String packageId) =>
      throw UnimplementedError();
}

class _FakeCrashChannel implements ApkCrashChannel {
  _FakeCrashChannel(this.log, {this.report});

  final List<String> log;

  /// The report `getLastCrash` returns; mutable so a test can change it between
  /// polls (e.g. none → detected).
  ApkCrashReport? report;
  int getLastCrashCalls = 0;

  @override
  Future<void> startCrashWatch(String packageId,
      {Duration window = kApkCrashWatchWindow}) async {
    log.add('startCrashWatch:$packageId:${window.inMilliseconds}');
  }

  @override
  Future<void> stopCrashWatch() async {
    log.add('stopCrashWatch');
  }

  @override
  Future<ApkCrashReport?> getLastCrash() async {
    getLastCrashCalls++;
    log.add('getLastCrash');
    return report;
  }
}

ApkCrashReport _detected(String pkg) => ApkCrashReport(
      packageId: pkg,
      availability: ApkCrashAvailability.detected,
      capturedAt: DateTime(2026, 6, 6),
      crashKind: ApkCrashKind.fatalException,
      exceptionClass: 'java.lang.IllegalStateException',
      topFrames: const ['at com.example.app.MainActivity.onCreate(MainActivity.kt:42)'],
      fileLine: 'MainActivity.kt:42',
      logTail: 'FATAL EXCEPTION: main',
      pid: 1234,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('armAndLaunch', () {
    test('arms the native watch BEFORE launching (PRD §3.2)', () async {
      final log = <String>[];
      final watcher = ApkCrashWatcher(
        installer: _FakeInstaller(log),
        channel: _FakeCrashChannel(log),
        window: const Duration(seconds: 8),
      );

      final launched = await watcher.armAndLaunch('com.example.app');

      expect(launched, isTrue);
      expect(log, [
        'startCrashWatch:com.example.app:8000',
        'openApp:com.example.app',
      ]);
      expect(watcher.isArmed, isTrue);
      expect(watcher.watchedPackageId, 'com.example.app');
      await watcher.dispose();
    });

    test('returns false when the package has no launcher entry', () async {
      final log = <String>[];
      final watcher = ApkCrashWatcher(
        installer: _FakeInstaller(log, openResult: false),
        channel: _FakeCrashChannel(log),
      );
      expect(await watcher.armAndLaunch('com.example.app'), isFalse);
      await watcher.dispose();
    });

    test('throws if reused after dispose', () async {
      final log = <String>[];
      final watcher = ApkCrashWatcher(
        installer: _FakeInstaller(log),
        channel: _FakeCrashChannel(log),
      );
      await watcher.dispose();
      expect(
        () => watcher.armAndLaunch('com.example.app'),
        throwsStateError,
      );
    });
  });

  group('poll', () {
    test('surfaces a detected fatal via the apkLastCrashProvider', () async {
      final log = <String>[];
      final channel = _FakeCrashChannel(log, report: _detected('com.example.app'));
      final container = ProviderContainer();
      addTearDown(container.dispose);

      const key = ApkCrashKey(repo: 'me/app', packageId: 'com.example.app');
      final watcher = ApkCrashWatcher(
        installer: _FakeInstaller(log),
        channel: channel,
        onReport: (report) =>
            container.read(apkLastCrashProvider(key).notifier).record(report),
      );

      await watcher.armAndLaunch('com.example.app');
      final report = await watcher.poll();

      expect(report, isNotNull);
      final stored = container.read(apkLastCrashProvider(key));
      expect(stored, isNotNull);
      expect(stored!.availability, ApkCrashAvailability.detected);
      expect(stored.exceptionClass, 'java.lang.IllegalStateException');
      expect(classifyApkCrash(stored).aiFixable, isTrue);
      await watcher.dispose();
    });

    test('a none report does NOT fire onReport (no false alarm)', () async {
      final log = <String>[];
      final channel = _FakeCrashChannel(
        log,
        report: ApkCrashReport.none(
          packageId: 'com.example.app',
          capturedAt: DateTime(2026, 6, 6),
        ),
      );
      var fired = false;
      final watcher = ApkCrashWatcher(
        installer: _FakeInstaller(log),
        channel: channel,
        onReport: (_) => fired = true,
      );

      await watcher.armAndLaunch('com.example.app');
      final report = await watcher.poll();

      expect(report, isNotNull);
      expect(report!.availability, ApkCrashAvailability.none);
      expect(fired, isFalse);
      await watcher.dispose();
    });

    test('an unavailable report DOES fire onReport (soft path)', () async {
      final log = <String>[];
      final channel = _FakeCrashChannel(
        log,
        report: ApkCrashReport.unavailable(
          packageId: 'com.example.app',
          capturedAt: DateTime(2026, 6, 6),
        ),
      );
      var fired = false;
      final watcher = ApkCrashWatcher(
        installer: _FakeInstaller(log),
        channel: channel,
        onReport: (_) => fired = true,
      );

      await watcher.armAndLaunch('com.example.app');
      await watcher.poll();
      expect(fired, isTrue);
      await watcher.dispose();
    });

    test('returns null and does not poll when not armed', () async {
      final log = <String>[];
      final channel = _FakeCrashChannel(log);
      final watcher = ApkCrashWatcher(
        installer: _FakeInstaller(log),
        channel: channel,
      );
      expect(await watcher.poll(), isNull);
      expect(channel.getLastCrashCalls, 0);
    });
  });

  group('window expiry', () {
    test('disposes and calls stopCrashWatch at the window end', () async {
      final log = <String>[];
      final watcher = ApkCrashWatcher(
        installer: _FakeInstaller(log),
        channel: _FakeCrashChannel(log),
        window: const Duration(milliseconds: 30),
      );

      await watcher.armAndLaunch('com.example.app');
      expect(watcher.isArmed, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 90));

      expect(watcher.isArmed, isFalse);
      expect(log, contains('stopCrashWatch'));
    });
  });

  group('resume re-polls', () {
    test('didChangeAppLifecycleState(resumed) re-polls native', () async {
      final log = <String>[];
      final channel = _FakeCrashChannel(log);
      final watcher = ApkCrashWatcher(
        installer: _FakeInstaller(log),
        channel: channel,
        window: const Duration(seconds: 8),
      );

      await watcher.armAndLaunch('com.example.app');
      final before = channel.getLastCrashCalls;

      watcher.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);

      expect(channel.getLastCrashCalls, before + 1);

      // A non-resumed state must NOT poll.
      watcher.didChangeAppLifecycleState(AppLifecycleState.paused);
      await Future<void>.delayed(Duration.zero);
      expect(channel.getLastCrashCalls, before + 1);
      await watcher.dispose();
    });
  });

  group('dispose', () {
    test('is idempotent and stops the native reader once', () async {
      final log = <String>[];
      final watcher = ApkCrashWatcher(
        installer: _FakeInstaller(log),
        channel: _FakeCrashChannel(log),
      );
      await watcher.armAndLaunch('com.example.app');
      await watcher.dispose();
      await watcher.dispose();
      expect(log.where((c) => c == 'stopCrashWatch').length, 1);
    });
  });

  group('apkCrashReportFromMap', () {
    test('deserializes a detected native map (matches MainActivity.kt shape)',
        () {
      final report = apkCrashReportFromMap(<String, Object?>{
        'packageId': 'com.example.app',
        'availability': 'detected',
        'capturedAt': 1749200000000,
        'crashKind': 'fatalException',
        'exceptionClass': 'java.lang.IllegalStateException',
        'topFrames': <Object?>[
          'at com.example.app.MainActivity.onCreate(MainActivity.kt:42)',
          'at android.app.Activity.performCreate(Activity.java:1)',
        ],
        'fileLine': 'MainActivity.kt:42',
        'logTail': 'FATAL EXCEPTION: main',
        'pid': 1234,
      });

      expect(report.packageId, 'com.example.app');
      expect(report.availability, ApkCrashAvailability.detected);
      expect(report.crashKind, ApkCrashKind.fatalException);
      expect(report.exceptionClass, 'java.lang.IllegalStateException');
      expect(report.topFrames.length, 2);
      expect(report.fileLine, 'MainActivity.kt:42');
      expect(report.pid, 1234);
      expect(report.isDetectedFatal, isTrue);
      expect(report.capturedAt,
          DateTime.fromMillisecondsSinceEpoch(1749200000000));
    });

    test('deserializes a none map', () {
      final report = apkCrashReportFromMap(<String, Object?>{
        'packageId': 'com.example.app',
        'availability': 'none',
        'capturedAt': 1749200000000,
        'crashKind': null,
        'exceptionClass': null,
        'topFrames': <Object?>[],
        'fileLine': null,
        'logTail': '',
        'pid': null,
      });
      expect(report.availability, ApkCrashAvailability.none);
      expect(report.crashKind, isNull);
      expect(report.topFrames, isEmpty);
      expect(report.isDetectedFatal, isFalse);
    });

    test('deserializes an unavailable map and coerces a num pid', () {
      final report = apkCrashReportFromMap(<String, Object?>{
        'packageId': 'com.example.app',
        'availability': 'unavailable',
        'capturedAt': 1749200000000.0,
        'crashKind': null,
        'exceptionClass': null,
        'topFrames': null,
        'fileLine': null,
        'logTail': 'logcat unavailable: denied',
        'pid': null,
      });
      expect(report.availability, ApkCrashAvailability.unavailable);
      expect(report.logTail, 'logcat unavailable: denied');
      expect(report.topFrames, isEmpty);
    });
  });

  group('MethodChannelApkCrashChannel', () {
    const channel = MethodChannel('gocode/apk_install');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;

    void install(Object? Function(MethodCall call) respond) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return respond(call);
      });
    }

    setUp(() => calls = <MethodCall>[]);
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('startCrashWatch passes packageId + windowMs', () async {
      install((_) => null);
      final c = MethodChannelApkCrashChannel();
      await c.startCrashWatch('com.example.app',
          window: const Duration(seconds: 5));
      expect(calls.single.method, 'startCrashWatch');
      final args = calls.single.arguments as Map;
      expect(args['packageId'], 'com.example.app');
      expect(args['windowMs'], 5000);
    });

    test('getLastCrash deserializes the native map', () async {
      install((_) => <Object?, Object?>{
            'packageId': 'com.example.app',
            'availability': 'detected',
            'capturedAt': 1749200000000,
            'crashKind': 'nativeSignal',
            'exceptionClass': 'signal 11 (SIGSEGV)',
            'topFrames': <Object?>['#00 pc 0000 libfoo.so'],
            'fileLine': null,
            'logTail': 'Fatal signal 11',
            'pid': 999,
          });
      final c = MethodChannelApkCrashChannel();
      final report = await c.getLastCrash();
      expect(report, isNotNull);
      expect(report!.crashKind, ApkCrashKind.nativeSignal);
      expect(report.exceptionClass, 'signal 11 (SIGSEGV)');
      expect(report.pid, 999);
    });

    test('getLastCrash returns null when native returns null', () async {
      install((_) => null);
      final c = MethodChannelApkCrashChannel();
      expect(await c.getLastCrash(), isNull);
    });

    test('translates a PlatformException into ApkInstallException', () async {
      install((_) => throw PlatformException(code: 'boom', message: 'nope'));
      final c = MethodChannelApkCrashChannel();
      expect(
        () => c.stopCrashWatch(),
        throwsA(isA<ApkInstallException>()
            .having((e) => e.code, 'code', 'boom')),
      );
    });
  });
}
