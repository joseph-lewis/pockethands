// Thin client for the Part-2 "Global MCPs" opt-in screen — T-AP2-FL1,
// PRD §6.2 / §6.3 / §6.5.
//
// The screen shows one toggle per catalog MCP. The opt-in STATE lives
// in the user's settings JSON under `agent_settings.mcp_opt_ins` (PRD
// §7 — "Part 2 adds three new top-level fields under agent_settings:
// mcp_opt_ins, mcp_resources, mcp_opt_in_history"). The Part-2 API
// phase shipped only the POST/DELETE toggle routes — there is no
// dedicated `GET /api/users/me/mcp_opt_ins` list route on the server.
// So, exactly like `mcp/mcp_service.dart` reads `mcp_config.servers`,
// this service reads the opt-in array straight out of
// `GET /api/v1/settings`. (If a list route is added later, only the
// `getOptIns` URL changes — the screen is unaffected.)
//
// Toggling fires the real Part-2 routes (PRD §6.3 / §6.5):
//   POST   /api/users/me/mcp_opt_ins/{name}   — opt in
//   DELETE /api/users/me/mcp_opt_ins/{name}   — opt out
//
// `mcp_opt_ins` elements are tolerated in BOTH the legacy string form
// (`"sentinel"`) and the T-AP2-RC2 object form
// (`{"name": "sentinel", "status": "active"}`); only the name is
// needed here. Per-toggle status badges are a later task (T-AP2-FL5).
//
// Per-user isolation is handled by the auth interceptor (PRD §3.6):
// every call lands against the active account's settings file, so two
// signed-in users never read or mutate each other's opt-ins.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';

// ─── Result types ────────────────────────────────────────────────────

/// Outcome of [GlobalMcpsService.getOptIns].
sealed class GetMcpOptInsResult {
  const GetMcpOptInsResult();
}

class GetMcpOptInsOk extends GetMcpOptInsResult {
  const GetMcpOptInsOk(this.optedIn);

  /// Set of catalog MCP names the caller is currently opted into.
  final Set<String> optedIn;
}

class GetMcpOptInsUnauthorized extends GetMcpOptInsResult {
  const GetMcpOptInsUnauthorized();
}

class GetMcpOptInsError extends GetMcpOptInsResult {
  const GetMcpOptInsError(this.message);
  final String message;
}

/// Outcome of [GlobalMcpsService.optIn] / [GlobalMcpsService.optOut].
sealed class ToggleMcpOptInResult {
  const ToggleMcpOptInResult();
}

class ToggleMcpOptInOk extends ToggleMcpOptInResult {
  const ToggleMcpOptInOk();
}

class ToggleMcpOptInUnauthorized extends ToggleMcpOptInResult {
  const ToggleMcpOptInUnauthorized();
}

class ToggleMcpOptInError extends ToggleMcpOptInResult {
  const ToggleMcpOptInError(this.message);
  final String message;
}

// ─── Service ─────────────────────────────────────────────────────────

class GlobalMcpsService {
  GlobalMcpsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  static const Duration _sendTimeout = Duration(seconds: 5);
  static const Duration _getReceiveTimeout = Duration(seconds: 15);

  /// A toggle enqueues an async provisioning job server-side (PRD §6.3
  /// step 4) and returns quickly — it does NOT block on the container
  /// spin-up — so a modest receive budget is enough.
  static const Duration _toggleReceiveTimeout = Duration(seconds: 30);

  /// Reads the caller's `mcp_opt_ins` out of `GET /api/v1/settings`.
  Future<GetMcpOptInsResult> getOptIns({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GetMcpOptInsError('Server URL is not configured.');
    }
    final url = '$normalized/api/v1/settings';
    try {
      final response = await _dio.get<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _getReceiveTimeout,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const GetMcpOptInsUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return GetMcpOptInsError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return GetMcpOptInsOk(_parseOptIns(response.data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const GetMcpOptInsError('Request cancelled.');
      }
      return GetMcpOptInsError(_humanize(e));
    } catch (e) {
      return GetMcpOptInsError(e.toString());
    }
  }

  /// `POST /api/users/me/mcp_opt_ins/{name}` — toggle [name] ON.
  Future<ToggleMcpOptInResult> optIn({
    required String baseUrl,
    required String name,
    CancelToken? cancelToken,
  }) {
    return _toggle(
      baseUrl: baseUrl,
      name: name,
      turnOn: true,
      cancelToken: cancelToken,
    );
  }

  /// `DELETE /api/users/me/mcp_opt_ins/{name}` — toggle [name] OFF.
  Future<ToggleMcpOptInResult> optOut({
    required String baseUrl,
    required String name,
    CancelToken? cancelToken,
  }) {
    return _toggle(
      baseUrl: baseUrl,
      name: name,
      turnOn: false,
      cancelToken: cancelToken,
    );
  }

  Future<ToggleMcpOptInResult> _toggle({
    required String baseUrl,
    required String name,
    required bool turnOn,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ToggleMcpOptInError('Server URL is not configured.');
    }
    // The server validates `{name}` against its own NAME_RE; we send
    // it path-encoded so a stray character can never break out of the
    // route segment.
    final url =
        '$normalized/api/users/me/mcp_opt_ins/${Uri.encodeComponent(name)}';
    final options = Options(
      validateStatus: (_) => true,
      sendTimeout: _sendTimeout,
      receiveTimeout: _toggleReceiveTimeout,
    );
    try {
      final response = turnOn
          ? await _dio.post<dynamic>(url,
              cancelToken: cancelToken, options: options)
          : await _dio.delete<dynamic>(url,
              cancelToken: cancelToken, options: options);
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const ToggleMcpOptInUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return ToggleMcpOptInError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const ToggleMcpOptInOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ToggleMcpOptInError('Request cancelled.');
      }
      return ToggleMcpOptInError(_humanize(e));
    } catch (e) {
      return ToggleMcpOptInError(e.toString());
    }
  }

  // ─── Parse helpers ─────────────────────────────────────────────────

  /// Pulls `mcp_opt_ins` out of the GET-settings body. Looks under
  /// `agent_settings.mcp_opt_ins` first (the canonical PRD §7 location)
  /// and then a flat top-level `mcp_opt_ins`, mirroring the tolerant
  /// dual-shape parse `mcp_service.dart` uses for `mcp_config`.
  static Set<String> _parseOptIns(Object? body) {
    if (body is! Map) return const <String>{};
    Object? optIns = body['mcp_opt_ins'];
    if (optIns is! List) {
      final agent = body['agent_settings'];
      if (agent is Map) optIns = agent['mcp_opt_ins'];
    }
    if (optIns is! List) return const <String>{};
    final out = <String>{};
    for (final raw in optIns) {
      // Legacy string form: the element IS the name.
      if (raw is String) {
        final n = raw.trim();
        if (n.isNotEmpty) out.add(n);
        continue;
      }
      // T-AP2-RC2 object form: {"name": ..., "status": ...}.
      if (raw is Map) {
        final n = raw['name'];
        if (n is String && n.trim().isNotEmpty) out.add(n.trim());
      }
    }
    return Set<String>.unmodifiable(out);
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
/// [authenticatedDioProvider] so requests carry the active account's
/// JWT (PRD §3.6).
final globalMcpsServiceProvider = Provider<GlobalMcpsService>((ref) {
  return GlobalMcpsService(dio: ref.watch(authenticatedDioProvider));
});
