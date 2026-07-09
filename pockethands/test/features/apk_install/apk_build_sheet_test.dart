// I4 — widget test for [ApkBuildSheet], the "Install (APK)" live build sheet
// (GoCode Build & Install APK Sub-PRD §2 / §3.5, T-IA6). This is the
// code-verifiable slice of I4 ("APK build & install; crash watcher active") —
// the live on-device leg is a human/Marionette follow-up. Here we drive the
// full happy path (start build → SSE stages → download → native install →
// success card) plus the classified-failure path, using fakes so no live
// server or device is required.
//
// IMPORTANT (guardrails): the sheet runs a `Timer.periodic(1s)` elapsed-time
// ticker that never lets `pumpAndSettle()` converge. So we ONLY use bounded
// `pump()` loops, never `pumpAndSettle()`.

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_build_service.dart';
import 'package:pockethands/features/apk_install/apk_build_sheet.dart';
import 'package:pockethands/features/apk_install/apk_installer.dart';

/// An [ApkBuildService] whose `streamBuild()` replays a scripted list of
/// events, whose `downloadApk()` resolves to a fake temp file, and whose
/// `startBuild()` returns a canned build id.
class _FakeApkBuildService extends ApkBuildService {
  _FakeApkBuildService(this._events, {this.terminalResult})
      : super(dio: Dio());

  final List<ApkBuildEvent> _events;
  final ApkBuildResult? terminalResult;
  bool startBuildCalled = false;
  bool downloadCalled = false;

  @override
  Future<String> startBuild({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
    String? moduleDir,
  }) async {
    startBuildCalled = true;
    return 'build-xyz';
  }

  @override
  Stream<ApkBuildEvent> streamBuild({
    required String baseUrl,
    required String buildId,
  }) async* {
    for (final ev in _events) {
      yield ev;
    }
  }

  @override
  Future<ApkBuildResult> getResult({
    required String baseUrl,
    required String buildId,
  }) async {
    return terminalResult ??
        const ApkBuildResult(buildId: 'build-xyz', status: ApkBuildStage.error);
  }

  @override
  Future<File> downloadApk({
    required String baseUrl,
    required String buildId,
    required String apkUrl,
    String? expectedSha256,
    int? expectedSize,
    void Function(int received, int total)? onProgress,
  }) async {
    downloadCalled = true;
    onProgress?.call(100, 100);
    // A temp file path is all the sheet needs — the native installer is faked.
    final f = File(
        '${Directory.systemTemp.path}/apk_build_sheet_test_${DateTime.now().microsecondsSinceEpoch}.apk');
    await f.writeAsBytes(const <int>[0]);
    return f;
  }
}

/// An [ApkInstaller] that reports permission granted and a launched install.
class _FakeApkInstaller extends ApkInstaller {
  bool installCalled = false;

  @override
  Future<bool> canInstall() async => true;

  @override
  Future<void> requestInstallPermission() async {}

  @override
  Future<bool> installApk(String path) async {
    installCalled = true;
    return true;
  }

  @override
  Future<bool> isInstalled(String packageId) async => true;

  @override
  Future<InstalledVersion?> getInstalledVersion(String packageId) async => null;

  @override
  Future<bool> openApp(String packageId) async => true;
}

/// Pump the sheet a bounded number of frames (never `pumpAndSettle` — the
/// elapsed-time ticker never converges). Wrapped in `runAsync` because the
/// fake `downloadApk` does real `dart:io` file writes, which won't resolve
/// inside the fake-async widget test zone otherwise.
Future<void> _settle(WidgetTester tester, {int frames = 12}) async {
  await tester.runAsync(() async {
    for (var i = 0; i < frames; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 100));
    }
  });
}

Widget _host({
  required _FakeApkBuildService service,
  required _FakeApkInstaller installer,
}) {
  return ProviderScope(
    overrides: [
      apkBuildServiceProvider.overrideWithValue(service),
      apkInstallerProvider.overrideWithValue(installer),
    ],
    child: const MaterialApp(
      home: Scaffold(
        body: ApkBuildSheet(
          repo: 'octocat/hello',
          gitProvider: 'github',
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('happy path: build → download → install → success card',
      (tester) async {
    final okResult = const ApkBuildResult(
      buildId: 'build-xyz',
      status: ApkBuildStage.ok,
      versionName: '1.2.3',
      versionCode: 42,
      sha256: 'abc',
      size: 100,
      apkUrl: '/api/v1/apk/build/build-xyz/apk',
    );
    final service = _FakeApkBuildService(
      [
        ApkBuildEvent(
            name: ApkBuildStage.cloning,
            data: const {'stage': ApkBuildStage.cloning}),
        ApkBuildEvent(
            name: ApkBuildStage.building,
            data: const {'stage': ApkBuildStage.building}),
        ApkBuildEvent(
          name: ApkBuildStage.ok,
          data: const {
            'status': ApkBuildStage.ok,
            'buildId': 'build-xyz',
            'versionName': '1.2.3',
            'versionCode': 42,
            'sha256': 'abc',
            'size': 100,
            'apkUrl': '/api/v1/apk/build/build-xyz/apk',
          },
        ),
      ],
      terminalResult: okResult,
    );
    final installer = _FakeApkInstaller();

    await tester.pumpWidget(_host(service: service, installer: installer));
    await _settle(tester);

    expect(service.startBuildCalled, isTrue);
    expect(service.downloadCalled, isTrue);
    expect(installer.installCalled, isTrue);
    expect(find.byKey(const ValueKey('apk-build-success')), findsOneWidget);
    expect(find.byKey(const ValueKey('apk-build-done-button')), findsOneWidget);
    expect(find.textContaining('Version 1.2.3'), findsOneWidget);
  });

  testWidgets('classified failure: error event lands on the failure card',
      (tester) async {
    final errResult = const ApkBuildResult(
      buildId: 'build-xyz',
      status: ApkBuildStage.error,
      errorStage: ApkBuildStage.building,
      errorReason: 'gradle blew up',
      classified: {'hint': 'Fix your build.gradle'},
    );
    final service = _FakeApkBuildService(
      [
        ApkBuildEvent(
          name: ApkBuildStage.error,
          data: const {
            'status': ApkBuildStage.error,
            'buildId': 'build-xyz',
            'errorStage': ApkBuildStage.building,
            'errorReason': 'gradle blew up',
            'classified': {'hint': 'Fix your build.gradle'},
          },
        ),
      ],
      terminalResult: errResult,
    );
    final installer = _FakeApkInstaller();

    await tester.pumpWidget(_host(service: service, installer: installer));
    await _settle(tester);

    expect(installer.installCalled, isFalse);
    expect(find.byKey(const ValueKey('apk-build-failure')), findsOneWidget);
    expect(find.byKey(const ValueKey('apk-build-close-button')), findsOneWidget);
    expect(find.textContaining('Fix your build.gradle'), findsOneWidget);
  });
}
