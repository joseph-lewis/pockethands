// I1 (Web build & deploy) — headless coverage for the DETECT leg of the
// clone→detect→build→publish chain. `WebDetectService` is the web sibling of
// `ApkDetectService`: it decodes the `/api/v1/web/detect` contract AND — the
// SOLID requirement (PRD §3.1) — resolves EVERY failure mode (non-2xx, network,
// malformed body) to a NOT-installable result so a broken probe can never
// surface a false "Web" Install button. We drive a scripted `HttpClientAdapter`
// (no live server); the full live deploy is the emulator/Marionette E2E step.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/web_install/web_detect_service.dart';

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

WebDetectService _service(_FakeAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return WebDetectService(dio: dio);
}

const _baseUrl = 'https://oh.example.com';

void main() {
  group('WebCandidate.fromJson', () {
    test('decodes a full candidate', () {
      final c = WebCandidate.fromJson(<String, dynamic>{
        'kind': 'vite',
        'moduleDir': 'apps/web',
        'buildCmd': 'npm ci && npm run build',
        'outputDir': 'dist',
        'hostMode': 'static',
        'packageManager': 'pnpm',
        'signalScore': 8.5,
      });
      expect(c, isNotNull);
      expect(c!.kind, 'vite');
      expect(c.moduleDir, 'apps/web');
      expect(c.buildCmd, 'npm ci && npm run build');
      expect(c.outputDir, 'dist');
      expect(c.hostMode, 'static');
      expect(c.packageManager, 'pnpm');
      expect(c.signalScore, 8.5);
      expect(c.label, 'apps/web');
    });

    test('candidate at repo root labels as (repo root)', () {
      final c = WebCandidate.fromJson(
        <String, dynamic>{'kind': 'static', 'moduleDir': ''},
      );
      expect(c, isNotNull);
      expect(c!.label, '(repo root)');
      expect(c.signalScore, 0);
    });

    test('a non-map or a missing/empty kind rejects to null', () {
      expect(WebCandidate.fromJson('not a map'), isNull);
      expect(WebCandidate.fromJson(<String, dynamic>{}), isNull);
      expect(
        WebCandidate.fromJson(<String, dynamic>{'kind': ''}),
        isNull,
      );
    });

    test('round-trips through toJson/fromJson', () {
      const original = WebCandidate(
        kind: 'next',
        moduleDir: 'web',
        buildCmd: 'npm run build',
        outputDir: '.next',
        hostMode: 'container',
        packageManager: 'npm',
        signalScore: 7,
      );
      final restored = WebCandidate.fromJson(original.toJson());
      expect(restored, equals(original));
    });
  });

  group('WebDetectResult.fromJson', () {
    test('decodes an installable result with multiple candidates', () {
      final r = WebDetectResult.fromJson(<String, dynamic>{
        'installable': true,
        'kind': 'vite',
        'moduleDir': 'apps/web',
        'buildCmd': 'npm ci && npm run build',
        'outputDir': 'dist',
        'hostMode': 'static',
        'packageManager': 'pnpm',
        'slugSuggestion': 'my-web-app',
        'candidates': [
          {'kind': 'vite', 'moduleDir': 'apps/web', 'signalScore': 8.5},
          {'kind': 'static', 'moduleDir': 'docs', 'signalScore': 3.0},
        ],
        'reason': null,
      });
      expect(r.installable, isTrue);
      expect(r.kind, 'vite');
      expect(r.moduleDir, 'apps/web');
      expect(r.slugSuggestion, 'my-web-app');
      expect(r.candidates, hasLength(2));
      expect(r.hasMultipleCandidates, isTrue);
      expect(r.candidates.first.signalScore, 8.5);
      expect(r.candidates.last.label, 'docs');
    });

    test('decodes a not-installable result with a reason', () {
      final r = WebDetectResult.fromJson(<String, dynamic>{
        'installable': false,
        'candidates': const <dynamic>[],
        'reason': 'No web app module found in the repo tree.',
      });
      expect(r.installable, isFalse);
      expect(r.hasMultipleCandidates, isFalse);
      expect(r.reason, contains('No web app'));
    });

    test('a malformed body decodes to not-installable, never throws', () {
      final r = WebDetectResult.fromJson('not a map');
      expect(r.installable, isFalse);
      expect(r.reason, contains('Malformed'));
    });

    test('skips malformed candidate entries but keeps valid ones', () {
      final r = WebDetectResult.fromJson(<String, dynamic>{
        'installable': true,
        'candidates': [
          {'kind': 'vite', 'moduleDir': 'a'},
          'garbage',
          {'kind': ''}, // rejected (empty kind)
          {'kind': 'static', 'moduleDir': 'b'},
        ],
      });
      expect(r.candidates, hasLength(2));
      expect(r.candidates.map((c) => c.kind), <String>['vite', 'static']);
    });

    test('round-trips an installable result through the detect cache', () {
      const original = WebDetectResult(
        installable: true,
        kind: 'vite',
        moduleDir: 'web',
        buildCmd: 'npm run build',
        outputDir: 'dist',
        hostMode: 'static',
        packageManager: 'npm',
        slugSuggestion: 'my-app',
        candidates: <WebCandidate>[
          WebCandidate(kind: 'vite', moduleDir: 'web', signalScore: 6),
        ],
      );
      final restored = WebDetectResult.fromJson(original.toJson());
      expect(restored.installable, isTrue);
      expect(restored.kind, 'vite');
      expect(restored.slugSuggestion, 'my-app');
      expect(restored.candidates, hasLength(1));
      expect(restored.candidates.single.kind, 'vite');
    });
  });

  group('WebDetectService.detect', () {
    test('returns the decoded result on 200 and wires query params', () async {
      final adapter = _FakeAdapter()
        ..reply = _Reply(200, <String, dynamic>{
          'installable': true,
          'kind': 'vite',
          'moduleDir': '',
          'slugSuggestion': 'me-app',
          'candidates': [
            {'kind': 'vite', 'moduleDir': ''}
          ],
        });
      final result = await _service(adapter).detect(
        baseUrl: _baseUrl,
        repo: 'me/app',
        gitProvider: 'github',
      );
      expect(result.installable, isTrue);
      expect(result.slugSuggestion, 'me-app');
      final q = adapter.requests.single.uri.queryParameters;
      expect(q['repo'], 'me/app');
      expect(q['gitProvider'], 'github');
      expect(q.containsKey('ref'), isFalse);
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

    test('an empty ref is omitted from the query', () async {
      final adapter = _FakeAdapter()
        ..reply = _Reply(200, <String, dynamic>{'installable': false});
      await _service(adapter).detect(
        baseUrl: _baseUrl,
        repo: 'me/app',
        gitProvider: 'github',
        ref: '',
      );
      expect(
        adapter.requests.single.uri.queryParameters.containsKey('ref'),
        isFalse,
      );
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
      expect(result.reason, contains("Couldn't reach"));
    });
  });
}
