// Anthropic *Console* OAuth (PKCE) service for the "Add LLM provider" flow
// (PRD POCKETHANDS LLM Profiles overhaul, T-LP-9 / AC-8 / AC-9 / §3.2-3.5).
//
// This is the LEGITIMATE, ToS-safe flow (NOT Claude subscription OAuth, which
// is banned — see PRD §0.1). The user signs into their Console account; we
// mint a fresh, long-lived API key on their behalf, store ONLY that key, and
// discard the one-shot OAuth token. From then on the profile behaves exactly
// like a paste-your-key BYOK profile (PRD §3.3 — no refresh handling).
//
// Flow:
//   1. Generate a PKCE pair (verifier + S256 challenge) and a random state.
//   2. Open `platform.claude.com/oauth/authorize?...scope=org:create_api_key`
//      in `flutter_web_auth_2`; the browser returns to `oh://anthropic-oauth/
//      callback?code=...&state=...`.
//   3. Exchange the code at `platform.claude.com/v1/oauth/token` for an OAuth
//      access token (one-shot — never stored).
//   4. Mint an API key: `POST api.anthropic.com/v1/api_keys` with
//      `Authorization: Bearer <oauth_token>`; discard the token; return the key.
//
// ── §3.5 — Anthropic Console OAuth client registration runbook (human owner) ──
// Do this ONCE, out-of-band, before flipping `kAnthropicConsoleOauthEnabled`:
//   1. Sign in at https://console.anthropic.com with the operator's Console
//      account (pay-as-you-go billing — NOT a Pro/Max subscription).
//   2. Go to Settings → OAuth Apps (path may shift; current as of 2026-05).
//   3. Create an OAuth app:
//        Name:         PocketHands
//        Description:  Mobile client for self-hosted OpenHands
//        Redirect URI: oh://anthropic-oauth/callback
//        Scopes:       org:create_api_key
//   4. Copy the issued client_id.
//   5. Paste it below over `TODO_REGISTER_WITH_ANTHROPIC`.
//   6. Flip `kAnthropicConsoleOauthEnabled = true` in `anthropic_oauth_flag.dart`.
//   7. Build + deploy a new Flutter release; smoke-test the tile (PRD §3.5 #8).
//
// SECURITY: the OAuth token and minted API key must NEVER appear in a log line
// or an outcome `message`. Failure messages are canned strings only.

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';

/// Replaced by the human owner with a real client_id (runbook §3.5 above).
/// While this placeholder is in place, [kAnthropicConsoleOauthEnabled] stays
/// `false` so the OAuth button is never shown.
const String kAnthropicConsoleOauthClientId = 'TODO_REGISTER_WITH_ANTHROPIC';

/// Deep-link the authorize page redirects back to (AC-8). Scheme `oh` is the
/// shared callback scheme already registered on both platforms.
const String kAnthropicOAuthCallbackScheme = 'oh';
const String kAnthropicOAuthRedirectUri = 'oh://anthropic-oauth/callback';

const String _authorizeUrl = 'https://platform.claude.com/oauth/authorize';
const String _tokenUrl = 'https://platform.claude.com/v1/oauth/token';
const String _mintKeyUrl = 'https://api.anthropic.com/v1/api_keys';
const String _scope = 'org:create_api_key';

/// Outcome categories surfaced to the Anthropic tile (T-LP-10). On anything
/// other than [success] the caller falls back to the paste-API-key path.
enum AnthropicOAuthOutcomeKind {
  /// Minted an API key — it's in [AnthropicOAuthOutcome.apiKey].
  success,

  /// User dismissed the `flutter_web_auth_2` session.
  cancelled,

  /// Returned `state` didn't match the one we sent — possible CSRF; abort.
  stateMismatch,

  /// Code → token exchange failed (bad code, non-2xx, missing token).
  exchangeFailed,

  /// Token → API-key mint failed (non-2xx or no key in the body).
  mintFailed,

  /// Network / platform failure starting or completing the flow.
  ioError,
}

@immutable
class AnthropicOAuthOutcome {
  const AnthropicOAuthOutcome({required this.kind, this.apiKey, this.message});

  final AnthropicOAuthOutcomeKind kind;

