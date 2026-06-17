// WebBuildService — the Flutter client for the server web build+publish farm
// (GoCode Web App Build→Host→Install Sub-PRD §2.2, T-W7 consuming the T-W3
// server endpoints). It is the web sibling of `ApkBuildService` and drives the
// three endpoints the live web build sheet needs:
//
//   POST /api/v1/web/deploy             → {deployId, slug, status}  (returns now)
//   GET  /api/v1/web/deploy/:id/stream  → SSE of stage events (clone → … → ready)
//   GET  /api/v1/web/deploy/:id/result  → the terminal job JSON
//
// Unlike the APK path there is NO device download/install step — the site is
// published server-side and the result carries the live `url`. So the sheet's
// happy path ends at `ready`; "Open" just visits the URL (web_opener.dart).

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../apk_install/installed_targets_providers.dart';
import 'web_sites_service.dart';

/// The deploy-job lifecycle stages, matching the server `WebDeployStatus`
/// strings (PRD §2.2). Kept as constants (not an enum) so they map straight to
/// the SSE `event:`/`status` strings the server emits.
class WebDeployStage {
  static const String queued = 'queued';
  static const String cloning = 'cloning';
  static const String detecting = 'detecting';
  static const String building = 'building';
  static const String publishing = 'publishing';
  static const String ready = 'ready';
  static const String error = 'error';
  static const String heartbeat = 'heartbeat';

  /// The ordered server stages the build sheet renders as a checklist.
  static const List<String> ordered = <String>[
    cloning,
    detecting,
    building,
    publishing,
  ];

  /// A human label for a stage string (the build-sheet step text).
  static String label(String stage) {
    switch (stage) {
      case queued:
        return 'Queued';
      case cloning:
        return 'Cloning repo';
      case detecting:
        return 'Detecting web app';
      case building:
        return 'Building site';
      case publishing:
        return 'Publishing';
      case ready:
        return 'Live';
      case error:
        return 'Failed';
      default:
        return stage;
    }
  }
}

/// One decoded SSE frame from `/deploy/:id/stream`. Wraps the raw `data:` map so
/// the terminal `ready`/`error` event (which carries the full job JSON) keeps
/// every field for [WebDeployResult.fromJson].
@immutable
class WebDeployEvent {
  const WebDeployEvent({required this.name, required this.data});

  /// The SSE `event:` name (== the stage/status for stage frames, or
  /// `heartbeat`).
  final String name;

  /// The decoded `data:` JSON object.
  final Map<String, dynamic> data;

  /// The stage this event reports (`data.stage`, falling back to the event
  /// name).
  String get stage => (data['stage'] as String?) ?? name;

  /// The job status this event reports (`data.status`, falling back to the
  /// event name).
  String get status => (data['status'] as String?) ?? name;

  bool get isHeartbeat => name == WebDeployStage.heartbeat;
  bool get isReady => status == WebDeployStage.ready;
  bool get isError => status == WebDeployStage.error;
  bool get isTerminal => isReady || isError;

  static WebDeployEvent fromSse(String name, Object? data) {
    final map = data is Map
        ? data.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};
    return WebDeployEvent(name: name, data: Map<String, dynamic>.from(map));
  }
}

/// The terminal job JSON from `/result` or the final SSE event (the server
/// `to_public()` shape, PRD §2.2).
@immutable
class WebDeployResult {
  const WebDeployResult({
    required this.deployId,
    required this.status,
    this.slug,
    this.url,
    this.kind,
    this.moduleDir,
    this.hostMode,
    this.buildCmd,
    this.outputDir,
    this.packageManager,
    this.fileCount,
    this.size,
    this.createdAt,
    this.expiresAt,
    this.timingsMs = const <String, int>{},
    this.errorStage,
    this.errorReason,
    this.logTail,
    this.classified,
  });

  final String deployId;
  final String status;

  // Success fields.
  final String? slug;

  /// The live site URL (`https://<slug>.jeltechsolutions.com`) — what "Open"
  /// visits.
  final String? url;
  final String? kind;
  final String? moduleDir;
  final String? hostMode;
  final String? buildCmd;
  final String? outputDir;
  final String? packageManager;
  final int? fileCount;
  final int? size;
  final int? createdAt;

  /// Unix-epoch (seconds) the site is reaped (createdAt + 90d).
  final int? expiresAt;

  /// Per-stage durations in milliseconds (operator's explicit "time it" ask).
  final Map<String, int> timingsMs;

  // Failure fields (feed the web "Send to AI" dialog).
  final String? errorStage;
  final String? errorReason;
  final String? logTail;
  final Map<String, String>? classified;

  bool get isReady => status == WebDeployStage.ready;
  bool get isError => status == WebDeployStage.error;

