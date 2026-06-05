// Regression guard for the "Zero operator-funded keys anywhere in the
// codebase" acceptance criterion (Free Cloud Models PRD §6 guardrail #1 /
// §0 N1 — the operator NEVER funds inference; BYO-key only).
//
// Two layers of defence:
//   1. No built-in provider template ships an embedded credential. The
//      `LlmProviderTemplate` type has no apiKey field by design — this test
//      additionally scans every string field for a key-shaped literal so a
//      future edit can never sneak one in via, say, a base URL or caveat.
//   2. A source scan of `lib/` fails if any operator-funded LLM provider key
//      literal appears in the shipped Dart. (The Firebase *client* config key
//      in firebase_options.dart is a public, rules-restricted client
//      identifier — NOT an operator-funded LLM inference key — so that one
//      file is explicitly excluded.)
//
// Pure value-type + filesystem checks — no widgets, no network, no binding.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/settings/llm_profiles/llm_provider.dart';

/// Prefixes used by the operator-funded LLM providers this PRD touches, each
/// followed by enough key-body characters to avoid matching ordinary prose.
/// Groq (gsk_), Anthropic (sk-ant-), OpenAI (sk-proj-/sk-), OpenRouter
/// (sk-or-v1-), NVIDIA NIM (nvapi-), Cerebras (csk-).
final RegExp _llmKeyPattern = RegExp(
  r'(gsk_|sk-ant-|sk-proj-|sk-or-v1-|nvapi-|csk-)[A-Za-z0-9_-]{16,}',
);

/// Google AI Studio / Gemini API keys ("AIza..."). The Firebase client key
/// shares this prefix, so callers must exclude firebase_options.dart.
final RegExp _googleKeyPattern = RegExp(r'AIza[A-Za-z0-9_-]{30,}');

void main() {
  group('Zero operator-funded keys — provider templates', () {
    test('no built-in template embeds a key-shaped literal in any field', () {
      for (final t in kBuiltInProviders) {
        final fields = <String, String>{
          'displayName': t.displayName,
          'defaultBaseUrl': t.defaultBaseUrl,
          'keyHelpUrl': t.keyHelpUrl,
          'description': t.description,
          'caveat': t.caveat,
          'defaultModelId': t.defaultModelId,
        };
        fields.forEach((name, value) {
          expect(_llmKeyPattern.hasMatch(value), isFalse,
              reason: '${t.provider}.$name must not embed an LLM key');
          expect(_googleKeyPattern.hasMatch(value), isFalse,
              reason: '${t.provider}.$name must not embed a Google AI key');
        });
      }
    });
  });

  group('Zero operator-funded keys — lib/ source scan', () {
    test('no operator-funded LLM key literal ships in lib/', () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue,
          reason: 'test must run from the package root');

      final offenders = <String>[];
      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        // Firebase client config key is a public, rules-restricted client
        // identifier — not an operator-funded LLM inference key.
        if (entity.path.endsWith('firebase_options.dart')) continue;

        final lines = entity.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i];
          if (_llmKeyPattern.hasMatch(line) ||
              _googleKeyPattern.hasMatch(line)) {
            offenders.add('${entity.path}:${i + 1}: ${line.trim()}');
          }
        }
      }

      expect(offenders, isEmpty,
          reason: 'operator-funded LLM keys must never ship in lib/:\n'
              '${offenders.join('\n')}');
    });
  });
}
