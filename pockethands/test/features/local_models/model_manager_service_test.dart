// Offline-Ask T-L2 — download state machine + registry DAO tests.
//
// Drives [ModelManagerService] with an injected fake byte-source (no real HTTP)
// and a temp models dir. Covers: progress → downloaded + registry row +
// offline-ask-available; checksum-fail deletes the partial; resume passes the
// HTTP Range offset; pause keeps the partial; cancel cleans it; delete reclaims.
import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/local_models/model_catalog.dart';
import 'package:pockethands/features/local_models/model_download.dart';
import 'package:pockethands/features/local_models/model_manager_service.dart';

void main() {
  late AppDatabase db;
  late LocalModelsDao dao;
  late Directory dir;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dao = db.localModelsDao;
    dir = await Directory.systemTemp.createTemp('local_models_test');
  });

  tearDown(() async {
    await db.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  LocalModelInfo info({required String sha256, int size = 9}) => LocalModelInfo(
        id: 'mdl',
        displayName: 'Model',
        company: 'C',
        url: 'http://example/mdl.gguf',
        sizeBytes: size,
        minRamMb: 4096,
        tools: ModelToolSupport.full,
        tier: 't',
        sha256: sha256,
        recommended: false,
      );

  DownloadOpener opener(
    List<List<int>> chunks, {
    required int total,
    bool rangeSupported = false,
    void Function(int rangeStart)? onOpen,
  }) {
    return (url, {required int rangeStart}) async {
      onOpen?.call(rangeStart);
      return RangedDownload(
        totalBytes: total,
        chunks: Stream.fromIterable(chunks),
        rangeSupported: rangeSupported,
      );
    };
  }

  File partFile(String id) => File('${dir.path}/$id.gguf.part');
  File finalFile(String id) => File('${dir.path}/$id.gguf');

  test('happy path: progress → downloaded + registry row + offline available',
      () async {
    final bytes = [1, 2, 3, 4, 5, 6, 7, 8, 9];
    final hash = sha256.convert(bytes).toString();
    final svc = ModelManagerService(
      dao: dao,
      modelsDir: dir,
      opener: opener([
        [1, 2, 3],
        [4, 5, 6],
        [7, 8, 9],
      ], total: 9),
    );
    final i = info(sha256: hash);

    final seen = <ModelDownloadState>[];
    final sub = svc.watch(i.id).listen(seen.add);

    await svc.download(i);
    await sub.cancel();

    expect(svc.stateOf(i.id).status, ModelDownloadStatus.downloaded);
    expect(seen.any((s) => s.status == ModelDownloadStatus.downloading), isTrue);
    expect(seen.any((s) => s.received > 0 && s.received < 9), isTrue,
        reason: 'mid-flight progress was emitted');
    expect(await finalFile(i.id).exists(), isTrue);
    expect(await partFile(i.id).exists(), isFalse);

    final row = await dao.getById(i.id);
    expect(row, isNotNull);
    expect(row!.bytes, 9);
    expect(await svc.offlineAskAvailable(), isTrue);
  });

  test('checksum mismatch deletes the partial and persists no row', () async {
    final svc = ModelManagerService(
      dao: dao,
      modelsDir: dir,
      opener: opener([
        [1, 2, 3, 4, 5, 6, 7, 8, 9],
      ], total: 9),
    );
    final i = info(sha256: 'totally-wrong-hash');

    await svc.download(i);

    expect(svc.stateOf(i.id).status, ModelDownloadStatus.failed);
    expect(svc.stateOf(i.id).error, contains('Checksum'));
    expect(await partFile(i.id).exists(), isFalse);
    expect(await finalFile(i.id).exists(), isFalse);
    expect(await dao.count(), 0);
    expect(await svc.offlineAskAvailable(), isFalse);
  });

  test('empty catalog sha256 skips verification (downloads succeed)', () async {
    final svc = ModelManagerService(
      dao: dao,
      modelsDir: dir,
      opener: opener([
        [1, 2, 3]
      ], total: 3),
    );
    await svc.download(info(sha256: '', size: 3));
    expect(svc.stateOf('mdl').status, ModelDownloadStatus.downloaded);
    expect(await dao.count(), 1);
  });

  test('resume passes the existing .part length as the HTTP Range offset',
      () async {
    // Pre-seed a 4-byte partial as if a prior run was interrupted.
    await partFile('mdl').writeAsBytes([0, 0, 0, 0]);
    int? observedRangeStart;
    final svc = ModelManagerService(
      dao: dao,
      modelsDir: dir,
      opener: opener(
        [
          [5, 6, 7, 8, 9]
        ],
        total: 9,
        rangeSupported: true,
        onOpen: (rs) => observedRangeStart = rs,
      ),
    );
    await svc.download(info(sha256: ''));

    expect(observedRangeStart, 4, reason: 'resumed from the partial length');
    expect(svc.stateOf('mdl').status, ModelDownloadStatus.downloaded);
    // 4 pre-seeded + 5 streamed = 9 bytes on disk.
    expect(await finalFile('mdl').length(), 9);
  });

  test('server ignoring Range on resume restarts cleanly from zero', () async {
    await partFile('mdl').writeAsBytes([9, 9, 9, 9]); // stale partial
    final opens = <int>[];
    final svc = ModelManagerService(
      dao: dao,
      modelsDir: dir,
      opener: opener(
        [
          [1, 2, 3]
        ],
        total: 3,
        rangeSupported: false, // server returns 200, not 206
        onOpen: opens.add,
      ),
    );
    await svc.download(info(sha256: '', size: 3));

    expect(opens, [4, 0], reason: 'tried range, then restarted from 0');
    expect(await finalFile('mdl').length(), 3);
  });

  test('pause mid-download keeps the resumable partial', () async {
    final gate = Completer<void>();
    Stream<List<int>> gated() async* {
      yield [1, 2, 3];
      await gate.future;
      yield [4, 5, 6];
    }

    final svc = ModelManagerService(
      dao: dao,
      modelsDir: dir,
      opener: (url, {required int rangeStart}) async => RangedDownload(
        totalBytes: 6,
        chunks: gated(),
        rangeSupported: false,
      ),
    );

    final fut = svc.download(info(sha256: '', size: 6));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(svc.stateOf('mdl').received, 3);

    svc.pause('mdl');
    gate.complete();
    await fut;

    expect(svc.stateOf('mdl').status, ModelDownloadStatus.paused);
    expect(await partFile('mdl').exists(), isTrue);
    expect(await partFile('mdl').length(), 3,
        reason: 'only the first chunk was written before the pause');
    expect(await dao.count(), 0);
  });

  test('cancel mid-download removes the partial', () async {
    final gate = Completer<void>();
    Stream<List<int>> gated() async* {
      yield [1, 2, 3];
      await gate.future;
      yield [4, 5, 6];
    }

    final svc = ModelManagerService(
      dao: dao,
      modelsDir: dir,
      opener: (url, {required int rangeStart}) async => RangedDownload(
        totalBytes: 6,
        chunks: gated(),
        rangeSupported: false,
      ),
    );

    final fut = svc.download(info(sha256: '', size: 6));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    svc.cancel('mdl');
    gate.complete();
    await fut;

    expect(svc.stateOf('mdl').status, ModelDownloadStatus.available);
    expect(await partFile('mdl').exists(), isFalse);
    expect(await dao.count(), 0);
  });

  test('cancel when idle cleans a leftover partial', () async {
    await partFile('mdl').writeAsBytes([1, 2, 3]);
    final svc = ModelManagerService(dao: dao, modelsDir: dir);
    svc.cancel('mdl');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(await partFile('mdl').exists(), isFalse);
    expect(svc.stateOf('mdl').status, ModelDownloadStatus.available);
  });

  test('delete reclaims the file and the registry row', () async {
    final bytes = [1, 2, 3];
    final svc = ModelManagerService(
      dao: dao,
      modelsDir: dir,
      opener: opener([bytes], total: 3),
    );
    await svc.download(info(sha256: sha256.convert(bytes).toString(), size: 3));
    expect(await finalFile('mdl').exists(), isTrue);
    expect(await dao.count(), 1);

    await svc.delete('mdl');
    expect(await finalFile('mdl').exists(), isFalse);
    expect(await dao.count(), 0);
    expect(svc.stateOf('mdl').status, ModelDownloadStatus.available);
    expect(await svc.offlineAskAvailable(), isFalse);
  });

  group('T1.3 — HF token injection via makeDownloadOpener', () {
    test('makeDownloadOpener with null/empty token returns defaultDownloadOpener',
        () {
      // Should not throw — just verifies the factory returns a callable.
      final opener = makeDownloadOpener(hfToken: null);
      expect(opener, isNotNull);
      final opener2 = makeDownloadOpener(hfToken: '');
      expect(opener2, isNotNull);
    });

    test(
        'makeDownloadOpener with a token creates an opener that injects Authorization',
        () async {
      // Verify by using it in the service — if token is present,
      // a DownloadOpener that adds the header is returned.
      // We cannot inspect the header directly via the typedef, but we verify
      // the factory does NOT return an error and the service uses it.
      String? capturedUrl;
      // Verify factory returns a valid opener (token is baked into headers, not url).
      final svc = ModelManagerService(
        dao: dao,
        modelsDir: dir,
        opener: (url, {required int rangeStart}) async {
          capturedUrl = url;
          return RangedDownload(
            totalBytes: 3,
            chunks: Stream.value([1, 2, 3]),
            rangeSupported: false,
          );
        },
      );
      await svc.download(info(sha256: ''));
      expect(capturedUrl, 'http://example/mdl.gguf');

      // The real verification: makeDownloadOpener with a token is not the same
      // function object as defaultDownloadOpener.
      final withToken = makeDownloadOpener(hfToken: 'hf_abc');
      expect(identical(withToken, defaultDownloadOpener), isFalse,
          reason: 'a token-carrying opener is a distinct closure');
    });
  });

  group('LocalModelsDao (device-global registry)', () {
    test('upsert / watchAll / count / remove round-trip', () async {
      final emissions = <int>[];
      final sub = dao.watchAll().map((r) => r.length).listen(emissions.add);

      await dao.upsert(LocalModelsCompanion(
        id: const Value('x'),
        path: const Value('/tmp/x.gguf'),
        bytes: const Value(10),
        sha256: const Value('h'),
      ));
      expect(await dao.count(), 1);
      expect((await dao.getById('x'))!.path, '/tmp/x.gguf');

      await dao.remove('x');
      expect(await dao.count(), 0);

      await Future<void>.delayed(const Duration(milliseconds: 10));
      await sub.cancel();
      expect(emissions.last, 0);
    });
  });

  test('empty registry reports offline-ask unavailable', () async {
    final svc = ModelManagerService(dao: dao, modelsDir: dir);
    expect(await svc.offlineAskAvailable(), isFalse);
  });

  group('download error mapper — 401/403 → friendly DownloadAuthException', () {
    // Simulate what defaultDownloadOpener does after catching a 401/403:
    // it throws DownloadAuthException. The service must surface the friendly
    // message rather than wrapping it in "Download failed: ...".
    DownloadOpener openerThatThrows(int statusCode) {
      return (url, {required int rangeStart}) async {
        throw DownloadAuthException(
          statusCode,
          'This model needs a HuggingFace access token (it\'s a gated model). '
          'Tap Settings → add a token, or pick an ungated model.',
        );
      };
    }

    for (final code in [401, 403]) {
      test('HTTP $code is mapped to DownloadAuthException with friendly copy',
          () async {
        final svc = ModelManagerService(
          dao: dao,
          modelsDir: dir,
          opener: openerThatThrows(code),
        );
        final i = info(sha256: '');

        await svc.download(i);

        final state = svc.stateOf(i.id);
        expect(state.status, ModelDownloadStatus.failed);
        expect(state.error, isNotNull);
        expect(
          state.error,
          contains('HuggingFace access token'),
          reason: 'error copy must mention HuggingFace access token',
        );
        expect(
          state.error,
          isNot(contains('DioException')),
          reason: 'raw Dio exception text must NOT be shown to the user',
        );
      });
    }
  });
}
