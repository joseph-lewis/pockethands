// Tests for [WhoamiService] + [WhoamiState] (PRD "Login With Either"
// §1.2 / §2.2 / AC-10, AC-F7, T-LE-F7).
//
// Strategy mirrors `linked_providers_service_test.dart`: install a
// [HttpClientAdapter] under a fresh [Dio] so the service's real
// `validateStatus`, JSON-decoding, and error-mapping branches all execute
// against the production code path (rather than subclassing the service).

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';
import 'package:pockethands/services/auth/whoami_service.dart';

class _CapturingAdapter implements HttpClientAdapter {
  _CapturingAdapter(this.handler);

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

ResponseBody _text(String body, {int status = 200}) {
  return ResponseBody.fromBytes(
    utf8.encode(body),
    status,
    headers: const {
      Headers.contentTypeHeader: ['text/plain'],
    },
  );
}

Dio _buildDio(_CapturingAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return dio;
}

const String _baseUrl = 'http://example.test';

Map<String, Object?> _fullBody() => <String, Object?>{
      'canonical_user_id': 'github:42229769',
      'primary_provider': 'github',
      'auth_provider': 'gitlab',
      'auth_provider_id': 'gitlab:7891011',
      'login': 'joseph-on-gitlab',
      'linked_providers': <Map<String, Object?>>[
        {
          'kind': 'github',
          'username': 'octocat',
          'linked_at': '2026-05-01T12:00:00Z',
        },
        {
          'kind': 'gitlab',
          'username': 'jlewis-gl',
          'linked_at': '2026-05-20T09:30:00Z',
        },
      ],
    };

void main() {
  group('WhoamiState.fromJson', () {
    test('parses the full identity surface', () {
      final state = WhoamiState.fromJson(_fullBody());

      expect(state.canonicalUserId, 'github:42229769');
      expect(state.primaryProvider, 'github');
      expect(state.authProvider, 'gitlab');
      expect(state.authProviderId, 'gitlab:7891011');
      expect(state.login, 'joseph-on-gitlab');
      expect(state.linkedProviders, hasLength(2));
      expect(state.linkedProviders[0].kind, 'github');
      expect(state.linkedProviders[0].username, 'octocat');
      expect(state.linkedProviders[0].linkedAt, DateTime.utc(2026, 5, 1, 12));
      expect(state.linkedProviders[1].kind, 'gitlab');
      expect(state.linkedProviders[1].username, 'jlewis-gl');
    });

    test('derives primary_provider from the canonical prefix when absent', () {
      final state = WhoamiState.fromJson(<String, Object?>{
        'canonical_user_id': 'gitlab:7891011',
      });

      // primary_provider absent → prefix of the canonical id.
      expect(state.primaryProvider, 'gitlab');
      // auth_provider absent → falls back to the primary.
      expect(state.authProvider, 'gitlab');
      // auth_provider_id absent → falls back to the canonical id.
      expect(state.authProviderId, 'gitlab:7891011');
      // login absent → null; linked_providers absent → empty.
      expect(state.login, isNull);
      expect(state.linkedProviders, isEmpty);
    });

    test('linked_providers is unmodifiable', () {
      final state = WhoamiState.fromJson(_fullBody());
      expect(
        () => state.linkedProviders
            .add(const LinkedProvider(kind: 'x', username: 'y')),
        throwsUnsupportedError,
      );
    });

    test('value equality across two equal parses', () {
      expect(WhoamiState.fromJson(_fullBody()),
          WhoamiState.fromJson(_fullBody()));
      expect(WhoamiState.fromJson(_fullBody()).hashCode,
          WhoamiState.fromJson(_fullBody()).hashCode);
    });

    test('non-Map body throws malformed_response', () {
      expect(
        () => WhoamiState.fromJson('nope'),
        throwsA(
          isA<WhoamiException>().having(
            (e) => e.reason,
            'reason',
            WhoamiException.reasonMalformedResponse,
          ),
        ),
      );
    });

    test('missing canonical_user_id throws malformed_response', () {
      expect(
        () => WhoamiState.fromJson(<String, Object?>{'primary_provider': 'x'}),
        throwsA(
          isA<WhoamiException>().having(
            (e) => e.reason,
            'reason',
            WhoamiException.reasonMalformedResponse,
          ),
        ),
      );
    });
  });

  group('WhoamiService.fetch', () {
    test('200 — parses the body and hits the canonical whoami URL', () async {
      final adapter = _CapturingAdapter((opts) async => _json(_fullBody()));
      final svc = WhoamiService(dio: _buildDio(adapter));

      final state = await svc.fetch(baseUrl: _baseUrl);

      expect(state.canonicalUserId, 'github:42229769');
      expect(state.primaryProvider, 'github');
      expect(state.authProvider, 'gitlab');
      expect(adapter.lastOptions!.method, 'GET');
      expect(
        adapter.lastOptions!.uri.toString(),
        '$_baseUrl/api/v1/auth/whoami',
      );
    });

    test('401 — surfaces as WhoamiException(reason: unauthorized)', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object>{'detail': 'nope'}, status: 401),
      );
      final svc = WhoamiService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.fetch(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<WhoamiException>());
      final ex = caught! as WhoamiException;
      expect(ex.reason, WhoamiException.reasonUnauthorized);
      expect(ex.statusCode, 401);
    });

    test('403 — also surfaces as unauthorized', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object>{}, status: 403),
      );
      final svc = WhoamiService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.fetch(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect((caught! as WhoamiException).reason,
          WhoamiException.reasonUnauthorized);
    });

    test('500 — surfaces as WhoamiException(reason: http)', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object>{}, status: 500),
      );
      final svc = WhoamiService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.fetch(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<WhoamiException>());
      final ex = caught! as WhoamiException;
      expect(ex.reason, WhoamiException.reasonHttp);
      expect(ex.statusCode, 500);
    });

    test('200 — non-Map body surfaces as malformed_response', () async {
      final adapter = _CapturingAdapter((opts) async => _text('OK'));
      final svc = WhoamiService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.fetch(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect((caught! as WhoamiException).reason,
          WhoamiException.reasonMalformedResponse);
    });

    test('network error surfaces as WhoamiException(reason: network)',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => throw DioException(
          requestOptions: opts,
          type: DioExceptionType.connectionError,
          message: 'connection refused',
        ),
      );
      final svc = WhoamiService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.fetch(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect((caught! as WhoamiException).reason,
          WhoamiException.reasonNetwork);
    });

    test('empty baseUrl — invalid_base_url, never reaches the wire', () async {
      final adapter = _CapturingAdapter((opts) async => _json(_fullBody()));
      final svc = WhoamiService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.fetch(baseUrl: '');
      } catch (e) {
        caught = e;
      }
      expect((caught! as WhoamiException).reason,
          WhoamiException.reasonInvalidBaseUrl);
      expect(adapter.lastOptions, isNull);
    });
  });
}