  /// The freshly minted Anthropic API key — set ONLY when [kind] == success.
  /// Persisted by the caller as the profile's `api_key`; never logged.
  final String? apiKey;

  /// Human-readable, credential-free description for non-success outcomes.
  final String? message;
}

/// PKCE verifier + its S256 challenge (RFC 7636).
@immutable
class PkcePair {
  const PkcePair({required this.verifier, required this.challenge});
  final String verifier;
  final String challenge;
}

class AnthropicOAuthService {
  AnthropicOAuthService({required Dio dio}) : _dio = dio;

  /// PLAIN Dio (NOT the authenticated one) — these hosts are Anthropic's, so
  /// the OpenHands JWT must never be attached. See ModelDiscoveryService.
  final Dio _dio;

  static const Duration _timeout = Duration(seconds: 12);

  /// Full interactive flow. Never throws — every failure maps to an outcome.
  /// Not unit-tested directly (drives the `flutter_web_auth_2` platform
  /// channel); the testable seam is [exchangeCodeForApiKey].
  Future<AnthropicOAuthOutcome> signIn({
    String clientId = kAnthropicConsoleOauthClientId,
    String? deviceName,
  }) async {
    final pkce = generatePkce();
    final state = _randomUrlToken(16);
    final String resultUrl;
    try {
      resultUrl = await FlutterWebAuth2.authenticate(
        url: buildAuthorizeUrl(
          clientId: clientId,
          codeChallenge: pkce.challenge,
          state: state,
        ),
        callbackUrlScheme: kAnthropicOAuthCallbackScheme,
      );
    } on Exception catch (e) {
      if (e.toString().toLowerCase().contains('cancel')) {
        return const AnthropicOAuthOutcome(
          kind: AnthropicOAuthOutcomeKind.cancelled,
        );
      }
      return const AnthropicOAuthOutcome(
        kind: AnthropicOAuthOutcomeKind.ioError,
        message: 'Could not open the Anthropic sign-in page.',
      );
    }
    final cb = parseCallback(resultUrl);
    if (cb.error != null) {
      return AnthropicOAuthOutcome(
        kind: AnthropicOAuthOutcomeKind.exchangeFailed,
        message: 'Anthropic sign-in failed (${cb.error}).',
      );
    }
    if (cb.state != state) {
      return const AnthropicOAuthOutcome(
        kind: AnthropicOAuthOutcomeKind.stateMismatch,
        message: 'Sign-in could not be verified. Please try again.',
      );
    }
    if (cb.code == null || cb.code!.isEmpty) {
      return const AnthropicOAuthOutcome(
        kind: AnthropicOAuthOutcomeKind.exchangeFailed,
        message: 'Anthropic did not return an authorization code.',
      );
    }
    return exchangeCodeForApiKey(
      code: cb.code!,
      codeVerifier: pkce.verifier,
      clientId: clientId,
      deviceName: deviceName,
    );
  }