  /// Sum of every recorded per-stage timing, in milliseconds.
  int get totalServerMs =>
      timingsMs.values.fold<int>(0, (sum, ms) => sum + ms);

  static WebDeployResult fromJson(Object? raw) {
    final map = raw is Map
        ? raw.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};
    final timings = <String, int>{};
    final t = map['timingsMs'];
    if (t is Map) {
      t.forEach((k, v) {
        if (v is num) timings[k.toString()] = v.toInt();
      });
    }
    Map<String, String>? classified;
    final c = map['classified'];
    if (c is Map) {
      classified = c.map((k, v) => MapEntry(k.toString(), '${v ?? ''}'));
    }
    int? asInt(Object? v) => v is num ? v.toInt() : null;
    return WebDeployResult(
      deployId: (map['deployId'] as String?) ?? '',
      status: (map['status'] as String?) ?? WebDeployStage.error,
      slug: map['slug'] as String?,
      url: map['url'] as String?,
      kind: map['kind'] as String?,
      moduleDir: map['moduleDir'] as String?,
      hostMode: map['hostMode'] as String?,
      buildCmd: map['buildCmd'] as String?,
      outputDir: map['outputDir'] as String?,
      packageManager: map['packageManager'] as String?,
      fileCount: asInt(map['fileCount']),
      size: asInt(map['size']),
      createdAt: asInt(map['createdAt']),
      expiresAt: asInt(map['expiresAt']),
      timingsMs: timings,
      errorStage: map['stage'] as String?,
      errorReason: map['reason'] as String?,
      logTail: map['logTail'] as String?,
      classified: classified,
    );
  }
}

/// Typed error so the build sheet can show a readable message and special-case
/// the per-user 1-in-flight cap (HTTP 429).
class WebBuildException implements Exception {
  WebBuildException(this.message, {this.statusCode, this.reason});
  final String message;
  final int? statusCode;
  final String? reason;

  /// The server's per-user "you already have a deploy running" cap.
  bool get isInFlight =>
      statusCode == 429 || reason == 'deploy_in_flight';

  @override
  String toString() => 'WebBuildException($statusCode: $message)';
}

/// The (deployId, slug) handle returned by [WebBuildService.startDeploy].
@immutable
class WebDeployHandle {
  const WebDeployHandle({required this.deployId, required this.slug});
  final String deployId;
  final String slug;
}

@immutable
class WebSlugCheck {
  const WebSlugCheck({required this.available, this.reason, this.suggestion});

  final bool available;
  final String? reason;
  final String? suggestion;

  static WebSlugCheck fromJson(Object? raw) {
    final map = raw is Map
        ? raw.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};
    return WebSlugCheck(
      available: map['available'] == true,
      reason: map['reason'] as String?,
      suggestion: (map['suggestion'] ?? map['suggestedSlug']) as String?,
    );
  }
}

