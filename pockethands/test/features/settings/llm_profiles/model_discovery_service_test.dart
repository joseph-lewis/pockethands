// Unit tests for the model-discovery service (T-LP-4 / AC-10 / §0.2).
//
// Each adapter path is driven through a real `Dio` whose transport is a
// `_FakeAdapter` — no real network, fully deterministic. We assert the
// request shape (URL, headers) AND that every status/parse outcome maps
// to the right sealed `ModelDiscoveryResult`. The final test is the
// security regression: the API key must NEVER leak into a result message.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/llm_profiles/llm_provider.dart';
import 'package:pockethands/features/settings/llm_profiles/model_discovery_service.dart';

/// Captures requests and returns a programmable response (or throws a
/// programmable [DioException]) so we can assert on the emitted request.
class _FakeAdapter implements HttpClientAdapter {
  int statusCode = 200;
  Object? body = const <String, dynamic>{};
  DioExceptionType? errorType;
  String? errorMessage;
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (errorType != null) {
      throw DioException(
        requestOptions: options,
        type: errorType!,
        message: errorMessage,
      );
    }
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(body)),
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

ModelDiscoveryService _service(_FakeAdapter adapter) {
  final dio = Dio()..httpClientAdapter = adapter;
  return ModelDiscoveryService(dio: dio);
}

void main() {
  group('ModelDiscoveryService.discover — happy paths', () {
    test('OpenAI parses {data:[{id}]} into ModelDiscoveryOk', () async {
      final adapter = _FakeAdapter()
        ..body = {
          'data': [
            {'id': 'gpt-5'},
            {'id': 'gpt-4o'},
          ],
        };
      final result = await _service(adapter).discover(
        provider: LlmProvider.openai,
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'sk-test',
      );
      expect(result, isA<ModelDiscoveryOk>());
      final ok = result as ModelDiscoveryOk;
      expect(ok.models.map((m) => m.id), ['gpt-5', 'gpt-4o']);
      // Bearer auth + no double-/v1 (base already ends in /v1).
      expect(adapter.requests.single.uri.toString(),
          'https://api.openai.com/v1/models');
      expect(adapter.requests.single.headers['Authorization'],
          'Bearer sk-test');
    });

    test('Anthropic uses the fixed host + x-api-key headers', () async {
      final adapter = _FakeAdapter()
        ..body = {
          'data': [
            {'id': 'claude-opus-4-7'},
          ],
        };
      final result = await _service(adapter).discover(
        provider: LlmProvider.anthropic,
        baseUrl: 'ignored://whatever',
        apiKey: 'ant-key',
      );
      expect((result as ModelDiscoveryOk).models.single.id, 'claude-opus-4-7');
      final req = adapter.requests.single;
      expect(req.uri.toString(), 'https://api.anthropic.com/v1/models');
      expect(req.headers['x-api-key'], 'ant-key');
      expect(req.headers['anthropic-version'], '2023-06-01');
      expect(req.headers.containsKey('Authorization'), isFalse);
    });

    test('Google strips models/ prefix and puts key in query string',
        () async {
      final adapter = _FakeAdapter()
        ..body = {
          'models': [
            {'name': 'models/gemini-3-pro', 'displayName': 'Gemini 3 Pro'},
          ],
        };
      final result = await _service(adapter).discover(
        provider: LlmProvider.google,
        baseUrl: '',
        apiKey: 'g-secret',
      );
      final ok = result as ModelDiscoveryOk;
      expect(ok.models.single.id, 'gemini-3-pro');
      expect(ok.models.single.displayName, 'Gemini 3 Pro');
      final req = adapter.requests.single;
      // Google's convention: key in query, NEVER in a header.
      expect(req.uri.queryParameters['key'], 'g-secret');
      expect(req.headers.values.any((v) => '$v'.contains('g-secret')), isFalse);
    });

    test('Other-compatible without a trailing /v1 appends /v1/models',
        () async {
      final adapter = _FakeAdapter()
        ..body = {
          'data': [
            {'id': 'local-model'},
          ],
        };
      await _service(adapter).discover(
        provider: LlmProvider.otherCompatible,
        baseUrl: 'http://localhost:1234/',
        apiKey: 'x',
      );
      expect(adapter.requests.single.uri.toString(),
          'http://localhost:1234/v1/models');
    });
  });

  group('ModelDiscoveryService.discover — failure mapping', () {
    test('401 → ModelDiscoveryUnauthorized', () async {
      final adapter = _FakeAdapter()..statusCode = 401;
      final result = await _service(adapter).discover(
        provider: LlmProvider.openai,
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'bad',
      );
      expect(result, isA<ModelDiscoveryUnauthorized>());
    });

    test('404 → ModelDiscoveryUnsupported', () async {
      final adapter = _FakeAdapter()..statusCode = 404;
      final result = await _service(adapter).discover(
        provider: LlmProvider.openai,
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'k',
      );
      expect(result, isA<ModelDiscoveryUnsupported>());
    });

    test('malformed body (no data list) → ModelDiscoveryUnsupported',
        () async {
      final adapter = _FakeAdapter()..body = {'unexpected': true};
      final result = await _service(adapter).discover(
        provider: LlmProvider.openai,
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'k',
      );
      expect(result, isA<ModelDiscoveryUnsupported>());
    });

    test('empty model list → ModelDiscoveryUnsupported', () async {
      final adapter = _FakeAdapter()..body = {'data': <dynamic>[]};
      final result = await _service(adapter).discover(
        provider: LlmProvider.openai,
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'k',
      );
      expect(result, isA<ModelDiscoveryUnsupported>());
    });

    test('429 → ModelDiscoveryRateLimited with a useful message', () async {
      final adapter = _FakeAdapter()..statusCode = 429;
      final result = await _service(adapter).discover(
        provider: LlmProvider.openai,
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'k',
      );
      expect(result, isA<ModelDiscoveryRateLimited>());
      expect(
        (result as ModelDiscoveryRateLimited).message,
        contains('rate-limited'),
      );
    });

    test('receive-timeout → ModelDiscoveryError with a useful message',
        () async {
      final adapter = _FakeAdapter()
        ..errorType = DioExceptionType.receiveTimeout;
      final result = await _service(adapter).discover(
        provider: LlmProvider.openai,
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'k',
      );
      expect(result, isA<ModelDiscoveryError>());
      expect((result as ModelDiscoveryError).message, contains('Timed out'));
    });
  });

  group('ModelDiscoveryService — security', () {
    test('API key never appears in an error message (Google, key in URL)',
        () async {
      const secret = 'super-secret-key-123';
      final adapter = _FakeAdapter()
        ..errorType = DioExceptionType.connectionError
        // A real DioException can carry the request URL (with the key)
        // in its message — assert the humanizer never echoes it.
        ..errorMessage = 'connect failed to ?key=$secret';
      final result = await _service(adapter).discover(
        provider: LlmProvider.google,
        baseUrl: '',
        apiKey: secret,
      );
      expect(result, isA<ModelDiscoveryError>());
      expect((result as ModelDiscoveryError).message, isNot(contains(secret)));
    });
  });
}
