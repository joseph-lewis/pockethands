// Free Cloud Models BYO-key PRD — Definition-of-Done invariant:
//   "**No server changes**; saved payload is the existing
//    `{model, base_url, api_key}` triple; keys never logged."
//
// This locks the contract that adding free providers (Groq, Cerebras,
// NVIDIA NIM, OpenCode Zen, …) is a Flutter-only change. The server still
// only ever receives the same `{ "llm": { model, base_url, api_key } }`
// body it always has — no new wire fields, for ANY provider in
// `kBuiltInProviders` (PRD §2 hard constraint, §8 "no-server-change
// invariant" + "no-secret tests").
//
// Two guarantees are asserted:
//   1. NO SERVER-SHAPE DRIFT — the POST body is exactly `{llm: {...}}` and
//      every key inside `llm` is one of {model, base_url, api_key}. A
//      provider template that smuggled an extra field into the save path
//      would fail here.
//   2. KEYS NEVER LOGGED — saving a profile with a secret key emits the
//      key ONLY inside the request body. It never appears in `debugPrint`
//      output, and `LlmProfile.toJson()` (the cache-serialized diagnostic
//      shape) never carries the key value.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/settings/llm_profiles/llm_provider.dart';

// ─── Fake HTTP adapter: captures the outgoing request body ──────────

class _CaptureAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];
  final List<List<int>> bodies = <List<int>>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requestStream != null) {
      final chunks = <int>[];
      await for (final c in requestStream) {
        chunks.addAll(c);
      }
      bodies.add(chunks);
    } else {
      bodies.add(const <int>[]);
    }
    // Always 200 OK with an empty JSON object — we only care about the
    // request we sent, not the reply.
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(const <String, Object>{})),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}

  Map<String, dynamic>? lastJsonBody() {
    if (bodies.isEmpty) return null;
    final last = bodies.last;
    if (last.isEmpty) return null;
    final decoded = jsonDecode(utf8.decode(last));
    return decoded is Map<String, dynamic> ? decoded : null;
  }

  String lastRawBody() {
    if (bodies.isEmpty || bodies.last.isEmpty) return '';
    return utf8.decode(bodies.last);
  }
}

const String _server = 'https://server.example.com';
const String _secret = 'sk-super-secret-key-DO-NOT-LOG-1234567890';

ProfilesService _serviceWith(_CaptureAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: _server));
  dio.httpClientAdapter = adapter;
  return ProfilesService(dio: dio);
}

