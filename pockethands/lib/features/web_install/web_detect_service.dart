// WebDetectService — the Flutter client for the web install gate
// (GoCode Web App Build→Host→Install Sub-PRD §3.1 / §3.6, T-W7 consuming the
// T-W1 server endpoint `GET /api/v1/web/detect`).
//
// It is the web sibling of `ApkDetectService`: the multi-target Install action
// on `ProjectDetailScreen` shows a "Web" target ONLY when this says the repo is
// installable-as-web. So — exactly like the APK gate — every failure mode here
// (auth, network, malformed JSON, a non-2xx) resolves to a NOT-installable
// result rather than throwing, which keeps a broken probe from surfacing a false
// Install button. The result is cached server-side per (user, repo, ref); the
// Flutter `FutureProvider.family` below caches it again for the screen lifetime.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/server/server_config.dart';
import '../apk_install/detect_cache_store.dart';

/// One installable web app module found in the repo tree (§3.1). A monorepo with
/// more than one web app returns several so the UI can offer a "which app?"
/// picker — the web mirror of [ApkCandidate].
@immutable
class WebCandidate {
  const WebCandidate({
    required this.kind,
    required this.moduleDir,
    this.buildCmd,
    this.outputDir,
    this.hostMode,
    this.packageManager,
    this.signalScore = 0,
  });

  /// `static` | `node` | `next` | `vite` | `cra` | `blazor_wasm` | `dotnet`.
  final String kind;

  /// Where the web app lives in the repo (`''` = repo root). The build runs
  /// here.
  final String moduleDir;

  /// The server build recipe (e.g. `npm ci && npm run build`), when known.
  final String? buildCmd;

  /// The build output dir the server publishes (e.g. `dist/`), when known.
  final String? outputDir;

  /// `static` or `container` — how the site is hosted (§3.3).
  final String? hostMode;

  /// `npm` | `pnpm` | `yarn`, resolved from the lockfile, when known.
  final String? packageManager;

  /// The §3.1 ranking score (signature strength).
  final double signalScore;

  /// Human label for the picker — the module dir, or "(repo root)".
  String get label => moduleDir.isEmpty ? '(repo root)' : moduleDir;

  static WebCandidate? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kind = raw['kind'];
    if (kind is! String || kind.isEmpty) return null;
    final score = raw['signalScore'];
    return WebCandidate(
      kind: kind,
      moduleDir: (raw['moduleDir'] as String?) ?? '',
      buildCmd: raw['buildCmd'] as String?,
      outputDir: raw['outputDir'] as String?,
      hostMode: raw['hostMode'] as String?,
      packageManager: raw['packageManager'] as String?,
      signalScore: score is num ? score.toDouble() : 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is WebCandidate &&
      other.kind == kind &&
      other.moduleDir == moduleDir &&
      other.buildCmd == buildCmd &&
      other.outputDir == outputDir &&
      other.hostMode == hostMode &&
      other.packageManager == packageManager &&
      other.signalScore == signalScore;

  @override
  int get hashCode => Object.hash(
        kind,
        moduleDir,
        buildCmd,
        outputDir,
        hostMode,
        packageManager,
        signalScore,
      );

  /// Serialize for the on-device detect cache (T5.3). Mirrors [fromJson] keys.
  Map<String, dynamic> toJson() => <String, dynamic>{
        'kind': kind,
        'moduleDir': moduleDir,
        if (buildCmd != null) 'buildCmd': buildCmd,
        if (outputDir != null) 'outputDir': outputDir,
        if (hostMode != null) 'hostMode': hostMode,
        if (packageManager != null) 'packageManager': packageManager,
        'signalScore': signalScore,
      };

  @override
  String toString() => 'WebCandidate($kind @ $label)';
}

/// The decoded `/api/v1/web/detect` response (PRD §3.1 contract:
/// `{installable, kind, moduleDir, buildCmd, outputDir, hostMode,
/// packageManager, candidates[], slugSuggestion, reason}`).
@immutable
class WebDetectResult {
  const WebDetectResult({
    required this.installable,
    this.kind,
    this.moduleDir,
    this.buildCmd,
    this.outputDir,
    this.hostMode,
    this.packageManager,
    this.slugSuggestion,
    this.candidates = const <WebCandidate>[],
    this.reason,
  });

  /// File-truth: `true` only when the server probe found a real web app module.
  /// The "Web" target shows iff this is `true`.
  final bool installable;

  /// The best candidate's kind (`vite`/`static`/…), when installable.
  final String? kind;

  /// The best candidate's module dir, when installable.
  final String? moduleDir;

  /// The best candidate's server build recipe, when known.
  final String? buildCmd;

  /// The best candidate's published output dir, when known.
  final String? outputDir;

  /// `static` or `container` for the best candidate, when known.
  final String? hostMode;

  /// The package manager for the best candidate, when known.
  final String? packageManager;

  /// The server-suggested slug (`<slug>.jeltechsolutions.com`), when
  /// installable.
  final String? slugSuggestion;

  /// Every installable module found — used for the multi-app picker.
  final List<WebCandidate> candidates;

  /// Why it isn't installable (the "Why not?" string), when `installable` is
  /// false. Also carries a client-side reason for a failed probe.
  final String? reason;

  /// A real monorepo with more than one installable web app → offer a picker.
  bool get hasMultipleCandidates => candidates.length > 1;

