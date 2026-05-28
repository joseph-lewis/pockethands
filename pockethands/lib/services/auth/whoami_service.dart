// Typed client + Riverpod surface for `GET /api/v1/auth/whoami`
// (PRD "Login With Either" §1.2 / §2.2 / AC-10, AC-F6, AC-F7).
//
// The endpoint returns the calling user's full identity surface:
//
//   {"canonical_user_id": "github:42229769",
//    "primary_provider":  "github",
//    "auth_provider":     "gitlab",
//    "auth_provider_id":  "gitlab:7891011",
//    "login":             "joseph-on-gitlab",
//    "linked_providers":  [{"kind": ..., "username": ..., "linked_at": ...}, ...]}
//
// `canonical_user_id` is the JWT `sub` (the canonical identity that NEVER
// changes after first sign-up, PRD §1.1) and `primary_provider` is its
// prefix. `auth_provider` / `auth_provider_id` / `login` describe the
// provider used for THIS session (informational — never authoritative).
//
// The Flutter account UI consumes this so it never has to parse the JWT
// client-side: the Linked-Providers screen derives the "Primary" marker
// from `primary_provider` (T-LE-F7 / AC-F7) and the account-info section
// renders "Signed in via <auth_provider>" (AC-F6).

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/server/server_config.dart' show serverConfigProvider;
import '../../features/settings/linked_providers/linked_provider.dart';

/// Typed error thrown by [WhoamiService] when a call can't produce a
/// [WhoamiState]. [reason] is a stable machine-readable code callers can
/// switch on; [statusCode] is populated when the failure came from an
/// HTTP response (null for connection errors / pre-flight failures).
///
/// The named reasons mirror [LinkedProvidersException] so the two auth
/// surfaces fail the same way: in particular [reasonUnauthorized] lets a
/// boot-time check (T-LE-F8) distinguish "JWT is dead → route back to
/// onboarding" from a transient network blip.
class WhoamiException implements Exception {
  const WhoamiException({required this.reason, this.message, this.statusCode});

  /// Server returned 401/403 — the JWT is missing, expired, or rejected.
  static const String reasonUnauthorized = 'unauthorized';

  /// Underlying network call failed (DNS, connect refused, timeout).
  static const String reasonNetwork = 'network';

  /// HTTP error that doesn't fit a named bucket (5xx, or 4xx other than
  /// 401/403).
  static const String reasonHttp = 'http';

  /// Server returned a 2xx but the body wasn't the shape we expected
  /// (missing `canonical_user_id`, or not a JSON object). Useful for
  /// diagnosing version skew between client and server.
  static const String reasonMalformedResponse = 'malformed_response';

  /// Server URL is missing / malformed — no request was attempted.
  static const String reasonInvalidBaseUrl = 'invalid_base_url';

  final String reason;
  final String? message;
  final int? statusCode;

  @override
  String toString() {
    final buf = StringBuffer('WhoamiException(reason: $reason');
    if (statusCode != null) buf.write(', status: $statusCode');
    if (message != null && message!.isNotEmpty) buf.write(', message: $message');
    buf.write(')');
    return buf.toString();
  }
}

/// Typed view over the `GET /api/v1/auth/whoami` response (PRD §1.2).
@immutable
class WhoamiState {
  const WhoamiState({
    required this.canonicalUserId,
    required this.primaryProvider,
    required this.authProvider,
    required this.authProviderId,
    this.login,
    this.linkedProviders = const <LinkedProvider>[],
  });

  /// The JWT `sub` claim — the canonical identity (e.g. `github:42229769`).
  /// NEVER the provider used to authenticate this session (PRD §1.1).
  final String canonicalUserId;

  /// Prefix of [canonicalUserId] — `'github'` or `'gitlab'`. The
  /// Linked-Providers screen uses this to mark the primary row instead of
  /// parsing the JWT client-side (AC-F7).
  final String primaryProvider;

  /// Provider used to authenticate THIS session (informational, PRD §2.2).
  /// May differ from [primaryProvider] when the user signed in via their
  /// linked secondary. Surfaced as "Signed in via `<provider>`" (AC-F6).
  final String authProvider;

  /// `<provider>:<numeric-id>` used to authenticate this session.
  final String authProviderId;

  /// Login handle from this session's provider (UI label only). Null when
  /// the server omitted it (e.g. a JWT minted before the claim existed).
  final String? login;

  /// The symmetric linked-providers list (primary first), same wire shape
  /// as `GET /api/v1/auth/linked-providers`.
  final List<LinkedProvider> linkedProviders;

