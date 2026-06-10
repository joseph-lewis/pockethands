// ApkDetectService — the Flutter client for the SOLID install gate
// (GoCode Build & Install APK Sub-PRD §3.2, T-IA6 consuming the T-IA4 server
// endpoint `GET /api/v1/apk/detect`).
//
// The Install/Open app-bar action on `ProjectDetailScreen` shows ONLY when this
// says a repo is installable (PRD: "err toward hiding"). So every failure mode
// here — auth, network, malformed JSON, a non-2xx — resolves to a
// NOT-installable result rather than throwing, which keeps a broken probe from
// ever surfacing a false Install button. The result is cached server-side per
// (user, repo, ref); the Flutter `FutureProvider.family` below caches it again
// for the lifetime of the screen so the projects list isn't re-probing on every
// rebuild.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/server/server_config.dart';
import 'detect_cache_store.dart';

/// One installable Android app module found in the repo tree (§3.2.2). A
/// monorepo with more than one app returns several of these so the UI can offer
/// a "which app?" picker.
@immutable
class ApkCandidate {
  const ApkCandidate({
    required this.kind,
    required this.moduleDir,
    this.packageId,
    this.signalScore = 0,
  });

  /// `flutter` | `gradle` | `react-native` | `capacitor` (the builder to run).
  final String kind;

  /// Where the app lives in the repo (`''` = repo root). The build runs here.
  final String moduleDir;

  /// The resolved applicationId, when the probe could read it. Drives the
  /// Install↔Open decision (§3.5) before a build has ever run.
  final String? packageId;

  /// The §3.2.2 ranking score (signature strength + language weight).
  final double signalScore;

  /// Human label for the picker — the module dir, or "(repo root)".
  String get label => moduleDir.isEmpty ? '(repo root)' : moduleDir;

  static ApkCandidate? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kind = raw['kind'];
    if (kind is! String || kind.isEmpty) return null;
    final score = raw['signalScore'];
    return ApkCandidate(
      kind: kind,
      moduleDir: (raw['moduleDir'] as String?) ?? '',
      packageId: (raw['packageId'] as String?),
      signalScore: score is num ? score.toDouble() : 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ApkCandidate &&
      other.kind == kind &&
      other.moduleDir == moduleDir &&
      other.packageId == packageId &&
      other.signalScore == signalScore;

  @override
  int get hashCode => Object.hash(kind, moduleDir, packageId, signalScore);

  /// Serialize for the on-device detect cache (T5.3). Mirrors [fromJson] keys.
  Map<String, dynamic> toJson() => <String, dynamic>{
        'kind': kind,
        'moduleDir': moduleDir,
        if (packageId != null) 'packageId': packageId,
        'signalScore': signalScore,
      };

  @override
  String toString() => 'ApkCandidate($kind @ $label, pkg=$packageId)';
}

/// The decoded `/api/v1/apk/detect` response (PRD §3.2 contract:
/// `{installable, kind, moduleDir, candidates[], packageId?, reason}`).
@immutable
class ApkDetectResult {
  const ApkDetectResult({
    required this.installable,
    this.kind,
    this.moduleDir,
    this.packageId,
    this.candidates = const <ApkCandidate>[],
    this.reason,
  });

  /// File-truth: `true` only when the server probe found a real Android app
  /// module. The button shows iff this is `true`.
  final bool installable;

  /// The best candidate's builder kind (`flutter`/`gradle`/…), when installable.
  final String? kind;

  /// The best candidate's module dir, when installable.
  final String? moduleDir;

  /// The best candidate's resolved applicationId, when known.
  final String? packageId;

  /// Every installable module found — used for the multi-app picker.
  final List<ApkCandidate> candidates;

  /// Why it isn't installable (the "Why not?" string), when `installable` is
  /// false. Also carries a client-side reason for a failed probe.
  final String? reason;

  /// A real monorepo with more than one installable app → offer a picker.
  bool get hasMultipleCandidates => candidates.length > 1;

  /// A NOT-installable result with a reason — the safe default returned for any
  /// probe failure so a broken gate can never surface a false Install button.
  const ApkDetectResult.notInstallable(String whyNot)
      : installable = false,
        kind = null,
        moduleDir = null,
        packageId = null,
        candidates = const <ApkCandidate>[],
        reason = whyNot;

