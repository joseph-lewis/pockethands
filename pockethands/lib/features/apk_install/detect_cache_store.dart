// DetectCacheStore — on-device stale-while-revalidate cache for APK/web detect
// results (T5.3 of the Five-Bug Fix PRD). Backs [apkDetectProvider] and
// [webDetectProvider] so the Install button appears instantly from cache on
// every project open and revalidates in the background, eliminating the flash.
//
// Design mirrors ComposerDraftStore / LastUsedModelStore: a thin abstract
// surface (production = SharedPreferences; tests = in-memory) so the cache
// can be injected and exercised without a real shared_preferences channel.
//
// Cache key schema: `<prefix>.<repo>.<gitProvider>.<ref>`
//   - prefix: 'apk_detect' or 'web_detect'
//   - repo, gitProvider, ref are URL-encoded to avoid collisions with `.`
//
// A cached blob is the JSON-encoded result; it is decoded at read time through
// the result class's own fromJson. A missing or corrupt entry returns null —
// the provider then waits for the live probe.

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apk_detect_service.dart';
import '../web_install/web_detect_service.dart';

// ---------------------------------------------------------------------------
// Cache-key helpers
// ---------------------------------------------------------------------------

/// Build a stable, collision-free SharedPreferences key for an APK detect
/// query. Uses `|` as the separator (URL-safe characters appear in repo paths
/// but `|` does not, so no escaping is needed).
String apkDetectCacheKey(String repo, String gitProvider, String? ref) {
  final r = ref ?? '';
  return 'apk_detect|$repo|$gitProvider|$r';
}

/// Build a stable, collision-free SharedPreferences key for a web detect
/// query.
String webDetectCacheKey(String repo, String gitProvider, String? ref) {
  final r = ref ?? '';
  return 'web_detect|$repo|$gitProvider|$r';
}

// ---------------------------------------------------------------------------
// Abstract surface
// ---------------------------------------------------------------------------

/// Minimal persistence surface so tests can inject an in-memory fake.
abstract class DetectCacheStore {
  /// Return the cached [ApkDetectResult] for [key], or `null` if absent/corrupt.
  Future<ApkDetectResult?> readApk(String key);

  /// Persist [result] under [key].
  Future<void> writeApk(String key, ApkDetectResult result);

  /// Return the cached [WebDetectResult] for [key], or `null` if absent/corrupt.
  Future<WebDetectResult?> readWeb(String key);

  /// Persist [result] under [key].
  Future<void> writeWeb(String key, WebDetectResult result);
}

// ---------------------------------------------------------------------------
// SharedPreferences-backed production store
// ---------------------------------------------------------------------------

/// Production store backed by `shared_preferences`.
class PrefsDetectCacheStore implements DetectCacheStore {
  const PrefsDetectCacheStore();

  @override
  Future<ApkDetectResult?> readApk(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null) return null;
      return ApkDetectResult.fromJson(jsonDecode(raw) as Object);
    } catch (_) {
      return null; // corrupt / unreadable — let the live probe replace it
    }
  }

  @override
  Future<void> writeApk(String key, ApkDetectResult result) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonEncode(result.toJson()));
    } catch (_) {
      // Cache write failures are non-fatal — the live result is already used.
    }
  }

  @override
  Future<WebDetectResult?> readWeb(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null) return null;
      return WebDetectResult.fromJson(jsonDecode(raw) as Object);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeWeb(String key, WebDetectResult result) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonEncode(result.toJson()));
    } catch (_) {}
  }
}

// ---------------------------------------------------------------------------
// In-memory store for widget/unit tests
// ---------------------------------------------------------------------------

/// In-memory store — no real SharedPreferences needed in tests.
class InMemoryDetectCacheStore implements DetectCacheStore {
  final Map<String, String> _data = {};

  @override
  Future<ApkDetectResult?> readApk(String key) async {
    final raw = _data[key];
    if (raw == null) return null;
    try {
      return ApkDetectResult.fromJson(jsonDecode(raw) as Object);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeApk(String key, ApkDetectResult result) async {
    _data[key] = jsonEncode(result.toJson());
  }

  @override
  Future<WebDetectResult?> readWeb(String key) async {
    final raw = _data[key];
    if (raw == null) return null;
    try {
      return WebDetectResult.fromJson(jsonDecode(raw) as Object);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeWeb(String key, WebDetectResult result) async {
    _data[key] = jsonEncode(result.toJson());
  }

  /// Synchronous peek for test assertions.
  String? rawFor(String key) => _data[key];
}

// ---------------------------------------------------------------------------
// Injectable provider
// ---------------------------------------------------------------------------

/// Injectable store provider. Tests override with an [InMemoryDetectCacheStore].
final detectCacheStoreProvider = Provider<DetectCacheStore>(
  (ref) => const PrefsDetectCacheStore(),
);
