// Thin client for the `/api/v1/notify` pairing endpoints (GOCODE_NOTIFY
// PRD §3.2 / §6.1) — the app side of the "Connect a coding agent" flow.
//
// Two endpoints are used by the "Connect a coding agent" screen:
//
//   - `POST /api/v1/notify/pair/start`  (JWT-authed)
//       No body. Returns a short-lived 6-digit pairing code bound to the
//       caller's user_id, a copyable `cli_hint`, and the code's
//       `expires_at` (TTL 10 min). The screen shows the code + a one-liner
//       the user pastes on their dev machine.
//
//   - `GET /api/v1/notify/keys`  (JWT-authed)
//       Lists the caller's connected agents (label, created/last-used). The
//       screen polls this while a code is showing so it can flip to the
//       "claimed ✓" success state the moment the CLI exchanges the code for
//       an API key (PRD §6.1 — "Polling … every few seconds … is acceptable
//       for v1"). The dedicated "Connected agents" management screen (list +
//       revoke) is a separate tracker line; this service only needs the read.
//
// Per-user isolation is enforced server-side: every request carries the
// active account's JWT via the [AuthInterceptor] on [authenticatedDioProvider]
// (PRD §0.4 — "a user's API key may only ever send to that user's own
// devices"); the client never supplies a user_id.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

/// Successful `POST /api/v1/notify/pair/start` payload (PRD §3.2).
class PairCode {
  const PairCode({
    required this.code,
    required this.expiresAt,
    required this.cliHint,
  });

  /// The 6-digit pairing code the user types into `gocode-notify login`.
  final String code;

  /// When the code stops being claimable (created_at + 10 min). Used to
  /// drive the on-screen countdown. May be null if the server omitted it
  /// or sent an unparseable value — the screen falls back to a 10-minute
  /// default in that case.
  final DateTime? expiresAt;

  /// Server-suggested CLI invocation (e.g. `gocode-notify login --code N`).
  /// The screen prefers its own `npx`-prefixed install one-liner (§6.1) but
  /// keeps this for completeness.
  final String cliHint;

  factory PairCode.fromJson(Map<String, dynamic> json) {
    final rawExpires = json['expires_at'];
    return PairCode(
      code: (json['code'] as String?) ?? '',
      expiresAt:
          rawExpires is String ? DateTime.tryParse(rawExpires)?.toLocal() : null,
      cliHint: (json['cli_hint'] as String?) ?? '',
    );
  }
}

/// One connected agent — a row of `GET /api/v1/notify/keys` (PRD §3.2).
class ConnectedAgent {
  const ConnectedAgent({
    required this.id,
    required this.label,
    this.createdAt,
    this.lastUsedAt,
  });

  final String id;
  final String label;
  final DateTime? createdAt;
  final DateTime? lastUsedAt;

  factory ConnectedAgent.fromJson(Map<String, dynamic> json) {
    DateTime? parse(Object? v) =>
        v is String ? DateTime.tryParse(v)?.toLocal() : null;
    return ConnectedAgent(
      id: (json['id'] as String?) ?? '',
      label: (json['label'] as String?) ?? 'Connected device',
      createdAt: parse(json['created_at']),
      lastUsedAt: parse(json['last_used_at']),
    );
  }
}

/// Result of [ConnectAgentService.startPairing].
sealed class PairStartResult {
  const PairStartResult();
}

class PairStartOk extends PairStartResult {
  const PairStartOk(this.code);
  final PairCode code;
}

class PairStartUnauthorized extends PairStartResult {
  const PairStartUnauthorized();
}

class PairStartError extends PairStartResult {
  const PairStartError(this.message);
  final String message;
}

/// Result of [ConnectAgentService.listKeys].
sealed class ListKeysResult {
  const ListKeysResult();
}

class ListKeysOk extends ListKeysResult {
  const ListKeysOk(this.agents);
  final List<ConnectedAgent> agents;
}

class ListKeysUnauthorized extends ListKeysResult {
  const ListKeysUnauthorized();
}

class ListKeysError extends ListKeysResult {
  const ListKeysError(this.message);
  final String message;
}

/// Result of [ConnectAgentService.revokeKey].
sealed class RevokeKeyResult {
  const RevokeKeyResult();
}

