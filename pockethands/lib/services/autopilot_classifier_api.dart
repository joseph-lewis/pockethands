// Typed client for the Stage-2 auto-routing classifier
// (`POST /api/v1/ralph/classify`, PRD §4 / §6.1 Phase 3).
//
// The composer's `_send()` calls this only when the Stage-1 local heuristic
// (`classifyHeuristically`, see `features/conversations/autopilot_routing.dart`)
// did NOT short-circuit. The server runs one tightly-bounded LLM turn using the
// caller's active LLM profile and returns strict JSON:
//
//   { "route": "agent" | "autopilot", "confidence": 0.0, "reason": "…",
//     "source": "llm" | "fallback" }
//
// CRITICAL invariant (PRD §3.1 / A9): classification NEVER blocks or errors the
// send. Unlike the rest of `RalphApi` (which raises `RalphApiException` on a
// non-2xx / network failure), this method swallows EVERY error — network,
// timeout, non-2xx, malformed body — and returns the fail-safe
// [AutopilotClassification.fallback] (route `agent`, confidence 0). The caller
// then folds that into `resolveRoute(...)`, which degrades a strong Stage-1
// heuristic to a suggestion rather than dropping silently to `agent`.
//
// The wall-clock cap is 12s, matching the server's
// `POCKETHANDS_RALPH_CLASSIFY_TIMEOUT_SEC` default (§3.1). Inject a `Dio` that
// already carries the auth interceptor (see [autopilotClassifierApiProvider]),
// exactly like [RalphApi].

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api/api_client.dart';

// ─── Tolerant JSON helpers ──────────────────────────────────────────
// Same defensive posture as `ralph_api.dart`: the server may add/omit fields
// without breaking the client.

Map<String, dynamic>? _map(Object? v) =>
    v is Map ? v.cast<String, dynamic>() : null;

String _strOr(Object? v, String fallback) =>
    v is String && v.isNotEmpty ? v : fallback;

double _doubleOr(Object? v, double fallback) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v) ?? fallback;
  return fallback;
}

// ─── Model ──────────────────────────────────────────────────────────

/// The result of `POST /api/v1/ralph/classify` (PRD §4.1).
///
/// [route] is the classifier's verdict — `"agent"` or `"autopilot"` — fed
/// verbatim into `resolveRoute(llmRoute: …)`. Any unrecognised route coerces to
/// `"agent"` (fail safe). [confidence] is the *autopilot* confidence, clamped to
/// `[0, 1]`. [source] is `"llm"` when the user's model produced the verdict, or
/// `"fallback"` when the server (or this client) degraded — surfaced for
/// diagnostics, never user-facing.
@immutable
class AutopilotClassification {
  const AutopilotClassification({
    required this.route,
    required this.confidence,
    required this.reason,
    required this.source,
  });

  /// `"agent"` | `"autopilot"`. Always one of the two (unknown → `"agent"`).
  final String route;

  /// Autopilot confidence in `[0, 1]`.
  final double confidence;

  /// A short (≤ 12 words) human-readable reason — shown on the suggestion chip.
  final String reason;

  /// `"llm"` (model produced it) | `"fallback"` (degraded). Diagnostics only.
  final String source;

  /// The fail-safe classification returned on ANY failure (timeout, network,
  /// non-2xx, malformed body). Routes to `agent` with zero confidence so the
  /// send is never blocked (PRD §3.1 / A9). `resolveRoute` still upgrades a
  /// strong Stage-1 heuristic to a suggestion from here.
  static const AutopilotClassification fallback = AutopilotClassification(
    route: 'agent',
    confidence: 0.0,
    reason: 'classifier unavailable',
    source: 'fallback',
  );

  /// Tolerant parse of the server's `{route, confidence, reason, source}` body.
  /// Coerces an unknown/empty `route` to `"agent"` and clamps `confidence` to
  /// `[0, 1]` — mirroring the server's own defensive parse (§4.2). A `null` /
  /// non-map body yields the [fallback].
  factory AutopilotClassification.fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return fallback;
    final route = _strOr(m['route'], 'agent').trim().toLowerCase();
    final normalizedRoute =
        (route == 'agent' || route == 'autopilot') ? route : 'agent';
    final rawConfidence = _doubleOr(m['confidence'], 0.0);
    final confidence =
        rawConfidence.isNaN ? 0.0 : rawConfidence.clamp(0.0, 1.0).toDouble();
    return AutopilotClassification(
      route: normalizedRoute,
      confidence: confidence,
      reason: _strOr(m['reason'], ''),
      source: _strOr(m['source'], 'llm'),
    );
  }

  @override
  String toString() =>
      'AutopilotClassification($route, c=$confidence, source=$source)';
}

// ─── Client ─────────────────────────────────────────────────────────

/// Typed client for `POST /api/v1/ralph/classify`. Inject a `Dio` carrying the
/// auth interceptor (see [autopilotClassifierApiProvider]).
class AutopilotClassifierApi {
  AutopilotClassifierApi({required Dio dio}) : _dio = dio;

  final Dio _dio;

  static const String _path = '/api/v1/ralph/classify';

  /// The client-side wall-clock cap, matching the server's 12s default
  /// (`POCKETHANDS_RALPH_CLASSIFY_TIMEOUT_SEC`, §3.1).
  static const Duration timeout = Duration(seconds: 12);

  /// Classify [message] for [conversationId]. Returns the server's verdict on a
  /// clean 2xx, else [AutopilotClassification.fallback] — this method NEVER
  /// throws (PRD §3.1 / A9).
  Future<AutopilotClassification> classify({
    required String baseUrl,
    required String message,
    required String conversationId,
    String? selectedRepository,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) return AutopilotClassification.fallback;
    try {
      final response = await _dio.post<dynamic>(
        '$normalized$_path',
        data: <String, dynamic>{
          'message': message,
          'conversation_id': conversationId,
          'selected_repository': ?selectedRepository,
        },
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: timeout,
          receiveTimeout: timeout,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code < 200 || code >= 300) {
        return AutopilotClassification.fallback;
      }
      return AutopilotClassification.fromJson(_decode(response.data));
    } catch (_) {
      // Network, timeout, decode — every failure degrades to the fail-safe.
      return AutopilotClassification.fallback;
    }
  }

  /// Dio usually hands back an already-decoded map, but if the response arrived
  /// as a raw string (text/plain or a missing content-type) decode it here so a
  /// well-formed body is still honoured. Unparseable → `null` → [fallback].
  static Object? _decode(Object? data) {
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
}

/// Riverpod-injectable singleton — built on [authenticatedDioProvider] so every
/// classify request carries the active account's JWT (matches [ralphApiProvider]).
final autopilotClassifierApiProvider = Provider<AutopilotClassifierApi>((ref) {
  return AutopilotClassifierApi(dio: ref.watch(authenticatedDioProvider));
});
