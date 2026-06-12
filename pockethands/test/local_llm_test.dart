import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/local_models/local_llm_discovery.dart';
import 'package:pockethands/models/llm_profile.dart';

void main() {
  group('LocalLlmDiscovery', () {
    test('detectLocalServers returns a list (may be empty in CI)', () async {
      final result = await LocalLlmDiscovery.detectLocalServers();
      expect(result, isA<List<String>>());
    });
  });

  group('LocalLlmDiscovery port scanning', () {
    test('scanPort returns false for closed port', () async {
      final isOpen = await LocalLlmDiscovery.scanPort(19999);
      expect(isOpen, isFalse);
    });

    test('scanPort on Ollama port returns a bool', () async {
      final isOpen = await LocalLlmDiscovery.scanPort(11434);
      expect(isOpen, isA<bool>());
    });
  });

  group('LlmProfile', () {
    test('toJson / fromJson round-trip', () {
      final profile = LlmProfile(
        id: 'test-id',
        name: 'Test Profile',
        provider: 'openai',
        model: 'gpt-4',
        baseUrl: null,
        apiKey: null,
      );
      final json = profile.toJson();
      final restored = LlmProfile.fromJson(json);
      expect(restored.id, equals(profile.id));
      expect(restored.name, equals(profile.name));
      expect(restored.provider, equals(profile.provider));
      expect(restored.model, equals(profile.model));
    });
  });
}
