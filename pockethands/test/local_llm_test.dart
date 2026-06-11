import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/annotations.dart';
import 'package:mockito/mockito.dart';
import 'package:http/http.dart' as http;
import 'package:pockethands/models/llm_profile.dart';
import '../lib/models/ollama_model.dart';
import 'local_llm_test.mocks.dart';

// Generate mocks for http.Client
@GenerateMocks([http.Client])
void main() {
  MockClient mockHttpClient;

  group('OllamaModel', () {
    setUp(() {
      mockHttpClient = MockClient();
    });

    group('fetchModels', () {
      test('parses JSON correctly from /api/tags response', () async {
        final model = OllamaModel(
          name: 'Test Ollama',
          baseUrl: 'http://localhost:11434',
          client: mockHttpClient,
        );
        when(mockHttpClient.get(any, headers: anyNamed('headers')))
            .thenAnswer((_) async => http.Response(
                  '{"models":[{"name":"llama2"},{"name":"mistral"}]}',
                  200,
                ));

        final models = await model.fetchModels();
        expect(models, equals(['llama2', 'mistral']));
      });

      test('handles empty model list gracefully', () async {
        final model = OllamaModel(
          name: 'Test Ollama',
          baseUrl: 'http://localhost:11434',
          client: mockHttpClient,
        );
        when(mockHttpClient.get(any, headers: anyNamed('headers')))
            .thenAnswer((_) async => http.Response(
                  '{"models":[]}',
                  200,
                ));

        final models = await model.fetchModels();
        expect(models, isEmpty);
      });

      test('returns empty list when endpoint unreachable', () async {
        final model = OllamaModel(
          name: 'Test Ollama',
          baseUrl: 'http://localhost:11434',
          client: mockHttpClient,
        );
        when(mockHttpClient.get(any, headers: anyNamed('headers')))
            .thenThrow(Exception('Connection refused'));

        final models = await model.fetchModels();
        expect(models, isEmpty);
      });

      test('handles malformed JSON gracefully', () async {
        final model = OllamaModel(
          name: 'Test Ollama',
          baseUrl: 'http://localhost:11434',
          client: mockHttpClient,
        );
        when(mockHttpClient.get(any, headers: anyNamed('headers')))
            .thenAnswer((_) async => http.Response(
                  'not-valid-json',
                  200,
                ));

        final models = await model.fetchModels();
        expect(models, isEmpty);
      });
    });

    group('checkConnectivity', () {
      test('returns true when endpoint responds with 200', () async {
        final model = OllamaModel(
          name: 'Test Ollama',
          baseUrl: 'http://localhost:11434',
          client: mockHttpClient,
        );
        when(mockHttpClient.get(any, headers: anyNamed('headers')))
            .thenAnswer((_) async => http.Response('ok', 200));

        final result = await model.checkConnectivity();
        expect(result, isTrue);
      });

      test('returns false when endpoint unreachable', () async {
        final model = OllamaModel(
          name: 'Test Ollama',
          baseUrl: 'http://localhost:11434',
          client: mockHttpClient,
        );
        when(mockHttpClient.get(any, headers: anyNamed('headers')))
            .thenThrow(Exception('Connection refused'));

        final result = await model.checkConnectivity();
        expect(result, isFalse);
      });

      test('returns false on non-200 response', () async {
        final model = OllamaModel(
          name: 'Test Ollama',
          baseUrl: 'http://localhost:11434',
          client: mockHttpClient,
        );
        when(mockHttpClient.get(any, headers: anyNamed('headers')))
            .thenAnswer((_) async => http.Response('error', 500));

        final result = await model.checkConnectivity();
        expect(result, isFalse);
      });
    });

    group('isLocalModel in LlmProfile', () {
      test('returns true for Ollama provider', () {
        final profile = _createProfile('ollama');
        expect(profile.isLocalModel, isTrue);
      });

      test('returns true for LM Studio provider', () {
        final profile = _createProfile('lmstudio');
        expect(profile.isLocalModel, isTrue);
      });

      test('returns false for OpenAI provider', () {
        final profile = _createProfile('openai');
        expect(profile.isLocalModel, isFalse);
      });

      test('returns false for Anthropic provider', () {
        final profile = _createProfile('anthropic');
        expect(profile.isLocalModel, isFalse);
      });
    });

    group('endpoint URL validation', () {
      test('rejects empty URL', () {
        expect(() => OllamaModel(name: 'test', baseUrl: ''),
            throwsArgumentError);
      });

      test('rejects URL without scheme', () {
        expect(
            () => OllamaModel(name: 'test', baseUrl: 'localhost:11434'),
            throwsArgumentError);
      });

      test('accepts valid http URL', () {
        expect(
            () => OllamaModel(
                name: 'test', baseUrl: 'http://localhost:11434'),
            returnsNormally);
      });

      test('accepts valid https URL', () {
        expect(
            () => OllamaModel(
                name: 'test', baseUrl: 'https://my-ollama.example.com'),
            returnsNormally);
      });
    });
  });
}

LlmProfile _createProfile(String provider) {
  return LlmProfile(
    id: 'test-id',
    name: 'Test Profile',
    provider: provider,
    model: 'test-model',
    baseUrl: 'http://localhost:11434',
  );
}