  static ApkDetectResult fromJson(Object? raw) {
    if (raw is! Map) {
      return const ApkDetectResult.notInstallable('Malformed detect response.');
    }
    final installable = raw['installable'] == true;
    final candidatesRaw = raw['candidates'];
    final candidates = <ApkCandidate>[];
    if (candidatesRaw is List) {
      for (final c in candidatesRaw) {
        final parsed = ApkCandidate.fromJson(c);
        if (parsed != null) candidates.add(parsed);
      }
    }
    return ApkDetectResult(
      installable: installable,
      kind: raw['kind'] as String?,
      moduleDir: raw['moduleDir'] as String?,
      packageId: raw['packageId'] as String?,
      candidates: candidates,
      reason: raw['reason'] as String?,
    );
  }

  /// Serialize for the on-device detect cache (T5.3). Mirrors [fromJson] keys
  /// so a cached blob round-trips back through [ApkDetectResult.fromJson].
  Map<String, dynamic> toJson() => <String, dynamic>{
        'installable': installable,
        if (kind != null) 'kind': kind,
        if (moduleDir != null) 'moduleDir': moduleDir,
        if (packageId != null) 'packageId': packageId,
        'candidates': candidates.map((c) => c.toJson()).toList(),
        if (reason != null) 'reason': reason,
      };

  @override
  String toString() =>
      'ApkDetectResult(installable: $installable, kind: $kind, '
      'moduleDir: $moduleDir, candidates: ${candidates.length})';
}

/// The detect client. Production wires it with [authenticatedDioProvider]; tests
/// inject a `Dio` carrying a scripted `HttpClientAdapter`.
class ApkDetectService {
  ApkDetectService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Probe whether [repo] produces an installable Android APK. NEVER throws —
  /// any auth/network/parse failure resolves to a NOT-installable result so the
  /// Install button stays hidden (the SOLID requirement, PRD §3.2).
  Future<ApkDetectResult> detect({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
  }) async {
    final url = '$baseUrl/api/v1/apk/detect';
    try {
      final resp = await _dio.get<dynamic>(
        url,
        queryParameters: <String, dynamic>{
          'repo': repo,
          'gitProvider': gitProvider,
          if (ref != null && ref.isNotEmpty) 'ref': ref,
        },
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 20),
        ),
      );
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        return ApkDetectResult.fromJson(resp.data);
      }
      return ApkDetectResult.notInstallable(
        'Install check unavailable (HTTP $code).',
      );
    } on DioException {
      return const ApkDetectResult.notInstallable(
        "Couldn't reach the build service.",
      );
    } catch (_) {
      return const ApkDetectResult.notInstallable('Install check failed.');
    }
  }
}

/// Riverpod-injectable detect client — overridden in tests with a fake `Dio`.
final apkDetectServiceProvider = Provider<ApkDetectService>((ref) {
  return ApkDetectService(dio: ref.watch(authenticatedDioProvider));
});

/// The (repo, provider, ref) key the [apkDetectProvider] family caches by.
@immutable
class ApkDetectQuery {
  const ApkDetectQuery({
    required this.repo,
    this.gitProvider = 'github',
    this.ref,
  });

  final String repo;
  final String gitProvider;
  final String? ref;

  @override
  bool operator ==(Object other) =>
      other is ApkDetectQuery &&
      other.repo == repo &&
      other.gitProvider == gitProvider &&
      other.ref == ref;

  @override
  int get hashCode => Object.hash(repo, gitProvider, ref);
}

/// Cached, reactive install-gate result for one project. Uses stale-while-
/// revalidate: returns a cached result instantly (no Install-button flash), then
/// fetches fresh from the server and writes back to cache (T5.3). Falls back to
/// the live probe result when no cache entry exists.
final apkDetectProvider =
    FutureProvider.family<ApkDetectResult, ApkDetectQuery>((ref, q) async {
  final service = ref.watch(apkDetectServiceProvider);
  final cache = ref.watch(detectCacheStoreProvider);
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  final cacheKey = apkDetectCacheKey(q.repo, q.gitProvider, q.ref);

  // Return cached result immediately if present (eliminates the flash).
  final cached = await cache.readApk(cacheKey);

  // Fetch from server in background; write result to cache.
  final liveFuture = service.detect(
    baseUrl: baseUrl,
    repo: q.repo,
    gitProvider: q.gitProvider,
    ref: q.ref,
  );

  if (cached != null) {
    // Revalidate in background without blocking the caller.
    liveFuture.then((fresh) => cache.writeApk(cacheKey, fresh)).ignore();
    return cached;
  }

  final live = await liveFuture;
  // Fire-and-forget cache write — failures are non-fatal per DetectCacheStore.
  cache.writeApk(cacheKey, live).ignore();
  return live;
});
