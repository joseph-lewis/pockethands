// Per-user Dynamic Workflow defaults + cost-guardrail client — T-DW6,
// Dynamic Workflows PRD §3.4 / §4 (T-DW6).
//
// Dynamic Workflows fan a hard task out across N cheap workers on the
// user's own bridge. Two knobs matter per-user:
//   1. Which models the engine uses (decomposer / worker / synth overrides
//      — empty means "inherit the bridge default": Sonnet / Haiku / Sonnet).
//   2. The fan-out economics: default `concurrency`, the default
//      `maxAgents` a launch suggests, and the **max** `maxAgents` ceiling
//      that NO request — Lane A (LLM) or Lane B (user) — may exceed
//      (PRD §3.4 "clamped server-side regardless of what the LLM requests").
//
// This is the client half (mirrors `claude_workflows_creds_service.dart`):
// it reads the per-user defaults out of `GET /api/v1/settings` and writes
// them to the per-user route. The actual hard clamp lives on the bridge /
// MCP (out of this repo per PRD §6), but [DynamicWorkflowDefaults.clampMaxAgents]
// is the same arithmetic so the app never *suggests* or *frames* a fan-out
// above the user's ceiling — Lane B (the confirm sheet) and the slash
// command both bound their suggestion by [maxMaxAgents].
//
// Per-user isolation (PRD §5): this service rides [authenticatedDioProvider],
// so every call carries the active account's JWT; the server stores the
// defaults against THAT user. No secret is involved here (models / counts
// are not sensitive), but the same per-user routing keeps user A's
// settings invisible to user B.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../conversations/manual_dynamic_workflow_action.dart'
    show
        kDynamicWorkflowMinAgents,
        kDynamicWorkflowDefaultMaxAgents,
        kDynamicWorkflowMaxAgentsCeiling;

// ─── Cost-guardrail constants (PRD §3.4) ────────────────────────────

/// The safe default worker concurrency when nothing is configured
/// (PRD §3.4 — "Defaults are safe (concurrency 8 …)").
const int kDynamicWorkflowDefaultConcurrency = 8;

// ─── Model ───────────────────────────────────────────────────────────

/// The opted-in user's Dynamic Workflow defaults, as read out of
/// `mcp_resources.claude-workflows.defaults` in `GET /api/v1/settings`.
///
/// All four `maxAgents`-related numbers are kept consistent by the factory
/// [DynamicWorkflowDefaults.sanitized]: every count is clamped into the
/// valid `[1, 110]` band, [defaultMaxAgents] is never allowed above
/// [maxMaxAgents] (a default above its own ceiling is nonsense), and
/// [concurrency] is bounded by the ceiling too (no point running more
/// workers concurrently than the cap allows).
@immutable
class DynamicWorkflowDefaults {
  const DynamicWorkflowDefaults({
    this.decomposerModel = '',
    this.workerModel = '',
    this.synthModel = '',
    this.concurrency = kDynamicWorkflowDefaultConcurrency,
    this.defaultMaxAgents = kDynamicWorkflowDefaultMaxAgents,
    this.maxMaxAgents = kDynamicWorkflowMaxAgentsCeiling,
  });

  /// Model override for the decomposer/planner step. Empty = inherit the
  /// bridge default (Sonnet). Sent verbatim as a `run_workflow` arg.
  final String decomposerModel;

  /// Model override for the cheap parallel workers. Empty = bridge default
  /// (Haiku).
  final String workerModel;

  /// Model override for the synthesize/merge step. Empty = bridge default
  /// (Sonnet).
  final String synthModel;

  /// Default bounded concurrency (how many workers run at once). Clamped to
  /// `[1, maxMaxAgents]`.
  final int concurrency;

  /// The `maxAgents` a fresh launch suggests when the task size is unknown
  /// (PRD §3.4 default 50). Clamped to `[1, maxMaxAgents]`.
  final int defaultMaxAgents;

  /// The per-user **ceiling** on workers. No request may exceed it
  /// (PRD §3.4 hard ceiling 110). Clamped to `[1, 110]`.
  final int maxMaxAgents;

  /// Canonical, internally-consistent copy. Use this whenever building a
  /// value from untrusted input (parsed settings, a form, an LLM arg):
  ///   - `maxMaxAgents` is clamped into `[1, 110]` first (it bounds the rest);
  ///   - `defaultMaxAgents` and `concurrency` are then clamped into
  ///     `[1, maxMaxAgents]`.
  factory DynamicWorkflowDefaults.sanitized({
    String decomposerModel = '',
    String workerModel = '',
    String synthModel = '',
    int concurrency = kDynamicWorkflowDefaultConcurrency,
    int defaultMaxAgents = kDynamicWorkflowDefaultMaxAgents,
    int maxMaxAgents = kDynamicWorkflowMaxAgentsCeiling,
  }) {
    final ceiling = maxMaxAgents.clamp(
      kDynamicWorkflowMinAgents,
      kDynamicWorkflowMaxAgentsCeiling,
    );
    return DynamicWorkflowDefaults(
      decomposerModel: decomposerModel.trim(),
      workerModel: workerModel.trim(),
      synthModel: synthModel.trim(),
      concurrency: concurrency.clamp(kDynamicWorkflowMinAgents, ceiling),
      defaultMaxAgents:
          defaultMaxAgents.clamp(kDynamicWorkflowMinAgents, ceiling),
      maxMaxAgents: ceiling,
    );
  }

