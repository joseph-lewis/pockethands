// Thin Dio client for the linked-providers REST surface (PRD §1.2):
//
//   GET    /api/v1/auth/linked-providers          → list providers
//   DELETE /api/v1/auth/linked-providers/gitlab   → unlink the GitLab key
//
// Both endpoints are JWT-gated — the request rides on
// [authenticatedDioProvider], which the auth interceptor uses to attach
// the active account's Bearer token. The server enforces per-user
// isolation: a user can only ever see / mutate their OWN
// `provider_tokens.json` (PRD §2.3, T-GL-S20).
//
// Per PRD §1.5 the OAuth link/start + link/callback endpoints return
// **503 + `{"error":"gitlab_oauth_not_configured"}`** when the operator
// has not configured the GitLab OAuth env vars. Today's
// `linked_providers.py` router actually keeps GET 200-only and DELETE
// 204-only even when unconfigured (T-GL-S21 — a deliberate choice so
// the Settings screen never has a dead "Linked Providers" tile). But
// the *client* must still tolerate 503 from a future server build:
// T-GL-F11 asserts that a 503 reply surfaces as
// `LinkedProvidersException(reason: 'unsupported')` so the UI can show
// the friendly "GitLab linking is not enabled on this server" banner
// instead of a generic error.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import 'linked_provider.dart';

/// Typed error thrown by [LinkedProvidersService] when a call can't
/// produce its normal happy-path return value. The [reason] string is
/// a stable machine-readable code the controller can switch on (e.g.
/// `unsupported` → render the "linking disabled" banner). [message] is
/// a human-readable explanation suitable for surfacing in a SnackBar
/// when no special-case UX exists. [statusCode] is populated when the
/// failure came from an HTTP response (null for connection errors).
class LinkedProvidersException implements Exception {
  const LinkedProvidersException({
    required this.reason,
    this.message,
    this.statusCode,
  });

  /// Server returned 503 `{"error":"gitlab_oauth_not_configured"}` —
  /// the operator has not configured the GitLab OAuth env vars on this
  /// deployment. The UI should hide the "Link GitLab" affordance and
  /// show an explanatory banner.
  static const String reasonUnsupported = 'unsupported';

  /// Server returned 401 — the JWT is missing or expired. The auth
  /// interceptor will normally bounce the user back to onboarding, but
  /// callers that want a typed handle can match on this code.
  static const String reasonUnauthorized = 'unauthorized';

  /// Server returned 403 — JWT was valid but the caller is not
  /// permitted to read / mutate this resource. Treated separately from
  /// 401 so the controller can avoid a sign-out loop.
  static const String reasonForbidden = 'forbidden';

  /// Underlying network call failed (DNS, connect refused, timeout).
  /// Tailscale being down is the common cause.
  static const String reasonNetwork = 'network';

  /// HTTP error that doesn't fit any of the named buckets (5xx other
  /// than 503, 4xx other than 401/403/503).
  static const String reasonHttp = 'http';

  /// Server URL is missing / malformed — the user hasn't completed
  /// onboarding, or the saved URL is unparseable. Distinct from
  /// [reasonNetwork] because no request was even attempted.
  static const String reasonInvalidBaseUrl = 'invalid_base_url';

  /// Server returned a 2xx but the body wasn't the shape we expected.
  /// Useful for diagnosing version skew between the Flutter client and
  /// the OpenHands server.
  static const String reasonMalformedResponse = 'malformed_response';

  final String reason;
  final String? message;
  final int? statusCode;

  @override
  String toString() {
    final buf = StringBuffer('LinkedProvidersException(reason: $reason');
    if (statusCode != null) buf.write(', status: $statusCode');
    if (message != null && message!.isNotEmpty) buf.write(', message: $message');
    buf.write(')');
    return buf.toString();
  }
}

class LinkedProvidersService {
  LinkedProvidersService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// `_collect_linked_providers` server-side just stats one small file
  /// — a tight budget is fine.
  static const Duration _sendTimeout = Duration(seconds: 5);
  static const Duration _receiveTimeout = Duration(seconds: 10);

