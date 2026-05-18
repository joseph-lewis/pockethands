// Thin wrapper around `dio` for the OpenHands REST API.
//
// For M2 this only exposes `pingServer(baseUrl)` — the unauthenticated
// reachability probe used by the onboarding wizard's "Where's your OpenHands
// server?" step (PRD §7.8). The full client with the auth interceptor that
// attaches the active account's JWT is a later tracker task.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth_interceptor.dart';

/// Result of [ApiClient.pingServer].
class PingResult {
  const PingResult({
    required this.ok,
    this.statusCode,
    this.message,
  });

  /// Server appears reachable and is talking like OpenHands.
  final bool ok;

  /// HTTP status code from the probe, when one was received.
  final int? statusCode;

  /// Human-readable error message on failure. Empty / null on success.
  final String? message;
}

class ApiClient {
  ApiClient({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  /// Lightweight reachability probe used by the onboarding wizard.
  ///
  /// Hits `GET <baseUrl>/api/v1/web-client/config` — an unauthenticated
  /// endpoint that every OpenHands server exposes. We treat any 2xx as
  /// success. 401/403 also indicates a healthy OpenHands (some deployments
  /// gate the config behind auth), so we report success there too rather
  /// than confusing the user with a false negative during onboarding.
  Future<PingResult> pingServer(String baseUrl) async {
    final normalized = normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const PingResult(
        ok: false,
        message: 'Enter a valid https:// URL.',
      );
    }
    final url = '$normalized/api/v1/web-client/config';
    try {
      final response = await _dio.get<dynamic>(
        url,
        options: Options(
          // Don't let dio throw on non-2xx — we inspect the code ourselves.
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 10),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        return PingResult(ok: true, statusCode: code);
      }
      // 401/403 = server is up but config probe needs auth — treat as ok.
      if (code == 401 || code == 403) {
        return PingResult(ok: true, statusCode: code);
      }
      return PingResult(
        ok: false,
        statusCode: code,
        message: 'Server replied with HTTP $code.',
      );
    } on DioException catch (e) {
      return PingResult(
        ok: false,
        message: _humanize(e),
      );
    } catch (e) {
      return PingResult(ok: false, message: e.toString());
    }
  }

  /// Strips trailing slashes and rejects obviously-malformed input. Returns
  /// `null` if the string can't be parsed as an absolute http(s) URL.
  static String? normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    if (!uri.hasScheme || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    if (uri.host.isEmpty) return null;
    // Drop a trailing slash for clean joining later.
    final s = trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
    return s;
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
        return 'Probe cancelled.';
      case DioExceptionType.badResponse:
        return 'Server returned an unexpected response.';
      case DioExceptionType.unknown:
        return e.message ?? 'Unknown network error.';
    }
  }
}

/// Riverpod-injectable singleton client. Provider-scoped so tests can
/// override it with a mock.
final apiClientProvider = Provider<ApiClient>((ref) => ApiClient());

/// Authenticated `Dio` instance — the [AuthInterceptor] is pre-attached
/// so every request automatically gets the active account's JWT, and
/// 401 responses trigger a sign-out + router redirect. Downstream
/// feature clients (chat, projects, settings) should `ref.watch` this
/// rather than constructing their own `Dio`.
final authenticatedDioProvider = Provider<Dio>((ref) {
  final dio = Dio();
  dio.interceptors.add(ref.watch(authInterceptorProvider));
  return dio;
});