  /// Visible-for-testing seam: code → OAuth token → minted API key. The two
  /// POSTs are mocked end-to-end in unit tests (no live Anthropic).
  Future<AnthropicOAuthOutcome> exchangeCodeForApiKey({
    required String code,
    required String codeVerifier,
    String clientId = kAnthropicConsoleOauthClientId,
    String? deviceName,
  }) async {
    final String token;
    try {
      final res = await _dio.post<dynamic>(
        _tokenUrl,
        data: {
          'grant_type': 'authorization_code',
          'code': code,
          'redirect_uri': kAnthropicOAuthRedirectUri,
          'client_id': clientId,
          'code_verifier': codeVerifier,
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          validateStatus: (_) => true,
          sendTimeout: _timeout,
          receiveTimeout: _timeout,
        ),
      );
      final body = res.data;
      final t = body is Map ? body['access_token'] ?? body['token'] : null;
      if (!_is2xx(res.statusCode) || t is! String || t.isEmpty) {
        return const AnthropicOAuthOutcome(
          kind: AnthropicOAuthOutcomeKind.exchangeFailed,
          message: 'Could not complete Anthropic sign-in. Try pasting a key.',
        );
      }
      token = t;
    } on DioException {
      return const AnthropicOAuthOutcome(
        kind: AnthropicOAuthOutcomeKind.ioError,
        message: 'Network error during Anthropic sign-in. Try pasting a key.',
      );
    }

    try {
      final res = await _dio.post<dynamic>(
        _mintKeyUrl,
        data: {'name': 'PocketHands on ${deviceName ?? 'this device'}'},
        options: Options(
          headers: {
            'Authorization': 'Bearer $token',
            'anthropic-version': '2023-06-01',
          },
          validateStatus: (_) => true,
          sendTimeout: _timeout,
          receiveTimeout: _timeout,
        ),
      );
      final key = _extractKey(res.data);
      if (!_is2xx(res.statusCode) || key == null || key.isEmpty) {
        return const AnthropicOAuthOutcome(
          kind: AnthropicOAuthOutcomeKind.mintFailed,
          message: 'Signed in, but creating an API key failed. Paste one instead.',
        );
      }
      // Token is discarded here — it falls out of scope and is never stored.
      return AnthropicOAuthOutcome(
        kind: AnthropicOAuthOutcomeKind.success,
        apiKey: key,
      );
    } on DioException {
      return const AnthropicOAuthOutcome(
        kind: AnthropicOAuthOutcomeKind.ioError,
        message: 'Network error creating an API key. Try pasting a key.',
      );
    }
  }

  // ── Pure, visible-for-testing helpers ─────────────────────────────────────

  /// Builds the authorize URL (AC-8). Exposed so tests can pin the params.
  static String buildAuthorizeUrl({
    required String clientId,
    required String codeChallenge,
    required String state,
    String redirectUri = kAnthropicOAuthRedirectUri,
  }) {
    return Uri.parse(_authorizeUrl).replace(queryParameters: {
      'client_id': clientId,
      'response_type': 'code',
      'redirect_uri': redirectUri,
      'scope': _scope,
      'code_challenge': codeChallenge,
      'code_challenge_method': 'S256',
      'state': state,
    }).toString();
  }

  /// Parses `oh://anthropic-oauth/callback?code=...&state=...` (or `?error=`).
  static ({String? code, String? state, String? error}) parseCallback(
    String resultUrl,
  ) {
    final uri = Uri.tryParse(resultUrl);
    if (uri == null) return (code: null, state: null, error: 'bad_callback');
    return (
      code: uri.queryParameters['code'],
      state: uri.queryParameters['state'],
      error: uri.queryParameters['error'],
    );
  }

  /// RFC 7636 S256: `base64url(sha256(ascii(verifier)))` without padding.
  static String computeS256Challenge(String verifier) {
    final digest = sha256.convert(ascii.encode(verifier));
    return base64Url.encode(digest.bytes).replaceAll('=', '');
  }

  /// Random 32-byte verifier + its S256 challenge.
  static PkcePair generatePkce({Random? random}) {
    final verifier = _randomUrlToken(32, random: random);
    return PkcePair(verifier: verifier, challenge: computeS256Challenge(verifier));
  }

  static String _randomUrlToken(int bytes, {Random? random}) {
    final rng = random ?? Random.secure();
    final data = List<int>.generate(bytes, (_) => rng.nextInt(256));
    return base64Url.encode(data).replaceAll('=', '');
  }

  static bool _is2xx(int? code) => code != null && code >= 200 && code < 300;

  /// Anthropic's `/v1/api_keys` response field isn't publicly standardized;
  /// probe the plausible names. TODO(T-LP-10 smoke): confirm the live field.
  static String? _extractKey(Object? body) {
    if (body is! Map) return null;
    for (final k in const ['raw_key', 'api_key', 'key', 'value']) {
      final v = body[k];
      if (v is String && v.isNotEmpty) return v;
    }
    return null;
  }
}

/// Riverpod-injectable singleton. Uses a PLAIN [Dio] — these are Anthropic's
/// hosts, so the OpenHands JWT must NOT be attached. Tests override this with
/// a service built on an adapter-stubbed Dio.
final anthropicOAuthServiceProvider = Provider<AnthropicOAuthService>((ref) {
  return AnthropicOAuthService(
    dio: Dio(BaseOptions(connectTimeout: const Duration(seconds: 12))),
  );
});
