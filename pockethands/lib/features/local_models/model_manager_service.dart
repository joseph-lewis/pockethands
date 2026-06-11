// Offline-Ask PRD §5 T-L2 — the Model Manager service.
//
// Owns the download state machine (progress / pause / resume / cancel /
// sha256-verify), persists verified models in the device-global `local_models`
// drift table, deletes-to-reclaim, and exposes the headline tracker flag
// "≥1 model downloaded ⇒ offline ask available" ([offlineAskAvailable] /
// [watchDownloadedCount]).
//
// Testability: the byte source is injected ([DownloadOpener]) so tests drive a
// fake chunked stream; the clock is injected for deterministic speed/ETA; the
// models dir is injected so tests use a temp dir. The real wiring (dio + a
// path_provider models dir) lives in the providers at the bottom.
import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/cache/app_database.dart';
import 'hf_token_service.dart';
import 'model_catalog.dart';
import 'model_download.dart';

/// Thrown by [defaultDownloadOpener] when the server returns 401 or 403 to
/// give the UI a typed, human-readable error instead of a raw DioException.
class DownloadAuthException implements Exception {
  const DownloadAuthException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => message;
}

/// Default real byte-source: a streamed dio GET with an HTTP Range header so
/// resume works when the server allows it.
Future<RangedDownload> defaultDownloadOpener(
  String url, {
  required int rangeStart,
}) async {
  return _doOpen(url, rangeStart: rangeStart, hfToken: null);
}

/// Creates a [DownloadOpener] that injects an optional HuggingFace token.
///
/// Use this factory when an HF token is available (T1.3). The happy path
/// (ungated models) works fine with [defaultDownloadOpener] (no token).
DownloadOpener makeDownloadOpener({String? hfToken}) {
  if (hfToken == null || hfToken.isEmpty) return defaultDownloadOpener;
  return (url, {required int rangeStart}) =>
      _doOpen(url, rangeStart: rangeStart, hfToken: hfToken);
}

/// Internal implementation shared by [defaultDownloadOpener] and
/// [makeDownloadOpener]. Adds `Authorization: Bearer <token>` when present.
Future<RangedDownload> _doOpen(
  String url, {
  required int rangeStart,
  required String? hfToken,
}) async {
  final dio = Dio();
  final headers = <String, dynamic>{};
  if (rangeStart > 0) headers['Range'] = 'bytes=$rangeStart-';
  if (hfToken != null && hfToken.isNotEmpty) {
    headers['Authorization'] = 'Bearer $hfToken';
  }
  try {
  final resp = await dio.get<ResponseBody>(
    url,
    options: Options(
      responseType: ResponseType.stream,
      headers: headers,
      // We handle non-2xx ourselves below.
      validateStatus: (s) => s != null && s >= 200 && s < 400,
    ),
  );
  final status = resp.statusCode ?? 0;
  final rangeSupported = status == 206;
  final body = resp.data!;
  // Resolve the FULL size. On a 206, Content-Range carries `…/<total>`; on a
  // 200, Content-Length is the full size.
  int total = 0;
  final contentRange = resp.headers.value('content-range');
  if (rangeSupported && contentRange != null) {
    final slash = contentRange.lastIndexOf('/');
    if (slash >= 0) {
      total = int.tryParse(contentRange.substring(slash + 1).trim()) ?? 0;
    }
  }
  if (total == 0) {
    final len = resp.headers.value('content-length');
    final remaining = len == null ? 0 : (int.tryParse(len) ?? 0);
    total = rangeSupported ? rangeStart + remaining : remaining;
  }
  return RangedDownload(
    totalBytes: total,
    chunks: body.stream,
    rangeSupported: rangeSupported,
  );
  } on DioException catch (e) {
    final code = e.response?.statusCode;
    if (code == 401 || code == 403) {
      throw DownloadAuthException(
        code!,
        'This model needs a HuggingFace access token (it\'s a gated model). '
        'Tap Settings → add a token, or pick an ungated model.',
      );
    }
    rethrow;
  }
}

class ModelManagerService {
  ModelManagerService({
    required LocalModelsDao dao,
    required Directory modelsDir,
    DownloadOpener opener = defaultDownloadOpener,
    DateTime Function() clock = DateTime.now,
  })  : _dao = dao,
        _modelsDir = modelsDir,
        _opener = opener,
        _clock = clock;

  final LocalModelsDao _dao;
  final Directory _modelsDir;
  final DownloadOpener _opener;
  final DateTime Function() _clock;

  final Map<String, ModelDownloadState> _states = {};
  final Map<String, StreamController<ModelDownloadState>> _controllers = {};
  final Set<String> _pauseRequested = {};
  final Set<String> _cancelRequested = {};
  final Set<String> _inFlight = {};

  File _finalFile(String id) => File('${_modelsDir.path}/$id.gguf');
  File _partFile(String id) => File('${_modelsDir.path}/$id.gguf.part');

