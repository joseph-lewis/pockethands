// T-IA6 — the Flutter `ApkBuildService` (GoCode Build & Install APK Sub-PRD §2)
// drives the four build-farm endpoints the live build sheet needs: it starts a
// build, parses the SSE stage stream, decodes the terminal result, and
// downloads + sha256-verifies the signed APK before the native install. We
// script an `HttpClientAdapter` + a temp download dir so the whole contract is
// locked with no live server or device.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_build_service.dart';

class _Reply {
  _Reply(this.statusCode, this.bytes, {this.headers = const {}});
  final int statusCode;
  final List<int> bytes;
  final Map<String, List<String>> headers;

  factory _Reply.json(int code, Object? body) => _Reply(
        code,
        utf8.encode(jsonEncode(body)),
        headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>['application/json'],
        },
      );
}

class _FakeAdapter implements HttpClientAdapter {
  final Map<String, _Reply> _rules = <String, _Reply>{};
  final List<RequestOptions> requests = <RequestOptions>[];
  final List<String> bodies = <String>[];

  void on(String suffix, _Reply reply) => _rules[suffix] = reply;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requestStream != null) {
      final chunks = <int>[];
      await for (final c in requestStream) {
        chunks.addAll(c);
      }
      bodies.add(utf8.decode(chunks));
    } else {
      bodies.add('');
    }
    final keys = _rules.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    _Reply? reply;
    for (final k in keys) {
      if (options.uri.path.endsWith(k)) {
        reply = _rules[k];
        break;
      }
    }
    reply ??= _Reply.json(200, const <String, Object>{});
    return ResponseBody.fromBytes(reply.bytes, reply.statusCode,
        headers: reply.headers);
  }

  @override
  void close({bool force = false}) {}
}

ApkBuildService _service(_FakeAdapter adapter, {Directory? dir}) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  if (dir != null) {
    return ApkBuildService(dio: dio, dirResolver: () async => dir);
  }
  return ApkBuildService(dio: dio);
}

const _baseUrl = 'https://oh.example.com';

