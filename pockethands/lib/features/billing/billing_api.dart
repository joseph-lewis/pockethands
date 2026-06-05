// Typed client for the current-plan reflection endpoint
// (Commercial Launch PRD §4 T-C2 / G2).
//
// The phone-side counterpart to `.pockethands-patches/v0/openhands/server/
// billing/tier_routes.py`:
//
//   GET /api/billing/me/entitlements → PlanOut (the caller's tier + limits)
//
// Conventions mirror the existing thin clients (`RalphApi`, `GitOpsApi`): the
// caller passes `baseUrl` per call, the auth interceptor on the injected `Dio`
// attaches the active account's JWT, the body parse is tolerant of unknown /
// missing keys, and a non-2xx response is mapped to a typed
// [BillingApiException] instead of leaking `DioException`.
//
// Because entitlements are server-side truth and the app only *reflects* them
// (PRD §5 rule 3), [BillingApi.fetchCurrentPlan] never throws on a transport
// failure — a dormant / offline app must still gate conservatively, so any
// error degrades to [Plan.free] (PRD §5 rule 6) via [fetchCurrentPlanOrFree].

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/server/server_config.dart';
import 'plan.dart';

/// Raised when the plan endpoint replies non-2xx (or the network fails).
/// [statusCode] is 0 for transport-level failures.
class BillingApiException implements Exception {
  const BillingApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'BillingApiException($statusCode, $message)';
}

Map<String, dynamic>? _map(Object? v) =>
    v is Map ? v.cast<String, dynamic>() : null;

String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;

/// Dio usually hands back a decoded map, but if a body arrives as a raw string
/// decode it here. Unparseable → `null`.
Object? _decode(Object? data) {
  if (data is String) {
    if (data.isEmpty) return null;
    try {
      return jsonDecode(data);
    } catch (_) {
      return null;
    }
  }
  return data;
}

/// Typed client for the `/api/billing/me/*` endpoints. Inject a `Dio` carrying
/// the auth interceptor (see [billingApiProvider]).
class BillingApi {
  BillingApi({required Dio dio}) : _dio = dio;

  final Dio _dio;

  static const String _path = '/api/billing/me/entitlements';

  /// `GET /api/billing/me/entitlements` — the caller's current plan + limits.
  /// Throws [BillingApiException] on any non-2xx / transport failure.
  Future<Plan> fetchCurrentPlan({required String baseUrl}) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      throw const BillingApiException(0, 'Server URL is not configured.');
    }
    try {
      final response = await _dio.get<dynamic>(
        '$normalized$_path',
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      final data = _decode(response.data);
      if (code >= 200 && code < 300) {
        return Plan.fromJson(data);
      }
      final body = _map(data);
      final detail = _str(body?['detail']) ?? _str(body?['message']);
      throw BillingApiException(code, detail ?? _statusMessage(code));
    } on DioException catch (e) {
      throw BillingApiException(0, _humanize(e));
    }
  }

  /// Like [fetchCurrentPlan] but swallows every error and returns [Plan.free]
  /// (PRD §5 rule 6) — for UI that must always render *some* plan badge.
  Future<Plan> fetchCurrentPlanOrFree({required String baseUrl}) async {
    try {
      return await fetchCurrentPlan(baseUrl: baseUrl);
    } catch (e) {
      debugPrint('billing: falling back to Free plan ($e)');
      return Plan.free;
    }
  }

  static const String _checkoutPath = '/api/billing/checkout';
  static const String _portalPath = '/api/billing/portal';

  /// `POST /api/billing/checkout` — start a hosted Stripe Checkout for the
  /// chosen ([tier], [cycle]) and return the URL the app should open
  /// (Commercial PRD §4 T-C3/T-C5: "Upgrade → checkout URL"). The client sends
  /// only (tier, cycle); the server maps it to a Price id (PRD §5 rule 3 — the
  /// app reflects, it never asserts billing internals). Throws
  /// [BillingApiException] for an un-purchasable tier or any non-2xx response.
  Future<String> createCheckoutSession({
    required String baseUrl,
    required BillingTier tier,
    required BillingCycle cycle,
  }) async {
    final tierWire = purchasableTierToWire(tier);
    if (tierWire == null) {
      throw const BillingApiException(0, 'This plan cannot be purchased.');
    }
    return _postForUrl(
      baseUrl: baseUrl,
      path: _checkoutPath,
      body: <String, dynamic>{
        'tier': tierWire,
        'cycle': billingCycleToWire(cycle),
      },
    );
  }

  /// `POST /api/billing/portal` — open the Stripe Customer Portal for the
  /// caller's existing subscription and return its URL (PRD §4 T-C5: "Manage
  /// billing → portal URL"). A `409` means the caller has never subscribed —
  /// surfaced via the typed exception so the UI can route them to checkout.
  Future<String> createPortalSession({required String baseUrl}) async {
    return _postForUrl(baseUrl: baseUrl, path: _portalPath);
  }

  /// Shared POST → `{url}` helper for the two session endpoints. Mirrors
  /// [fetchCurrentPlan]'s validate-status + decode + error-mapping posture, but
  /// (unlike the reflection endpoint) DOES throw on failure: starting a
  /// purchase is an explicit user action, so the screen must surface the error
  /// rather than silently degrade.
  Future<String> _postForUrl({
    required String baseUrl,
    required String path,
    Map<String, dynamic>? body,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      throw const BillingApiException(0, 'Server URL is not configured.');
    }
    try {
      final response = await _dio.post<dynamic>(
        '$normalized$path',
        data: body,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      final data = _decode(response.data);
      if (code >= 200 && code < 300) {
        final url = _str(_map(data)?['url']);
        if (url == null) {
          throw const BillingApiException(
              502, 'Billing server did not return a URL.');
        }
        return url;
      }
      final errBody = _map(data);
      final detail = _str(errBody?['detail']) ?? _str(errBody?['message']);
      throw BillingApiException(code, detail ?? _statusMessage(code));
    } on DioException catch (e) {
      throw BillingApiException(0, _humanize(e));
    }
  }

  static String _statusMessage(int code) {
    switch (code) {
      case 0:
        return 'Could not reach the server.';
      case 401:
        return 'You are not signed in.';
      case 403:
        return 'You do not have permission to read this plan.';
      case 404:
        return 'No plan was found for this account.';
      default:
        return 'Server replied with HTTP $code.';
    }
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

/// Riverpod-injectable singleton — built on [authenticatedDioProvider] so every
/// request carries the active account's JWT (matches [gitOpsApiProvider]).
final billingApiProvider = Provider<BillingApi>((ref) {
  return BillingApi(dio: ref.watch(authenticatedDioProvider));
});

/// The caller's current plan, fetched against the active server. Always
/// resolves (degrades to [Plan.free] on any failure, PRD §5 rule 6) so the
/// Plans screen / badge can render unconditionally. Refreshable via
/// `ref.invalidate(currentPlanProvider)` after a checkout returns.
final currentPlanProvider = FutureProvider<Plan>((ref) async {
  final api = ref.watch(billingApiProvider);
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  return api.fetchCurrentPlanOrFree(baseUrl: baseUrl);
});
