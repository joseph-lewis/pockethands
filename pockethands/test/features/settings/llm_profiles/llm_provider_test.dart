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

    test('otherCompatible uses a snake_case route id', () {
      expect(LlmProvider.otherCompatible.routeId, 'other_compatible');
    });

    test('fromRouteId throws on an unknown id', () {
      expect(() => LlmProvider.fromRouteId('bogus'), throwsArgumentError);
    });
  });
}