/// The build client. Production wires it with [authenticatedDioProvider]; tests
/// inject a `Dio` with a scripted adapter.
class WebBuildService {
  WebBuildService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// `POST /api/v1/web/deploy` → the new deploy handle (PRD §2.2). Throws
  /// [WebBuildException] on any non-2xx (the 429 cap is flagged via
  /// [WebBuildException.isInFlight]).
  Future<WebDeployHandle> startDeploy({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
    String? moduleDir,
    String? slug,
  }) async {
    final url = '$baseUrl/api/v1/web/deploy';
    try {
      final resp = await _dio.post<dynamic>(
        url,
        data: <String, dynamic>{
          'repo': repo,
          'gitProvider': gitProvider,
          if (ref != null && ref.isNotEmpty) 'ref': ref,
          if (moduleDir != null && moduleDir.isNotEmpty) 'moduleDir': moduleDir,
          if (slug != null && slug.isNotEmpty) 'slug': slug,
        },
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 20),
        ),
      );
      final code = resp.statusCode ?? 0;
      final body = resp.data;
      if (code >= 200 && code < 300 && body is Map) {
        final id = body['deployId'];
        if (id is String && id.isNotEmpty) {
          return WebDeployHandle(
            deployId: id,
            slug: (body['slug'] as String?) ?? '',
          );
        }
        throw WebBuildException('Deploy did not start (no deployId).',
            statusCode: code);
      }
      throw WebBuildException(
        _reasonDetail(body) ?? 'Deploy failed to start (HTTP $code).',
        statusCode: code,
        reason: _reason(body),
      );
    } on DioException catch (e) {
      throw WebBuildException(
        e.message ?? 'Could not reach the build service.',
      );
    }
  }

  /// `GET /api/v1/web/deploy/:id/stream` — live SSE stage events. Yields one
  /// [WebDeployEvent] per frame until a terminal `ready`/`error` (or the stream
  /// closes). Heartbeat frames are passed through.
  Stream<WebDeployEvent> streamDeploy({
    required String baseUrl,
    required String deployId,
  }) async* {
    final url = '$baseUrl/api/v1/web/deploy/$deployId/stream';
    final resp = await _dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        validateStatus: (s) => s != null && s >= 200 && s < 300,
        headers: <String, dynamic>{'Accept': 'text/event-stream'},
        receiveTimeout: Duration.zero,
      ),
    );
    final body = resp.data;
    if (body == null) {
      throw WebBuildException('Deploy stream returned no body.',
          statusCode: resp.statusCode);
    }
    yield* parseSse(body.stream);
  }

  /// `GET /api/v1/web/slug/check?slug=...` — live availability check for
  /// the editable slug field on the web deploy sheet.
  Future<WebSlugCheck> checkSlug({
    required String baseUrl,
    required String slug,
  }) async {
    final url = '$baseUrl/api/v1/web/slug/check';
    try {
      final resp = await _dio.get<dynamic>(
        url,
        queryParameters: <String, dynamic>{'slug': slug},
        options: Options(validateStatus: (_) => true),
      );
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        return WebSlugCheck.fromJson(resp.data);
      }
      throw WebBuildException(
        _reasonDetail(resp.data) ?? 'Could not check slug (HTTP $code).',
        statusCode: code,
        reason: _reason(resp.data),
      );
    } on DioException catch (e) {
      throw WebBuildException(e.message ?? 'Could not reach the build service.');
    }
  }

  /// `GET /api/v1/web/deploy/:id/result` — the terminal/current job JSON.
  Future<WebDeployResult> getResult({
    required String baseUrl,
    required String deployId,
  }) async {
    final url = '$baseUrl/api/v1/web/deploy/$deployId/result';
    try {
      final resp = await _dio.get<dynamic>(
        url,
        options: Options(validateStatus: (_) => true),
      );
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        return WebDeployResult.fromJson(resp.data);
      }
      throw WebBuildException(
        _reasonDetail(resp.data) ??
            'Could not read deploy result (HTTP $code).',
        statusCode: code,
        reason: _reason(resp.data),
      );
    } on DioException catch (e) {
      throw WebBuildException(
          e.message ?? 'Could not reach the build service.');
    }
  }

  static String? _reason(Object? body) =>
      body is Map ? body['reason'] as String? : null;

  static String? _reasonDetail(Object? body) {
    if (body is! Map) return null;
    final detail = body['detail'];
    if (detail is String && detail.isNotEmpty) return detail;
    final reason = body['reason'];
    return reason is String && reason.isNotEmpty ? reason : null;
  }

  /// Parse a raw `text/event-stream` byte stream into [WebDeployEvent]s. Each
  /// frame is `event: <name>` + one or more `data:` lines, terminated by a blank
  /// line (mirrors `ApkBuildService.parseSse`). `static` + exposed so it can be
  /// unit tested against a synthetic byte stream with no live server.
  static Stream<WebDeployEvent> parseSse(Stream<List<int>> byteStream) async* {
    final lines = byteStream
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    String? event;
    final dataBuf = StringBuffer();

    WebDeployEvent? flush() {
      if (dataBuf.isEmpty) {
        event = null;
        return null;
      }
      final dataStr = dataBuf.toString();
      dataBuf.clear();
      final name = event ?? 'message';
      event = null;
      Object? parsed;
      try {
        parsed = jsonDecode(dataStr);
      } catch (_) {
        return null;
      }
      return WebDeployEvent.fromSse(name, parsed);
    }

    await for (final line in lines) {
      if (line.isEmpty) {
        final ev = flush();
        if (ev != null) yield ev;
        continue;
      }
      if (line.startsWith(':')) continue; // SSE comment / keep-alive.
      if (line.startsWith('event:')) {
        event = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        if (dataBuf.isNotEmpty) dataBuf.write('\n');
        dataBuf.write(line.substring(5).trimLeft());
      }
    }
    final tail = flush();
    if (tail != null) yield tail;
  }
}

/// Riverpod-injectable build client — overridden in tests with a fake `Dio`.
final webBuildServiceProvider = Provider<WebBuildService>((ref) {
  return WebBuildService(dio: ref.watch(authenticatedDioProvider));
});

/// The in-session OPTIMISTIC override: the URL of a site just deployed/updated
/// this session, written immediately on a successful deploy so the button flips
/// Install→Open instantly — before the durable [webSitesProvider] re-fetch lands.
/// Keyed by repo `owner/repo`; `null` = no in-session deploy yet. This is the
/// optimistic layer ONLY; the source of truth is the server list (see below).
final webInstalledUrlOptimisticProvider =
    StateProvider.family<String?, String>((ref, repo) => null);

