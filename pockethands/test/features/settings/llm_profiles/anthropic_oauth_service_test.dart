// Unit tests for the Anthropic Console OAuth service (T-LP-9 / AC-8 / AC-10).
//
// We never hit Anthropic: the two POSTs (code→token exchange, token→API-key
// mint) ride a `Dio` whose transport is a `_FakeAdapter` that routes by URL.
// Tests cover the PKCE math (RFC 7636 vector), the authorize-URL shape, the
// callback parser, the full mocked exchange→mint, every failure branch, and a
// regression that no secret leaks into an outcome message.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/llm_profiles/anthropic_oauth_service.dart';

/// Captured request: URL, headers, and the decoded body string.
class _Recorded {
  _Recorded(this.uri, this.headers, this.body);
  final Uri uri;
  final Map<String, dynamic> headers;
  final String body;
}

/// Routes by URL substring: `/oauth/token` → token response, `/api_keys` →
/// mint response. Each leg can be given a status + JSON body independently.
class _FakeAdapter implements HttpClientAdapter {
  int tokenStatus = 200;
  Object tokenBody = const {'access_token': 'oauth-tok-xyz'};
  int mintStatus = 200;
  Object mintBody = const {'raw_key': 'sk-ant-minted-123'};
  final List<_Recorded> requests = <_Recorded>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final bytes = <int>[];
    if (requestStream != null) {
      await for (final chunk in requestStream) {
        bytes.addAll(chunk);
      }
    }
    requests.add(_Recorded(options.uri, options.headers, utf8.decode(bytes)));
    final isToken = options.uri.toString().contains('/oauth/token');
    final status = isToken ? tokenStatus : mintStatus;
    final body = isToken ? tokenBody : mintBody;
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

AnthropicOAuthService _service(_FakeAdapter adapter) {
  final dio = Dio()..httpClientAdapter = adapter;
  return AnthropicOAuthService(dio: dio);
}

void main() {
  group('PKCE', () {
    test('computeS256Challenge matches RFC 7636 Appendix B vector', () {
      // The canonical example verifier/challenge pair from RFC 7636.
      const verifier = 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk';
      const challenge = 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM';
      expect(AnthropicOAuthService.computeS256Challenge(verifier), challenge);
    });

    test('generatePkce yields a self-consistent, unpadded, unique pair', () {
      final a = AnthropicOAuthService.generatePkce();
      final b = AnthropicOAuthService.generatePkce();
      expect(a.challenge,
          AnthropicOAuthService.computeS256Challenge(a.verifier));
      expect(a.verifier, isNot(contains('=')));
      expect(a.challenge, isNot(contains('=')));
      expect(a.verifier, isNot(b.verifier)); // random per call
    });
  });

  group('buildAuthorizeUrl', () {
    test('carries the PKCE S256 params, scope, and redirect (AC-8)', () {
      final url = AnthropicOAuthService.buildAuthorizeUrl(
        clientId: 'client-123',
        codeChallenge: 'chal',
        state: 'st8',
      );
      final uri = Uri.parse(url);
      expect(uri.origin + uri.path, 'https://platform.claude.com/oauth/authorize');
      expect(uri.queryParameters['client_id'], 'client-123');
      expect(uri.queryParameters['response_type'], 'code');
      expect(uri.queryParameters['redirect_uri'], kAnthropicOAuthRedirectUri);
      expect(uri.queryParameters['scope'], 'org:create_api_key');
      expect(uri.queryParameters['code_challenge'], 'chal');
      expect(uri.queryParameters['code_challenge_method'], 'S256');
      expect(uri.queryParameters['state'], 'st8');
    });
  });

  group('parseCallback', () {
    test('extracts code + state on success', () {
      final r = AnthropicOAuthService.parseCallback(
        'oh://anthropic-oauth/callback?code=abc&state=st8',
      );
      expect(r.code, 'abc');
      expect(r.state, 'st8');
      expect(r.error, isNull);
    });

    test('surfaces error param', () {
      final r = AnthropicOAuthService.parseCallback(
        'oh://anthropic-oauth/callback?error=access_denied',
      );
      expect(r.error, 'access_denied');
      expect(r.code, isNull);
    });
  });

  group('exchangeCodeForApiKey — mocked end-to-end', () {
    test('exchanges code → token → minted key (success)', () async {
      final adapter = _FakeAdapter();
      final outcome = await _service(adapter).exchangeCodeForApiKey(
        code: 'auth-code-1',
        codeVerifier: 'verifier-1',
        clientId: 'client-123',
        deviceName: 'Pixel 9',
      );

      expect(outcome.kind, AnthropicOAuthOutcomeKind.success);
      expect(outcome.apiKey, 'sk-ant-minted-123');

      // Leg 1: token exchange — form-encoded body carries the PKCE verifier.
      final tokenReq =
          adapter.requests.firstWhere((r) => r.uri.path.contains('oauth/token'));
      expect(tokenReq.uri.toString(),
          'https://platform.claude.com/v1/oauth/token');
      expect(tokenReq.body, contains('code=auth-code-1'));
      expect(tokenReq.body, contains('code_verifier=verifier-1'));
      expect(tokenReq.body, contains('grant_type=authorization_code'));

      // Leg 2: key mint — Bearer <oauth_token> + named key.
      final mintReq =
          adapter.requests.firstWhere((r) => r.uri.path.contains('api_keys'));
      expect(mintReq.uri.toString(), 'https://api.anthropic.com/v1/api_keys');
      expect(mintReq.headers['Authorization'], 'Bearer oauth-tok-xyz');
      expect(mintReq.body, contains('Pixel 9'));
    });

    test('parses alternate key field names', () async {
      final adapter = _FakeAdapter()..mintBody = const {'key': 'alt-key-9'};
      final outcome = await _service(adapter).exchangeCodeForApiKey(
        code: 'c',
        codeVerifier: 'v',
      );
      expect(outcome.kind, AnthropicOAuthOutcomeKind.success);
      expect(outcome.apiKey, 'alt-key-9');
    });

    test('non-2xx token exchange → exchangeFailed (no mint attempted)',
        () async {
      final adapter = _FakeAdapter()
        ..tokenStatus = 400
        ..tokenBody = const {'error': 'invalid_grant'};
      final outcome = await _service(adapter).exchangeCodeForApiKey(
        code: 'bad',
        codeVerifier: 'v',
      );
      expect(outcome.kind, AnthropicOAuthOutcomeKind.exchangeFailed);
      expect(adapter.requests.any((r) => r.uri.path.contains('api_keys')),
          isFalse);
    });

    test('token ok but mint non-2xx → mintFailed', () async {
      final adapter = _FakeAdapter()
        ..mintStatus = 403
        ..mintBody = const {'error': 'forbidden'};
      final outcome = await _service(adapter).exchangeCodeForApiKey(
        code: 'c',
        codeVerifier: 'v',
      );
      expect(outcome.kind, AnthropicOAuthOutcomeKind.mintFailed);
    });

    test('missing access_token → exchangeFailed', () async {
      final adapter = _FakeAdapter()..tokenBody = const {'unexpected': true};
      final outcome = await _service(adapter).exchangeCodeForApiKey(
        code: 'c',
        codeVerifier: 'v',
      );
      expect(outcome.kind, AnthropicOAuthOutcomeKind.exchangeFailed);
    });

    test('no secret (token or key) leaks into an outcome message', () async {
      final adapter = _FakeAdapter()
        ..mintStatus = 403
        ..mintBody = const {'error': 'forbidden'};
      final outcome = await _service(adapter).exchangeCodeForApiKey(
        code: 'c',
        codeVerifier: 'v',
      );
      expect(outcome.message, isNotNull);
      expect(outcome.message, isNot(contains('oauth-tok-xyz')));
      expect(outcome.message, isNot(contains('sk-ant')));
    });
  });
}
