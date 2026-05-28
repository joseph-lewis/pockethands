// Tests for [LinkedProvidersService] (Settings → Linked Providers,
// PRD §1.2, T-GL-F11).
//
// Acceptance criteria for T-GL-F11:
//   1. GET / DELETE round-trips against a mocked Dio.
//   2. A 503 reply surfaces as
//      `LinkedProvidersException(reason: 'unsupported')` so the UI
//      can render the "GitLab linking is not enabled on this server"
//      banner instead of a generic error.
//
// Strategy: install a [HttpClientAdapter] under a fresh [Dio] so the
// service's real `validateStatus`, JSON-decoding, and `_throwIfHttpError`
// branches all execute — mocking at the adapter layer (not subclassing
// the service) is what gives us coverage of the production code path,
// not just the test surface. Mirrors the pattern in
// `test/agent_config_sync_service_test.dart`.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_service.dart';

class _CapturingAdapter implements HttpClientAdapter {
  _CapturingAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  RequestOptions? lastOptions;
  final List<RequestOptions> allOptions = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<dynamic>? cancelFuture,
  ) async {
    lastOptions = options;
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

ResponseBody _empty({int status = 204}) {
  return ResponseBody.fromBytes(<int>[], status);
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

void main() {
  group('LinkedProvidersService.list (T-GL-F11 GET round-trips)', () {
    test('200 — parses providers array into LinkedProvider list', () async {
      final adapter = _CapturingAdapter((opts) async {
        return _json(<String, Object>{
          'providers': <Map<String, Object>>[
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
        });
      });
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      final out = await svc.list(baseUrl: _baseUrl);

      expect(out, hasLength(2));
      expect(out[0].kind, 'github');
      expect(out[0].username, 'octocat');
      expect(out[0].linkedAt, DateTime.utc(2026, 5, 1, 12));
      expect(out[1].kind, 'gitlab');
      expect(out[1].username, 'jlewis-gl');
      expect(out[1].linkedAt, DateTime.utc(2026, 5, 20, 9, 30));

      // Wire contract: GET against the canonical path.
      expect(adapter.lastOptions!.method, 'GET');
      expect(
        adapter.lastOptions!.path,
        contains('/api/v1/auth/linked-providers'),
      );
      // The service strips the trailing slash so the URL joins cleanly.
      expect(
        adapter.lastOptions!.uri.toString(),
        '$_baseUrl/api/v1/auth/linked-providers',
      );
    });

    test('200 — empty providers list parses to empty', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object>{'providers': <Object>[]}),
      );
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      final out = await svc.list(baseUrl: _baseUrl);
      expect(out, isEmpty);
      // Result is unmodifiable — adding should throw.
      expect(() => out.add(const LinkedProvider(kind: 'x', username: 'y')),
          throwsUnsupportedError);
    });

    test(
        '503 — surfaces as LinkedProvidersException(reason: unsupported) '
        '(T-GL-F11 acceptance)', () async {
      final adapter = _CapturingAdapter((opts) async => _json(
            <String, Object>{'error': 'gitlab_oauth_not_configured'},
            status: 503,
          ));
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.list(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }

      expect(caught, isA<LinkedProvidersException>());
      final ex = caught! as LinkedProvidersException;
      expect(ex.reason, LinkedProvidersException.reasonUnsupported);
      expect(ex.reason, 'unsupported');
      expect(ex.statusCode, 503);
      // The "error" key from the body is exposed via message so the UI
      // (or a SnackBar fallback) can diagnose without parsing again.
      expect(ex.message, 'gitlab_oauth_not_configured');
    });

    test('401 — surfaces as LinkedProvidersException(reason: unauthorized)',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object>{'detail': 'nope'}, status: 401),
      );
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.list(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<LinkedProvidersException>());
      final ex = caught! as LinkedProvidersException;
      expect(ex.reason, LinkedProvidersException.reasonUnauthorized);
      expect(ex.statusCode, 401);
    });

    test('500 — surfaces as LinkedProvidersException(reason: http)', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object>{}, status: 500),
      );
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.list(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<LinkedProvidersException>());
      final ex = caught! as LinkedProvidersException;
      expect(ex.reason, LinkedProvidersException.reasonHttp);
      expect(ex.statusCode, 500);
    });

    test('200 — non-Map body surfaces as malformed_response', () async {
      final adapter = _CapturingAdapter((opts) async => _text('OK'));
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.list(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<LinkedProvidersException>());
      final ex = caught! as LinkedProvidersException;
      expect(ex.reason, LinkedProvidersException.reasonMalformedResponse);
      // New behaviour: the malformed message now includes a body
      // preview so the error is diagnosable from a screenshot.
      expect(ex.message, contains('OK'));
    });

    test('200 — HTML body re-classifies as unauthorized (stale-JWT path)',
        () async {
      // Simulates a reverse-proxy auth wall returning a 200 + HTML
      // login page in lieu of FastAPI's 401. Without this branch the
      // user would see "Server response was not a JSON object" — which
      // tells them nothing actionable. With it, they see a
      // "session has expired, sign in again" message that maps to the
      // existing unauthorized UX path.
      const html =
          '<!DOCTYPE html><html><head><title>Sign in</title></head>'
          '<body>Please sign in to continue.</body></html>';
      final adapter = _CapturingAdapter((opts) async => _text(html));
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.list(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<LinkedProvidersException>());
      final ex = caught! as LinkedProvidersException;
      expect(ex.reason, LinkedProvidersException.reasonUnauthorized);
      expect(ex.message, isNotNull);
      expect(ex.message!.toLowerCase(), contains('sign in'));
    });

    test('200 — captive-portal text-plain re-classifies as unauthorized',
        () async {
      // Some captive portals / corporate firewalls return text/plain
      // with phrases like "Authentication required". Same UX outcome
      // as the HTML branch — surface as unauthorized.
      final adapter = _CapturingAdapter(
        (opts) async => _text('Authentication required for this resource.'),
      );
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.list(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<LinkedProvidersException>());
      expect(
        (caught! as LinkedProvidersException).reason,
        LinkedProvidersException.reasonUnauthorized,
      );
    });

    test('200 — Map without providers key surfaces as malformed_response',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object>{'unexpected': 'shape'}),
      );
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.list(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<LinkedProvidersException>());
      expect(
        (caught! as LinkedProvidersException).reason,
        LinkedProvidersException.reasonMalformedResponse,
      );
    });

    test('empty baseUrl — invalid_base_url, never reaches the wire',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object>{'providers': <Object>[]}),
      );
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.list(baseUrl: '');
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<LinkedProvidersException>());
      expect(
        (caught! as LinkedProvidersException).reason,
        LinkedProvidersException.reasonInvalidBaseUrl,
      );
      expect(adapter.lastOptions, isNull);
    });
  });

  group('LinkedProvidersService.unlinkGitlab (T-GL-F11 DELETE round-trips)',
      () {
    test('204 — completes without throwing; hits the canonical URL',
        () async {
      final adapter = _CapturingAdapter((opts) async => _empty(status: 204));
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      await svc.unlinkGitlab(baseUrl: _baseUrl);

      expect(adapter.lastOptions!.method, 'DELETE');
      expect(
        adapter.lastOptions!.uri.toString(),
        '$_baseUrl/api/v1/auth/linked-providers/gitlab',
      );
    });

    test('200 — also treated as success (DELETE allows 2xx)', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object>{'ok': true}, status: 200),
      );
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      // Should not throw.
      await svc.unlinkGitlab(baseUrl: _baseUrl);
      expect(adapter.lastOptions!.method, 'DELETE');
    });

    test('404 — idempotent: no prior link existed, still succeeds',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object>{'detail': 'no link'},
            status: 404),
      );
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      // Per PRD T-GL-S19: "second DELETE is idempotent (204 either way)."
      // The service treats 404 as semantic success.
      await svc.unlinkGitlab(baseUrl: _baseUrl);
    });

    test(
        '503 — surfaces as LinkedProvidersException(reason: unsupported) '
        '(T-GL-F11 acceptance)', () async {
      final adapter = _CapturingAdapter((opts) async => _json(
            <String, Object>{'error': 'gitlab_oauth_not_configured'},
            status: 503,
          ));
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.unlinkGitlab(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }

      expect(caught, isA<LinkedProvidersException>());
      final ex = caught! as LinkedProvidersException;
      expect(ex.reason, LinkedProvidersException.reasonUnsupported);
      expect(ex.statusCode, 503);
    });

    test('401 — surfaces as LinkedProvidersException(reason: unauthorized)',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object>{}, status: 401),
      );
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.unlinkGitlab(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<LinkedProvidersException>());
      expect(
        (caught! as LinkedProvidersException).reason,
        LinkedProvidersException.reasonUnauthorized,
      );
    });

    test('500 — surfaces as LinkedProvidersException(reason: http)',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object>{}, status: 500),
      );
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.unlinkGitlab(baseUrl: _baseUrl);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<LinkedProvidersException>());
      expect(
        (caught! as LinkedProvidersException).reason,
        LinkedProvidersException.reasonHttp,
      );
    });

    test('empty baseUrl — invalid_base_url, never reaches the wire',
        () async {
      final adapter = _CapturingAdapter((opts) async => _empty());
      final svc = LinkedProvidersService(dio: _buildDio(adapter));

      Object? caught;
      try {
        await svc.unlinkGitlab(baseUrl: '');
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<LinkedProvidersException>());
      expect(
        (caught! as LinkedProvidersException).reason,
        LinkedProvidersException.reasonInvalidBaseUrl,
      );
      expect(adapter.lastOptions, isNull);
    });
  });
}
