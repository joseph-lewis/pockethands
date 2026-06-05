// Unit tests for the provider type model (T-LP-2 / AC-1 / AC-2).
//
// Pure value-type checks — no widgets, no network, no Flutter binding.
// Verifies the built-in templates cover every provider, ship valid
// URLs, and that the route-id mapping round-trips.

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/settings/llm_profiles/llm_provider.dart';

void main() {
  group('kBuiltInProviders', () {
    test('covers every LlmProvider value exactly once, in enum order', () {
      expect(kBuiltInProviders.length, LlmProvider.values.length);
      expect(
        kBuiltInProviders.map((t) => t.provider).toList(),
        LlmProvider.values,
      );
    });

    test('every template has a non-empty name, description, and icon', () {
      for (final t in kBuiltInProviders) {
        expect(t.displayName.trim(), isNotEmpty, reason: '${t.provider}');
        expect(t.description.trim(), isNotEmpty, reason: '${t.provider}');
        expect(t.icon.codePoint, isNonZero, reason: '${t.provider}');
      }
    });

    test('non-empty base URLs are valid https URLs with a host', () {
      for (final t in kBuiltInProviders) {
        if (t.defaultBaseUrl.isEmpty) {
          // Only the catch-all may ship without a canonical base URL.
          expect(t.provider, LlmProvider.otherCompatible);
          continue;
        }
        final uri = Uri.parse(t.defaultBaseUrl);
        expect(uri.scheme, 'https', reason: t.defaultBaseUrl);
        expect(uri.host, isNotEmpty, reason: t.defaultBaseUrl);
      }
    });

    test('non-empty key-help URLs are valid https URLs with a host', () {
      for (final t in kBuiltInProviders) {
        if (t.keyHelpUrl.isEmpty) continue;
        final uri = Uri.parse(t.keyHelpUrl);
        expect(uri.scheme, 'https', reason: t.keyHelpUrl);
        expect(uri.host, isNotEmpty, reason: t.keyHelpUrl);
      }
    });

    test('canonical base URLs match the PRD §0.2 / AC-2 table', () {
      String urlFor(LlmProvider p) =>
          kBuiltInProviders.firstWhere((t) => t.provider == p).defaultBaseUrl;
      expect(urlFor(LlmProvider.anthropic), 'https://api.anthropic.com');
      expect(urlFor(LlmProvider.openai), 'https://api.openai.com/v1');
      expect(
        urlFor(LlmProvider.google),
        'https://generativelanguage.googleapis.com',
      );
      expect(urlFor(LlmProvider.openrouter), 'https://openrouter.ai/api/v1');
      expect(urlFor(LlmProvider.otherCompatible), '');
    });
  });

  group('LlmProvider.routeId', () {
    test('round-trips through fromRouteId for every value', () {
      for (final p in LlmProvider.values) {
        expect(LlmProvider.fromRouteId(p.routeId), p);
      }
    });

    test('multi-word providers use a snake_case route id', () {
      expect(LlmProvider.otherCompatible.routeId, 'other_compatible');
      expect(LlmProvider.nvidiaNim.routeId, 'nvidia_nim');
      expect(LlmProvider.opencodeZen.routeId, 'opencode_zen');
    });

    test('fromRouteId throws on an unknown id', () {
      expect(() => LlmProvider.fromRouteId('bogus'), throwsArgumentError);
    });
  });

  group('Free Cloud Models PRD — T-F1 new providers', () {
    test('Groq/Cerebras/NVIDIA-NIM/OpenCode-Zen are present', () {
      final present = kBuiltInProviders.map((t) => t.provider).toSet();
      expect(present, containsAll(<LlmProvider>[
        LlmProvider.groq,
        LlmProvider.cerebras,
        LlmProvider.nvidiaNim,
        LlmProvider.opencodeZen,
      ]));
    });

    test('new providers carry the PRD §4 base + key-help URLs', () {
      String baseFor(LlmProvider p) => templateFor(p).defaultBaseUrl;
      String keyFor(LlmProvider p) => templateFor(p).keyHelpUrl;
      expect(baseFor(LlmProvider.groq), 'https://api.groq.com/openai/v1');
      expect(keyFor(LlmProvider.groq), 'https://console.groq.com/keys');
      expect(baseFor(LlmProvider.cerebras), 'https://api.cerebras.ai/v1');
      expect(
        baseFor(LlmProvider.nvidiaNim),
        'https://integrate.api.nvidia.com/v1',
      );
      expect(baseFor(LlmProvider.opencodeZen), 'https://opencode.ai/zen/v1');
    });

    test('every freeTier provider has a non-empty caveat + default model',
        () {
      final freeProviders =
          kBuiltInProviders.where((t) => t.freeTier).toList();
      // Groq, OpenRouter, Gemini, Cerebras, NVIDIA NIM, OpenCode Zen.
      expect(freeProviders, hasLength(6));
      for (final t in freeProviders) {
        expect(t.caveat.trim(), isNotEmpty, reason: '${t.provider} caveat');
        expect(t.defaultModelId.trim(), isNotEmpty,
            reason: '${t.provider} defaultModelId');
      }
    });

    test('Gemini caveat surfaces the prompt-training privacy note (G6)', () {
      final gemini = templateFor(LlmProvider.google);
      expect(gemini.freeTier, isTrue);
      expect(gemini.caveat.toLowerCase(), contains('prompts'));
    });

    test('premium + catch-all providers are not flagged free', () {
      for (final p in [
        LlmProvider.anthropic,
        LlmProvider.openai,
        LlmProvider.otherCompatible,
      ]) {
        expect(templateFor(p).freeTier, isFalse, reason: '$p');
      }
    });
  });

  group('Provider grouping — T-F2', () {
    test('free BYO-key group is the first section', () {
      expect(LlmProviderGroup.values.first, LlmProviderGroup.byoKeyFree);
    });

    test('providers map to the expected group', () {
      LlmProviderGroup g(LlmProvider p) => p.group;
      for (final p in [
        LlmProvider.groq,
        LlmProvider.openrouter,
        LlmProvider.google,
        LlmProvider.cerebras,
        LlmProvider.nvidiaNim,
        LlmProvider.opencodeZen,
      ]) {
        expect(g(p), LlmProviderGroup.byoKeyFree, reason: '$p');
      }
      expect(g(LlmProvider.anthropic), LlmProviderGroup.premiumFrontier);
      expect(g(LlmProvider.openai), LlmProviderGroup.premiumFrontier);
      expect(g(LlmProvider.otherCompatible), LlmProviderGroup.compatible);
    });

    test('picker order lists every provider exactly once, free group first',
        () {
      expect(kProviderPickerOrder.toSet(), LlmProvider.values.toSet());
      expect(kProviderPickerOrder, hasLength(LlmProvider.values.length));
      // First six entries are the free BYO-key group.
      for (final p in kProviderPickerOrder.take(6)) {
        expect(p.group, LlmProviderGroup.byoKeyFree, reason: '$p');
      }
      // The OpenAI-compatible catch-all is last.
      expect(kProviderPickerOrder.last, LlmProvider.otherCompatible);
    });
  });
}