/// "This repo's web app is live at this URL" — now DERIVED (T-D3) so it survives
/// an app restart instead of the old in-session-only `null` lie (PRD §0/§3.1).
/// Keyed by repo `owner/repo`; `null` = not deployed (or expired) → show Install.
///
/// Resolution order (A2: hydrate from drift FIRST, then revalidate):
///   1. The on-device drift row ([liveInstalledTargetProvider]) — INSTANT
///      first-frame Open if a `live` web row exists.
///   2. The in-session optimistic URL ([webInstalledUrlOptimisticProvider]) if a
///      deploy/update happened this session — flips the button instantly.
///   3. Otherwise the durable server list ([webSitesProvider]) joined by repo via
///      `deployedSiteForRepo(repo)`, returning the URL only for a LIVE (not
///      expired) site so an expired record degrades to Install (PRD §3.2 row 4).
///
/// While the server list is still loading (cold start) it falls back to the
/// drift value (or optimistic if none), so the button shows Open/Install instantly
/// based on cache, then flips if revalidation differs.
final webInstalledUrlProvider = Provider.family<String?, String>((ref, repo) {
  // A2: FIRST — hydrate from drift (synchronous, first-frame instant).
  final driftRow = ref.watch(liveInstalledTargetProvider(repo)).valueOrNull;
  if (driftRow != null && driftRow.target == 'web') {
    final driftUrl = driftRow.url;
    if (driftUrl != null && driftUrl.isNotEmpty) {
      return driftUrl;
    }
  }

  // THEN — in-session optimistic URL.
  final optimistic = ref.watch(webInstalledUrlOptimisticProvider(repo));
  if (optimistic != null && optimistic.isNotEmpty) return optimistic;

  // FINALLY — server list revalidation.
  final sites = ref.watch(webSitesProvider).maybeWhen(
        data: (list) => list,
        orElse: () => const <WebSiteRecord>[],
      );
  final site = sites.deployedSiteForRepo(repo);
  if (site == null || site.isExpired(DateTime.now())) return null;
  final url = site.url;
  return (url != null && url.isNotEmpty) ? url : null;
});

/// The four web-target button states the app-bar action renders (PRD §3.2 / T-D4).
/// Driven by [deployedSiteForRepo] + the in-session deploy flag — NOT a server
/// `status` field (the `/web/sites` shape has none; see identity.md §4):
///   * [install]  — no matching live site (none persisted, or the record's URL is
///     missing) → offer a fresh deploy.
///   * [open]     — a live, non-expired site exists (or one was just deployed this
///     session) → open the URL.
///   * [building] — a deploy this session is in flight ([webInstallBuildingProvider]
///     is set) → show a disabled "Building…" affordance.
///   * [expired]  — a record exists but is past its 90-day TTL → fall back to
///     Install, with a subtle "expired, re-deploy" hint (PRD §3.2 row 4).
enum WebInstallButtonState { install, open, building, expired }

/// In-session flag: `true` while a deploy/update for [repo] is in flight, set by
/// `onWebInstall` around the build sheet so the button can show "Building…".
/// Keyed by repo `owner/repo`; resets to `false` once the deploy finishes. This is
/// the ONLY source of the building state — `/web/sites` only ever lists already-
/// READY sites (identity.md §4), so building is never derivable from the list.
final webInstallBuildingProvider =
    StateProvider.family<bool, String>((ref, repo) => false);

/// Derived web button state for [repo] (PRD §3.2, T-D4). Composes the in-flight
/// deploy flag, the optimistic+durable URL ([webInstalledUrlProvider]), and the
/// raw server record (to tell an EXPIRED record apart from "never deployed"):
///   building flag → [WebInstallButtonState.building]
///   live URL      → [WebInstallButtonState.open]
///   expired record→ [WebInstallButtonState.expired]
///   otherwise     → [WebInstallButtonState.install]
final webInstallStateProvider =
    Provider.family<WebInstallButtonState, String>((ref, repo) {
  if (ref.watch(webInstallBuildingProvider(repo))) {
    return WebInstallButtonState.building;
  }
  final url = ref.watch(webInstalledUrlProvider(repo));
  if (url != null && url.isNotEmpty) return WebInstallButtonState.open;

  // No live URL: distinguish an expired record (show the re-deploy hint) from a
  // repo that was never deployed (plain Install).
  final sites = ref.watch(webSitesProvider).maybeWhen(
        data: (list) => list,
        orElse: () => const <WebSiteRecord>[],
      );
  final site = sites.deployedSiteForRepo(repo);
  if (site != null && site.isExpired(DateTime.now())) {
    return WebInstallButtonState.expired;
  }
  return WebInstallButtonState.install;
});