  /// A NOT-installable result with a reason — the safe default returned for any
  /// probe failure so a broken gate can never surface a false Install button.
  const WebDetectResult.notInstallable(String whyNot)
      : installable = false,
        kind = null,
        moduleDir = null,
        buildCmd = null,
        outputDir = null,
        hostMode = null,
        packageManager = null,
        slugSuggestion = null,
        candidates = const <WebCandidate>[],
        reason = whyNot;

  static WebDetectResult fromJson(Object? raw) {
    if (raw is! Map) {
      return const WebDetectResult.notInstallable('Malformed detect response.');
    }
    final installable = raw['installable'] == true;
    final candidatesRaw = raw['candidates'];
    final candidates = <WebCandidate>[];
    if (candidatesRaw is List) {
      for (final c in candidatesRaw) {
        final parsed = WebCandidate.fromJson(c);
        if (parsed != null) candidates.add(parsed);
      }
    }
    return WebDetectResult(
      installable: installable,
      kind: raw['kind'] as String?,
      moduleDir: raw['moduleDir'] as String?,
      buildCmd: raw['buildCmd'] as String?,
      outputDir: raw['outputDir'] as String?,
      hostMode: raw['hostMode'] as String?,
      packageManager: raw['packageManager'] as String?,
      slugSuggestion: raw['slugSuggestion'] as String?,
      candidates: candidates,
      reason: raw['reason'] as String?,
    );
  }

  /// Serialize for the on-device detect cache (T5.3). Mirrors [fromJson] keys
  /// so a cached blob round-trips back through [WebDetectResult.fromJson].
  Map<String, dynamic> toJson() => <String, dynamic>{
        'installable': installable,
        if (kind != null) 'kind': kind,
        if (moduleDir != null) 'moduleDir': moduleDir,
        if (buildCmd != null) 'buildCmd': buildCmd,
        if (outputDir != null) 'outputDir': outputDir,
        if (hostMode != null) 'hostMode': hostMode,
        if (packageManager != null) 'packageManager': packageManager,
        if (slugSuggestion != null) 'slugSuggestion': slugSuggestion,
        'candidates': candidates.map((c) => c.toJson()).toList(),
        if (reason != null) 'reason': reason,
      };

  @override
  String toString() =>
      'WebDetectResult(installable: $installable, kind: $kind, '
      'moduleDir: $moduleDir, candidates: ${candidates.length})';
}

/// The detect client. Production wires it with [authenticatedDioProvider]; tests
/// inject a `Dio` carrying a scripted `HttpClientAdapter`.
class WebDetectService {
  WebDetectService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Probe whether [repo] produces an installable web app. NEVER throws — any
  /// auth/network/parse failure resolves to a NOT-installable result so the Web
  /// target stays hidden (the SOLID requirement, PRD §3.1 mirrors APK §3.2).
  Future<WebDetectResult> detect({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
  }) async {
    final url = '$baseUrl/api/v1/web/detect';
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
        return WebDetectResult.fromJson(resp.data);
      }
      return WebDetectResult.notInstallable(
        'Web install check unavailable (HTTP $code).',
      );
    } on DioException {
      return const WebDetectResult.notInstallable(
        "Couldn't reach the build service.",
      );
    } catch (_) {
      return const WebDetectResult.notInstallable('Web install check failed.');
    }
  }
}

/// Riverpod-injectable detect client — overridden in tests with a fake `Dio`.
final webDetectServiceProvider = Provider<WebDetectService>((ref) {
  return WebDetectService(dio: ref.watch(authenticatedDioProvider));
});

/// The (repo, provider, ref) key the [webDetectProvider] family caches by.
@immutable
class WebDetectQuery {
  const WebDetectQuery({
    required this.repo,
    this.gitProvider = 'github',
    this.ref,
  });

  final String repo;
  final String gitProvider;
  final String? ref;

  @override
  bool operator ==(Object other) =>
      other is WebDetectQuery &&
      other.repo == repo &&
      other.gitProvider == gitProvider &&
      other.ref == ref;

  @override
  int get hashCode => Object.hash(repo, gitProvider, ref);
}

/// Cached, reactive web-install-gate result for one project. Uses stale-while-
/// revalidate: returns a cached result instantly (no Install-button flash), then
/// fetches fresh from the server and writes back to cache (T5.3).
final webDetectProvider =
    FutureProvider.family<WebDetectResult, WebDetectQuery>((ref, q) async {
  final service = ref.watch(webDetectServiceProvider);
  final cache = ref.watch(detectCacheStoreProvider);
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  final cacheKey = webDetectCacheKey(q.repo, q.gitProvider, q.ref);

  // Return cached result immediately if present (eliminates the flash).
  final cached = await cache.readWeb(cacheKey);

  // Fetch from server in background; write result to cache.
  final liveFuture = service.detect(
    baseUrl: baseUrl,
    repo: q.repo,
    gitProvider: q.gitProvider,
    ref: q.ref,
  );

  if (cached != null) {
    // Revalidate in background without blocking the caller.
    liveFuture.then((fresh) => cache.writeWeb(cacheKey, fresh)).ignore();
    return cached;
  }

  final live = await liveFuture;
  cache.writeWeb(cacheKey, live).ignore();
  return live;
});
