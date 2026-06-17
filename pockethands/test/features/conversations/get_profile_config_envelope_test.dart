// Regression: the Edit LLM Profile screen rendered EMPTY (no model / base
// URL pre-filled) even though the profile clearly had those values saved.
//
// ROOT CAUSE: the server's single-profile DETAIL endpoint
// (`GET /api/v1/settings/profiles/{name}`) returns the LLM config under a
// `config` envelope — NOT at the top level like the LIST endpoint does:
//
//   LIST  (`GET /profiles`)        → { name, model, base_url, api_key_set }
//   DETAIL(`GET /profiles/{name}`) → { name, config: { model, base_url,
//                                       api_key: null, ... }, api_key_set }
//
// `LlmProfile.fromJson` reads `model` / `base_url` at the TOP level (the LIST
// shape), so for the DETAIL shape both came back null → the form pre-filled
// blank. `ProfilesService.getProfile` now flattens the `config` envelope
// before parsing. These tests lock that in for the three body shapes the
// client must tolerate: the real `config` envelope, the legacy `profile`
// wrapper, and a bare profile object.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/profiles_service.dart';

const String _server = 'https://server.example.com';

/// A canned-response adapter that always replies with [statusCode] + [body].
class _CannedAdapter implements HttpClientAdapter {
  _CannedAdapter(this.body, {this.statusCode = 200});
  final Object body;
  final int statusCode;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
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

ProfilesService _serviceWith(_CannedAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: _server));
  dio.httpClientAdapter = adapter;
  return ProfilesService(dio: dio);
}

void main() {
  group('getProfile flattens the DETAIL `config` envelope (Edit-screen '
      'pre-fill regression)', () {
    test('config-wrapped body → model + base_url + api_key_set pre-filled',
        () async {
      // Exactly the shape ProfileDetailResponse produces server-side.
      final adapter = _CannedAdapter(<String, Object?>{
        'name': 'opus',
        'config': <String, Object?>{
          'model': 'openai/cp/claude-opus-4-7',
          'base_url': 'https://ai2.jeltechsolutions.com/v1',
          'api_key': null, // server always nulls the key value
        },
        'api_key_set': true,
      });
      final service = _serviceWith(adapter);

      final r = await service.getProfile(baseUrl: _server, name: 'opus');

      expect(r, isA<GetProfileOk>());
      final p = (r as GetProfileOk).profile;
      expect(p.name, 'opus');
      expect(p.model, 'openai/cp/claude-opus-4-7',
          reason: 'model lives under `config` and must be lifted out so the '
              'edit form pre-fills it');
      expect(p.baseUrl, 'https://ai2.jeltechsolutions.com/v1',
          reason: 'base_url lives under `config` and must be lifted out');
      expect(p.apiKeySet, isTrue,
          reason: 'api_key_set is top-level and must survive the flatten');
    });

    test('top-level fields win over config on key collision', () async {
      // If a (hypothetical) future server ever echoed `name`/`api_key_set`
      // inside config too, the top-level values must remain authoritative.
      final adapter = _CannedAdapter(<String, Object?>{
        'name': 'real-name',
        'config': <String, Object?>{
          'name': 'stale-name',
          'model': 'gpt-4o',
          'base_url': 'https://api.openai.com/v1',
        },
        'api_key_set': false,
      });
      final service = _serviceWith(adapter);

      final r = await service.getProfile(baseUrl: _server, name: 'real-name');

      final p = (r as GetProfileOk).profile;
      expect(p.name, 'real-name');
      expect(p.model, 'gpt-4o');
      expect(p.baseUrl, 'https://api.openai.com/v1');
      expect(p.apiKeySet, isFalse);
    });

    test('legacy {profile:{...}} wrapper still works (top-level shape inside)',
        () async {
      final adapter = _CannedAdapter(<String, Object?>{
        'profile': <String, Object?>{
          'name': 'groq',
          'model': 'llama-3.3-70b-versatile',
          'base_url': 'https://api.groq.com/openai/v1',
          'api_key_set': true,
        },
      });
      final service = _serviceWith(adapter);

      final r = await service.getProfile(baseUrl: _server, name: 'groq');

      final p = (r as GetProfileOk).profile;
      expect(p.name, 'groq');
      expect(p.model, 'llama-3.3-70b-versatile');
      expect(p.baseUrl, 'https://api.groq.com/openai/v1');
      expect(p.apiKeySet, isTrue);
    });

    test('bare profile object (no envelope) still works', () async {
      final adapter = _CannedAdapter(<String, Object?>{
        'name': 'lan',
        'model': 'qwen2.5',
        'base_url': 'http://10.0.0.5:8080/v1',
        'api_key_set': false,
      });
      final service = _serviceWith(adapter);

      final r = await service.getProfile(baseUrl: _server, name: 'lan');

      final p = (r as GetProfileOk).profile;
      expect(p.model, 'qwen2.5');
      expect(p.baseUrl, 'http://10.0.0.5:8080/v1');
    });

    test('404 still maps to GetProfileNotFound', () async {
      final adapter = _CannedAdapter(
        <String, Object?>{'detail': "Profile 'ghost' not found"},
        statusCode: 404,
      );
      final service = _serviceWith(adapter);

      final r = await service.getProfile(baseUrl: _server, name: 'ghost');
      expect(r, isA<GetProfileNotFound>());
    });
  });
}