void main() {
  // The set of keys the server contract allows inside the `llm` object.
  // The whole point of the invariant: this set NEVER grows when we add a
  // new client-side provider.
  const allowedLlmKeys = <String>{'model', 'base_url', 'api_key'};

  group('No-server-change invariant: saved payload is the {model, base_url, '
      'api_key} triple for EVERY provider', () {
    for (final template in kBuiltInProviders) {
      test('${template.displayName}: POST body is exactly '
          '{llm:{model,base_url,api_key}} — no extra fields', () async {
        final adapter = _CaptureAdapter();
        final service = _serviceWith(adapter);

        // Use the template's own canonical data where present; fall back to
        // representative values for otherCompatible (which has none baked in).
        final model = template.defaultModelId.isNotEmpty
            ? template.defaultModelId
            : 'some-model';
        final profileBaseUrl = template.defaultBaseUrl.isNotEmpty
            ? template.defaultBaseUrl
            : 'http://192.168.1.50:11434/v1';

        final result = await service.saveProfile(
          baseUrl: _server,
          name: template.provider.routeId,
          model: model,
          profileBaseUrl: profileBaseUrl,
          apiKey: _secret,
        );

        expect(result, isA<SaveProfileOk>());

        final body = adapter.lastJsonBody();
        expect(body, isNotNull,
            reason: 'saveProfile must POST a JSON body');

        // Top level: ONLY `llm`.
        expect(body!.keys, equals(<String>{'llm'}),
            reason: 'top-level body must be exactly {"llm": {...}} — no '
                'sibling fields may leak in for ${template.displayName}');

        final llm = body['llm'];
        expect(llm, isA<Map<String, dynamic>>());
        final llmMap = llm as Map<String, dynamic>;

        // NO SERVER-SHAPE DRIFT: every key is one of the three allowed.
        expect(llmMap.keys.toSet().difference(allowedLlmKeys), isEmpty,
            reason: 'unexpected field(s) in the llm payload for '
                '${template.displayName}: '
                '${llmMap.keys.toSet().difference(allowedLlmKeys)}');

        // The triple is faithfully transmitted.
        expect(llmMap['model'], model);
        expect(llmMap['base_url'], profileBaseUrl);
        expect(llmMap['api_key'], _secret);
      });
    }
  });

  group('Optional-key semantics (PRD §4.1) hold under the invariant', () {
    test('null apiKey omits api_key entirely (preserve existing key)',
        () async {
      final adapter = _CaptureAdapter();
      final service = _serviceWith(adapter);

      await service.saveProfile(
        baseUrl: _server,
        name: 'groq',
        model: 'llama-3.3-70b-versatile',
        profileBaseUrl: 'https://api.groq.com/openai/v1',
        apiKey: null,
      );

      final llm = (adapter.lastJsonBody()!['llm']) as Map<String, dynamic>;
      expect(llm.containsKey('api_key'), isFalse,
          reason: 'a null key must be omitted so the server preserves the '
              'existing one — never sent as null');
      expect(llm.keys.toSet().difference(<String>{'model', 'base_url'}),
          isEmpty);
    });

    test('empty-string apiKey is sent (explicit clear-intent)', () async {
      final adapter = _CaptureAdapter();
      final service = _serviceWith(adapter);

      await service.saveProfile(
        baseUrl: _server,
        name: 'lan',
        model: 'qwen2.5',
        profileBaseUrl: 'http://10.0.0.5:8080/v1',
        apiKey: '',
      );

      final llm = (adapter.lastJsonBody()!['llm']) as Map<String, dynamic>;
      expect(llm.containsKey('api_key'), isTrue);
      expect(llm['api_key'], '');
    });

    test('keyless LAN endpoint (no key at all) saves only {model, base_url}',
        () async {
      final adapter = _CaptureAdapter();
      final service = _serviceWith(adapter);

      await service.saveProfile(
        baseUrl: _server,
        name: 'ollama',
        model: 'llama3.2',
        profileBaseUrl: 'http://127.0.0.1:11434/v1',
        // apiKey omitted → null → no api_key field.
      );

      final llm = (adapter.lastJsonBody()!['llm']) as Map<String, dynamic>;
      expect(llm.keys.toSet(), equals(<String>{'model', 'base_url'}));
    });
  });

  group('Keys are never logged or serialized into diagnostics', () {
    test('saving a profile with a secret key emits it ONLY in the request '
        'body — never via debugPrint', () async {
      final adapter = _CaptureAdapter();
      final service = _serviceWith(adapter);

      final logged = <String>[];
      final previous = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logged.add(message);
      };
      try {
        final result = await service.saveProfile(
          baseUrl: _server,
          name: 'groq',
          model: 'llama-3.3-70b-versatile',
          profileBaseUrl: 'https://api.groq.com/openai/v1',
          apiKey: _secret,
        );
        expect(result, isA<SaveProfileOk>());
      } finally {
        debugPrint = previous;
      }

      // The secret must appear in the wire body (sanity: it WAS sent)...
      expect(adapter.lastRawBody(), contains(_secret));
      // ...but NOWHERE in any log line.
      for (final line in logged) {
        expect(line.contains(_secret), isFalse,
            reason: 'API key leaked into a debugPrint log line: $line');
      }
    });

    test('LlmProfile.toJson() (cache/diagnostic shape) never carries a key '
        'value — only api_key_set bool', () {
      // Server profiles never even model the key, but assert the serialized
      // diagnostic map can never contain the secret string.
      const profile = LlmProfile(
        name: 'groq',
        model: 'llama-3.3-70b-versatile',
        baseUrl: 'https://api.groq.com/openai/v1',
        apiKeySet: true,
      );

      final json = profile.toJson();
      expect(json.containsKey('api_key'), isFalse);
      expect(jsonEncode(json).contains(_secret), isFalse);
      // The non-secret bool replacement is what survives instead.
      expect(json['api_key_set'], true);
      // toString() (often logged) must not carry a key either.
      expect(profile.toString().contains(_secret), isFalse);
    });
  });
}
