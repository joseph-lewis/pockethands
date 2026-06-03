// Tests for [AutopilotClassifierApi] + [AutopilotClassification] (PRD §4 / §6.1
// Phase 3). Covers the JSON parse + the error→fallback path (the tracker's
// acceptance line for this task).
//
// Strategy mirrors `test/services/auth/whoami_service_test.dart`: install a
// fake [HttpClientAdapter] under a fresh [Dio] so the client's real
// `validateStatus`, decode, and swallow-all-errors branches execute against the
// production code path.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/services/autopilot_classifier_api.dart';

class _CapturingAdapter implements HttpClientAdapter {
  _CapturingAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  RequestOptions? lastOptions;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<dynamic>? cancelFuture,
  ) async {
    lastOptions = options;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, {int status = 200}) {
  return ResponseBody.fromBytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: const {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

ResponseBody _text(String body, {int status = 200}) {
  return ResponseBody.fromBytes(
    utf8.encode(body),
    status,
    headers: const {
      Headers.contentTypeHeader: ['text/plain'],
    },
  );
}

Dio _buildDio(_CapturingAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return dio;
}

const String _baseUrl = 'http://example.test';

void main() {
  group('AutopilotClassification.fromJson', () {
    test('parses a well-formed autopilot verdict', () {
      final c = AutopilotClassification.fromJson(<String, Object?>{
        'route': 'autopilot',
        'confidence': 0.92,
        'reason': 'multi-step build across files',
        'source': 'llm',
      });

      expect(c.route, 'autopilot');
      expect(c.confidence, 0.92);
      expect(c.reason, 'multi-step build across files');
      expect(c.source, 'llm');
    });

    test('clamps an out-of-range confidence into [0, 1]', () {
      expect(
        AutopilotClassification.fromJson(
            <String, Object?>{'route': 'autopilot', 'confidence': 1.5}).confidence,
        1.0,
      );
      expect(
        AutopilotClassification.fromJson(
            <String, Object?>{'route': 'autopilot', 'confidence': -3}).confidence,
        0.0,
      );
    });

    test('coerces an unknown / empty route to "agent"', () {
      expect(
        AutopilotClassification.fromJson(
            <String, Object?>{'route': 'loop', 'confidence': 0.99}).route,
        'agent',
      );
      expect(
        AutopilotClassification.fromJson(<String, Object?>{'confidence': 0.5})
            .route,
        'agent',
      );
    });

    test('parses a string confidence and normalises route casing', () {
      final c = AutopilotClassification.fromJson(<String, Object?>{
        'route': 'AUTOPILOT',
        'confidence': '0.7',
      });
      expect(c.route, 'autopilot');
      expect(c.confidence, 0.7);
    });

    test('a null / non-map body yields the fallback', () {
      expect(AutopilotClassification.fromJson(null).source, 'fallback');
      expect(AutopilotClassification.fromJson('nope').route, 'agent');
      expect(AutopilotClassification.fromJson(42).confidence, 0.0);
    });

    test('fallback is route agent, zero confidence, source fallback', () {
      const f = AutopilotClassification.fallback;
      expect(f.route, 'agent');
      expect(f.confidence, 0.0);
      expect(f.source, 'fallback');
    });
  });

  group('AutopilotClassifierApi.classify', () {
    test('returns the server verdict on a clean 200', () async {
      final adapter = _CapturingAdapter((_) async => _json(<String, Object?>{
            'route': 'autopilot',
            'confidence': 0.88,
            'reason': 'big job',
            'source': 'llm',
          }));
      final api = AutopilotClassifierApi(dio: _buildDio(adapter));

      final c = await api.classify(
        baseUrl: _baseUrl,
        message: 'migrate the whole codebase to null safety',
        conversationId: 'conv-1',
      );

      expect(c.route, 'autopilot');
      expect(c.confidence, 0.88);
      expect(c.source, 'llm');
    });

    test('POSTs to /api/v1/ralph/classify with the expected body', () async {
      final adapter = _CapturingAdapter(
          (_) async => _json(<String, Object?>{'route': 'agent'}));
      final api = AutopilotClassifierApi(dio: _buildDio(adapter));

      await api.classify(
        baseUrl: _baseUrl,
        message: 'hello',
        conversationId: 'conv-9',
        selectedRepository: 'octocat/hello',
      );

      final opts = adapter.lastOptions!;
      expect(opts.method, 'POST');
      expect(opts.path, '$_baseUrl/api/v1/ralph/classify');
      final body = opts.data as Map;
      expect(body['message'], 'hello');
      expect(body['conversation_id'], 'conv-9');
      expect(body['selected_repository'], 'octocat/hello');
    });

    test('omits selected_repository when null', () async {
      final adapter = _CapturingAdapter(
          (_) async => _json(<String, Object?>{'route': 'agent'}));
      final api = AutopilotClassifierApi(dio: _buildDio(adapter));

      await api.classify(
        baseUrl: _baseUrl,
        message: 'hi',
        conversationId: 'conv-2',
      );

      final body = adapter.lastOptions!.data as Map;
      expect(body.containsKey('selected_repository'), isFalse);
    });

    test('a non-2xx status degrades to the fallback (no throw)', () async {
      final adapter = _CapturingAdapter(
          (_) async => _text('boom', status: 500));
      final api = AutopilotClassifierApi(dio: _buildDio(adapter));

      final c = await api.classify(
        baseUrl: _baseUrl,
        message: 'anything',
        conversationId: 'conv-3',
      );

      expect(c.route, 'agent');
      expect(c.confidence, 0.0);
      expect(c.source, 'fallback');
    });

    test('a transport error degrades to the fallback (no throw)', () async {
      final adapter = _CapturingAdapter((opts) async {
        throw DioException.connectionError(
          requestOptions: opts,
          reason: 'host unreachable',
        );
      });
      final api = AutopilotClassifierApi(dio: _buildDio(adapter));

      final c = await api.classify(
        baseUrl: _baseUrl,
        message: 'anything',
        conversationId: 'conv-4',
      );

      expect(c.source, 'fallback');
      expect(c.route, 'agent');
    });

    test('a malformed body degrades to the fallback', () async {
      final adapter = _CapturingAdapter(
          (_) async => _text('not json at all', status: 200));
      final api = AutopilotClassifierApi(dio: _buildDio(adapter));

      final c = await api.classify(
        baseUrl: _baseUrl,
        message: 'anything',
        conversationId: 'conv-5',
      );

      expect(c.source, 'fallback');
      expect(c.route, 'agent');
    });

    test('an unconfigured base URL degrades to the fallback', () async {
      final adapter = _CapturingAdapter(
          (_) async => _json(<String, Object?>{'route': 'autopilot'}));
      final api = AutopilotClassifierApi(dio: _buildDio(adapter));

      final c = await api.classify(
        baseUrl: '',
        message: 'anything',
        conversationId: 'conv-6',
      );

      expect(c.source, 'fallback');
      expect(adapter.lastOptions, isNull); // never hit the network
    });
  });
}
