// Bootstrap-time JWT validation (PRD §2 T-FR-1; AC-1, AC-5).
//
// The root cause behind the "stale-JWT silent-success" bug is that the
// auth controller trusts a `flutter_secure_storage` account row without
// ever asking the server "is this JWT still good?". A row can survive an
// emulator wipe / app update with a JWT that the server has since
// expired or revoked — the user then lands on a half-functional empty
// Home with no path back to onboarding.
//
// This service is the canonical "is the stored JWT still good?" probe.
// It hits the same unauthenticated-friendly config endpoint the
// onboarding wizard uses (`/api/v1/web-client/config`) but, because the
// caller passes the *authenticated* Dio (with the `AuthInterceptor`
// attached), the JWT rides along and the server can reject it.
//
// CRITICAL race-safety contract (AC-5): only a DEFINITIVE 401/403 maps
// to [JwtBootstrapResult.expired]. Timeouts, 5xx, connection refused,
// TLS/DNS errors — anything that is NOT a clean auth rejection — map to
// [JwtBootstrapResult.networkUnknown] so a brief Tailscale blip or a
// server reboot NEVER silently signs the user out.
//
// This task ships the pure service + tests only. Wiring it into
// `app.dart` / the auth controller is T-FR-2.

import 'package:dio/dio.dart';

import '../../services/auth/whoami_service.dart';
import '../api/api_client.dart' show ApiClient;

/// Outcome of a bootstrap-time JWT validation probe.
enum JwtBootstrapResult {
  /// The server accepted the JWT — the config probe returned a 2xx.
  valid,

  /// The server DEFINITIVELY rejected the JWT — HTTP 401 or 403 ONLY.
  /// This is the only outcome a caller may treat as "sign the user out".
  expired,

  /// Any other failure: timeout, 5xx, connection refused, TLS, DNS, a
  /// non-2xx/non-401/403 status, or a malformed base URL. The caller
  /// MUST keep the stored row and show the offline banner — NEVER log
  /// the user out on these (they are transient).
  networkUnknown,
}

/// Canonical bootstrap JWT validator. See file header for the contract.
class JwtBootstrapValidator {
  // Static-only namespace — no instances.
  JwtBootstrapValidator._();

  /// Unauthenticated-friendly endpoint every OpenHands server exposes.
  /// With the authenticated Dio it round-trips the active JWT so the
  /// server can reject a stale one with a 401/403.
  static const String configPath = '/api/v1/web-client/config';

  /// Tight timeout (PRD §6 risk: validator must not become a startup
  /// bottleneck).
  static const Duration timeout = Duration(seconds: 5);

  /// Probes `GET {baseUrl}/api/v1/web-client/config` using [dio] (which
  /// is expected to be the authenticated Dio with the JWT-attaching
  /// interceptor). Returns one of [JwtBootstrapResult].
  ///
  /// [dio] is the project's authenticated Dio (`authenticatedDioProvider`);
  /// the parameter is typed as the concrete `Dio` it produces.
  static Future<JwtBootstrapResult> validate({
    required Dio dio,
    required String baseUrl,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      // We can't even form a URL — that's not a definitive auth
      // rejection, so we must not sign the user out.
      return JwtBootstrapResult.networkUnknown;
    }
    final url = '$normalized$configPath';
    try {
      final response = await dio.get<dynamic>(
        url,
        options: Options(
          // Inspect the status ourselves so 401/403 don't throw.
          validateStatus: (_) => true,
          sendTimeout: timeout,
          receiveTimeout: timeout,
        ),
      );
      final code = response.statusCode ?? 0;
      // Definitive auth rejection — the ONLY path that signs out.
      if (code == 401 || code == 403) {
        return JwtBootstrapResult.expired;
      }
      if (code >= 200 && code < 300) {
        return JwtBootstrapResult.valid;
      }
      // 5xx, redirects, captive-portal codes, etc. — not a clean auth
      // failure. Keep the user signed in.
      return JwtBootstrapResult.networkUnknown;
    } on DioException {
      // Timeouts, connection refused, TLS, DNS — all transient.
      return JwtBootstrapResult.networkUnknown;
    } catch (_) {
      // Defensive: any unexpected error is still "unknown", never expired.
      return JwtBootstrapResult.networkUnknown;
    }
  }

  /// Bootstrap-time identity probe via `GET /api/v1/auth/whoami` (PRD
  /// "Login With Either" AC-F7 / T-LE-F8). `whoami` is the auth-gated,
  /// identity-bearing endpoint: it returns 401 both when the JWT is
  /// expired AND when the canonical user no longer exists on disk — the
  /// two "bounce to onboarding" conditions AC-F7 names. This makes it a
  /// strictly stronger boot probe than [validate], which hits the
  /// unauthenticated-friendly config endpoint that can 200 even for a
  /// dead JWT.
  ///
  /// The SAME race-safety contract holds (AC-5): ONLY a definitive 401/403
  /// (`WhoamiException.reasonUnauthorized`) maps to
  /// [JwtBootstrapResult.expired]. Every other outcome — network blip,
  /// 5xx, a malformed body (client/server version skew), or a missing
  /// base URL — maps to [JwtBootstrapResult.networkUnknown] so a transient
  /// failure NEVER signs the user out.
  static Future<JwtBootstrapResult> validateViaWhoami({
    required WhoamiService service,
    required String baseUrl,
  }) async {
    try {
      await service.fetch(baseUrl: baseUrl);
      return JwtBootstrapResult.valid;
    } on WhoamiException catch (e) {
      // Only a clean auth rejection signs out; everything else is treated
      // as transient (do NOT sign out on 5xx / network / malformed body).
      return e.reason == WhoamiException.reasonUnauthorized
          ? JwtBootstrapResult.expired
          : JwtBootstrapResult.networkUnknown;
    } catch (_) {
      // Defensive: any unexpected error is "unknown", never expired.
      return JwtBootstrapResult.networkUnknown;
    }
  }
}
