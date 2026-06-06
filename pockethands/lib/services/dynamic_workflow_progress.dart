// Typed client + model for a Dynamic Workflow's live progress poll
// (Dynamic Workflows PRD §3.3, T-DW5).
//
// The fan-out engine lives in `claude-pty-bridge` (the one shared truth —
// §3.1, NON-GOAL §6 "no re-implementation"). GoCode is a pure consumer: a
// `run_workflow` MCP call decomposes a task, fans it out across N cheap
// workers, and synthesizes one answer. Long runs (50–110 workers, minutes)
// need a live surface or they feel hung on a phone (§3.3) — this client
// fetches the bridge's poll-based progress so [DynamicWorkflowTile] can
// render stage / a worker progress bar / OK-failed counts / elapsed / live
// tokens, and collapse to a one-line summary on completion.
//
// Wire path. The bridge's own contract is `GET /v1/workflows/:id/progress`
// (§3.3), but the user's bridge endpoint + key live server-side only (§5 —
// the key never reaches the client). So, exactly like [RalphApi] proxies the
// Autopilot loop through `/api/v1/ralph/*`, this client polls the GoCode
// server at `GET /api/v1/workflows/{runId}/progress`; the server injects the
// caller's bridge key and forwards to their bridge. Built on
// [authenticatedDioProvider], every poll carries the active account's JWT, so
// progress is scoped per-user/per-run (§5 isolation — GoCode never lists
// another user's runs). NO token streaming (bridge GOLDEN RULE / §6) — this
// is poll-only, mirroring the bridge's own dashboard.
//
// Decode posture mirrors [RalphApi]: the bridge emits camelCase
// (`runId`, `totalAgents`, `workersDone`, `tokensSoFar`), so each field reads
// the camelCase key first and falls back to snake_case, and every parse
// tolerates missing / unknown keys so a server-side addition never crashes
// the poll.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api/api_client.dart';

// ─── Tolerant decode helpers (same posture as ralph_api.dart) ───────

int? _intOrNull(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}

int _intOr(Object? v, int fallback) => _intOrNull(v) ?? fallback;

