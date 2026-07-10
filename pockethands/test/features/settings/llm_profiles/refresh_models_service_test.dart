// Unit tests for the "Refresh models" action core (PRD T11 — BYOK &
// model-refresh audit/fix).
//
// `RefreshModelsDiff.compute` is pure — no I/O, no keys — so most of
// these tests exercise it directly. The final group drives the full
// `RefreshModelsService.refresh` through a real `Dio` with a fake
// transport (same `_FakeAdapter` pattern as
// model_discovery_service_test.dart) to prove the end-to-end wiring and,
// critically, that a rejected/failed refresh NEVER leaks the API key in
// its message.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/llm_profiles/llm_provider.dart';
import 'package:pockethands/features/settings/llm_profiles/model_discovery_service.dart';
import 'package:pockethands/features/settings/llm_profiles/refresh_models_service.dart';

class _FakeAdapter implements HttpClientAdapter {
  int statusCode = 200;
  Object? body = const <String, dynamic>{};
  DioExceptionType? errorType;
  String? errorMessage;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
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

void main() {
  group('RefreshModelsDiff.compute — pure reconciliation', () {
    test('all previously-selected ids still live → all preserved', () {
      final diff = RefreshModelsDiff.compute(
        previouslySelected: const ['gpt-5', 'gpt-5-mini'],
        liveModels: const [
          DiscoveredModel(id: 'gpt-5'),
          DiscoveredModel(id: 'gpt-5-mini'),
          DiscoveredModel(id: 'gpt-5-nano'),
        ],
      );
      expect(diff.preserved, ['gpt-5', 'gpt-5-mini']);
      expect(diff.removed, isEmpty);
      expect(diff.added, ['gpt-5-nano']);
      expect(diff.hasRemovals, isFalse);
      expect(diff.live, ['gpt-5', 'gpt-5-mini', 'gpt-5-nano']);
    });

    test('a selected id missing from live list is flagged removed', () {
      final diff = RefreshModelsDiff.compute(
        previouslySelected: const ['gpt-4-legacy', 'gpt-5'],
        liveModels: const [DiscoveredModel(id: 'gpt-5')],
      );
      expect(diff.preserved, ['gpt-5']);
      expect(diff.removed, ['gpt-4-legacy']);
      expect(diff.hasRemovals, isTrue);
      expect(diff.added, isEmpty);
    });

    test('empty previous selection → nothing preserved/removed, all added',
        () {
      final diff = RefreshModelsDiff.compute(
        previouslySelected: const [],
        liveModels: const [
          DiscoveredModel(id: 'a'),
          DiscoveredModel(id: 'b'),
        ],
      );
      expect(diff.preserved, isEmpty);
      expect(diff.removed, isEmpty);
      expect(diff.added, ['a', 'b']);
    });

    test('empty live list → every prior selection is removed', () {
      final diff = RefreshModelsDiff.compute(
        previouslySelected: const ['a', 'b'],
        liveModels: const [],
      );
      expect(diff.preserved, isEmpty);
      expect(diff.removed, ['a', 'b']);
      expect(diff.hasRemovals, isTrue);
      expect(diff.added, isEmpty);
      expect(diff.live, isEmpty);
    });
  });

  group('RefreshModelsService.refresh — end-to-end via fake transport', () {
    test('success maps ModelDiscoveryOk into a preserve/remove/add diff',
        () async {
      final adapter = _FakeAdapter()
        ..body = {
          'data': [
            {'id': 'llama-3.3-70b'},
            {'id': 'llama-4-scout'},
          ],
        };
      final dio = Dio()..httpClientAdapter = adapter;
      final svc = RefreshModelsService(ModelDiscoveryService(dio: dio));

      final outcome = await svc.refresh(
        provider: LlmProvider.groq,
        baseUrl: 'https://api.groq.com/openai/v1',
        apiKey: 'sk-super-secret-do-not-leak',
        previouslySelected: const ['llama-3.3-70b', 'llama-3.1-8b-retired'],
      );

      expect(outcome, isA<RefreshModelsSuccess>());
      final diff = (outcome as RefreshModelsSuccess).diff;
      expect(diff.preserved, ['llama-3.3-70b']);
      expect(diff.removed, ['llama-3.1-8b-retired']);
      expect(diff.added, ['llama-4-scout']);
    });

    test('401 maps to a failure whose message never contains the key',
        () async {
      final adapter = _FakeAdapter()..statusCode = 401;
      final dio = Dio()..httpClientAdapter = adapter;
      final svc = RefreshModelsService(ModelDiscoveryService(dio: dio));
      const secretKey = 'sk-super-secret-do-not-leak';

      final outcome = await svc.refresh(
        provider: LlmProvider.openai,
        baseUrl: 'https://api.openai.com/v1',
        apiKey: secretKey,
        previouslySelected: const ['gpt-5'],
      );

      expect(outcome, isA<RefreshModelsFailure>());
      final message = (outcome as RefreshModelsFailure).message;
      expect(message.contains(secretKey), isFalse);
    });

    test('429 maps to a rate-limited failure, key-free message', () async {
      final adapter = _FakeAdapter()..statusCode = 429;
      final dio = Dio()..httpClientAdapter = adapter;
      final svc = RefreshModelsService(ModelDiscoveryService(dio: dio));
      const secretKey = 'sk-another-secret-value';

      final outcome = await svc.refresh(
        provider: LlmProvider.cerebras,
        baseUrl: 'https://api.cerebras.ai/v1',
        apiKey: secretKey,
        previouslySelected: const ['llama3.1-8b'],
      );

      expect(outcome, isA<RefreshModelsFailure>());
      final message = (outcome as RefreshModelsFailure).message;
      expect(message.contains(secretKey), isFalse);
      expect(message.toLowerCase(), contains('rate'));
    });

    test('network error maps to failure, existing selections untouched',
        () async {
      final adapter = _FakeAdapter()
        ..errorType = DioExceptionType.connectionTimeout;
      final dio = Dio()..httpClientAdapter = adapter;
      final svc = RefreshModelsService(ModelDiscoveryService(dio: dio));

      final outcome = await svc.refresh(
        provider: LlmProvider.nvidiaNim,
        baseUrl: 'https://integrate.api.nvidia.com/v1',
        apiKey: 'sk-timeout-test',
        previouslySelected: const ['meta/llama-3.1-405b-instruct'],
      );

      expect(outcome, isA<RefreshModelsFailure>());
      // A failed refresh returns ONLY a message — it never returns a
      // diff, so the caller has no path to accidentally clear the
      // existing selection on a transient network failure.
      expect(outcome, isNot(isA<RefreshModelsSuccess>()));
    });
  });
}
