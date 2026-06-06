// ApkBuildService — the Flutter client for the server APK build farm
// (GoCode Build & Install APK Sub-PRD §2, T-IA6 consuming the T-IA2/3 server
// endpoints). It drives the four server endpoints the live build sheet needs:
//
//   POST /api/v1/apk/build              → {buildId}  (returns immediately)
//   GET  /api/v1/apk/build/:id/stream   → SSE of stage events (clone → … → ok)
//   GET  /api/v1/apk/build/:id/result   → the terminal job JSON
//   GET  /api/v1/apk/build/:id/apk      → the signed .apk (streamed, sha256 hdr)
//
// The download half mirrors `ModelManagerService`: a dio streamed GET into the
// app-private `apk_install/` dir (the exact dir the FileProvider in
// `file_paths.xml` exposes), with an incremental sha256 verify before the file
// is handed to the native installer. The byte sink + download dir are injectable
// so unit tests drive a synthetic stream into a temp dir with no real network.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/api/api_client.dart';
import 'apk_installer.dart';

/// The build-job lifecycle stages, matching the server `BuildStatus` strings
/// (PRD §2). Kept as constants (not an enum) so they map straight to the SSE
/// `event:`/`status` strings the server emits.
class ApkBuildStage {
  static const String queued = 'queued';
  static const String cloning = 'cloning';
  static const String detecting = 'detecting';
  static const String building = 'building';
  static const String signing = 'signing';
  static const String stashing = 'stashing';
  static const String ok = 'ok';
  static const String error = 'error';
  static const String heartbeat = 'heartbeat';

  /// The ordered server stages the build sheet renders as a checklist.
  static const List<String> ordered = <String>[
    cloning,
    detecting,
    building,
    signing,
    stashing,
  ];

  /// A human label for a stage string (the build-sheet step text).
  static String label(String stage) {
    switch (stage) {
      case queued:
        return 'Queued';
      case cloning:
        return 'Cloning repo';
      case detecting:
        return 'Detecting app';
      case building:
        return 'Building release APK';
      case signing:
        return 'Signing';
      case stashing:
        return 'Finalizing';
      case ok:
        return 'Built';
      case error:
        return 'Failed';
      default:
        return stage;
    }
  }
}

/// One decoded SSE frame from `/build/:id/stream`. Wraps the raw `data:` map so
/// the terminal `ok`/`error` event (which carries the full job JSON) keeps every
/// field for [ApkBuildResult.fromJson].
@immutable
class ApkBuildEvent {
  const ApkBuildEvent({required this.name, required this.data});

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

  bool get isHeartbeat => name == ApkBuildStage.heartbeat;
  bool get isOk => status == ApkBuildStage.ok;
  bool get isError => status == ApkBuildStage.error;
  bool get isTerminal => isOk || isError;

  static ApkBuildEvent fromSse(String name, Object? data) {
    final map = data is Map
        ? data.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};
    return ApkBuildEvent(name: name, data: Map<String, dynamic>.from(map));
  }
}

/// The terminal job JSON from `/result` or the final SSE event (the server
/// `to_public()` shape, PRD §2).
@immutable
class ApkBuildResult {
  const ApkBuildResult({
    required this.buildId,
    required this.status,
    this.kind,
    this.moduleDir,
    this.packageId,
    this.versionName,
    this.versionCode,
    this.sha256,
    this.size,
    this.apkUrl,
    this.timingsMs = const <String, int>{},
    this.errorStage,
    this.errorReason,
    this.logTail,
    this.classified,
  });

  final String buildId;
  final String status;

  // Success fields.
  final String? kind;
  final String? moduleDir;
  final String? packageId;
  final String? versionName;
  final int? versionCode;
  final String? sha256;
  final int? size;

  /// The relative APK path (`/api/v1/apk/build/:id/apk`) — join with the base
  /// URL to download.
  final String? apkUrl;

  /// Per-stage durations in milliseconds (operator's explicit "time it" ask).
  final Map<String, int> timingsMs;

  // Failure fields (feed T-IA7's "Send to AI" dialog).
  final String? errorStage;
  final String? errorReason;
  final String? logTail;
  final Map<String, String>? classified;

  bool get isOk => status == ApkBuildStage.ok;
  bool get isError => status == ApkBuildStage.error;

