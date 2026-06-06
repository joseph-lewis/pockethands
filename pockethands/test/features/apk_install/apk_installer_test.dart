// T-IA5 — the Dart-side `ApkInstaller` channel wrapper (GoCode Build & Install
// APK Sub-PRD §3.4) correctly marshals to/from the native `gocode/apk_install`
// MethodChannel. We mock the platform channel (no real Android needed) and
// assert the method names, argument shapes, return marshalling, and error
// translation that the native `MainActivity.kt` handler agrees on.
//
// The on-emulator round-trip (push a signed APK → installApk → isInstalled →
// openApp, plus `adb install -r`) is the T-IA5 "Verify (full, emulator)" step;
// it needs a live device and is exercised in the E2E pass. These unit tests
// lock the contract so the native + Dart sides can't silently drift.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_installer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('gocode/apk_install');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> log;
  late ApkInstaller installer;

  // Each test installs a handler that records the call and returns the value
  // the native side would. `respond` lets a test override the return per method.
  void install(Object? Function(MethodCall call) respond) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      log.add(call);
      return respond(call);
    });
  }

  setUp(() {
    log = <MethodCall>[];
    installer = MethodChannelApkInstaller();
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  group('canInstall', () {
    test('returns the native boolean', () async {
      install((_) => true);
      expect(await installer.canInstall(), isTrue);
      expect(log.single.method, 'canInstall');
    });

    test('null from native is treated as false', () async {
      install((_) => null);
      expect(await installer.canInstall(), isFalse);
    });
  });

  test('requestInstallPermission invokes the channel', () async {
    install((_) => null);
    await installer.requestInstallPermission();
    expect(log.single.method, 'requestInstallPermission');
  });

  group('installApk', () {
    test('passes the path and returns the launch result', () async {
      install((_) => true);
      final ok = await installer.installApk('/data/app/files/apk_install/x.apk');
      expect(ok, isTrue);
      expect(log.single.method, 'installApk');
      expect(
        (log.single.arguments as Map)['path'],
        '/data/app/files/apk_install/x.apk',
      );
    });

    test('translates a PlatformException into ApkInstallException', () async {
      install((_) => throw PlatformException(
            code: 'not_found',
            message: 'APK file does not exist',
          ));
      expect(
        () => installer.installApk('/missing.apk'),
        throwsA(isA<ApkInstallException>()
            .having((e) => e.code, 'code', 'not_found')),
      );
    });
  });

  group('isInstalled', () {
    test('passes packageId and returns true', () async {
      install((_) => true);
      expect(await installer.isInstalled('com.example.app'), isTrue);
      expect(log.single.method, 'isInstalled');
      expect((log.single.arguments as Map)['packageId'], 'com.example.app');
    });

    test('returns false when native reports not installed', () async {
      install((_) => false);
      expect(await installer.isInstalled('com.example.app'), isFalse);
    });
  });

  group('getInstalledVersion', () {
    test('marshals the version map', () async {
      install((_) => <Object?, Object?>{
            'versionName': '1.2.3',
            'versionCode': 42,
          });
      final v = await installer.getInstalledVersion('com.example.app');
      expect(v, const InstalledVersion(versionName: '1.2.3', versionCode: 42));
    });

    test('returns null when the package is not installed', () async {
      install((_) => null);
      expect(await installer.getInstalledVersion('com.example.app'), isNull);
    });

    test('coerces a num versionCode (Kotlin Long) to int', () async {
      install((_) => <Object?, Object?>{
            'versionName': '2.0',
            'versionCode': 1000000000,
          });
      final v = await installer.getInstalledVersion('com.example.app');
      expect(v!.versionCode, 1000000000);
    });
  });

  group('openApp', () {
    test('returns true when a launch intent exists', () async {
      install((_) => true);
      expect(await installer.openApp('com.example.app'), isTrue);
      expect(log.single.method, 'openApp');
      expect((log.single.arguments as Map)['packageId'], 'com.example.app');
    });

    test('returns false when there is no launcher entry', () async {
      install((_) => false);
      expect(await installer.openApp('com.example.app'), isFalse);
    });
  });
}
