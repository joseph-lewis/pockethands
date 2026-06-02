// Tests for [SettingsService] — MULTI_MODEL_RUNNER PRD §7.6 / §10.4.
//
// The MULTI_MODEL_RUNNER PRD adds a per-user "Default Ralph Wiggums
// Loop Model" setting (`default_ralph_runner_profile`). The data layer
// for it lives on the existing [SettingsService] (the `/api/v1/settings`
// client), so this suite covers:
//
//   - GET parses `default_ralph_runner_profile` into
//     [UserSettings.defaultRalphRunnerProfile] (non-empty string wins;
//     missing / null / blank reads as null = "use the active profile").
//   - GET still parses `global_system_prompt` (no regression — the field
//     predates this PRD and shares the same response model).
//   - [SettingsService.updateField] POSTs the PRD §7.6 deep-merge body
//     `{ "agent_settings_diff": { "<field>": <value> } }`, sending a
//     null value verbatim so a field can be explicitly cleared.
//   - 401/403 → Unauthorized; 5xx → Error carrying the server detail;
//     an unconfigured base URL fails before touching the wire.
//
// Strategy: install an [HttpClientAdapter] under a fresh [Dio] so the
// service's real `validateStatus` / JSON-decoding / status branches all
// run — mocking at the adapter layer (not subclassing the service) is
// what exercises the production code path. Mirrors the pattern in
// `test/features/settings/linked_providers/linked_providers_service_test.dart`.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/settings/system_prompt/settings_service.dart';