  /// Public accessor for a downloaded model's on-device GGUF file (D3.1).
  /// Host-safe: builds a path only — no native call. Callers in the local
  /// lane pass this to `LlamaCppInferenceEngine(modelPath: ...)`.
  File ggufFileFor(String id) => _finalFile(id);

  ModelDownloadState stateOf(String id) =>
      _states[id] ??
      ModelDownloadState(modelId: id, status: ModelDownloadStatus.available);

  /// Per-model state stream: emits the current state immediately, then updates.
  Stream<ModelDownloadState> watch(String id) async* {
    yield stateOf(id);
    yield* _controllerFor(id).stream;
  }

  StreamController<ModelDownloadState> _controllerFor(String id) =>
      _controllers.putIfAbsent(
          id, () => StreamController<ModelDownloadState>.broadcast());

  void _emit(ModelDownloadState s) {
    _states[s.modelId] = s;
    final c = _controllers[s.modelId];
    if (c != null && !c.isClosed) c.add(s);
  }

  /// True once ≥1 model is downloaded ⇒ the offline-ask lane is available.
  Future<bool> offlineAskAvailable() async => (await _dao.count()) >= 1;

  /// Reactive downloaded-model count for the "offline ask available" surface.
  Stream<int> watchDownloadedCount() =>
      _dao.watchAll().map((rows) => rows.length);

  /// Total bytes consumed by downloaded model files (disk-usage UI).
  Future<int> totalBytesOnDisk() async {
    final rows = await _dao.all();
    return rows.fold<int>(0, (sum, r) => sum + r.bytes);
  }

  void pause(String id) {
    if (_inFlight.contains(id)) _pauseRequested.add(id);
  }

  void cancel(String id) {
    if (_inFlight.contains(id)) {
      _cancelRequested.add(id);
    } else {
      // Not running — just clean any partial + reset to available.
      _cleanPart(id);
      _emit(ModelDownloadState(
          modelId: id, status: ModelDownloadStatus.available));
    }
  }

  Future<void> resume(LocalModelInfo info) => download(info);

  /// Delete a downloaded model (delete-to-reclaim). Removes the file + the
  /// drift row; safe to call even if the file is already gone.
  Future<void> delete(String id) async {
    final f = _finalFile(id);
    if (await f.exists()) await f.delete();
    await _cleanPart(id);
    await _dao.remove(id);
    _emit(ModelDownloadState(
        modelId: id, status: ModelDownloadStatus.available));
  }

  Future<void> _cleanPart(String id) async {
    final p = _partFile(id);
    if (await p.exists()) await p.delete();
  }