  /// The single cost-guardrail primitive (PRD §3.4 / T-DW6 verify):
  /// clamp ANY requested worker count down to the per-user ceiling (and up
  /// to the floor of 1). This is the parity of the bridge's server-side
  /// clamp — Lane A (the LLM asking for more) and Lane B (a user-entered
  /// count) both pass through it before a fan-out is suggested or framed, so
  /// "the LLM cannot exceed the ceiling by asking for more."
  int clampMaxAgents(int requested) =>
      requested.clamp(kDynamicWorkflowMinAgents, maxMaxAgents);

  /// The non-secret JSON shape sent to the server / forwarded as
  /// `run_workflow` args. Empty model overrides are omitted so the bridge
  /// falls back to its own defaults rather than being handed `""`.
  Map<String, Object?> toJson() => <String, Object?>{
        if (decomposerModel.isNotEmpty) 'decomposer_model': decomposerModel,
        if (workerModel.isNotEmpty) 'worker_model': workerModel,
        if (synthModel.isNotEmpty) 'synth_model': synthModel,
        'concurrency': concurrency,
        'default_max_agents': defaultMaxAgents,
        'max_max_agents': maxMaxAgents,
      };

  DynamicWorkflowDefaults copyWith({
    String? decomposerModel,
    String? workerModel,
    String? synthModel,
    int? concurrency,
    int? defaultMaxAgents,
    int? maxMaxAgents,
  }) {
    return DynamicWorkflowDefaults.sanitized(
      decomposerModel: decomposerModel ?? this.decomposerModel,
      workerModel: workerModel ?? this.workerModel,
      synthModel: synthModel ?? this.synthModel,
      concurrency: concurrency ?? this.concurrency,
      defaultMaxAgents: defaultMaxAgents ?? this.defaultMaxAgents,
      maxMaxAgents: maxMaxAgents ?? this.maxMaxAgents,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DynamicWorkflowDefaults &&
      other.decomposerModel == decomposerModel &&
      other.workerModel == workerModel &&
      other.synthModel == synthModel &&
      other.concurrency == concurrency &&
      other.defaultMaxAgents == defaultMaxAgents &&
      other.maxMaxAgents == maxMaxAgents;

  @override
  int get hashCode => Object.hash(decomposerModel, workerModel, synthModel,
      concurrency, defaultMaxAgents, maxMaxAgents);
}

// ─── Result types ────────────────────────────────────────────────────

/// Outcome of [DynamicWorkflowDefaultsService.getDefaults].
sealed class GetDynamicWorkflowDefaultsResult {
  const GetDynamicWorkflowDefaultsResult();
}

class GetDynamicWorkflowDefaultsOk extends GetDynamicWorkflowDefaultsResult {
  const GetDynamicWorkflowDefaultsOk(this.defaults);
  final DynamicWorkflowDefaults defaults;
}

class GetDynamicWorkflowDefaultsUnauthorized
    extends GetDynamicWorkflowDefaultsResult {
  const GetDynamicWorkflowDefaultsUnauthorized();
}

class GetDynamicWorkflowDefaultsError extends GetDynamicWorkflowDefaultsResult {
  const GetDynamicWorkflowDefaultsError(this.message);
  final String message;
}

/// Outcome of [DynamicWorkflowDefaultsService.saveDefaults].
sealed class SaveDynamicWorkflowDefaultsResult {
  const SaveDynamicWorkflowDefaultsResult();
}

class SaveDynamicWorkflowDefaultsOk extends SaveDynamicWorkflowDefaultsResult {
  const SaveDynamicWorkflowDefaultsOk();
}

class SaveDynamicWorkflowDefaultsUnauthorized
    extends SaveDynamicWorkflowDefaultsResult {
  const SaveDynamicWorkflowDefaultsUnauthorized();
}

class SaveDynamicWorkflowDefaultsError
    extends SaveDynamicWorkflowDefaultsResult {
  const SaveDynamicWorkflowDefaultsError(this.message);
  final String message;
}

// ─── Service ─────────────────────────────────────────────────────────

class DynamicWorkflowDefaultsService {
  DynamicWorkflowDefaultsService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Catalog key — matches the Dynamic Workflows MCP and the
  /// `mcp_resources` / route segment the server uses.
  static const String catalogName = 'claude-workflows';

  static const Duration _sendTimeout = Duration(seconds: 5);
  static const Duration _getReceiveTimeout = Duration(seconds: 15);
  static const Duration _saveReceiveTimeout = Duration(seconds: 30);

  static String get _defaultsPath =>
      '/api/users/me/mcp_opt_ins/$catalogName/defaults';

  /// Reads the caller's Dynamic Workflow defaults out of
  /// `GET /api/v1/settings`. A missing block yields the safe defaults
  /// (never an error) so a fresh user simply gets the conservative caps.
  Future<GetDynamicWorkflowDefaultsResult> getDefaults({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const GetDynamicWorkflowDefaultsError(
          'Server URL is not configured.');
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
        return const GetDynamicWorkflowDefaultsUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return GetDynamicWorkflowDefaultsError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return GetDynamicWorkflowDefaultsOk(parseDefaults(response.data));
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const GetDynamicWorkflowDefaultsError('Request cancelled.');
      }
      return GetDynamicWorkflowDefaultsError(_humanize(e));
    } catch (e) {
      return GetDynamicWorkflowDefaultsError(e.toString());
    }
  }

  /// `POST /api/users/me/mcp_opt_ins/claude-workflows/defaults` — persist
  /// the per-user defaults. The value is sanitized first so the server
  /// never sees an out-of-band count even if a future caller forgets.
  Future<SaveDynamicWorkflowDefaultsResult> saveDefaults({
    required String baseUrl,
    required DynamicWorkflowDefaults defaults,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const SaveDynamicWorkflowDefaultsError(
          'Server URL is not configured.');
    }
    final url = '$normalized$_defaultsPath';
    final safe = DynamicWorkflowDefaults.sanitized(
      decomposerModel: defaults.decomposerModel,
      workerModel: defaults.workerModel,
      synthModel: defaults.synthModel,
      concurrency: defaults.concurrency,
      defaultMaxAgents: defaults.defaultMaxAgents,
      maxMaxAgents: defaults.maxMaxAgents,
    );
    try {
      final response = await _dio.post<dynamic>(
        url,
        cancelToken: cancelToken,
        data: safe.toJson(),
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _saveReceiveTimeout,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const SaveDynamicWorkflowDefaultsUnauthorized();
      }
      if (code < 200 || code >= 300) {
        return SaveDynamicWorkflowDefaultsError(
          _extractServerMessage(response.data) ??
              'Server replied with HTTP $code.',
        );
      }
      return const SaveDynamicWorkflowDefaultsOk();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const SaveDynamicWorkflowDefaultsError('Request cancelled.');
      }
      return SaveDynamicWorkflowDefaultsError(_humanize(e));
    } catch (e) {
      return SaveDynamicWorkflowDefaultsError(e.toString());
    }
  }

