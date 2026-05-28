// Tests for [JwtBootstrapValidator] (PRD §2 T-FR-1; AC-1, AC-5).
//
// Covers all branches of the validation matrix:
//   - 200  → JwtBootstrapResult.valid
//   - 401  → JwtBootstrapResult.expired  (definitive auth rejection)
//   - 403  → JwtBootstrapResult.expired  (user removed from allow-list)
//   - 503  → JwtBootstrapResult.networkUnknown  (NEVER log out on 5xx)
//   - network timeout → JwtBootstrapResult.networkUnknown
//
// AC-5 race-safety: the 503 + timeout cases are the heart of the
// contract — under a transient outage we must keep the user signed in.
//
// Strategy mirrors `linked_providers_service_test.dart`: install a
// fake [HttpClientAdapter] under a fresh [Dio] so the validator's real
// `validateStatus` / error-handling branches all execute against the
// production code path.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/auth/jwt_bootstrap_validator.dart';
import 'package:pockethands/services/auth/whoami_service.dart';

/// Fake adapter that runs [handler] for every request. The handler may
/// return a [ResponseBody] (HTTP-level reply) or throw a [DioException]
/// (connection-level failure) to simulate timeouts / refused connections.
class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  RequestOptions? lastOptions;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<dynamic>? cancelFuture,
  ) async {
    lastOptions = options;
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

Dio _buildDio(_StubAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return dio;
}

const String _baseUrl = 'https://openhands.example.test';

void main() {
  group('JwtBootstrapValidator.validate', () {
    test('200 → valid; hits the canonical config path', () async {
      final adapter = _StubAdapter(
        (opts) async => _json(<String, Object>{'feature_flags': <String>[]}),
      );

      final result = await JwtBootstrapValidator.validate(
        dio: _buildDio(adapter),
        baseUrl: _baseUrl,
      );

      expect(result, JwtBootstrapResult.valid);
      expect(adapter.lastOptions!.method, 'GET');
      expect(
        adapter.lastOptions!.uri.toString(),
        '$_baseUrl/api/v1/web-client/config',
      );
    });

    test('401 → expired (definitive auth rejection)', () async {
      final adapter = _StubAdapter(
        (opts) async => _json(<String, Object>{'error': 'auth_required'},
            status: 401),
      );

      final result = await JwtBootstrapValidator.validate(
        dio: _buildDio(adapter),
        baseUrl: _baseUrl,
      );

      expect(result, JwtBootstrapResult.expired);
    });

    test('403 → expired (user removed from allow-list)', () async {
      final adapter = _StubAdapter(
        (opts) async => _json(<String, Object>{'error': 'forbidden'},
            status: 403),
      );

      final result = await JwtBootstrapValidator.validate(
        dio: _buildDio(adapter),
        baseUrl: _baseUrl,
      );

      expect(result, JwtBootstrapResult.expired);
    });

    test('503 → networkUnknown (AC-5: never log out on 5xx)', () async {
      final adapter = _StubAdapter(
        (opts) async => _json(<String, Object>{}, status: 503),
      );

      final result = await JwtBootstrapValidator.validate(
        dio: _buildDio(adapter),
        baseUrl: _baseUrl,
      );

      expect(result, JwtBootstrapResult.networkUnknown);
    });

    test('network timeout → networkUnknown (AC-5: never log out on a blip)',
        () async {
      final adapter = _StubAdapter(
        (opts) async => throw DioException(
          requestOptions: opts,
          type: DioExceptionType.connectionTimeout,
          error: 'simulated timeout',
        ),
      );

      final result = await JwtBootstrapValidator.validate(
        dio: _buildDio(adapter),
        baseUrl: _baseUrl,
      );

      expect(result, JwtBootstrapResult.networkUnknown);
    });

    test('malformed base URL → networkUnknown; never reaches the wire',
        () async {
      final adapter = _StubAdapter(
        (opts) async => _json(<String, Object>{}),
      );

      final result = await JwtBootstrapValidator.validate(
        dio: _buildDio(adapter),
        baseUrl: 'not a url',
      );

      expect(result, JwtBootstrapResult.networkUnknown);
      expect(adapter.lastOptions, isNull);
    });
  });

  // T-LE-F8 / AC-F7: the boot probe now goes through `/api/v1/auth/whoami`.
  // Same contract as [validate] — ONLY a 401/403 signs out; every other
  // failure (5xx, network, malformed body, bad URL) is treated as a
  // transient blip and keeps the user signed in.
  group('JwtBootstrapValidator.validateViaWhoami', () {
    WhoamiService svc(_StubAdapter adapter) =>
        WhoamiService(dio: _buildDio(adapter));

    test('200 (valid whoami) → valid; hits the canonical whoami path',
        () async {
      final adapter = _StubAdapter(
        (opts) async =>
            _json(<String, Object>{'canonical_user_id': 'github:42229769'}),
      );

      final result = await JwtBootstrapValidator.validateViaWhoami(
        service: svc(adapter),
        baseUrl: _baseUrl,
      );

      expect(result, JwtBootstrapResult.valid);
      expect(adapter.lastOptions!.method, 'GET');
      expect(
        adapter.lastOptions!.uri.toString(),
        '$_baseUrl/api/v1/auth/whoami',
      );
    });

    test('401 → expired (JWT dead or canonical missing)', () async {
      final adapter = _StubAdapter(
        (opts) async =>
            _json(<String, Object>{'detail': 'sign-in required'}, status: 401),
      );

      final result = await JwtBootstrapValidator.validateViaWhoami(
        service: svc(adapter),
        baseUrl: _baseUrl,
      );

      expect(result, JwtBootstrapResult.expired);
    });

    test('403 → expired', () async {
      final adapter = _StubAdapter(
        (opts) async => _json(<String, Object>{}, status: 403),
      );

      final result = await JwtBootstrapValidator.validateViaWhoami(
        service: svc(adapter),
        baseUrl: _baseUrl,
      );

      expect(result, JwtBootstrapResult.expired);
    });

    test('503 → networkUnknown (AC-5: never log out on 5xx)', () async {
      final adapter = _StubAdapter(
        (opts) async => _json(<String, Object>{}, status: 503),
      );

      final result = await JwtBootstrapValidator.validateViaWhoami(
        service: svc(adapter),
        baseUrl: _baseUrl,
      );

      expect(result, JwtBootstrapResult.networkUnknown);
    });

    test('network timeout → networkUnknown (AC-5)', () async {
      final adapter = _StubAdapter(
        (opts) async => throw DioException(
          requestOptions: opts,
          type: DioExceptionType.connectionTimeout,
          error: 'simulated timeout',
        ),
      );

      final result = await JwtBootstrapValidator.validateViaWhoami(
        service: svc(adapter),
        baseUrl: _baseUrl,
      );

      expect(result, JwtBootstrapResult.networkUnknown);
    });

    test('200 malformed body (version skew) → networkUnknown, NOT expired',
        () async {
      // A 2xx whose body lacks `canonical_user_id` is client/server skew,
      // not an auth failure — it must never sign the user out.
      final adapter = _StubAdapter(
        (opts) async => _json(<String, Object>{'unexpected': 'shape'}),
      );

      final result = await JwtBootstrapValidator.validateViaWhoami(
        service: svc(adapter),
        baseUrl: _baseUrl,
      );

      expect(result, JwtBootstrapResult.networkUnknown);
    });

    test('empty base URL → networkUnknown; never reaches the wire', () async {
      final adapter = _StubAdapter(
        (opts) async =>
            _json(<String, Object>{'canonical_user_id': 'github:42229769'}),
      );

      final result = await JwtBootstrapValidator.validateViaWhoami(
        service: svc(adapter),
        baseUrl: '',
      );

      expect(result, JwtBootstrapResult.networkUnknown);
      expect(adapter.lastOptions, isNull);
    });
  });
}