class RevokeKeyOk extends RevokeKeyResult {
  const RevokeKeyOk();
}

class RevokeKeyUnauthorized extends RevokeKeyResult {
  const RevokeKeyUnauthorized();
}

class RevokeKeyError extends RevokeKeyResult {
  const RevokeKeyError(this.message);
  final String message;
}

class ConnectAgentService {
  ConnectAgentService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// `POST /api/v1/notify/pair/start` — mint a fresh 6-digit pairing code.
  Future<PairStartResult> startPairing({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const PairStartError('Server URL is not configured.');
    }
    try {
      final response = await _dio.post<dynamic>(
        '$normalized/api/v1/notify/pair/start',
        cancelToken: cancelToken,
        options: Options(
          contentType: 'application/json',
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const PairStartUnauthorized();
      if (code < 200 || code >= 300) {
        return PairStartError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      final data = response.data;
      if (data is! Map<String, dynamic>) {
        return const PairStartError('Unexpected response from server.');
      }
      return PairStartOk(PairCode.fromJson(data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const PairStartError('Request cancelled.');
      }
      return PairStartError(_humanize(e));
    } catch (e) {
      return PairStartError(e.toString());
    }
  }

  /// `GET /api/v1/notify/keys` — list the caller's connected agents.
  Future<ListKeysResult> listKeys({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const ListKeysError('Server URL is not configured.');
    }
    try {
      final response = await _dio.get<dynamic>(
        '$normalized/api/v1/notify/keys',
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const ListKeysUnauthorized();
      if (code < 200 || code >= 300) {
        return ListKeysError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return ListKeysOk(_parseKeys(response.data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const ListKeysError('Request cancelled.');
      }
      return ListKeysError(_humanize(e));
    } catch (e) {
      return ListKeysError(e.toString());
    }
  }

  /// `DELETE /api/v1/notify/keys/{id}` — revoke one connected agent.
  ///
  /// A 404 is treated as success: the server returns it when the key is
  /// already gone (revoked elsewhere, or the local list was stale), and the
  /// caller's desired end-state — "this agent is no longer connected" — holds
  /// either way, so the row should still disappear.
  Future<RevokeKeyResult> revokeKey({
    required String baseUrl,
    required String id,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const RevokeKeyError('Server URL is not configured.');
    }
    if (id.isEmpty) {
      return const RevokeKeyError('Missing agent id.');
    }
    try {
      final response = await _dio.delete<dynamic>(
        '$normalized/api/v1/notify/keys/$id',
        cancelToken: cancelToken,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) return const RevokeKeyUnauthorized();
      if (code == 404) return const RevokeKeyOk();
      if (code < 200 || code >= 300) {
        return RevokeKeyError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const RevokeKeyOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const RevokeKeyError('Request cancelled.');
      }
      return RevokeKeyError(_humanize(e));
    } catch (e) {
      return RevokeKeyError(e.toString());
    }
  }

  /// Accept either a bare JSON array or a `{ "keys": [...] }` envelope so a
  /// minor server-shape choice doesn't break the screen.
  static List<ConnectedAgent> _parseKeys(Object? data) {
    final list = switch (data) {
      List<dynamic> l => l,
      Map<String, dynamic> m when m['keys'] is List => m['keys'] as List,
      _ => const <dynamic>[],
    };
    return [
      for (final item in list)
        if (item is Map<String, dynamic>) ConnectedAgent.fromJson(item),
    ];
  }

  static String? _extractServerMessage(Object? data) {
    if (data is Map) {
      final detail = data['detail'] ?? data['message'] ?? data['error'];
      if (detail is String && detail.trim().isNotEmpty) return detail.trim();
    }
    return null;
  }

  static String _humanize(DioException e) {
    return switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout =>
        'The server took too long to respond.',
      DioExceptionType.connectionError =>
        'Could not reach the server. Check your connection.',
      _ => _extractServerMessage(e.response?.data) ??
          'Network error: ${e.message ?? e.type.name}.',
    };
  }
}

final connectAgentServiceProvider = Provider<ConnectAgentService>((ref) {
  return ConnectAgentService(dio: ref.watch(authenticatedDioProvider));
});
