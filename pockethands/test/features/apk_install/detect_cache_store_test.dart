// T5.3 — Tests for DetectCacheStore: round-trip equality via InMemoryDetectCacheStore,
// cache key stability, and provider caching integration.
//
// Uses InMemoryDetectCacheStore (no shared_preferences mock needed).

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_detect_service.dart';
import 'package:pockethands/features/apk_install/detect_cache_store.dart';
import 'package:pockethands/features/web_install/web_detect_service.dart';

void main() {
  group('DetectCacheStore — cache key helpers', () {
    test('apkDetectCacheKey is stable and uses | separator', () {
      final key =
          apkDetectCacheKey('owner/repo', 'github', 'main');
      expect(key, 'apk_detect|owner/repo|github|main');
    });

    test('apkDetectCacheKey with null ref uses empty string', () {
      final key = apkDetectCacheKey('owner/repo', 'github', null);
      expect(key, 'apk_detect|owner/repo|github|');
    });

    test('webDetectCacheKey is stable', () {
      final key =
          webDetectCacheKey('owner/repo', 'gitlab', 'dev');
      expect(key, 'web_detect|owner/repo|gitlab|dev');
    });

    test('different repos produce different keys', () {
      final k1 = apkDetectCacheKey('a/repo', 'github', null);
      final k2 = apkDetectCacheKey('b/repo', 'github', null);
      expect(k1, isNot(equals(k2)));
    });
  });

  group('InMemoryDetectCacheStore — APK round-trip', () {
    test('read returns null when cache is empty', () async {
      final store = InMemoryDetectCacheStore();
      expect(await store.readApk('some-key'), isNull);
    });

    test('write then read round-trips a NOT-installable result', () async {
      final store = InMemoryDetectCacheStore();
      const result = ApkDetectResult.notInstallable('test reason');
      await store.writeApk('k', result);
      final loaded = await store.readApk('k');
      expect(loaded, isNotNull);
      expect(loaded!.installable, isFalse);
      expect(loaded.reason, 'test reason');
    });

    test('write then read round-trips a full installable ApkDetectResult', () async {
      final store = InMemoryDetectCacheStore();
      const candidate = ApkCandidate(
        kind: 'flutter',
        moduleDir: 'app',
        packageId: 'com.example.app',
        signalScore: 3.5,
      );
      const result = ApkDetectResult(
        installable: true,
        kind: 'flutter',
        moduleDir: 'app',
        packageId: 'com.example.app',
        candidates: [candidate],
      );
      await store.writeApk('apk-key', result);
      final loaded = await store.readApk('apk-key');
      expect(loaded, isNotNull);
      expect(loaded!.installable, isTrue);
      expect(loaded.kind, 'flutter');
      expect(loaded.moduleDir, 'app');
      expect(loaded.packageId, 'com.example.app');
      expect(loaded.candidates.length, 1);
      expect(loaded.candidates.first.kind, 'flutter');
      expect(loaded.candidates.first.moduleDir, 'app');
      expect(loaded.candidates.first.signalScore, 3.5);
    });

    test('rawFor returns JSON string after write', () async {
      final store = InMemoryDetectCacheStore();
      const result = ApkDetectResult.notInstallable('test');
      await store.writeApk('x', result);
      final raw = store.rawFor('x');
      expect(raw, isNotNull);
      final decoded = jsonDecode(raw!) as Map;
      expect(decoded['installable'], isFalse);
      expect(decoded['reason'], 'test');
    });

    test('different keys are independent', () async {
      final store = InMemoryDetectCacheStore();
      const r1 = ApkDetectResult.notInstallable('r1');
      const r2 = ApkDetectResult(installable: true, kind: 'flutter');
      await store.writeApk('key1', r1);
      await store.writeApk('key2', r2);
      final loaded1 = await store.readApk('key1');
      final loaded2 = await store.readApk('key2');
      expect(loaded1!.installable, isFalse);
      expect(loaded2!.installable, isTrue);
    });
  });

  group('InMemoryDetectCacheStore — Web round-trip', () {
    test('read returns null when cache is empty', () async {
      final store = InMemoryDetectCacheStore();
      expect(await store.readWeb('some-key'), isNull);
    });

    test('write then read round-trips a NOT-installable WebDetectResult', () async {
      final store = InMemoryDetectCacheStore();
      const result = WebDetectResult.notInstallable('web reason');
      await store.writeWeb('k', result);
      final loaded = await store.readWeb('k');
      expect(loaded, isNotNull);
      expect(loaded!.installable, isFalse);
      expect(loaded.reason, 'web reason');
    });

    test('write then read round-trips a full installable WebDetectResult', () async {
      final store = InMemoryDetectCacheStore();
      const candidate = WebCandidate(
        kind: 'vite',
        moduleDir: 'web',
        buildCmd: 'npm run build',
        outputDir: 'dist',
        hostMode: 'static',
        packageManager: 'npm',
        signalScore: 2.0,
      );
      const result = WebDetectResult(
        installable: true,
        kind: 'vite',
        moduleDir: 'web',
        buildCmd: 'npm run build',
        outputDir: 'dist',
        hostMode: 'static',
        packageManager: 'npm',
        slugSuggestion: 'my-app',
        candidates: [candidate],
      );
      await store.writeWeb('web-key', result);
      final loaded = await store.readWeb('web-key');
      expect(loaded, isNotNull);
      expect(loaded!.installable, isTrue);
      expect(loaded.kind, 'vite');
      expect(loaded.buildCmd, 'npm run build');
      expect(loaded.outputDir, 'dist');
      expect(loaded.hostMode, 'static');
      expect(loaded.packageManager, 'npm');
      expect(loaded.slugSuggestion, 'my-app');
      expect(loaded.candidates.length, 1);
      expect(loaded.candidates.first.kind, 'vite');
      expect(loaded.candidates.first.buildCmd, 'npm run build');
    });
  });
}