  // ─── Parse helpers ─────────────────────────────────────────────────

  /// Pulls `mcp_resources.claude-workflows.defaults` out of the
  /// GET-settings body, tolerant of both `agent_settings.mcp_resources`
  /// and a flat top-level `mcp_resources` (mirrors the dbmcp / creds
  /// parse). A missing/garbled block returns the safe defaults rather than
  /// throwing — every numeric field is funnelled through
  /// [DynamicWorkflowDefaults.sanitized] so a bad server value can never
  /// raise the user's effective ceiling.
  static DynamicWorkflowDefaults parseDefaults(Object? body) {
    final fallback = DynamicWorkflowDefaults.sanitized();
    if (body is! Map) return fallback;
    Object? resources = body['mcp_resources'];
    if (resources is! Map) {
      final agent = body['agent_settings'];
      if (agent is Map) resources = agent['mcp_resources'];
    }
    if (resources is! Map) return fallback;
    final cw = resources[catalogName];
    if (cw is! Map) return fallback;
    final defaults = cw['defaults'];
    if (defaults is! Map) return fallback;

    return DynamicWorkflowDefaults.sanitized(
      decomposerModel: _str(defaults['decomposer_model']),
      workerModel: _str(defaults['worker_model']),
      synthModel: _str(defaults['synth_model']),
      concurrency: _int(
          defaults['concurrency'], kDynamicWorkflowDefaultConcurrency),
      defaultMaxAgents: _int(
          defaults['default_max_agents'], kDynamicWorkflowDefaultMaxAgents),
      maxMaxAgents:
          _int(defaults['max_max_agents'], kDynamicWorkflowMaxAgentsCeiling),
    );
  }

  static String _str(Object? v) => v is String ? v.trim() : '';

  static int _int(Object? v, int fallback) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim()) ?? fallback;
    return fallback;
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

/// Riverpod-injectable singleton — built on [authenticatedDioProvider]
/// so requests carry the active account's JWT (per-user isolation, PRD §5).
final dynamicWorkflowDefaultsServiceProvider =
    Provider<DynamicWorkflowDefaultsService>((ref) {
  return DynamicWorkflowDefaultsService(
      dio: ref.watch(authenticatedDioProvider));
});