  /// `GET /api/v1/auth/linked-providers` — returns the providers list
  /// (always includes `github`; includes `gitlab` only if linked).
  ///
  /// Throws [LinkedProvidersException] on any non-2xx / network error.
  /// 503 surfaces as `reason: unsupported` so the UI can render the
  /// linking-disabled banner. 2xx with a malformed body surfaces as
  /// `reason: malformed_response` rather than throwing on a cast.
  Future<List<LinkedProvider>> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      throw const LinkedProvidersException(
        reason: LinkedProvidersException.reasonInvalidBaseUrl,
        message: 'Server URL is not configured.',
      );
    }
    final url = '$normalized/api/v1/auth/linked-providers';
    final Response<dynamic> response;
    try {
      response = await _dio.get<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          // Inspect status code ourselves so 503 maps cleanly to the
          // `unsupported` reason instead of a generic DioException.
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _receiveTimeout,
        ),
      );
    } on DioException catch (e) {
      throw _fromDioException(e);
    }
    _throwIfHttpError(response);
    return _parseProvidersList(response.data);
  }

  /// `DELETE /api/v1/auth/linked-providers/gitlab` — idempotent.
  ///
  /// Returns normally on 2xx (including 204 success and 404 "no link
  /// existed", per the PRD's "idempotent — returning 204 either way is
  /// also acceptable" clause — both shapes resolve the user's intent).
  /// Throws [LinkedProvidersException] on anything else; 503 surfaces
  /// as `reason: unsupported`.
  Future<void> unlinkGitlab({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      throw const LinkedProvidersException(
        reason: LinkedProvidersException.reasonInvalidBaseUrl,
        message: 'Server URL is not configured.',
      );
    }
    final url = '$normalized/api/v1/auth/linked-providers/gitlab';
    final Response<dynamic> response;
    try {
      response = await _dio.delete<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _receiveTimeout,
        ),
      );
    } on DioException catch (e) {
      throw _fromDioException(e);
    }
    final code = response.statusCode ?? 0;
    // 404 = "no link existed" — semantically the same outcome the
    // caller asked for ("ensure the gitlab key is gone"), so treat it
    // as success per the PRD's idempotency note.
    if ((code >= 200 && code < 300) || code == 404) return;
    _throwIfHttpError(response);
  }

  /// `DELETE /api/v1/auth/linked-providers/github` — symmetric to
  /// [unlinkGitlab] (PRD §1.2 / AC-9). Lets a GitLab-primary user
  /// remove their linked GitHub provider.
  ///
  /// Returns normally on 2xx and on 404 (idempotent — "no link
  /// existed" is the same outcome the caller asked for). The server
  /// refuses with **400 `cannot_unlink_primary_provider`** when GitHub
  /// is the caller's canonical primary AND no other provider is linked
  /// (PRD §0 Scenario E); that surfaces here as a
  /// [LinkedProvidersException] (`reason: http`, statusCode 400) the
  /// caller can show in a SnackBar. The UI normally disables the
  /// primary's unlink affordance before this can be hit (T-LE-F4), so
  /// the 400 is a defensive backstop rather than an expected path.
  Future<void> unlinkGithub({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      throw const LinkedProvidersException(
        reason: LinkedProvidersException.reasonInvalidBaseUrl,
        message: 'Server URL is not configured.',
      );
    }
    final url = '$normalized/api/v1/auth/linked-providers/github';
    final Response<dynamic> response;
    try {
      response = await _dio.delete<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _receiveTimeout,
        ),
      );
    } on DioException catch (e) {
      throw _fromDioException(e);
    }
    final code = response.statusCode ?? 0;
    if ((code >= 200 && code < 300) || code == 404) return;
    _throwIfHttpError(response);
  }

  // ─── Internals ─────────────────────────────────────────────────────

  /// Centralised HTTP-error → [LinkedProvidersException] mapping.
  /// Returns normally on 2xx (caller proceeds to parse the body).
  static void _throwIfHttpError(Response<dynamic> response) {
    final code = response.statusCode ?? 0;
    if (code >= 200 && code < 300) return;
    if (code == 503) {
      throw LinkedProvidersException(
        reason: LinkedProvidersException.reasonUnsupported,
        statusCode: code,
        message: _extractServerMessage(response.data) ??
            'GitLab linking is not enabled on this server.',
      );
    }
    if (code == 401) {
      throw LinkedProvidersException(
        reason: LinkedProvidersException.reasonUnauthorized,
        statusCode: code,
        message: _extractServerMessage(response.data) ??
            'Sign-in required.',
      );
    }
    if (code == 403) {
      throw LinkedProvidersException(
        reason: LinkedProvidersException.reasonForbidden,
        statusCode: code,
        message: _extractServerMessage(response.data) ??
            'Not permitted.',
      );
    }
    throw LinkedProvidersException(
      reason: LinkedProvidersException.reasonHttp,
      statusCode: code,
      message: _extractServerMessage(response.data) ??
          'Server replied with HTTP $code.',
    );
  }

  /// Maps the GET response body into a list of [LinkedProvider].
  /// Tolerant: a body that isn't shaped as `{providers: [...]}` yields
  /// a [LinkedProvidersException] with `reason: malformed_response`
  /// rather than crashing on a cast, so version skew between client
  /// and server fails loud-but-recoverable.
  ///
  /// Special case: when the 2xx body looks like an HTML page (e.g. a
  /// reverse-proxy auth wall or a captive portal sneaking in between
  /// us and FastAPI, or a stale JWT being silently swallowed into a
  /// login page), we re-classify as [reasonUnauthorized] so the
  /// existing "Sign-in required" UI path renders rather than the
  /// useless "Server response was not a JSON object" — this is what
  /// users actually need to see when their session has expired.
  static List<LinkedProvider> _parseProvidersList(Object? body) {
    if (body is! Map) {
      // The single most common cause of "2xx + non-Map body" in the
      // wild is a stale account row + dead JWT: the request reaches
      // some auth layer that returns its own HTML/text login page
      // with status 200 instead of letting FastAPI's `auth_required`
      // dependency throw a 401. Detect that shape and reroute to
      // the unauthorized branch so the user is told to re-sign-in.
      if (_looksLikeAuthHtml(body)) {
        throw const LinkedProvidersException(
          reason: LinkedProvidersException.reasonUnauthorized,
          message: 'Your session has expired. Please sign in again.',
        );
      }
      throw LinkedProvidersException(
        reason: LinkedProvidersException.reasonMalformedResponse,
        // Include a short preview of what we got so the error is
        // diagnosable from a screenshot. Truncated to 80 chars.
        message: 'Server returned an unexpected response shape. '
            'Got: ${_previewBody(body)}',
      );
    }
    final raw = body['providers'];
    if (raw is! List) {
      throw const LinkedProvidersException(
        reason: LinkedProvidersException.reasonMalformedResponse,
        message: 'Server response missing the `providers` array.',
      );
    }
    final out = <LinkedProvider>[];
    for (final entry in raw) {
      if (entry is Map) {
        out.add(LinkedProvider.fromJson(entry));
      }
    }
    return List<LinkedProvider>.unmodifiable(out);
  }

  static LinkedProvidersException _fromDioException(DioException e) {
    if (CancelToken.isCancel(e)) {
      return const LinkedProvidersException(
        reason: LinkedProvidersException.reasonNetwork,
        message: 'Request cancelled.',
      );
    }
    return LinkedProvidersException(
      reason: LinkedProvidersException.reasonNetwork,
      message: _humanize(e),
    );
  }

  static String? _extractServerMessage(Object? body) {
    if (body is Map) {
      for (final key in const ['detail', 'message', 'error']) {
        final v = body[key];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
    }
    if (body is String && body.trim().isNotEmpty) return body.trim();
    return null;
  }

  /// Heuristic: does this body look like an HTML page (login wall,
  /// captive portal, Caddy 5xx page) rather than a JSON object?
  /// Used to re-classify "2xx + non-Map body" as `unauthorized` so
  /// the user sees a "sign in again" CTA instead of a useless
  /// "Server response was not a JSON object." message.
  static bool _looksLikeAuthHtml(Object? body) {
    if (body is! String) return false;
    final t = body.trimLeft().toLowerCase();
    if (t.isEmpty) return false;
    // Common signatures of an intercepted-by-auth-layer response.
    if (t.startsWith('<!doctype html') || t.startsWith('<html')) return true;
    if (t.startsWith('<') && t.contains('<title>') && t.contains('sign')) {
      return true;
    }
    // Some captive portals return text/plain "Authentication required".
    if (t.contains('authentication required') ||
        t.contains('please sign in') ||
        t.contains('login required')) {
      return true;
    }
    return false;
  }

  /// Short, diagnostically-useful preview of an unexpected body. Used
  /// in the malformed-response message so the user (or our support
  /// team via a screenshot) can see WHAT the server actually sent.
  static String _previewBody(Object? body) {
    if (body == null) return '(null)';
    if (body is String) {
      final t = body.trim();
      if (t.isEmpty) return '(empty)';
      return t.length > 80 ? '${t.substring(0, 80)}…' : t;
    }
    final t = body.toString();
    return t.length > 80 ? '${t.substring(0, 80)}…' : t;
  }

  static String _humanize(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return 'Connection timed out. Check Tailscale is up and try again.';
      case DioExceptionType.badCertificate:
        return 'TLS certificate rejected.';
      case DioExceptionType.connectionError:
        return 'Could not reach the server. Is Tailscale connected?';
      case DioExceptionType.cancel:
        return 'Request cancelled.';
      case DioExceptionType.badResponse:
        return 'Server returned an unexpected response.';
      case DioExceptionType.unknown:
        return e.message ?? 'Unknown network error.';
    }
  }
}

/// Riverpod-injectable singleton — built on top of
/// [authenticatedDioProvider] so every request automatically carries
/// the active account's JWT (PRD §3.6). Tests should override this
/// provider with a service constructed against a mocked Dio.
final linkedProvidersServiceProvider = Provider<LinkedProvidersService>((ref) {
  return LinkedProvidersService(dio: ref.watch(authenticatedDioProvider));
});