  /// Drive a download to completion (or pause / cancel / failure). Idempotent
  /// per model: a second call while one is in flight is ignored.
  Future<void> download(LocalModelInfo info) async {
    final id = info.id;
    if (_inFlight.contains(id)) return;
    _inFlight.add(id);
    _pauseRequested.remove(id);
    _cancelRequested.remove(id);
    try {
      await _modelsDir.create(recursive: true);
      // Already done?
      if (await _dao.getById(id) != null && await _finalFile(id).exists()) {
        _emit(ModelDownloadState(
            modelId: id,
            status: ModelDownloadStatus.downloaded,
            received: info.sizeBytes,
            total: info.sizeBytes));
        return;
      }

      final part = _partFile(id);
      var rangeStart = await part.exists() ? await part.length() : 0;

      _emit(ModelDownloadState(
          modelId: id,
          status: ModelDownloadStatus.queued,
          received: rangeStart));

      var opened = await _opener(info.url, rangeStart: rangeStart);
      // Server ignored our Range on a resume attempt ⇒ restart cleanly.
      if (rangeStart > 0 && !opened.rangeSupported) {
        await _cleanPart(id);
        rangeStart = 0;
        opened = await _opener(info.url, rangeStart: 0);
      }
      final total = opened.totalBytes;

      final sink = part.openWrite(
          mode: rangeStart > 0 ? FileMode.append : FileMode.write);
      var received = rangeStart;
      DateTime lastTick = _clock();
      int lastTickBytes = received;

      _emit(ModelDownloadState(
          modelId: id,
          status: ModelDownloadStatus.downloading,
          received: received,
          total: total));

      try {
        await for (final chunk in opened.chunks) {
          if (_cancelRequested.remove(id)) {
            await sink.close();
            await _cleanPart(id);
            _emit(ModelDownloadState(
                modelId: id, status: ModelDownloadStatus.available));
            return;
          }
          if (_pauseRequested.remove(id)) {
            await sink.flush();
            await sink.close();
            _emit(ModelDownloadState(
                modelId: id,
                status: ModelDownloadStatus.paused,
                received: received,
                total: total));
            return;
          }
          sink.add(chunk);
          received += chunk.length;

          final now = _clock();
          final dtMs = now.difference(lastTick).inMilliseconds;
          double? rate;
          Duration? eta;
          if (dtMs >= 250) {
            rate = (received - lastTickBytes) * 1000.0 / dtMs;
            if (rate > 0 && total > received) {
              eta = Duration(
                  milliseconds: ((total - received) / rate * 1000).round());
            }
            lastTick = now;
            lastTickBytes = received;
          }
          _emit(ModelDownloadState(
              modelId: id,
              status: ModelDownloadStatus.downloading,
              received: received,
              total: total,
              bytesPerSec: rate ?? _states[id]?.bytesPerSec,
              eta: eta ?? _states[id]?.eta));
        }
        await sink.flush();
        await sink.close();
      } catch (e) {
        await sink.flush();
        await sink.close();
        // Keep the `.part` so the next resume picks up where we left off.
        _emit(ModelDownloadState(
            modelId: id,
            status: ModelDownloadStatus.failed,
            received: received,
            total: total,
            error: 'Download failed: $e'));
        return;
      }

      // ── Verify ──────────────────────────────────────────────────────────
      _emit(ModelDownloadState(
          modelId: id,
          status: ModelDownloadStatus.verifying,
          received: received,
          total: total));

      if (info.hasChecksum) {
        final actual = await _sha256OfFile(part);
        if (actual.toLowerCase() != info.sha256.toLowerCase()) {
          // Checksum failure DELETES the partial + surfaces a retry (PRD §5).
          await _cleanPart(id);
          _emit(ModelDownloadState(
              modelId: id,
              status: ModelDownloadStatus.failed,
              received: 0,
              total: total,
              error: 'Checksum mismatch — file was deleted. Tap to retry.'));
          return;
        }
      }

      // ── Commit ──────────────────────────────────────────────────────────
      final finalFile = _finalFile(id);
      if (await finalFile.exists()) await finalFile.delete();
      await part.rename(finalFile.path);
      final bytes = await finalFile.length();
      await _dao.upsert(LocalModelsCompanion(
        id: Value(id),
        path: Value(finalFile.path),
        bytes: Value(bytes),
        sha256: Value(info.sha256),
        status: const Value('downloaded'),
      ));
      _emit(ModelDownloadState(
          modelId: id,
          status: ModelDownloadStatus.downloaded,
          received: bytes,
          total: bytes));
    } on DownloadAuthException catch (e) {
      _emit(ModelDownloadState(
          modelId: id,
          status: ModelDownloadStatus.failed,
          error: e.message));
    } catch (e) {
      _emit(ModelDownloadState(
          modelId: id,
          status: ModelDownloadStatus.failed,
          error: 'Download failed: $e'));
    } finally {
      _inFlight.remove(id);
      _pauseRequested.remove(id);
      _cancelRequested.remove(id);
    }
  }

  /// Reconcile in-memory state with what's already on disk (call on screen
  /// open) so a previously-downloaded model shows as downloaded.
  Future<void> hydrate(Iterable<LocalModelInfo> catalog) async {
    final rows = {for (final r in await _dao.all()) r.id: r};
    for (final m in catalog) {
      if (rows.containsKey(m.id) && await _finalFile(m.id).exists()) {
        _emit(ModelDownloadState(
            modelId: m.id,
            status: ModelDownloadStatus.downloaded,
            received: rows[m.id]!.bytes,
            total: rows[m.id]!.bytes));
      } else if (await _partFile(m.id).exists()) {
        final got = await _partFile(m.id).length();
        _emit(ModelDownloadState(
            modelId: m.id,
            status: ModelDownloadStatus.paused,
            received: got,
            total: m.sizeBytes));
      }
    }
  }

  Future<String> _sha256OfFile(File f) async {
    final digest = await sha256.bind(f.openRead()).first;
    return digest.toString();
  }

  void dispose() {
    for (final c in _controllers.values) {
      c.close();
    }
    _controllers.clear();
  }
}

/// The app-support models directory (`…/local_models/`). Kept out of
/// user-visible storage so the OS can reclaim it under pressure.
final modelsDirProvider = FutureProvider<Directory>((ref) async {
  final base = await getApplicationSupportDirectory();
  final dir = Directory('${base.path}/local_models');
  await dir.create(recursive: true);
  return dir;
});

/// The process-wide Model Manager service. Awaits the models dir; until that
/// resolves the manager screen shows a spinner.
final modelManagerServiceProvider =
    FutureProvider<ModelManagerService>((ref) async {
  final dir = await ref.watch(modelsDirProvider.future);
  final db = ref.watch(appDatabaseProvider);
  // T1.3 — inject the optional HF token so gated model downloads can succeed.
  // The happy path (ungated models) passes null → no Authorization header.
  final hfToken = await ref.watch(hfTokenProvider.future);
  final opener = makeDownloadOpener(hfToken: hfToken);
  final service = ModelManagerService(
    dao: db.localModelsDao,
    modelsDir: dir,
    opener: opener,
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Reactive "is the offline-ask lane available?" flag (≥1 model downloaded).
final offlineAskAvailableProvider = StreamProvider<bool>((ref) async* {
  final db = ref.watch(appDatabaseProvider);
  yield* db.localModelsDao.watchAll().map((rows) => rows.isNotEmpty);
});