void main() {
  group('ApkBuildResult.fromJson', () {
    test('decodes a success result with timings', () {
      final r = ApkBuildResult.fromJson(<String, dynamic>{
        'buildId': 'abc',
        'status': 'ok',
        'kind': 'flutter',
        'moduleDir': '',
        'packageId': 'com.example.app',
        'versionName': '1.2.3',
        'versionCode': 42,
        'sha256': 'deadbeef',
        'size': 1024,
        'apkUrl': '/api/v1/apk/build/abc/apk',
        'timingsMs': {'cloning': 1000, 'building': 5000},
      });
      expect(r.isOk, isTrue);
      expect(r.packageId, 'com.example.app');
      expect(r.versionCode, 42);
      expect(r.apkUrl, '/api/v1/apk/build/abc/apk');
      expect(r.totalServerMs, 6000);
    });

    test('decodes an error result with the classified hint', () {
      final r = ApkBuildResult.fromJson(<String, dynamic>{
        'buildId': 'abc',
        'status': 'error',
        'stage': 'building',
        'reason': 'build_failed',
        'logTail': 'gradle exploded',
        'classified': {'kind': 'gradle_version_mismatch', 'hint': 'bump it'},
      });
      expect(r.isError, isTrue);
      expect(r.errorStage, 'building');
      expect(r.classified?['hint'], 'bump it');
    });
  });

  group('parseSse', () {
    test('parses stage frames then a terminal ok frame', () async {
      const sse = 'event: cloning\n'
          'data: {"stage":"cloning","status":"cloning"}\n'
          '\n'
          'event: building\n'
          'data: {"stage":"building","status":"building"}\n'
          '\n'
          'event: ok\n'
          'data: {"stage":"ok","status":"ok","buildId":"abc","apkUrl":"/x"}\n'
          '\n';
      final events = await ApkBuildService.parseSse(
        Stream<List<int>>.value(utf8.encode(sse)),
      ).toList();
      expect(events, hasLength(3));
      expect(events[0].stage, 'cloning');
      expect(events[0].isTerminal, isFalse);
      expect(events.last.isOk, isTrue);
      expect(events.last.isTerminal, isTrue);
      expect(ApkBuildResult.fromJson(events.last.data).apkUrl, '/x');
    });

    test('flags a heartbeat frame', () async {
      const sse = 'event: heartbeat\n'
          'data: {"at":"now","elapsed_sec":30}\n'
          '\n';
      final events = await ApkBuildService.parseSse(
        Stream<List<int>>.value(utf8.encode(sse)),
      ).toList();
      expect(events.single.isHeartbeat, isTrue);
      expect(events.single.isTerminal, isFalse);
    });
  });

  group('startBuild', () {
    test('returns the buildId on 2xx', () async {
      final adapter = _FakeAdapter()
        ..on('/apk/build',
            _Reply.json(200, {'buildId': 'xyz', 'status': 'queued'}));
      final id = await _service(adapter).startBuild(
        baseUrl: _baseUrl,
        repo: 'me/app',
        gitProvider: 'github',
        moduleDir: 'apps/mobile',
      );
      expect(id, 'xyz');
      expect(jsonDecode(adapter.bodies.single)['moduleDir'], 'apps/mobile');
    });

    test('429 surfaces as an in-flight exception', () async {
      final adapter = _FakeAdapter()
        ..on('/apk/build',
            _Reply.json(429, {'reason': 'build_in_flight', 'detail': 'wait'}));
      await expectLater(
        _service(adapter).startBuild(
          baseUrl: _baseUrl,
          repo: 'me/app',
          gitProvider: 'github',
        ),
        throwsA(isA<ApkBuildException>()
            .having((e) => e.isInFlight, 'isInFlight', isTrue)),
      );
    });
  });

  group('streamBuild', () {
    test('yields decoded events from the SSE endpoint', () async {
      const sse = 'event: cloning\ndata: {"status":"cloning"}\n\n'
          'event: ok\ndata: {"status":"ok","buildId":"abc"}\n\n';
      final adapter = _FakeAdapter()
        ..on('/stream', _Reply(200, utf8.encode(sse)));
      final events = await _service(adapter)
          .streamBuild(baseUrl: _baseUrl, buildId: 'abc')
          .toList();
      expect(events.map((e) => e.status), ['cloning', 'ok']);
    });
  });

  group('downloadApk', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('apk_dl_test'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('writes the APK and verifies a matching sha256', () async {
      final payload = utf8.encode('PK\x03\x04 fake apk bytes');
      final expected = sha256.convert(payload).toString();
      final adapter = _FakeAdapter()
        ..on('/apk', _Reply(200, payload, headers: {
          'x-apk-size': ['${payload.length}'],
        }));
      final progress = <int>[];
      final file = await _service(adapter, dir: tmp).downloadApk(
        baseUrl: _baseUrl,
        buildId: 'abc',
        apkUrl: '/api/v1/apk/build/abc/apk',
        expectedSha256: expected,
        expectedSize: payload.length,
        onProgress: (r, t) => progress.add(r),
      );
      expect(await file.exists(), isTrue);
      expect(await file.readAsBytes(), payload);
      expect(file.path.endsWith('abc.apk'), isTrue);
      expect(progress.last, payload.length);
      // The .part staging file is gone after the rename.
      expect(File('${tmp.path}/abc.apk.part').existsSync(), isFalse);
    });

    test('rejects a checksum mismatch and deletes the partial', () async {
      final payload = utf8.encode('corrupt');
      final adapter = _FakeAdapter()..on('/apk', _Reply(200, payload));
      await expectLater(
        _service(adapter, dir: tmp).downloadApk(
          baseUrl: _baseUrl,
          buildId: 'abc',
          apkUrl: '/api/v1/apk/build/abc/apk',
          expectedSha256: 'not-the-real-hash',
        ),
        throwsA(isA<ApkBuildException>()
            .having((e) => e.reason, 'reason', 'sha256_mismatch')),
      );
      expect(File('${tmp.path}/abc.apk').existsSync(), isFalse);
      expect(File('${tmp.path}/abc.apk.part').existsSync(), isFalse);
    });
  });
}