class _CapturingAdapter implements HttpClientAdapter {
  _CapturingAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> allOptions = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<dynamic>? cancelFuture,
  ) async {
    allOptions.add(options);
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

Dio _buildDio(_CapturingAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return dio;
}

const String _baseUrl = 'https://example.test';

void main() {
  group('SettingsService.getSettings — default_ralph_runner_profile', () {
    test('parses a non-empty profile name into the typed field', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object?>{
          'default_ralph_runner_profile': 'opus',
          'global_system_prompt': 'be terse',
        }),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);

      expect(r, isA<GetSettingsOk>());
      final ok = r as GetSettingsOk;
      expect(ok.settings.defaultRalphRunnerProfile, 'opus');
      // No regression: the pre-existing field still parses.
      expect(ok.settings.globalSystemPrompt, 'be terse');
      expect(adapter.allOptions.single.method, 'GET');
      expect(adapter.allOptions.single.uri.path, '/api/v1/settings');
    });

    test('missing field reads as null ("use the active profile")', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object?>{'global_system_prompt': 'x'}),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      final ok = r as GetSettingsOk;
      expect(ok.settings.defaultRalphRunnerProfile, isNull);
      expect(ok.settings.globalSystemPrompt, 'x');
    });

    test('explicit null reads as null', () async {
      final adapter = _CapturingAdapter(
        (opts) async =>
            _json(<String, Object?>{'default_ralph_runner_profile': null}),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect((r as GetSettingsOk).settings.defaultRalphRunnerProfile, isNull);
    });

    test('blank/whitespace value reads as null', () async {
      final adapter = _CapturingAdapter(
        (opts) async =>
            _json(<String, Object?>{'default_ralph_runner_profile': '   '}),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect((r as GetSettingsOk).settings.defaultRalphRunnerProfile, isNull);
    });

    test('trims surrounding whitespace from a real value', () async {
      final adapter = _CapturingAdapter(
        (opts) async =>
            _json(<String, Object?>{'default_ralph_runner_profile': '  opus '}),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect((r as GetSettingsOk).settings.defaultRalphRunnerProfile, 'opus');
    });

    test('non-Map body falls back to all-null settings', () async {
      final adapter = _CapturingAdapter((opts) async => _json(const <Object>[]));
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      final ok = r as GetSettingsOk;
      expect(ok.settings.defaultRalphRunnerProfile, isNull);
      expect(ok.settings.globalSystemPrompt, isNull);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _CapturingAdapter(
          (opts) async => _json(const <String, Object>{}, status: code),
        );
        final svc = SettingsService(dio: _buildDio(adapter));
        final r = await svc.getSettings(baseUrl: _baseUrl);
        expect(r, isA<GetSettingsUnauthorized>(), reason: 'status $code');
      }
    });
  });

  // RALPH_ORACLE_WORKER_SPLIT PRD §4.1/§5.2 — the oracle profile field is
  // parsed with the SAME forgiving normalization as the worker field, and is
  // independent of it (selecting an oracle profile must not disturb the worker
  // field, mirroring the server-side accessor isolation in T1).
  group('SettingsService.getSettings — default_ralph_oracle_profile', () {
    test('parses a non-empty oracle profile name into the typed field',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object?>{
          'default_ralph_runner_profile': 'haiku',
          'default_ralph_oracle_profile': 'opus',
        }),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);

      expect(r, isA<GetSettingsOk>());
      final ok = r as GetSettingsOk;
      expect(ok.settings.defaultRalphOracleProfile, 'opus');
      // Oracle is independent of the worker field (§4.1): both surface.
      expect(ok.settings.defaultRalphRunnerProfile, 'haiku');
    });

    test('missing field reads as null ("same as worker")', () async {
      final adapter = _CapturingAdapter(
        (opts) async =>
            _json(<String, Object?>{'default_ralph_runner_profile': 'haiku'}),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      final ok = r as GetSettingsOk;
      // No oracle key present → null = "Same as worker" (§4.2 fallback).
      expect(ok.settings.defaultRalphOracleProfile, isNull);
      // The worker field still parses untouched.
      expect(ok.settings.defaultRalphRunnerProfile, 'haiku');
    });

    test('explicit null reads as null', () async {
      final adapter = _CapturingAdapter(
        (opts) async =>
            _json(<String, Object?>{'default_ralph_oracle_profile': null}),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect((r as GetSettingsOk).settings.defaultRalphOracleProfile, isNull);
    });

    test('blank/whitespace value reads as null', () async {
      final adapter = _CapturingAdapter(
        (opts) async =>
            _json(<String, Object?>{'default_ralph_oracle_profile': '   '}),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect((r as GetSettingsOk).settings.defaultRalphOracleProfile, isNull);
    });

    test('trims surrounding whitespace from a real value', () async {
      final adapter = _CapturingAdapter(
        (opts) async =>
            _json(<String, Object?>{'default_ralph_oracle_profile': '  opus '}),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect((r as GetSettingsOk).settings.defaultRalphOracleProfile, 'opus');
    });

    test('non-Map body falls back to a null oracle profile', () async {
      final adapter = _CapturingAdapter((opts) async => _json(const <Object>[]));
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect((r as GetSettingsOk).settings.defaultRalphOracleProfile, isNull);
    });
  });

  // RALPH_ORACLE_PRIME PRD §4.5/§5.1 — the Oracle Prime profile field is parsed
  // with the SAME forgiving normalization as the worker + oracle fields, and is
  // independent of both (selecting a prime profile must not disturb the worker
  // or oracle fields — all three coexist, mirroring the server-side accessor
  // isolation in T1).
  group('SettingsService.getSettings — default_ralph_oracle_prime_profile', () {
    test('parses a non-empty prime profile name into the typed field',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object?>{
          'default_ralph_runner_profile': 'haiku',
          'default_ralph_oracle_profile': 'sonnet',
          'default_ralph_oracle_prime_profile': 'opus',
        }),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);

      expect(r, isA<GetSettingsOk>());
      final ok = r as GetSettingsOk;
      expect(ok.settings.defaultRalphOraclePrimeProfile, 'opus');
      // Prime is independent of worker AND oracle (§4.5): all three surface.
      expect(ok.settings.defaultRalphRunnerProfile, 'haiku');
      expect(ok.settings.defaultRalphOracleProfile, 'sonnet');
    });

    test('missing field reads as null ("same as oracle")', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object?>{
          'default_ralph_runner_profile': 'haiku',
          'default_ralph_oracle_profile': 'sonnet',
        }),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      final ok = r as GetSettingsOk;
      // No prime key present → null = "Same as oracle" (§4.5 fallback chain).
      expect(ok.settings.defaultRalphOraclePrimeProfile, isNull);
      // The worker + oracle fields still parse untouched.
      expect(ok.settings.defaultRalphRunnerProfile, 'haiku');
      expect(ok.settings.defaultRalphOracleProfile, 'sonnet');
    });

    test('explicit null reads as null', () async {
      final adapter = _CapturingAdapter(
        (opts) async =>
            _json(<String, Object?>{'default_ralph_oracle_prime_profile': null}),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect(
        (r as GetSettingsOk).settings.defaultRalphOraclePrimeProfile,
        isNull,
      );
    });

    test('blank/whitespace value reads as null', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(
            <String, Object?>{'default_ralph_oracle_prime_profile': '   '}),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect(
        (r as GetSettingsOk).settings.defaultRalphOraclePrimeProfile,
        isNull,
      );
    });

    test('trims surrounding whitespace from a real value', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(
            <String, Object?>{'default_ralph_oracle_prime_profile': '  opus '}),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect(
        (r as GetSettingsOk).settings.defaultRalphOraclePrimeProfile,
        'opus',
      );
    });

    test('non-Map body falls back to a null prime profile', () async {
      final adapter = _CapturingAdapter((opts) async => _json(const <Object>[]));
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect(
        (r as GetSettingsOk).settings.defaultRalphOraclePrimeProfile,
        isNull,
      );
    });
  });

  group('SettingsService.updateField', () {
    test('POSTs the PRD §7.6 agent_settings_diff body with the value',
        () async {
      final adapter =
          _CapturingAdapter((opts) async => _json(const <String, Object>{}));
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.updateField(
        'default_ralph_runner_profile',
        'opus',
        baseUrl: _baseUrl,
      );

      expect(r, isA<SaveSettingsOk>());
      final opts = adapter.allOptions.single;
      expect(opts.method, 'POST');
      expect(opts.uri.path, '/api/v1/settings');
      final data = opts.data as Map;
      expect(data['agent_settings_diff'], <String, Object?>{
        'default_ralph_runner_profile': 'opus',
      });
    });

    test('sends a null value verbatim (clears the field)', () async {
      final adapter =
          _CapturingAdapter((opts) async => _json(const <String, Object>{}));
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.updateField(
        'default_ralph_runner_profile',
        null,
        baseUrl: _baseUrl,
      );

      expect(r, isA<SaveSettingsOk>());
      final diff =
          (adapter.allOptions.single.data as Map)['agent_settings_diff'] as Map;
      // The key is present (explicit clear), and its value is null.
      expect(diff.containsKey('default_ralph_runner_profile'), isTrue);
      expect(diff['default_ralph_runner_profile'], isNull);
    });

    test('writes the oracle profile name verbatim (§5.2)', () async {
      final adapter =
          _CapturingAdapter((opts) async => _json(const <String, Object>{}));
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.updateField(
        'default_ralph_oracle_profile',
        'opus',
        baseUrl: _baseUrl,
      );

      expect(r, isA<SaveSettingsOk>());
      final data = adapter.allOptions.single.data as Map;
      expect(data['agent_settings_diff'], <String, Object?>{
        'default_ralph_oracle_profile': 'opus',
      });
    });

    test('writes a null oracle profile ("Same as worker") verbatim', () async {
      final adapter =
          _CapturingAdapter((opts) async => _json(const <String, Object>{}));
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.updateField(
        'default_ralph_oracle_profile',
        null,
        baseUrl: _baseUrl,
      );

      expect(r, isA<SaveSettingsOk>());
      final diff =
          (adapter.allOptions.single.data as Map)['agent_settings_diff'] as Map;
      // "Same as worker" is an explicit null clear, not an omission.
      expect(diff.containsKey('default_ralph_oracle_profile'), isTrue);
      expect(diff['default_ralph_oracle_profile'], isNull);
    });

    test('writes the prime profile name verbatim (§5.1)', () async {
      final adapter =
          _CapturingAdapter((opts) async => _json(const <String, Object>{}));
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.updateField(
        'default_ralph_oracle_prime_profile',
        'opus',
        baseUrl: _baseUrl,
      );

      expect(r, isA<SaveSettingsOk>());
      final data = adapter.allOptions.single.data as Map;
      expect(data['agent_settings_diff'], <String, Object?>{
        'default_ralph_oracle_prime_profile': 'opus',
      });
    });

    test('writes a null prime profile ("Same as oracle") verbatim', () async {
      final adapter =
          _CapturingAdapter((opts) async => _json(const <String, Object>{}));
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.updateField(
        'default_ralph_oracle_prime_profile',
        null,
        baseUrl: _baseUrl,
      );

      expect(r, isA<SaveSettingsOk>());
      final diff =
          (adapter.allOptions.single.data as Map)['agent_settings_diff'] as Map;
      // "Same as oracle" is an explicit null clear, not an omission.
      expect(diff.containsKey('default_ralph_oracle_prime_profile'), isTrue);
      expect(diff['default_ralph_oracle_prime_profile'], isNull);
    });

    test('maps 401/403 to Unauthorized', () async {
      for (final code in [401, 403]) {
        final adapter = _CapturingAdapter(
          (opts) async => _json(const <String, Object>{}, status: code),
        );
        final svc = SettingsService(dio: _buildDio(adapter));
        final r = await svc.updateField(
          'default_ralph_runner_profile',
          'opus',
          baseUrl: _baseUrl,
        );
        expect(r, isA<SaveSettingsUnauthorized>(), reason: 'status $code');
      }
    });

    test('maps 5xx to Error carrying the server detail', () async {
      final adapter = _CapturingAdapter(
        (opts) async =>
            _json(<String, Object>{'detail': 'boom'}, status: 500),
      );
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.updateField(
        'default_ralph_runner_profile',
        'opus',
        baseUrl: _baseUrl,
      );
      expect(r, isA<SaveSettingsError>());
      expect((r as SaveSettingsError).message, 'boom');
    });

    test('rejects an empty field name without an HTTP call', () async {
      final adapter =
          _CapturingAdapter((opts) async => _json(const <String, Object>{}));
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.updateField('   ', 'opus', baseUrl: _baseUrl);
      expect(r, isA<SaveSettingsError>());
      expect(adapter.allOptions, isEmpty);
    });

    test('unconfigured base URL fails before touching the wire', () async {
      final adapter =
          _CapturingAdapter((opts) async => _json(const <String, Object>{}));
      final svc = SettingsService(dio: _buildDio(adapter));

      final r = await svc.updateField(
        'default_ralph_runner_profile',
        'opus',
        baseUrl: '',
      );
      expect(r, isA<SaveSettingsError>());
      expect(adapter.allOptions, isEmpty);
    });
  });
}
