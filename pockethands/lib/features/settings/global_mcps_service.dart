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
// (`{"name": "sentinel", "status": "active"}`). The element's `status`
// field is surfaced here as an [McpOptInStatus] so the toggle screen
// can paint the per-toggle indicator (T-AP2-FL5, PRD §6.2): green=
// active, orange=provisioning, red=failed, gray=off.
//
// Realtime status (T-AP2-FL5) rides the [mcpOptInStatusEventsProvider]
// stream. The OpenHands event channel that Part 1 already uses for
// tool-call status carries a new `mcp.opt_in.status_change` event type
// (PRD §15 note 7); the Flutter app consumes that channel by polling
// `GET /api/v1/settings` on an interval (PRD §4.3 "Option A" — the
// same REST-poll choice `events_service.dart` made) and emitting an
// [McpOptInStatusEvent] for every MCP whose status differs from the
// previous poll. The provider is overridable so tests can drive the
// four-state transition from a stub stream.
//
// Per-user isolation is handled by the auth interceptor (PRD §3.6):
// every call lands against the active account's settings file, so two
// signed-in users never read or mutate each other's opt-ins.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/server/server_config.dart';

// ─── Per-MCP status (T-AP2-FL5) ──────────────────────────────────────

/// The lifecycle state of one catalog MCP, as painted on its toggle
/// (T-AP2-FL5, PRD §6.2). `off` is the implicit state of any catalog
/// MCP NOT present in `mcp_opt_ins`; the other three mirror the
/// T-AP2-RC2 `status` values the reconciler writes back into each
/// opt-in entry (`active` / `provisioning` / `provisioning_failed`).
enum McpOptInStatus {
  /// Not opted in — gray.
  off,

  /// Opt-in accepted; the reconciler is still creating per-user
  /// resources (also covers the `archiving` tear-down) — orange.
  provisioning,

  /// Resources are live and the MCP is usable — green.
  active,

  /// Provisioning failed; the MCP is opted in but unusable — red.
  failed,
}

/// Maps a T-AP2-RC2 wire `status` string to an [McpOptInStatus].
/// RC2 statuses are `active | provisioning | provisioning_failed |
/// archiving`. A legacy string-form opt-in carries no status, so it is
/// treated as [McpOptInStatus.active] (it is opted in and, lacking any
/// failure signal, assumed usable). Unknown strings degrade the same
/// way rather than throwing.
McpOptInStatus mcpOptInStatusFromWire(String? wire) {
  switch (wire?.trim().toLowerCase()) {
    case 'provisioning':
    case 'archiving':
      return McpOptInStatus.provisioning;
    case 'provisioning_failed':
    case 'failed':
      return McpOptInStatus.failed;
    case 'active':
    case null:
    case '':
      return McpOptInStatus.active;
    default:
      return McpOptInStatus.active;
  }
}

/// One `mcp.opt_in.status_change` event (PRD §15 note 7) — the unit of
/// the realtime feed behind T-AP2-FL5. [status] is the MCP's new
/// state; [McpOptInStatus.off] means it left the opt-in set.
@immutable
class McpOptInStatusEvent {
  const McpOptInStatusEvent(this.name, this.status);

  /// Catalog MCP name (the `{name}` route segment / catalog key).
  final String name;

  /// The MCP's new lifecycle state.
  final McpOptInStatus status;

  @override
  bool operator ==(Object other) =>
      other is McpOptInStatusEvent &&
      other.name == name &&
      other.status == status;

  @override
  int get hashCode => Object.hash(name, status);

  @override
  String toString() => 'McpOptInStatusEvent($name, $status)';
}

// ─── Result types ────────────────────────────────────────────────────

/// Outcome of [GlobalMcpsService.getOptIns].
sealed class GetMcpOptInsResult {
  const GetMcpOptInsResult();
}

class GetMcpOptInsOk extends GetMcpOptInsResult {
  const GetMcpOptInsOk(this.optedIn, {this.statuses = const {}});

  /// Set of catalog MCP names the caller is currently opted into.
  final Set<String> optedIn;

  /// Per-MCP lifecycle status keyed by catalog name (T-AP2-FL5). Every
  /// name in [optedIn] has an entry here; a name absent from both is
  /// [McpOptInStatus.off].
  final Map<String, McpOptInStatus> statuses;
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
      final entries = _parseOptInEntries(response.data);
      return GetMcpOptInsOk(
        entries.keys.toSet(),
        statuses: entries,
      );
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