  /// Parses a decoded whoami body into a [WhoamiState]. Throws
  /// [WhoamiException] (`reason: malformed_response`) when the body isn't a
  /// JSON object or is missing the load-bearing `canonical_user_id`. The
  /// informational fields degrade gracefully: a missing `primary_provider`
  /// is derived from the canonical id's prefix (mirroring the server), and
  /// `auth_provider*` fall back to the canonical identity.
  factory WhoamiState.fromJson(Object? body) {
    if (body is! Map) {
      throw const WhoamiException(
        reason: WhoamiException.reasonMalformedResponse,
        message: 'Whoami response was not a JSON object.',
      );
    }
    final canonical = body['canonical_user_id'];
    if (canonical is! String || canonical.isEmpty) {
      throw const WhoamiException(
        reason: WhoamiException.reasonMalformedResponse,
        message: 'Whoami response missing `canonical_user_id`.',
      );
    }
    final primaryRaw = body['primary_provider'];
    final primary = primaryRaw is String && primaryRaw.isNotEmpty
        ? primaryRaw
        : _prefixOf(canonical);
    final authProviderRaw = body['auth_provider'];
    final authProvider = authProviderRaw is String && authProviderRaw.isNotEmpty
        ? authProviderRaw
        : primary;
    final authProviderIdRaw = body['auth_provider_id'];
    final authProviderId =
        authProviderIdRaw is String && authProviderIdRaw.isNotEmpty
            ? authProviderIdRaw
            : canonical;
    final loginRaw = body['login'];
    final login = loginRaw is String && loginRaw.isNotEmpty ? loginRaw : null;
    final linkedRaw = body['linked_providers'];
    final linked = <LinkedProvider>[
      if (linkedRaw is List)
        for (final entry in linkedRaw)
          if (entry is Map) LinkedProvider.fromJson(entry),
    ];
    return WhoamiState(
      canonicalUserId: canonical,
      primaryProvider: primary,
      authProvider: authProvider,
      authProviderId: authProviderId,
      login: login,
      linkedProviders: List<LinkedProvider>.unmodifiable(linked),
    );
  }

  static String _prefixOf(String userId) {
    final idx = userId.indexOf(':');
    return idx <= 0 ? userId : userId.substring(0, idx);
  }

  @override
  bool operator ==(Object other) =>
      other is WhoamiState &&
      other.canonicalUserId == canonicalUserId &&
      other.primaryProvider == primaryProvider &&
      other.authProvider == authProvider &&
      other.authProviderId == authProviderId &&
      other.login == login &&
      listEquals(other.linkedProviders, linkedProviders);

  @override
  int get hashCode => Object.hash(
        canonicalUserId,
        primaryProvider,
        authProvider,
        authProviderId,
        login,
        Object.hashAll(linkedProviders),
      );
}

/// Thin Dio client for `GET /api/v1/auth/whoami`. The request rides on the
/// authenticated Dio so the caller's Bearer JWT is attached automatically.
class WhoamiService {
  WhoamiService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  static const String whoamiPath = '/api/v1/auth/whoami';

  static const Duration _sendTimeout = Duration(seconds: 5);
  static const Duration _receiveTimeout = Duration(seconds: 10);

  /// Fetches the caller's identity surface. Throws [WhoamiException] on any
  /// non-2xx / network / malformed-body outcome; 401/403 map to
  /// `reason: unauthorized` so a boot-time check can route to onboarding.
  Future<WhoamiState> fetch({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      throw const WhoamiException(
        reason: WhoamiException.reasonInvalidBaseUrl,
        message: 'Server URL is not configured.',
      );
    }
    final url = '$normalized$whoamiPath';
    final Response<dynamic> response;
    try {
      response = await _dio.get<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          // Inspect the status ourselves so 401 maps cleanly to
          // `unauthorized` rather than a generic DioException.
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _receiveTimeout,
        ),
      );
    } on DioException catch (e) {
      throw _fromDioException(e);
    }
    _throwIfHttpError(response);
    return WhoamiState.fromJson(response.data);
  }

  static void _throwIfHttpError(Response<dynamic> response) {
    final code = response.statusCode ?? 0;
    if (code >= 200 && code < 300) return;
    if (code == 401 || code == 403) {
      throw WhoamiException(
        reason: WhoamiException.reasonUnauthorized,
        statusCode: code,
        message: _extractServerMessage(response.data) ?? 'Sign-in required.',
      );
    }
    throw WhoamiException(
      reason: WhoamiException.reasonHttp,
      statusCode: code,
      message: _extractServerMessage(response.data) ??
          'Server replied with HTTP $code.',
    );
  }

  static WhoamiException _fromDioException(DioException e) {
    return WhoamiException(
      reason: WhoamiException.reasonNetwork,
      message: CancelToken.isCancel(e) ? 'Request cancelled.' : e.message,
    );
  }

  static String? _extractServerMessage(Object? body) {
    if (body is Map) {
      for (final key in const ['detail', 'message', 'error']) {
        final v = body[key];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
    }
    return null;
  }
}

/// Riverpod-injectable singleton built on [authenticatedDioProvider] so
/// every request automatically carries the active account's JWT. Tests
/// override this with a service constructed against a mocked Dio.
final whoamiServiceProvider = Provider<WhoamiService>((ref) {
  return WhoamiService(dio: ref.watch(authenticatedDioProvider));
});

/// Resolves the active session's [WhoamiState] from the configured server.
/// Auto-disposed so a screen that opens it doesn't pin a stale identity
/// after it closes. Widget tests override this (or [whoamiServiceProvider])
/// to avoid real network. The Linked-Providers screen reads this to mark
/// the primary provider (T-LE-F7); it tolerates loading / error states by
/// falling back to the JWT-derived prefix, so a whoami blip never blanks
/// the screen.
final whoamiProvider = FutureProvider.autoDispose<WhoamiState>((ref) async {
  final service = ref.watch(whoamiServiceProvider);
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  return service.fetch(baseUrl: baseUrl);
});