double? _doubleOrNull(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

bool _boolOr(Object? v, bool fallback) => v is bool ? v : fallback;

String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;

String _strOr(Object? v, String fallback) =>
    v is String && v.isNotEmpty ? v : fallback;

Map<String, dynamic>? _map(Object? v) =>
    v is Map ? v.cast<String, dynamic>() : null;

/// Reads the first present key from [m], trying [camel] then [snake]. Lets one
/// tolerant getter span the bridge's camelCase payload and any snake_case
/// proxy/legacy shape without duplicating the lookup at each call site.
Object? _pick(Map<String, dynamic> m, String camel, String snake) =>
    m.containsKey(camel) ? m[camel] : m[snake];

// ─── Errors ─────────────────────────────────────────────────────────

/// Raised when the progress poll replies non-2xx (or the network fails).
/// [statusCode] is 0 for transport-level failures.
class DynamicWorkflowApiException implements Exception {
  const DynamicWorkflowApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'DynamicWorkflowApiException($statusCode, $message)';
}

// ─── Model ──────────────────────────────────────────────────────────

/// The pipeline stage a workflow run is in. The bridge's stage vocabulary is
/// open-ended; [DynamicWorkflowStage.fromRaw] maps the known names and routes
/// anything else to [unknown] so a novel server stage never crashes the tile.
enum DynamicWorkflowStage {
  /// The decomposer is splitting the task into independent subtasks.
  decompose,

  /// The workers are fanned out and running concurrently.
  fanOut,

  /// The synthesizer is merging the worker digests into one answer.
  synth,

  /// A terminal stage (succeeded or failed) — see [DynamicWorkflowProgress.finished].
  done,

  /// An unrecognised stage string (forward-compatible fallback).
  unknown;

  /// Maps a raw bridge `stage`/`phase` string to a [DynamicWorkflowStage].
  static DynamicWorkflowStage fromRaw(String? raw) {
    switch ((raw ?? '').toLowerCase().replaceAll('_', '-')) {
      case 'decompose':
      case 'decomposing':
      case 'plan':
      case 'planning':
        return DynamicWorkflowStage.decompose;
      case 'fan-out':
      case 'fanout':
      case 'workers':
      case 'working':
      case 'run':
      case 'running':
        return DynamicWorkflowStage.fanOut;
      case 'synth':
      case 'synthesize':
      case 'synthesizing':
      case 'synthesis':
        return DynamicWorkflowStage.synth;
      case 'done':
      case 'complete':
      case 'completed':
      case 'finished':
      case 'failed':
      case 'error':
        return DynamicWorkflowStage.done;
      default:
        return DynamicWorkflowStage.unknown;
    }
  }

  /// Short human label for the tile ("Decomposing", "Fanning out", …).
  String get label {
    switch (this) {
      case DynamicWorkflowStage.decompose:
        return 'Decomposing';
      case DynamicWorkflowStage.fanOut:
        return 'Fanning out';
      case DynamicWorkflowStage.synth:
        return 'Synthesizing';
      case DynamicWorkflowStage.done:
        return 'Done';
      case DynamicWorkflowStage.unknown:
        return 'Working';
    }
  }
}

/// One decoded `GET /api/v1/workflows/{runId}/progress` snapshot (PRD §3.3).
@immutable
class DynamicWorkflowProgress {
  const DynamicWorkflowProgress({
    required this.runId,
    required this.stage,
    required this.totalAgents,
    required this.workersDone,
    required this.workersOk,
    required this.workersFailed,
    required this.elapsedSec,
    required this.tokensSoFar,
    required this.done,
    this.percentRaw,
    this.failed = false,
  });

  final String runId;
  final DynamicWorkflowStage stage;

  /// Total worker count the decompose produced (0 until decompose finishes).
  final int totalAgents;

  /// Workers that have returned (OK or failed).
  final int workersDone;
  final int workersOk;
  final int workersFailed;

  /// Wall-clock seconds since the run began.
  final int elapsedSec;

  /// Live cumulative token burn across all workers + the decompose/synth.
  final int tokensSoFar;

  /// True once the run reached a terminal state (succeeded OR failed).
  final bool done;

  /// True when the terminal state was a failure (vs. a clean completion).
  final bool failed;

  /// The bridge's own `percent` (0..100) when it sends one; null → derive
  /// from [workersDone] / [totalAgents] (see [progress]).
  final double? percentRaw;

  /// Convenience: terminal in any form.
  bool get finished => done;

  /// Fractional progress for a [LinearProgressIndicator] in `[0, 1]`, or null
  /// (indeterminate) before the worker count is known. The bridge's own
  /// `percent` wins when present; otherwise `workersDone / totalAgents`.
  double? get progress {
    if (finished) return 1.0;
    final p = percentRaw;
    if (p != null) return (p / 100.0).clamp(0.0, 1.0);
    if (totalAgents <= 0) return null; // still decomposing — indeterminate.
    return (workersDone / totalAgents).clamp(0.0, 1.0);
  }

  factory DynamicWorkflowProgress.fromJson(Object? raw, {String? runId}) {
    final m = _map(raw) ?? const <String, dynamic>{};
    final stageStr = _str(_pick(m, 'stage', 'phase'))?.toString();
    final terminalState = _str(_pick(m, 'state', 'status'))?.toLowerCase();
    final stage = DynamicWorkflowStage.fromRaw(stageStr ?? terminalState);

    final explicitDone = _boolOr(_pick(m, 'done', 'finished'), false);
    final stateIsTerminal = terminalState != null &&
        const <String>{
          'done',
          'complete',
          'completed',
          'finished',
          'failed',
          'error',
        }.contains(terminalState);
    final done = explicitDone ||
        stateIsTerminal ||
        stage == DynamicWorkflowStage.done;

    final failed = _boolOr(m['failed'], false) ||
        terminalState == 'failed' ||
        terminalState == 'error';

    final total = _intOr(_pick(m, 'totalAgents', 'total_agents'), 0);
    final ok = _intOr(_pick(m, 'workersOk', 'workers_ok'), 0);
    final failedCount =
        _intOr(_pick(m, 'workersFailed', 'workers_failed'), 0);
    // `workersDone` may be omitted; fall back to ok+failed so the bar still
    // advances on a payload that only reports the per-outcome tallies.
    final doneCount = _intOrNull(_pick(m, 'workersDone', 'workers_done')) ??
        (ok + failedCount);

    return DynamicWorkflowProgress(
      runId: runId ?? _strOr(_pick(m, 'runId', 'run_id'), ''),
      stage: stage,
      totalAgents: total,
      workersDone: doneCount,
      workersOk: ok,
      workersFailed: failedCount,
      elapsedSec: _intOr(_pick(m, 'elapsedSec', 'elapsed_sec'), 0),
      tokensSoFar: _intOr(_pick(m, 'tokensSoFar', 'tokens_so_far'), 0),
      done: done,
      failed: failed,
      percentRaw: _doubleOrNull(m['percent']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DynamicWorkflowProgress &&
      other.runId == runId &&
      other.stage == stage &&
      other.totalAgents == totalAgents &&
      other.workersDone == workersDone &&
      other.workersOk == workersOk &&
      other.workersFailed == workersFailed &&
      other.elapsedSec == elapsedSec &&
      other.tokensSoFar == tokensSoFar &&
      other.done == done &&
      other.failed == failed &&
      other.percentRaw == percentRaw;

  @override
  int get hashCode => Object.hash(runId, stage, totalAgents, workersDone,
      workersOk, workersFailed, elapsedSec, tokensSoFar, done, failed,
      percentRaw);

  @override
  String toString() =>
      'DynamicWorkflowProgress($runId, ${stage.name}, $workersDone/$totalAgents)';
}

// ─── Client ─────────────────────────────────────────────────────────

/// Polls the GoCode server for a Dynamic Workflow run's live progress.
/// Inject a `Dio` that already carries the auth interceptor (see
/// [dynamicWorkflowProgressApiProvider]).
class DynamicWorkflowProgressApi {
  DynamicWorkflowProgressApi({required Dio dio}) : _dio = dio;

  final Dio _dio;

  static const String _prefix = '/api/v1/workflows';

  /// `GET /api/v1/workflows/{runId}/progress` — one poll-based progress
  /// snapshot. Throws [DynamicWorkflowApiException] on a non-2xx reply or a
  /// transport failure (statusCode 0).
  Future<DynamicWorkflowProgress> progress({
    required String baseUrl,
    required String runId,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      throw const DynamicWorkflowApiException(
          0, 'Server URL is not configured.');
    }
    final url = '$normalized$_prefix/${Uri.encodeComponent(runId)}/progress';
    try {
      final response = await _dio.get<dynamic>(
        url,
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code < 200 || code >= 300) {
        final body = _map(response.data);
        final detail = _str(body?['detail']) ?? _str(body?['message']);
        throw DynamicWorkflowApiException(
            code, detail ?? 'Workflow progress unavailable (HTTP $code).');
      }
      return DynamicWorkflowProgress.fromJson(response.data, runId: runId);
    } on DioException catch (e) {
      throw DynamicWorkflowApiException(0, _humanize(e));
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

/// Riverpod-injectable singleton — built on [authenticatedDioProvider] so
/// every progress poll carries the active account's JWT (per-user isolation,
/// PRD §5).
final dynamicWorkflowProgressApiProvider =
    Provider<DynamicWorkflowProgressApi>((ref) {
  return DynamicWorkflowProgressApi(dio: ref.watch(authenticatedDioProvider));
});