  /// Sum of every recorded per-stage timing, in milliseconds — the headline
  /// "installed in N.Ns" number the build sheet shows.
  int get totalServerMs =>
      timingsMs.values.fold<int>(0, (sum, ms) => sum + ms);

  static ApkBuildResult fromJson(Object? raw) {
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
    final code = map['versionCode'];
    final size = map['size'];
    return ApkBuildResult(
      buildId: (map['buildId'] as String?) ?? '',
      status: (map['status'] as String?) ?? ApkBuildStage.error,
      kind: map['kind'] as String?,
      moduleDir: map['moduleDir'] as String?,
      packageId: map['packageId'] as String?,
      versionName: map['versionName'] as String?,
      versionCode: code is num ? code.toInt() : null,
      sha256: map['sha256'] as String?,
      size: size is num ? size.toInt() : null,
      apkUrl: map['apkUrl'] as String?,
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
class ApkBuildException implements Exception {
  ApkBuildException(this.message, {this.statusCode, this.reason});
  final String message;
  final int? statusCode;
  final String? reason;

  /// The server's per-user "you already have a build running" cap (PRD §3.3).
  bool get isInFlight =>
      statusCode == 429 || reason == 'build_in_flight';

  @override
  String toString() => 'ApkBuildException($statusCode: $message)';
}

/// Resolves the on-device dir the APK is downloaded into. Default is the
/// app-private `apk_install/` dir under the support (Android `getFilesDir()`)
/// path — exactly what the FileProvider `files-path` in `file_paths.xml`
/// exposes, so the native installer can read the content:// URI.
typedef ApkDownloadDirResolver = Future<Directory> Function();

Future<Directory> _defaultApkDownloadDir() async {
  final support = await getApplicationSupportDirectory();
  final dir = Directory('${support.path}/apk_install');
  await dir.create(recursive: true);
  return dir;
}

/// The build client. Production wires it with [authenticatedDioProvider]; tests
/// inject a `Dio` with a scripted adapter and a temp [dirResolver].
class ApkBuildService {
  ApkBuildService({
    required Dio dio,
    ApkDownloadDirResolver dirResolver = _defaultApkDownloadDir,
  })  : _dio = dio,
        _dirResolver = dirResolver;

  final Dio _dio;
  final ApkDownloadDirResolver _dirResolver;

  /// `POST /api/v1/apk/build` → the new build id (PRD §2). Throws
  /// [ApkBuildException] on any non-2xx (the 429 cap is flagged via
  /// [ApkBuildException.isInFlight]).
  Future<String> startBuild({
    required String baseUrl,
    required String repo,
    required String gitProvider,
    String? ref,
    String? moduleDir,
  }) async {
    final url = '$baseUrl/api/v1/apk/build';
    try {
      final resp = await _dio.post<dynamic>(
        url,
        data: <String, dynamic>{
          'repo': repo,
          'gitProvider': gitProvider,
          if (ref != null && ref.isNotEmpty) 'ref': ref,
          if (moduleDir != null && moduleDir.isNotEmpty) 'moduleDir': moduleDir,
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
        final id = body['buildId'];
        if (id is String && id.isNotEmpty) return id;
        throw ApkBuildException('Build did not start (no buildId).',
            statusCode: code);
      }
      throw ApkBuildException(
        _reasonDetail(body) ?? 'Build failed to start (HTTP $code).',
        statusCode: code,
        reason: _reason(body),
      );
    } on DioException catch (e) {
      throw ApkBuildException(
        e.message ?? 'Could not reach the build service.',
      );
    }
  }

  /// `GET /api/v1/apk/build/:id/stream` — live SSE stage events. Yields one
  /// [ApkBuildEvent] per frame until a terminal `ok`/`error` (or the stream
  /// closes). Heartbeat frames are passed through (the sheet uses them to keep
  /// its "still working" timer honest).
  Stream<ApkBuildEvent> streamBuild({
    required String baseUrl,
    required String buildId,
  }) async* {
    final url = '$baseUrl/api/v1/apk/build/$buildId/stream';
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
      throw ApkBuildException('Build stream returned no body.',
          statusCode: resp.statusCode);
    }
    yield* parseSse(body.stream);
  }

  /// `GET /api/v1/apk/build/:id/result` — the terminal/current job JSON.
  Future<ApkBuildResult> getResult({
    required String baseUrl,
    required String buildId,
  }) async {
    final url = '$baseUrl/api/v1/apk/build/$buildId/result';
    try {
      final resp = await _dio.get<dynamic>(
        url,
        options: Options(validateStatus: (_) => true),
      );
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        return ApkBuildResult.fromJson(resp.data);
      }
      throw ApkBuildException(
        _reasonDetail(resp.data) ?? 'Could not read build result (HTTP $code).',
        statusCode: code,
        reason: _reason(resp.data),
      );
    } on DioException catch (e) {
      throw ApkBuildException(e.message ?? 'Could not reach the build service.');
    }
  }

  /// `GET <baseUrl><apkUrl>` — download the signed APK into the app-private
  /// `apk_install/` dir, verifying its sha256 against [expectedSha256] before
  /// returning the file. Mirrors `ModelManagerService`: streamed, `.part` →
  /// final rename so a half-download is never handed to the installer.
  ///
  /// [onProgress] reports `(received, total)` bytes for the transfer bar.
  Future<File> downloadApk({
    required String baseUrl,
    required String buildId,
    required String apkUrl,
    String? expectedSha256,
    int? expectedSize,
    void Function(int received, int total)? onProgress,
  }) async {
    final dir = await _dirResolver();
    final finalFile = File('${dir.path}/$buildId.apk');
    final partFile = File('${dir.path}/$buildId.apk.part');
    if (await partFile.exists()) await partFile.delete();

    final url = apkUrl.startsWith('http') ? apkUrl : '$baseUrl$apkUrl';
    final ResponseBody body;
    int total;
    try {
      final resp = await _dio.get<ResponseBody>(
        url,
        options: Options(
          responseType: ResponseType.stream,
          validateStatus: (s) => s != null && s >= 200 && s < 300,
          receiveTimeout: Duration.zero,
        ),
      );
      final data = resp.data;
      if (data == null) {
        throw ApkBuildException('APK download returned no body.',
            statusCode: resp.statusCode);
      }
      body = data;
      final lenHeader = resp.headers.value('x-apk-size') ??
          resp.headers.value(Headers.contentLengthHeader);
      total = expectedSize ??
          (lenHeader == null ? 0 : int.tryParse(lenHeader) ?? 0);
    } on DioException catch (e) {
      throw ApkBuildException(e.message ?? 'APK download failed.');
    }

    final sink = partFile.openWrite();
    var received = 0;
    try {
      await for (final chunk in body.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
    } finally {
      await sink.close();
    }

    // Verify over the written file (same approach as ModelManagerService) so a
    // corrupt transfer is never handed to the installer.
    final actual = (await sha256.bind(partFile.openRead()).first).toString();
    if (expectedSha256 != null &&
        expectedSha256.isNotEmpty &&
        actual.toLowerCase() != expectedSha256.toLowerCase()) {
      await partFile.delete();
      throw ApkBuildException(
        'Downloaded APK is corrupt (checksum mismatch).',
        reason: 'sha256_mismatch',
      );
    }

    if (await finalFile.exists()) await finalFile.delete();
    await partFile.rename(finalFile.path);
    return finalFile;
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

  /// Parse a raw `text/event-stream` byte stream into [ApkBuildEvent]s. Each
  /// frame is `event: <name>` + one or more `data:` lines, terminated by a
  /// blank line (mirrors `RalphApi.parseSseStream`). `static` + exposed so it
  /// can be unit tested against a synthetic byte stream with no live server.
  static Stream<ApkBuildEvent> parseSse(Stream<List<int>> byteStream) async* {
    final lines = byteStream
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    String? event;
    final dataBuf = StringBuffer();

    ApkBuildEvent? flush() {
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
      return ApkBuildEvent.fromSse(name, parsed);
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
final apkBuildServiceProvider = Provider<ApkBuildService>((ref) {
  return ApkBuildService(dio: ref.watch(authenticatedDioProvider));
});

/// Reactive installed-state for one applicationId — drives the Install↔Open
/// decision (§3.5). Invalidate after an install completes so the button flips.
final apkInstalledProvider =
    FutureProvider.family<bool, String>((ref, packageId) async {
  if (packageId.isEmpty) return false;
  final installer = ref.watch(apkInstallerProvider);
  try {
    return await installer.isInstalled(packageId);
  } catch (_) {
    return false;
  }
});