  /// Pulls `mcp_opt_ins` out of the GET-settings body as a
  /// name → [McpOptInStatus] map. Looks under `agent_settings.
  /// mcp_opt_ins` first (the canonical PRD §7 location) and then a
  /// flat top-level `mcp_opt_ins`, mirroring the tolerant dual-shape
  /// parse `mcp_service.dart` uses for `mcp_config`. A legacy
  /// string-form element carries no status and maps to
  /// [McpOptInStatus.active] (T-AP2-FL5).
  static Map<String, McpOptInStatus> _parseOptInEntries(Object? body) {
    if (body is! Map) return const <String, McpOptInStatus>{};
    Object? optIns = body['mcp_opt_ins'];
    if (optIns is! List) {
      final agent = body['agent_settings'];
      if (agent is Map) optIns = agent['mcp_opt_ins'];
    }
    if (optIns is! List) return const <String, McpOptInStatus>{};
    final out = <String, McpOptInStatus>{};
    for (final raw in optIns) {
      // Legacy string form: the element IS the name, no status.
      if (raw is String) {
        final n = raw.trim();
        if (n.isNotEmpty) out[n] = McpOptInStatus.active;
        continue;
      }
      // T-AP2-RC2 object form: {"name": ..., "status": ...}.
      if (raw is Map) {
        final n = raw['name'];
        if (n is String && n.trim().isNotEmpty) {
          final s = raw['status'];
          out[n.trim()] = mcpOptInStatusFromWire(s is String ? s : null);
        }
      }
    }
    return Map<String, McpOptInStatus>.unmodifiable(out);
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

// ─── Realtime status feed (T-AP2-FL5) ────────────────────────────────

/// How often the production [mcpOptInStatusEventsProvider] polls
/// `GET /api/v1/settings` for status changes. Overridable in tests.
/// PRD §6.3 step 7: category-A opt-ins settle in <1s, category-C in
/// ~5s, Marionette cold-start ~90s — a 10s cadence catches every
/// transition without hammering the server.
final mcpStatusPollIntervalProvider = Provider<Duration>(
  (_) => const Duration(seconds: 10),
);

/// Realtime feed of `mcp.opt_in.status_change` events (T-AP2-FL5, PRD
/// §15 note 7). The production implementation polls
/// `GET /api/v1/settings` every [mcpStatusPollIntervalProvider] and
/// emits an [McpOptInStatusEvent] for each MCP whose status changed
/// since the previous poll (an MCP that dropped out of the opt-in set
/// emits [McpOptInStatus.off]). Tests override this provider with a
/// stub stream to drive the four-state transition deterministically.
final mcpOptInStatusEventsProvider =
    StreamProvider.autoDispose<McpOptInStatusEvent>((ref) {
  final service = ref.watch(globalMcpsServiceProvider);
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  final interval = ref.watch(mcpStatusPollIntervalProvider);
  return _pollMcpOptInStatuses(service, baseUrl, interval);
});

/// Polls `getOptIns` on [interval] and yields one event per changed
/// MCP. Diffing against the previous snapshot keeps the stream quiet
/// when nothing moved, so a screen subscriber only rebuilds on a real
/// transition.
Stream<McpOptInStatusEvent> _pollMcpOptInStatuses(
  GlobalMcpsService service,
  String baseUrl,
  Duration interval,
) async* {
  final seen = <String, McpOptInStatus>{};
  await for (final _ in Stream<void>.periodic(interval)) {
    final r = await service.getOptIns(baseUrl: baseUrl);
    if (r is! GetMcpOptInsOk) continue;
    final now = <String, McpOptInStatus>{
      for (final name in r.optedIn)
        name: r.statuses[name] ?? McpOptInStatus.active,
    };
    for (final entry in now.entries) {
      if (seen[entry.key] != entry.value) {
        yield McpOptInStatusEvent(entry.key, entry.value);
      }
    }
    for (final name in seen.keys) {
      if (!now.containsKey(name)) {
        yield McpOptInStatusEvent(name, McpOptInStatus.off);
      }
    }
    seen
      ..clear()
      ..addAll(now);
  }
}
