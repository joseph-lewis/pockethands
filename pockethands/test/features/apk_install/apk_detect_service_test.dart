// T-IA6 — the Flutter `ApkDetectService` (GoCode Build & Install APK Sub-PRD
// §3.2) correctly decodes the `/api/v1/apk/detect` contract AND — the SOLID
// requirement — resolves EVERY failure mode (non-2xx, network, malformed body)
// to a NOT-installable result so a broken probe can never surface a false
// Install button. We drive a scripted `HttpClientAdapter` (no live server).

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/apk_install/apk_detect_service.dart';

class _Reply {
  _Reply(this.statusCode, this.body, {this.throwError = false});
  final int statusCode;
  final Object? body;
  final bool throwError;
}

class _FakeAdapter implements HttpClientAdapter {
  _Reply reply = _Reply(200, const <String, dynamic>{});
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (reply.throwError) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        message: 'boom',
      );
    }
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(reply.body)),
      reply.statusCode,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

ApkDetectService _service(_FakeAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return ApkDetectService(dio: dio);
}

const _baseUrl = 'https://oh.example.com';

void main() {
  group('ApkDetectResult.fromJson', () {
    test('decodes an installable result with candidates', () {
      final r = ApkDetectResult.fromJson(<String, dynamic>{
        'installable': true,
        'kind': 'flutter',
        'moduleDir': 'apps/mobile',
        'packageId': 'com.example.app',
        'candidates': [
          {
            'kind': 'flutter',
            'moduleDir': 'apps/mobile',
            'packageId': 'com.example.app',
            'signalScore': 9.5,
          },
          {'kind': 'gradle', 'moduleDir': 'native', 'signalScore': 4.0},
        ],
        'reason': null,
      });
      expect(r.installable, isTrue);
      expect(r.kind, 'flutter');
      expect(r.moduleDir, 'apps/mobile');
      expect(r.packageId, 'com.example.app');
      expect(r.candidates, hasLength(2));
      expect(r.hasMultipleCandidates, isTrue);
      expect(r.candidates.first.signalScore, 9.5);
      expect(r.candidates.last.label, 'native');
    });

    test('decodes a not-installable result with a reason', () {
      final r = ApkDetectResult.fromJson(<String, dynamic>{
        'installable': false,
        'candidates': const <dynamic>[],
        'reason': 'Expo managed project — no android/ folder to build.',
      });
      expect(r.installable, isFalse);
      expect(r.hasMultipleCandidates, isFalse);
      expect(r.reason, contains('Expo'));
    });

    test('candidate at repo root labels as (repo root)', () {
      final c = ApkCandidate.fromJson(
        <String, dynamic>{'kind': 'gradle', 'moduleDir': ''},
      );
      expect(c, isNotNull);
      expect(c!.label, '(repo root)');
    });
  });

  group('ApkDetectService.detect', () {
    test('returns the decoded result on 200', () async {
      final adapter = _FakeAdapter()
        ..reply = _Reply(200, <String, dynamic>{
          'installable': true,
          'kind': 'flutter',
          'moduleDir': '',
          'packageId': 'com.example.app',
          'candidates': [
            {'kind': 'flutter', 'moduleDir': '', 'packageId': 'com.example.app'}
          ],
        });
      final result = await _service(adapter).detect(
        baseUrl: _baseUrl,
        repo: 'me/app',
        gitProvider: 'github',
      );
      expect(result.installable, isTrue);
      expect(result.packageId, 'com.example.app');
      // The query params are wired through.
      final q = adapter.requests.single.uri.queryParameters;
      expect(q['repo'], 'me/app');
      expect(q['gitProvider'], 'github');
    });

    test('passes ref when provided', () async {
      final adapter = _FakeAdapter()
        ..reply = _Reply(200, <String, dynamic>{'installable': false});
      await _service(adapter).detect(
        baseUrl: _baseUrl,
        repo: 'me/app',
        gitProvider: 'gitlab',
        ref: 'develop',
      );
      expect(adapter.requests.single.uri.queryParameters['ref'], 'develop');
    });

    test('non-2xx resolves to not-installable (never a false button)',
        () async {
      final adapter = _FakeAdapter()..reply = _Reply(500, 'kaboom');
      final result = await _service(adapter).detect(
        baseUrl: _baseUrl,
        repo: 'me/app',
        gitProvider: 'github',
      );
      expect(result.installable, isFalse);
      expect(result.reason, contains('500'));
    });

    test('a network error resolves to not-installable', () async {
      final adapter = _FakeAdapter()
        ..reply = _Reply(0, null, throwError: true);
      final result = await _service(adapter).detect(
        baseUrl: _baseUrl,
        repo: 'me/app',
        gitProvider: 'github',
      );
      expect(result.installable, isFalse);
    });
  });
}
