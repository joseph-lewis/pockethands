// Typed client for the server-side Ralph REST API (PRD §5.2 / §6.1).
//
// T-RP-K1 — exposes one method per REST endpoint under `/api/v1/ralph`:
//   6 core   : start, status, progress, stream, stop, answer
//   4 queue  : queueList, queueAdd, queueRemove, queueClear
//   1 archive: review
//
// Plus the Dart models the dashboard / stream / progress / queue screens
// (T-RP-K3.x) consume:
//   RalphStatus       — GET /status response
//   RalphProgress     — GET /progress response (rich morning-after report)
//   RalphStreamEvent  — sealed family for the SSE /stream event types
//   RalphQueueEntry   — one entry of `queue.json`
//   RalphArchive      — one `.ralph-<slug>/` row from GET /review (no archive=)
//
// Conventions mirror the existing thin clients (`GitRepositoriesService`,
// `ApiClient`): the caller passes `baseUrl` per call, the auth interceptor
// on the injected `Dio` attaches the active account's JWT, every `fromJson`
// tolerates unknown / missing keys, and non-2xx responses raise a typed
// [RalphApiException] instead of leaking `DioException`.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api/api_client.dart';

// ─── JSON decode helpers ────────────────────────────────────────────
// Tolerant primitives — the server may add/omit fields without breaking
// the client (same defensive posture as `Repository.fromJson`).

String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;

String _strOr(Object? v, String fallback) => v is String && v.isNotEmpty ? v : fallback;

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

DateTime? _dateTime(Object? v) =>
    v is String && v.isNotEmpty ? DateTime.tryParse(v) : null;

List<String> _stringList(Object? v) =>
    v is List ? v.whereType<String>().toList(growable: false) : const <String>[];

Map<String, dynamic>? _map(Object? v) =>
    v is Map ? v.cast<String, dynamic>() : null;

List<dynamic> _list(Object? v) => v is List ? v : const <dynamic>[];

// ─── Errors ─────────────────────────────────────────────────────────

/// Raised when a Ralph endpoint replies non-2xx (or the network fails).
///
/// [statusCode] is 0 for transport-level failures. [reason] carries the
/// server's machine-readable `reason` field when present (e.g. the
/// `no_tracker_checkboxes` 422 from `/start` and `/queue/add`).
class RalphApiException implements Exception {
  const RalphApiException(this.statusCode, this.message, {this.reason});

  final int statusCode;
  final String message;
  final String? reason;

  @override
  String toString() => 'RalphApiException($statusCode, $message'
      '${reason == null ? '' : ', reason: $reason'})';
}

// ─── /status ────────────────────────────────────────────────────────

/// A question raised by an iter and waiting for `/ralph-answer`.
@immutable
class RalphPendingQuestion {
  const RalphPendingQuestion({
    required this.id,
    required this.summary,
    this.defaultGuess,
    this.raisedAt,
  });

  final String id;
  final String summary;
  final String? defaultGuess;
  final DateTime? raisedAt;

  static RalphPendingQuestion? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final id = _str(m['id']);
    if (id == null) return null;
    return RalphPendingQuestion(
      id: id,
      summary: _strOr(m['summary'], ''),
      defaultGuess: _str(m['default_guess']),
      raisedAt: _dateTime(m['raised_at']),
    );
  }

  static List<RalphPendingQuestion> listFromJson(Object? raw) => _list(raw)
      .map(RalphPendingQuestion.fromJson)
      .whereType<RalphPendingQuestion>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'summary': summary,
        if (defaultGuess != null) 'default_guess': defaultGuess,
        if (raisedAt != null) 'raised_at': raisedAt!.toIso8601String(),
      };

  @override
  bool operator ==(Object other) =>
      other is RalphPendingQuestion &&
      other.id == id &&
      other.summary == summary &&
      other.defaultGuess == defaultGuess &&
      other.raisedAt == raisedAt;

  @override
  int get hashCode => Object.hash(id, summary, defaultGuess, raisedAt);
}

/// Decoded `GET /api/v1/ralph/status` response.
@immutable
class RalphStatus {
  const RalphStatus({
    required this.loopId,
    required this.status,
    required this.iterCurrent,
    required this.iterTotalDone,
    required this.iterTotalFailed,
    required this.trackerDone,
    required this.trackerTotal,
    this.startedAt,
    this.lastIterAt,
    this.lastCommitSha,
    this.lastCommitMsg,
    this.currentIterLogTail,
    this.pendingQuestions = const <RalphPendingQuestion>[],
    this.consecutiveFailures = 0,
    this.runtimeSeconds = 0,
    this.lastNetworkOutageSec = 0,
    this.currentIterElapsedSec = 0,
    this.currentIterExtensionsUsed = 0,
    this.currentIterHangBudgetSec = 0,
    this.blockedReason,
    this.queueHalted = false,
    this.queueHaltReason,
    this.queuePendingCount = 0,
  });

  /// e.g. `openhandapp-20260520-031234`.
  final String loopId;

  /// running | waiting_for_network | paused_question | paused_thrash |
  /// completed | blocked | stopped (kept as a raw string — the server's
  /// status vocabulary is open-ended, see PRD §5.4.1).
  final String status;

  final int iterCurrent;
  final int iterTotalDone;
  final int iterTotalFailed;
  final int trackerDone;
  final int trackerTotal;
  final DateTime? startedAt;
  final DateTime? lastIterAt;
  final String? lastCommitSha;
  final String? lastCommitMsg;
  final String? currentIterLogTail;
  final List<RalphPendingQuestion> pendingQuestions;
  final int consecutiveFailures;
  final int runtimeSeconds;
  final int lastNetworkOutageSec;

  /// Seconds since the current iter started. May legitimately exceed
  /// 1800 (smart-extension watchdog, §7.5) — NOT a "stuck" signal.
  final int currentIterElapsedSec;

  /// Smart-extensions granted to the CURRENT iter (0..HANG_MAX_EXTENSIONS).
  final int currentIterExtensionsUsed;

  /// Effective hang budget for the live iter (base + extensions, capped).
  final int currentIterHangBudgetSec;

  /// Optional reason why the loop is blocked (when status == 'blocked').
  /// Used to surface the blocker reason on the dashboard when halted.
  final String? blockedReason;

  final bool queueHalted;
  final String? queueHaltReason;
  final int queuePendingCount;

  factory RalphStatus.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphStatus(
      loopId: _strOr(m['loop_id'], ''),
      status: _strOr(m['status'], 'unknown'),
      iterCurrent: _intOr(m['iter_current'], 0),
      iterTotalDone: _intOr(m['iter_total_done'], 0),
      iterTotalFailed: _intOr(m['iter_total_failed'], 0),
      trackerDone: _intOr(m['tracker_done'], 0),
      trackerTotal: _intOr(m['tracker_total'], 0),
      startedAt: _dateTime(m['started_at']),
      lastIterAt: _dateTime(m['last_iter_at']),
      lastCommitSha: _str(m['last_commit_sha']),
      lastCommitMsg: _str(m['last_commit_msg']),
      currentIterLogTail: _str(m['current_iter_log_tail']),
      pendingQuestions: RalphPendingQuestion.listFromJson(m['pending_questions']),
      consecutiveFailures: _intOr(m['consecutive_failures'], 0),
      runtimeSeconds: _intOr(m['runtime_seconds'], 0),
      lastNetworkOutageSec: _intOr(m['last_network_outage_sec'], 0),
      currentIterElapsedSec: _intOr(m['current_iter_elapsed_sec'], 0),
      currentIterExtensionsUsed: _intOr(m['current_iter_extensions_used'], 0),
      currentIterHangBudgetSec: _intOr(m['current_iter_hang_budget_sec'], 0),
      blockedReason: _str(m['blocked_reason']),
      queueHalted: _boolOr(m['queue_halted'], false),
      queueHaltReason: _str(m['queue_halt_reason']),
      queuePendingCount: _intOr(m['queue_pending_count'], 0),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'loop_id': loopId,
        'status': status,
        'iter_current': iterCurrent,
        'iter_total_done': iterTotalDone,
        'iter_total_failed': iterTotalFailed,
        'tracker_done': trackerDone,
        'tracker_total': trackerTotal,
        if (startedAt != null) 'started_at': startedAt!.toIso8601String(),
        if (lastIterAt != null) 'last_iter_at': lastIterAt!.toIso8601String(),
        if (lastCommitSha != null) 'last_commit_sha': lastCommitSha,
        if (lastCommitMsg != null) 'last_commit_msg': lastCommitMsg,
        if (currentIterLogTail != null)
          'current_iter_log_tail': currentIterLogTail,
        'pending_questions':
            pendingQuestions.map((q) => q.toJson()).toList(growable: false),
        'consecutive_failures': consecutiveFailures,
        'runtime_seconds': runtimeSeconds,
        'last_network_outage_sec': lastNetworkOutageSec,
        'current_iter_elapsed_sec': currentIterElapsedSec,
        'current_iter_extensions_used': currentIterExtensionsUsed,
        'current_iter_hang_budget_sec': currentIterHangBudgetSec,
        if (blockedReason != null) 'blocked_reason': blockedReason,
        'queue_halted': queueHalted,
        if (queueHaltReason != null) 'queue_halt_reason': queueHaltReason,
        'queue_pending_count': queuePendingCount,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphStatus &&
      other.loopId == loopId &&
      other.status == status &&
      other.iterCurrent == iterCurrent &&
      other.iterTotalDone == iterTotalDone &&
      other.iterTotalFailed == iterTotalFailed &&
      other.trackerDone == trackerDone &&
      other.trackerTotal == trackerTotal &&
      other.startedAt == startedAt &&
      other.lastIterAt == lastIterAt &&
      other.lastCommitSha == lastCommitSha &&
      other.lastCommitMsg == lastCommitMsg &&
      other.currentIterLogTail == currentIterLogTail &&
      listEquals(other.pendingQuestions, pendingQuestions) &&
      other.consecutiveFailures == consecutiveFailures &&
      other.runtimeSeconds == runtimeSeconds &&
      other.lastNetworkOutageSec == lastNetworkOutageSec &&
      other.currentIterElapsedSec == currentIterElapsedSec &&
      other.currentIterExtensionsUsed == currentIterExtensionsUsed &&
      other.currentIterHangBudgetSec == currentIterHangBudgetSec &&
      other.blockedReason == blockedReason &&
      other.queueHalted == queueHalted &&
      other.queueHaltReason == queueHaltReason &&
      other.queuePendingCount == queuePendingCount;

  @override
  int get hashCode => Object.hashAll(<Object?>[
        loopId,
        status,
        iterCurrent,
        iterTotalDone,
        iterTotalFailed,
        trackerDone,
        trackerTotal,
        startedAt,
        lastIterAt,
        lastCommitSha,
        lastCommitMsg,
        currentIterLogTail,
        Object.hashAll(pendingQuestions),
        consecutiveFailures,
        runtimeSeconds,
        lastNetworkOutageSec,
        currentIterElapsedSec,
        currentIterExtensionsUsed,
        currentIterHangBudgetSec,
        blockedReason,
        queueHalted,
        queueHaltReason,
        queuePendingCount,
      ]);

  @override
  String toString() =>
      'RalphStatus($loopId, $status, $trackerDone/$trackerTotal)';
}

// ─── /start ─────────────────────────────────────────────────────────

/// Decoded `POST /api/v1/ralph/start` (200) response.
@immutable
class RalphStartResult {
  const RalphStartResult({
    required this.loopId,
    required this.branch,
    required this.trackerCount,
    this.pid,
    this.startedAt,
    this.status = 'running',
    this.expectedCompletionEtaMin,
  });

  final String loopId;
  final String branch;
  final int trackerCount;
  final int? pid;
  final DateTime? startedAt;
  final String status;
  final int? expectedCompletionEtaMin;

  factory RalphStartResult.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphStartResult(
      loopId: _strOr(m['loop_id'], ''),
      branch: _strOr(m['branch'], ''),
      trackerCount: _intOr(m['tracker_count'], 0),
      pid: _intOrNull(m['pid']),
      startedAt: _dateTime(m['started_at']),
      status: _strOr(m['status'], 'running'),
      expectedCompletionEtaMin: _intOrNull(m['expected_completion_eta_min']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'loop_id': loopId,
        'branch': branch,
        'tracker_count': trackerCount,
        if (pid != null) 'pid': pid,
        if (startedAt != null) 'started_at': startedAt!.toIso8601String(),
        'status': status,
        if (expectedCompletionEtaMin != null)
          'expected_completion_eta_min': expectedCompletionEtaMin,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphStartResult &&
      other.loopId == loopId &&
      other.branch == branch &&
      other.trackerCount == trackerCount &&
      other.pid == pid &&
      other.startedAt == startedAt &&
      other.status == status &&
      other.expectedCompletionEtaMin == expectedCompletionEtaMin;

  @override
  int get hashCode => Object.hash(loopId, branch, trackerCount, pid,
      startedAt, status, expectedCompletionEtaMin);

  @override
  String toString() => 'RalphStartResult($loopId, $branch)';
}

// ─── /progress ──────────────────────────────────────────────────────

/// Header block of the `/progress` report.
@immutable
class RalphProgressHeader {
  const RalphProgressHeader({
    required this.project,
    required this.branch,
    required this.runnerKind,
    required this.currentState,
    this.startedAt,
    this.lastActiveAt,
  });

  final String project;
  final String branch;
  final String runnerKind;
  final String currentState;
  final DateTime? startedAt;
  final DateTime? lastActiveAt;

  factory RalphProgressHeader.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphProgressHeader(
      project: _strOr(m['project'], ''),
      branch: _strOr(m['branch'], ''),
      runnerKind: _strOr(m['runner_kind'], ''),
      currentState: _strOr(m['current_state'], 'unknown'),
      startedAt: _dateTime(m['started_at']),
      lastActiveAt: _dateTime(m['last_active_at']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'project': project,
        'branch': branch,
        'runner_kind': runnerKind,
        'current_state': currentState,
        if (startedAt != null) 'started_at': startedAt!.toIso8601String(),
        if (lastActiveAt != null)
          'last_active_at': lastActiveAt!.toIso8601String(),
      };

  @override
  bool operator ==(Object other) =>
      other is RalphProgressHeader &&
      other.project == project &&
      other.branch == branch &&
      other.runnerKind == runnerKind &&
      other.currentState == currentState &&
      other.startedAt == startedAt &&
      other.lastActiveAt == lastActiveAt;

  @override
  int get hashCode => Object.hash(
      project, branch, runnerKind, currentState, startedAt, lastActiveAt);
}

/// `progress` counters block.
@immutable
class RalphProgressCounts {
  const RalphProgressCounts({
    required this.tasksDone,
    required this.tasksTotal,
    required this.itersRun,
    this.lastIterOutcome,
  });

  final int tasksDone;
  final int tasksTotal;
  final int itersRun;
  final String? lastIterOutcome;

  factory RalphProgressCounts.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphProgressCounts(
      tasksDone: _intOr(m['tasks_done'], 0),
      tasksTotal: _intOr(m['tasks_total'], 0),
      itersRun: _intOr(m['iters_run'], 0),
      lastIterOutcome: _str(m['last_iter_outcome']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'tasks_done': tasksDone,
        'tasks_total': tasksTotal,
        'iters_run': itersRun,
        if (lastIterOutcome != null) 'last_iter_outcome': lastIterOutcome,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphProgressCounts &&
      other.tasksDone == tasksDone &&
      other.tasksTotal == tasksTotal &&
      other.itersRun == itersRun &&
      other.lastIterOutcome == lastIterOutcome;

  @override
  int get hashCode =>
      Object.hash(tasksDone, tasksTotal, itersRun, lastIterOutcome);
}

/// `loop_status` block.
@immutable
class RalphLoopStatus {
  const RalphLoopStatus({
    required this.pidAlive,
    required this.stopFilePresent,
    this.blockedReason,
  });

  final bool pidAlive;
  final bool stopFilePresent;
  final String? blockedReason;

  factory RalphLoopStatus.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphLoopStatus(
      pidAlive: _boolOr(m['pid_alive'], false),
      stopFilePresent: _boolOr(m['stop_file_present'], false),
      blockedReason: _str(m['blocked_reason']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'pid_alive': pidAlive,
        'stop_file_present': stopFilePresent,
        'blocked_reason': blockedReason,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphLoopStatus &&
      other.pidAlive == pidAlive &&
      other.stopFilePresent == stopFilePresent &&
      other.blockedReason == blockedReason;

  @override
  int get hashCode => Object.hash(pidAlive, stopFilePresent, blockedReason);
}

/// One row of `recent_activity`.
@immutable
class RalphRecentActivity {
  const RalphRecentActivity({
    required this.iter,
    required this.outcome,
    this.task,
    this.durationSec,
  });

  final int iter;
  final String outcome;
  final String? task;
  final int? durationSec;

  static RalphRecentActivity? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final iter = _intOrNull(m['iter']);
    if (iter == null) return null;
    return RalphRecentActivity(
      iter: iter,
      outcome: _strOr(m['outcome'], ''),
      task: _str(m['task']),
      durationSec: _intOrNull(m['duration_sec']),
    );
  }

  static List<RalphRecentActivity> listFromJson(Object? raw) => _list(raw)
      .map(RalphRecentActivity.fromJson)
      .whereType<RalphRecentActivity>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'iter': iter,
        'outcome': outcome,
        if (task != null) 'task': task,
        if (durationSec != null) 'duration_sec': durationSec,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphRecentActivity &&
      other.iter == iter &&
      other.outcome == outcome &&
      other.task == task &&
      other.durationSec == durationSec;

  @override
  int get hashCode => Object.hash(iter, outcome, task, durationSec);
}

/// One row of `questions_raised` — the question plus the oracle's answer.
@immutable
class RalphQuestionRecord {
  const RalphQuestionRecord({
    required this.id,
    required this.iter,
    required this.question,
    this.oracleAnswer,
    this.oracleConfidence,
    this.sentinelVerdict,
  });

  final String id;
  final int iter;
  final String question;
  final String? oracleAnswer;
  final double? oracleConfidence;
  final String? sentinelVerdict;

  static RalphQuestionRecord? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final id = _str(m['id']);
    if (id == null) return null;
    return RalphQuestionRecord(
      id: id,
      iter: _intOr(m['iter'], 0),
      question: _strOr(m['question'], ''),
      oracleAnswer: _str(m['oracle_answer']),
      oracleConfidence: _doubleOrNull(m['oracle_confidence']),
      sentinelVerdict: _str(m['sentinel_verdict']),
    );
  }

  static List<RalphQuestionRecord> listFromJson(Object? raw) => _list(raw)
      .map(RalphQuestionRecord.fromJson)
      .whereType<RalphQuestionRecord>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'iter': iter,
        'question': question,
        'oracle_answer': oracleAnswer,
        'oracle_confidence': oracleConfidence,
        'sentinel_verdict': sentinelVerdict,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphQuestionRecord &&
      other.id == id &&
      other.iter == iter &&
      other.question == question &&
      other.oracleAnswer == oracleAnswer &&
      other.oracleConfidence == oracleConfidence &&
      other.sentinelVerdict == sentinelVerdict;

  @override
  int get hashCode => Object.hash(
      id, iter, question, oracleAnswer, oracleConfidence, sentinelVerdict);
}

/// One row of `failed_iters`.
@immutable
class RalphFailedIter {
  const RalphFailedIter({required this.iter, this.task, this.lesson});

  final int iter;
  final String? task;
  final String? lesson;

  static RalphFailedIter? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final iter = _intOrNull(m['iter']);
    if (iter == null) return null;
    return RalphFailedIter(
      iter: iter,
      task: _str(m['task']),
      lesson: _str(m['lesson']),
    );
  }

  static List<RalphFailedIter> listFromJson(Object? raw) => _list(raw)
      .map(RalphFailedIter.fromJson)
      .whereType<RalphFailedIter>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'iter': iter,
        if (task != null) 'task': task,
        if (lesson != null) 'lesson': lesson,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphFailedIter &&
      other.iter == iter &&
      other.task == task &&
      other.lesson == lesson;

  @override
  int get hashCode => Object.hash(iter, task, lesson);
}

/// One row of `hangs_detected` (enriched per §7.5).
@immutable
class RalphHang {
  const RalphHang({
    required this.iter,
    this.killedAt,
    this.elapsedSecAtKill,
    this.extensionsGranted,
    this.killReason,
    this.lastPaneExcerpt,
  });

  final int iter;
  final DateTime? killedAt;
  final int? elapsedSecAtKill;
  final int? extensionsGranted;

  /// max_total_reached | productivity_check_failed | idle_stall | user_stop.
  final String? killReason;
  final String? lastPaneExcerpt;

  static RalphHang? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final iter = _intOrNull(m['iter']);
    if (iter == null) return null;
    return RalphHang(
      iter: iter,
      killedAt: _dateTime(m['killed_at']),
      elapsedSecAtKill: _intOrNull(m['elapsed_sec_at_kill']),
      extensionsGranted: _intOrNull(m['extensions_granted']),
      killReason: _str(m['kill_reason']),
      lastPaneExcerpt: _str(m['last_pane_excerpt']),
    );
  }

  static List<RalphHang> listFromJson(Object? raw) => _list(raw)
      .map(RalphHang.fromJson)
      .whereType<RalphHang>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'iter': iter,
        if (killedAt != null) 'killed_at': killedAt!.toIso8601String(),
        if (elapsedSecAtKill != null) 'elapsed_sec_at_kill': elapsedSecAtKill,
        if (extensionsGranted != null) 'extensions_granted': extensionsGranted,
        if (killReason != null) 'kill_reason': killReason,
        if (lastPaneExcerpt != null) 'last_pane_excerpt': lastPaneExcerpt,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphHang &&
      other.iter == iter &&
      other.killedAt == killedAt &&
      other.elapsedSecAtKill == elapsedSecAtKill &&
      other.extensionsGranted == extensionsGranted &&
      other.killReason == killReason &&
      other.lastPaneExcerpt == lastPaneExcerpt;

  @override
  int get hashCode => Object.hash(iter, killedAt, elapsedSecAtKill,
      extensionsGranted, killReason, lastPaneExcerpt);
}

/// One row of `extensions_granted_summary.iters_with_extensions`.
@immutable
class RalphIterExtensions {
  const RalphIterExtensions({
    required this.iter,
    required this.extensionsGranted,
    this.finalRuntimeSec,
    this.outcome,
  });

  final int iter;
  final int extensionsGranted;
  final int? finalRuntimeSec;
  final String? outcome;

  static RalphIterExtensions? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final iter = _intOrNull(m['iter']);
    if (iter == null) return null;
    return RalphIterExtensions(
      iter: iter,
      extensionsGranted: _intOr(m['extensions_granted'], 0),
      finalRuntimeSec: _intOrNull(m['final_runtime_sec']),
      outcome: _str(m['outcome']),
    );
  }

  static List<RalphIterExtensions> listFromJson(Object? raw) => _list(raw)
      .map(RalphIterExtensions.fromJson)
      .whereType<RalphIterExtensions>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'iter': iter,
        'extensions_granted': extensionsGranted,
        if (finalRuntimeSec != null) 'final_runtime_sec': finalRuntimeSec,
        if (outcome != null) 'outcome': outcome,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphIterExtensions &&
      other.iter == iter &&
      other.extensionsGranted == extensionsGranted &&
      other.finalRuntimeSec == finalRuntimeSec &&
      other.outcome == outcome;

  @override
  int get hashCode =>
      Object.hash(iter, extensionsGranted, finalRuntimeSec, outcome);
}

/// Optional `extensions_granted_summary` block (omitted when no iter
/// received an extension — §7.5 backwards-compat).
@immutable
class RalphExtensionsSummary {
  const RalphExtensionsSummary({
    required this.totalExtensionsGranted,
    this.itersWithExtensions = const <RalphIterExtensions>[],
  });

  final int totalExtensionsGranted;
  final List<RalphIterExtensions> itersWithExtensions;

  factory RalphExtensionsSummary.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphExtensionsSummary(
      totalExtensionsGranted: _intOr(m['total_extensions_granted'], 0),
      itersWithExtensions:
          RalphIterExtensions.listFromJson(m['iters_with_extensions']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'total_extensions_granted': totalExtensionsGranted,
        'iters_with_extensions': itersWithExtensions
            .map((e) => e.toJson())
            .toList(growable: false),
      };

  @override
  bool operator ==(Object other) =>
      other is RalphExtensionsSummary &&
      other.totalExtensionsGranted == totalExtensionsGranted &&
      listEquals(other.itersWithExtensions, itersWithExtensions);

  @override
  int get hashCode => Object.hash(
      totalExtensionsGranted, Object.hashAll(itersWithExtensions));
}

/// One row of `sentinel_reviews`.
@immutable
class RalphSentinelReview {
  const RalphSentinelReview({
    required this.iter,
    required this.critical,
    required this.warning,
    required this.info,
  });

  final int iter;
  final int critical;
  final int warning;
  final int info;

  static RalphSentinelReview? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final iter = _intOrNull(m['iter']);
    if (iter == null) return null;
    return RalphSentinelReview(
      iter: iter,
      critical: _intOr(m['critical'], 0),
      warning: _intOr(m['warning'], 0),
      info: _intOr(m['info'], 0),
    );
  }

  static List<RalphSentinelReview> listFromJson(Object? raw) => _list(raw)
      .map(RalphSentinelReview.fromJson)
      .whereType<RalphSentinelReview>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'iter': iter,
        'critical': critical,
        'warning': warning,
        'info': info,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphSentinelReview &&
      other.iter == iter &&
      other.critical == critical &&
      other.warning == warning &&
      other.info == info;

  @override
  int get hashCode => Object.hash(iter, critical, warning, info);
}

/// One row of `commits`.
@immutable
class RalphCommit {
  const RalphCommit({required this.sha, required this.msg, this.at});

  final String sha;
  final String msg;
  final DateTime? at;

  static RalphCommit? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final sha = _str(m['sha']);
    if (sha == null) return null;
    return RalphCommit(
      sha: sha,
      msg: _strOr(m['msg'], ''),
      at: _dateTime(m['at']),
    );
  }

  static List<RalphCommit> listFromJson(Object? raw) => _list(raw)
      .map(RalphCommit.fromJson)
      .whereType<RalphCommit>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'sha': sha,
        'msg': msg,
        if (at != null) 'at': at!.toIso8601String(),
      };

  @override
  bool operator ==(Object other) =>
      other is RalphCommit &&
      other.sha == sha &&
      other.msg == msg &&
      other.at == at;

  @override
  int get hashCode => Object.hash(sha, msg, at);
}

/// One row of `attention_items` (🔴 needs human action).
@immutable
class RalphAttentionItem {
  const RalphAttentionItem({required this.kind, required this.summary, this.iter});

  final String kind;
  final String summary;
  final int? iter;

  static RalphAttentionItem? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final kind = _str(m['kind']);
    if (kind == null) return null;
    return RalphAttentionItem(
      kind: kind,
      summary: _strOr(m['summary'], ''),
      iter: _intOrNull(m['iter']),
    );
  }

  static List<RalphAttentionItem> listFromJson(Object? raw) => _list(raw)
      .map(RalphAttentionItem.fromJson)
      .whereType<RalphAttentionItem>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'kind': kind,
        'summary': summary,
        if (iter != null) 'iter': iter,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphAttentionItem &&
      other.kind == kind &&
      other.summary == summary &&
      other.iter == iter;

  @override
  int get hashCode => Object.hash(kind, summary, iter);
}

/// Decoded `GET /api/v1/ralph/progress` (and `/review?archive=`) response.
@immutable
class RalphProgress {
  const RalphProgress({
    required this.loopId,
    required this.header,
    required this.progress,
    required this.loopStatus,
    this.recentActivity = const <RalphRecentActivity>[],
    this.questionsRaised = const <RalphQuestionRecord>[],
    this.failedIters = const <RalphFailedIter>[],
    this.hangsDetected = const <RalphHang>[],
    this.extensionsGrantedSummary,
    this.sentinelReviews = const <RalphSentinelReview>[],
    this.commits = const <RalphCommit>[],
    this.attentionItems = const <RalphAttentionItem>[],
  });

  final String loopId;
  final RalphProgressHeader header;
  final RalphProgressCounts progress;
  final RalphLoopStatus loopStatus;
  final List<RalphRecentActivity> recentActivity;
  final List<RalphQuestionRecord> questionsRaised;
  final List<RalphFailedIter> failedIters;
  final List<RalphHang> hangsDetected;

  /// Null when no iter received a smart-extension this loop (§7.5).
  final RalphExtensionsSummary? extensionsGrantedSummary;
  final List<RalphSentinelReview> sentinelReviews;
  final List<RalphCommit> commits;
  final List<RalphAttentionItem> attentionItems;

  factory RalphProgress.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    final summaryRaw = m['extensions_granted_summary'];
    return RalphProgress(
      loopId: _strOr(m['loop_id'], ''),
      header: RalphProgressHeader.fromJson(m['header']),
      progress: RalphProgressCounts.fromJson(m['progress']),
      loopStatus: RalphLoopStatus.fromJson(m['loop_status']),
      recentActivity: RalphRecentActivity.listFromJson(m['recent_activity']),
      questionsRaised: RalphQuestionRecord.listFromJson(m['questions_raised']),
      failedIters: RalphFailedIter.listFromJson(m['failed_iters']),
      hangsDetected: RalphHang.listFromJson(m['hangs_detected']),
      extensionsGrantedSummary: summaryRaw is Map
          ? RalphExtensionsSummary.fromJson(summaryRaw)
          : null,
      sentinelReviews: RalphSentinelReview.listFromJson(m['sentinel_reviews']),
      commits: RalphCommit.listFromJson(m['commits']),
      attentionItems: RalphAttentionItem.listFromJson(m['attention_items']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'loop_id': loopId,
        'header': header.toJson(),
        'progress': progress.toJson(),
        'loop_status': loopStatus.toJson(),
        'recent_activity':
            recentActivity.map((e) => e.toJson()).toList(growable: false),
        'questions_raised':
            questionsRaised.map((e) => e.toJson()).toList(growable: false),
        'failed_iters':
            failedIters.map((e) => e.toJson()).toList(growable: false),
        'hangs_detected':
            hangsDetected.map((e) => e.toJson()).toList(growable: false),
        if (extensionsGrantedSummary != null)
          'extensions_granted_summary': extensionsGrantedSummary!.toJson(),
        'sentinel_reviews':
            sentinelReviews.map((e) => e.toJson()).toList(growable: false),
        'commits': commits.map((e) => e.toJson()).toList(growable: false),
        'attention_items':
            attentionItems.map((e) => e.toJson()).toList(growable: false),
      };

  @override
  bool operator ==(Object other) =>
      other is RalphProgress &&
      other.loopId == loopId &&
      other.header == header &&
      other.progress == progress &&
      other.loopStatus == loopStatus &&
      listEquals(other.recentActivity, recentActivity) &&
      listEquals(other.questionsRaised, questionsRaised) &&
      listEquals(other.failedIters, failedIters) &&
      listEquals(other.hangsDetected, hangsDetected) &&
      other.extensionsGrantedSummary == extensionsGrantedSummary &&
      listEquals(other.sentinelReviews, sentinelReviews) &&
      listEquals(other.commits, commits) &&
      listEquals(other.attentionItems, attentionItems);

  @override
  int get hashCode => Object.hashAll(<Object?>[
        loopId,
        header,
        progress,
        loopStatus,
        Object.hashAll(recentActivity),
        Object.hashAll(questionsRaised),
        Object.hashAll(failedIters),
        Object.hashAll(hangsDetected),
        extensionsGrantedSummary,
        Object.hashAll(sentinelReviews),
        Object.hashAll(commits),
        Object.hashAll(attentionItems),
      ]);

  @override
  String toString() => 'RalphProgress($loopId, ${progress.tasksDone}/'
      '${progress.tasksTotal})';
}

// ─── /stream (SSE) ──────────────────────────────────────────────────

/// Base type for the SSE event family emitted by `GET /ralph/stream`.
///
/// Sealed so callers (`RalphStreamScreen`, T-RP-K3.2) can `switch` over
/// every variant exhaustively. Decode an `event:`/`data:` pair with
/// [RalphStreamEvent.fromSse].
sealed class RalphStreamEvent {
  const RalphStreamEvent();

  /// The SSE `event:` name for this variant.
  String get eventType;

  /// The SSE `data:` payload for this variant.
  Map<String, dynamic> toJson();

  /// Dispatches on the SSE `event:` name. Unknown event names decode to
  /// [RalphStreamUnknown] so a server-side addition never crashes the UI.
  static RalphStreamEvent fromSse(String event, Object? rawData) {
    final data = _map(rawData) ?? const <String, dynamic>{};
    switch (event) {
      case 'header':
        return RalphStreamHeader.fromJson(data);
      case 'lines':
        return RalphStreamLines.fromJson(data);
      case 'footer':
        return RalphStreamFooter.fromJson(data);
      case 'rollover':
        return RalphStreamRollover.fromJson(data);
      case 'heartbeat':
        return RalphStreamHeartbeat.fromJson(data);
      case 'extension':
        return RalphStreamExtension.fromJson(data);
      case 'end':
        return RalphStreamEnd.fromJson(data);
      default:
        return RalphStreamUnknown(event, data);
    }
  }
}

/// `event: header` — start of an iter's stream.
@immutable
class RalphStreamHeader extends RalphStreamEvent {
  const RalphStreamHeader({
    required this.iter,
    required this.project,
    required this.session,
    required this.tasksDone,
    required this.tasksTotal,
    this.firstUnchecked,
    this.intervalSec,
    this.durationSec,
    this.startedAt,
  });

  final int iter;
  final String project;
  final String session;
  final int tasksDone;
  final int tasksTotal;
  final String? firstUnchecked;
  final int? intervalSec;
  final int? durationSec;
  final DateTime? startedAt;

  factory RalphStreamHeader.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphStreamHeader(
      iter: _intOr(m['iter'], 0),
      project: _strOr(m['project'], ''),
      session: _strOr(m['session'], ''),
      tasksDone: _intOr(m['tasks_done'], 0),
      tasksTotal: _intOr(m['tasks_total'], 0),
      firstUnchecked: _str(m['first_unchecked']),
      intervalSec: _intOrNull(m['interval_sec']),
      durationSec: _intOrNull(m['duration_sec']),
      startedAt: _dateTime(m['started_at']),
    );
  }

  @override
  String get eventType => 'header';

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
        'iter': iter,
        'project': project,
        'session': session,
        'tasks_done': tasksDone,
        'tasks_total': tasksTotal,
        if (firstUnchecked != null) 'first_unchecked': firstUnchecked,
        if (intervalSec != null) 'interval_sec': intervalSec,
        if (durationSec != null) 'duration_sec': durationSec,
        if (startedAt != null) 'started_at': startedAt!.toIso8601String(),
      };

  @override
  bool operator ==(Object other) =>
      other is RalphStreamHeader &&
      other.iter == iter &&
      other.project == project &&
      other.session == session &&
      other.tasksDone == tasksDone &&
      other.tasksTotal == tasksTotal &&
      other.firstUnchecked == firstUnchecked &&
      other.intervalSec == intervalSec &&
      other.durationSec == durationSec &&
      other.startedAt == startedAt;

  @override
  int get hashCode => Object.hash(iter, project, session, tasksDone,
      tasksTotal, firstUnchecked, intervalSec, durationSec, startedAt);
}

/// `event: lines` — newly-appeared, server-diffed pane content.
@immutable
class RalphStreamLines extends RalphStreamEvent {
  const RalphStreamLines({required this.iter, required this.text, this.at});

  final int iter;
  final String text;
  final DateTime? at;

  factory RalphStreamLines.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphStreamLines(
      iter: _intOr(m['iter'], 0),
      text: _strOr(m['text'], ''),
      at: _dateTime(m['at']),
    );
  }

  @override
  String get eventType => 'lines';

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
        'iter': iter,
        'text': text,
        if (at != null) 'at': at!.toIso8601String(),
      };

  @override
  bool operator ==(Object other) =>
      other is RalphStreamLines &&
      other.iter == iter &&
      other.text == text &&
      other.at == at;

  @override
  int get hashCode => Object.hash(iter, text, at);
}

/// `event: footer` — an iter ended; carries the exit marker.
@immutable
class RalphStreamFooter extends RalphStreamEvent {
  const RalphStreamFooter({
    required this.iter,
    required this.exitMarker,
    this.endedAt,
  });

  final int iter;
  final String exitMarker;
  final DateTime? endedAt;

  factory RalphStreamFooter.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphStreamFooter(
      iter: _intOr(m['iter'], 0),
      exitMarker: _strOr(m['exit_marker'], ''),
      endedAt: _dateTime(m['ended_at']),
    );
  }

  @override
  String get eventType => 'footer';

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
        'iter': iter,
        'exit_marker': exitMarker,
        if (endedAt != null) 'ended_at': endedAt!.toIso8601String(),
      };

  @override
  bool operator ==(Object other) =>
      other is RalphStreamFooter &&
      other.iter == iter &&
      other.exitMarker == exitMarker &&
      other.endedAt == endedAt;

  @override
  int get hashCode => Object.hash(iter, exitMarker, endedAt);
}

/// `event: rollover` — a new iter started. `reason == "queue_advance"`
/// (with [nextSlug]) when the rollover crossed a queued PRD boundary.
@immutable
class RalphStreamRollover extends RalphStreamEvent {
  const RalphStreamRollover({
    required this.prevIter,
    required this.nextIter,
    this.newSession,
    this.reason,
    this.nextSlug,
  });

  final int prevIter;
  final int nextIter;
  final String? newSession;
  final String? reason;
  final String? nextSlug;

  factory RalphStreamRollover.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphStreamRollover(
      prevIter: _intOr(m['prev_iter'], 0),
      nextIter: _intOr(m['next_iter'], 0),
      newSession: _str(m['new_session']),
      reason: _str(m['reason']),
      nextSlug: _str(m['next_slug']),
    );
  }

  @override
  String get eventType => 'rollover';

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
        'prev_iter': prevIter,
        'next_iter': nextIter,
        if (newSession != null) 'new_session': newSession,
        if (reason != null) 'reason': reason,
        if (nextSlug != null) 'next_slug': nextSlug,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphStreamRollover &&
      other.prevIter == prevIter &&
      other.nextIter == nextIter &&
      other.newSession == newSession &&
      other.reason == reason &&
      other.nextSlug == nextSlug;

  @override
  int get hashCode =>
      Object.hash(prevIter, nextIter, newSession, reason, nextSlug);
}

/// `event: heartbeat` — emitted every ~30s of stream idleness.
@immutable
class RalphStreamHeartbeat extends RalphStreamEvent {
  const RalphStreamHeartbeat({this.at, this.elapsedSec});

  final DateTime? at;
  final int? elapsedSec;

  factory RalphStreamHeartbeat.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphStreamHeartbeat(
      at: _dateTime(m['at']),
      elapsedSec: _intOrNull(m['elapsed_sec']),
    );
  }

  @override
  String get eventType => 'heartbeat';

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
        if (at != null) 'at': at!.toIso8601String(),
        if (elapsedSec != null) 'elapsed_sec': elapsedSec,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphStreamHeartbeat &&
      other.at == at &&
      other.elapsedSec == elapsedSec;

  @override
  int get hashCode => Object.hash(at, elapsedSec);
}

/// `event: extension` — the smart-extension watchdog granted or denied
/// an extension at a soft-ceiling boundary (§7.5).
@immutable
class RalphStreamExtension extends RalphStreamEvent {
  const RalphStreamExtension({
    required this.iter,
    required this.extensionsUsed,
    this.decision,
    this.reason,
    this.maxExtensions,
    this.newTotalLimitSec,
    this.maxTotalSec,
    this.logGrowthBytes,
    this.windowSec,
    this.at,
  });

  final int iter;
  final int extensionsUsed;

  /// `null` => granted; `"denied"` => the iter is about to be killed.
  final String? decision;

  /// productivity_check_failed | max_extensions_reached | max_total_reached.
  final String? reason;
  final int? maxExtensions;
  final int? newTotalLimitSec;
  final int? maxTotalSec;
  final int? logGrowthBytes;
  final int? windowSec;
  final DateTime? at;

  /// True when this event represents a granted extension (not a denial).
  bool get granted => decision != 'denied';

  factory RalphStreamExtension.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphStreamExtension(
      iter: _intOr(m['iter'], 0),
      extensionsUsed: _intOr(m['extensions_used'], 0),
      decision: _str(m['decision']),
      reason: _str(m['reason']),
      maxExtensions: _intOrNull(m['max_extensions']),
      newTotalLimitSec: _intOrNull(m['new_total_limit_sec']),
      maxTotalSec: _intOrNull(m['max_total_sec']),
      logGrowthBytes: _intOrNull(m['log_growth_bytes']),
      windowSec: _intOrNull(m['window_sec']),
      at: _dateTime(m['at']),
    );
  }

  @override
  String get eventType => 'extension';

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
        'iter': iter,
        'extensions_used': extensionsUsed,
        if (decision != null) 'decision': decision,
        if (reason != null) 'reason': reason,
        if (maxExtensions != null) 'max_extensions': maxExtensions,
        if (newTotalLimitSec != null) 'new_total_limit_sec': newTotalLimitSec,
        if (maxTotalSec != null) 'max_total_sec': maxTotalSec,
        if (logGrowthBytes != null) 'log_growth_bytes': logGrowthBytes,
        if (windowSec != null) 'window_sec': windowSec,
        if (at != null) 'at': at!.toIso8601String(),
      };

  @override
  bool operator ==(Object other) =>
      other is RalphStreamExtension &&
      other.iter == iter &&
      other.extensionsUsed == extensionsUsed &&
      other.decision == decision &&
      other.reason == reason &&
      other.maxExtensions == maxExtensions &&
      other.newTotalLimitSec == newTotalLimitSec &&
      other.maxTotalSec == maxTotalSec &&
      other.logGrowthBytes == logGrowthBytes &&
      other.windowSec == windowSec &&
      other.at == at;

  @override
  int get hashCode => Object.hashAll(<Object?>[
        iter,
        extensionsUsed,
        decision,
        reason,
        maxExtensions,
        newTotalLimitSec,
        maxTotalSec,
        logGrowthBytes,
        windowSec,
        at,
      ]);
}

/// `event: end` — the last event on the stream.
@immutable
class RalphStreamEnd extends RalphStreamEvent {
  const RalphStreamEnd({required this.reason, this.at});

  /// duration_cap | loop_completed | loop_stopped | no_session_5min |
  /// client_disconnect | signal_TERM | done.
  final String reason;
  final DateTime? at;

  factory RalphStreamEnd.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphStreamEnd(
      reason: _strOr(m['reason'], 'unknown'),
      at: _dateTime(m['at']),
    );
  }

  @override
  String get eventType => 'end';

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
        'reason': reason,
        if (at != null) 'at': at!.toIso8601String(),
      };

  @override
  bool operator ==(Object other) =>
      other is RalphStreamEnd && other.reason == reason && other.at == at;

  @override
  int get hashCode => Object.hash(reason, at);
}

/// Catch-all for an SSE `event:` name the client doesn't model yet.
@immutable
class RalphStreamUnknown extends RalphStreamEvent {
  const RalphStreamUnknown(this.event, this.data);

  final String event;
  final Map<String, dynamic> data;

  @override
  String get eventType => event;

  @override
  Map<String, dynamic> toJson() => Map<String, dynamic>.of(data);

  @override
  bool operator ==(Object other) =>
      other is RalphStreamUnknown &&
      other.event == event &&
      mapEquals(other.data, data);

  @override
  int get hashCode => Object.hash(event, Object.hashAll(data.entries
      .map((e) => Object.hash(e.key, e.value))));
}

// ─── /queue ─────────────────────────────────────────────────────────

/// One entry of `queue.json` (PRD §5.2.1).
@immutable
class RalphQueueEntry {
  const RalphQueueEntry({
    required this.id,
    required this.prdPath,
    this.prdTitle,
    this.prdSummaryFirstLine,
    this.trackerCount,
    this.addedAt,
    this.status = 'pending',
    this.initArgs = const <String>[],
    this.position,
  });

  final String id;
  final String prdPath;
  final String? prdTitle;
  final String? prdSummaryFirstLine;
  final int? trackerCount;
  final DateTime? addedAt;
  final String status;
  final List<String> initArgs;
  final int? position;

  static RalphQueueEntry? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final id = _str(m['id']);
    if (id == null) return null;
    return RalphQueueEntry(
      id: id,
      prdPath: _strOr(m['prd_path'], ''),
      prdTitle: _str(m['prd_title']),
      prdSummaryFirstLine: _str(m['prd_summary_first_line']),
      trackerCount: _intOrNull(m['tracker_count']),
      addedAt: _dateTime(m['added_at']),
      status: _strOr(m['status'], 'pending'),
      initArgs: _stringList(m['init_args']),
      position: _intOrNull(m['position']),
    );
  }

  static List<RalphQueueEntry> listFromJson(Object? raw) => _list(raw)
      .map(RalphQueueEntry.fromJson)
      .whereType<RalphQueueEntry>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'prd_path': prdPath,
        if (prdTitle != null) 'prd_title': prdTitle,
        if (prdSummaryFirstLine != null)
          'prd_summary_first_line': prdSummaryFirstLine,
        if (trackerCount != null) 'tracker_count': trackerCount,
        if (addedAt != null) 'added_at': addedAt!.toIso8601String(),
        'status': status,
        'init_args': initArgs,
        if (position != null) 'position': position,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphQueueEntry &&
      other.id == id &&
      other.prdPath == prdPath &&
      other.prdTitle == prdTitle &&
      other.prdSummaryFirstLine == prdSummaryFirstLine &&
      other.trackerCount == trackerCount &&
      other.addedAt == addedAt &&
      other.status == status &&
      listEquals(other.initArgs, initArgs) &&
      other.position == position;

  @override
  int get hashCode => Object.hash(id, prdPath, prdTitle, prdSummaryFirstLine,
      trackerCount, addedAt, status, Object.hashAll(initArgs), position);

  @override
  String toString() => 'RalphQueueEntry($id, ${prdTitle ?? prdPath})';
}

/// Decoded `GET /api/v1/ralph/queue` response.
@immutable
class RalphQueue {
  const RalphQueue({
    required this.projectId,
    this.queueFile,
    this.version = 1,
    this.entries = const <RalphQueueEntry>[],
    this.activeLoopId,
    this.activeLoopStatus,
    this.autoAdvanceEnabled = true,
  });

  final String projectId;
  final String? queueFile;
  final int version;
  final List<RalphQueueEntry> entries;
  final String? activeLoopId;
  final String? activeLoopStatus;
  final bool autoAdvanceEnabled;

  factory RalphQueue.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphQueue(
      projectId: _strOr(m['project_id'], ''),
      queueFile: _str(m['queue_file']),
      version: _intOr(m['version'], 1),
      entries: RalphQueueEntry.listFromJson(m['entries']),
      activeLoopId: _str(m['active_loop_id']),
      activeLoopStatus: _str(m['active_loop_status']),
      autoAdvanceEnabled: _boolOr(m['auto_advance_enabled'], true),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'project_id': projectId,
        if (queueFile != null) 'queue_file': queueFile,
        'version': version,
        'entries': entries.map((e) => e.toJson()).toList(growable: false),
        'active_loop_id': activeLoopId,
        'active_loop_status': activeLoopStatus,
        'auto_advance_enabled': autoAdvanceEnabled,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphQueue &&
      other.projectId == projectId &&
      other.queueFile == queueFile &&
      other.version == version &&
      listEquals(other.entries, entries) &&
      other.activeLoopId == activeLoopId &&
      other.activeLoopStatus == activeLoopStatus &&
      other.autoAdvanceEnabled == autoAdvanceEnabled;

  @override
  int get hashCode => Object.hash(projectId, queueFile, version,
      Object.hashAll(entries), activeLoopId, activeLoopStatus,
      autoAdvanceEnabled);
}

// ─── /review ────────────────────────────────────────────────────────

/// One archived `.ralph-<slug>/` directory from `GET /review` (no
/// `archive=` parameter).
@immutable
class RalphArchive {
  const RalphArchive({
    required this.slug,
    this.completedAt,
    this.trackerDone = 0,
    this.trackerTotal = 0,
    this.branch,
  });

  final String slug;
  final DateTime? completedAt;
  final int trackerDone;
  final int trackerTotal;
  final String? branch;

  static RalphArchive? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final slug = _str(m['slug']);
    if (slug == null) return null;
    return RalphArchive(
      slug: slug,
      completedAt: _dateTime(m['completed_at']),
      trackerDone: _intOr(m['tracker_done'], 0),
      trackerTotal: _intOr(m['tracker_total'], 0),
      branch: _str(m['branch']),
    );
  }

  static List<RalphArchive> listFromJson(Object? raw) => _list(raw)
      .map(RalphArchive.fromJson)
      .whereType<RalphArchive>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'slug': slug,
        if (completedAt != null) 'completed_at': completedAt!.toIso8601String(),
        'tracker_done': trackerDone,
        'tracker_total': trackerTotal,
        if (branch != null) 'branch': branch,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphArchive &&
      other.slug == slug &&
      other.completedAt == completedAt &&
      other.trackerDone == trackerDone &&
      other.trackerTotal == trackerTotal &&
      other.branch == branch;

  @override
  int get hashCode =>
      Object.hash(slug, completedAt, trackerDone, trackerTotal, branch);

  @override
  String toString() => 'RalphArchive($slug)';
}

/// Result of [RalphApi.review] — the endpoint returns either the archive
/// list (no `archive=`) or a full progress report (with `archive=`).
sealed class RalphReviewResult {
  const RalphReviewResult();
}

/// `GET /review` with no `archive=` — the list of available archives.
class RalphReviewArchiveList extends RalphReviewResult {
  const RalphReviewArchiveList(this.projectId, this.archives);
  final String projectId;
  final List<RalphArchive> archives;
}

/// `GET /review?archive=<slug>` — a full progress report for the archive.
class RalphReviewReport extends RalphReviewResult {
  const RalphReviewReport(this.report);
  final RalphProgress report;
}

// ─── /synthesize ────────────────────────────────────────────────────

/// Result of `POST /ralph/synthesize` (PRD §6 Phase 3). The server turns a
/// plain message into a checkbox PRD and **auto-starts** a Ralph loop on the
/// originating conversation, returning the loop id + the synthesized PRD so
/// the app can show the status strip + "View PRD" without re-fetching.
///
/// The PRD is NEVER shown unprompted (PRD §3.2 step 4) — [prdMarkdown] is held
/// for an on-demand "View PRD" sheet only.
@immutable
class RalphSynthesisResult {
  const RalphSynthesisResult({
    required this.ralphProjectId,
    required this.prdMarkdown,
    this.prdTitle,
    this.askedQuestions = false,
    this.source,
    this.runnerKind,
  });

  /// The Ralph project id (== the originating conversation id) the app uses
  /// to reach the 5 Ralph screens + poll `/status`.
  final String ralphProjectId;

  /// The full synthesized PRD markdown. Shown only behind a "View PRD" tap.
  final String prdMarkdown;

  /// First-`# H1` title of the PRD, when the server could infer one.
  final String? prdTitle;

  /// True when the synthesis turn asked 1–4 clarifying questions first (the
  /// app then renders the inline question round and waits for answers before
  /// a loop runs). The server currently emits the round via the conversation
  /// event stream and keeps this `false`, but the field is honored so the
  /// flow is ready when the synthesis prompt drives the ambiguity pass.
  final bool askedQuestions;

  /// `'llm'` when the user's model produced the PRD, `'fallback'` when the
  /// server used its deterministic checkbox PRD (model unavailable / empty /
  /// no checkboxes). Surfaced for diagnostics; not user-facing.
  final String? source;

  /// The runner kind the loop was started with (default
  /// `openhands-conversation`).
  final String? runnerKind;

  factory RalphSynthesisResult.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphSynthesisResult(
      ralphProjectId:
          _strOr(m['ralph_project_id'] ?? m['conversation_id'], ''),
      prdMarkdown: _strOr(m['prd_markdown'], ''),
      prdTitle: _str(m['prd_title']),
      askedQuestions: _boolOr(m['asked_questions'], false),
      source: _str(m['source']),
      runnerKind: _str(m['runner_kind']),
    );
  }

  @override
  String toString() =>
      'RalphSynthesisResult($ralphProjectId, asked=$askedQuestions, '
      'source=$source)';
}

// ─── /prd ───────────────────────────────────────────────────────────

/// The persisted PRD for a project's loop (`GET /ralph/prd`, PRD §6 Phase 3).
/// Fetched lazily for the "View PRD" sheet — never on the cheap status poll.
@immutable
class RalphPrdDocument {
  const RalphPrdDocument({
    required this.projectId,
    required this.prdMarkdown,
    this.prdTitle,
  });

  final String projectId;
  final String prdMarkdown;
  final String? prdTitle;

  factory RalphPrdDocument.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphPrdDocument(
      projectId: _strOr(m['project_id'], ''),
      prdMarkdown: _strOr(m['prd_markdown'], ''),
      prdTitle: _str(m['prd_title']),
    );
  }

  @override
  String toString() => 'RalphPrdDocument($projectId, ${prdTitle ?? '<untitled>'})';
}

// ─── /active ────────────────────────────────────────────────────────

/// A single running loop returned by `GET /ralph/active` — the per-user
/// discovery projection that lets the phone app surface loops it did NOT
/// launch itself (Remote Autopilot Launch PRD §5 client work #1). An
/// IDE-launched loop's `projectId` is generated server-side, so the app
/// has no other way to learn it exists; this endpoint is how it
/// DISCOVERS it and merges it into the Active Runs screen.
///
/// [origin]/[ide] are `null` for a JWT/app-launched loop (which carries
/// no origin marker); for an IDE-launched loop they read e.g.
/// `origin: "ide-launch"`, `ide: "cursor"` — enough for the
/// "Launched from Cursor" badge (§3.3) without a second round-trip.
@immutable
class RalphActiveLoop {
  const RalphActiveLoop({
    required this.projectId,
    required this.loopId,
    this.origin,
    this.ide,
    this.prdTitle,
    this.status,
    this.startedAt,
  });

  /// The loop's project id (== conversation id, §3.1) — the opaque uuid
  /// the app uses to open the existing stream/progress/stop/answer
  /// screens for this loop.
  final String projectId;

  /// The loop id (e.g. `openhandapp-20260606-031234`).
  final String loopId;

  /// `"ide-launch"` for a desktop-IDE-launched loop, else `null`.
  final String? origin;

  /// The IDE label (`cursor` | `claude_code` | `opencode` | free text),
  /// or `null` when the loop was launched from the app / has no origin.
  final String? ide;

  /// First H1 of the loop's PRD, used as the tile title.
  final String? prdTitle;

  /// Raw server status string (open-ended vocabulary, see [RalphStatus]).
  final String? status;

  /// ISO-8601 start timestamp, parsed best-effort.
  final DateTime? startedAt;

  /// True when this loop was launched from a desktop IDE (so the app
  /// badges it "Launched from `<IDE>`").
  bool get isIdeLaunched => origin == 'ide-launch';

  static RalphActiveLoop? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final projectId = _str(m['project_id']);
    if (projectId == null) return null;
    return RalphActiveLoop(
      projectId: projectId,
      loopId: _strOr(m['loop_id'], ''),
      origin: _str(m['origin']),
      ide: _str(m['ide']),
      prdTitle: _str(m['prd_title']),
      status: _str(m['status']),
      startedAt: _dateTime(m['started_at']),
    );
  }

  /// Decodes the `{loops: [...]}` envelope (or a bare array) into a list,
  /// dropping any malformed rows. Never throws.
  static List<RalphActiveLoop> listFromJson(Object? raw) {
    final Object? rows = raw is Map ? raw['loops'] : raw;
    return _list(rows)
        .map(RalphActiveLoop.fromJson)
        .whereType<RalphActiveLoop>()
        .toList(growable: false);
  }

  @override
  String toString() =>
      'RalphActiveLoop($projectId, ide=${ide ?? '-'}, status=$status)';
}

// ─── /tokens ────────────────────────────────────────────────────────

/// One row of per-model/role token usage (from `GET /api/v1/ralph/tokens`).
@immutable
class RalphTokenRow {
  const RalphTokenRow({
    required this.model,
    required this.role,
    required this.calls,
    this.tokens,
    this.tokensUnknownCount = 0,
    this.walltimeSeconds = 0,
  });

  /// Model identifier (e.g. `'glm-4.6'`, `'cp/claude-sonnet-4-6'`).
  final String model;

  /// Role: `'worker'`, `'oracle'`, `'oracle_prime'`, etc.
  final String role;

  /// Number of API calls made with this model+role.
  final int calls;

  /// Total tokens consumed (null when the model is subscription-based and
  /// token counts are unknown — e.g. Anthropic via PTY bridge).
  final int? tokens;

  /// Count of API calls made with this model+role where tokens were unknown
  /// (subscription models). When present, implies some rows have null tokens.
  final int tokensUnknownCount;

  /// Total wall-clock time (seconds) spent in calls with this model+role.
  final int walltimeSeconds;

  /// True when this row's tokens are unknown (subscription model).
  bool get tokensUnknown => tokens == null;

  static RalphTokenRow? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final model = _str(m['model']);
    if (model == null) return null;
    return RalphTokenRow(
      model: model,
      role: _strOr(m['role'], ''),
      calls: _intOr(m['calls'], 0),
      tokens: _intOrNull(m['tokens']),
      tokensUnknownCount: _intOr(m['tokens_unknown_count'], 0),
      walltimeSeconds: _intOr(m['walltime_seconds'], 0),
    );
  }

  static List<RalphTokenRow> listFromJson(Object? raw) => _list(raw)
      .map(RalphTokenRow.fromJson)
      .whereType<RalphTokenRow>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'model': model,
        'role': role,
        'calls': calls,
        if (tokens != null) 'tokens': tokens,
        'tokens_unknown_count': tokensUnknownCount,
        'walltime_seconds': walltimeSeconds,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphTokenRow &&
      other.model == model &&
      other.role == role &&
      other.calls == calls &&
      other.tokens == tokens &&
      other.tokensUnknownCount == tokensUnknownCount &&
      other.walltimeSeconds == walltimeSeconds;

  @override
  int get hashCode => Object.hash(
      model, role, calls, tokens, tokensUnknownCount, walltimeSeconds);

  @override
  String toString() =>
      'RalphTokenRow($model, $role, calls=$calls, tokens=$tokens)';
}

/// Overall token usage summary (from `GET /api/v1/ralph/tokens`).
@immutable
class RalphTokenOverall {
  const RalphTokenOverall({
    required this.calls,
    this.tokens,
    this.walltimeSeconds = 0,
  });

  /// Total number of API calls across all models/roles.
  final int calls;

  /// Total tokens consumed (null when ANY row has unknown tokens, indicating
  /// subscription models are in the mix). Prefer [tokens] ?? 0 + a fallback
  /// display of "[n calls]" when null.
  final int? tokens;

  /// Total wall-clock time (seconds) across all calls.
  final int walltimeSeconds;

  /// True when this overall has null tokens (subscription models present).
  bool get tokensUnknown => tokens == null;

  factory RalphTokenOverall.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphTokenOverall(
      calls: _intOr(m['calls'], 0),
      tokens: _intOrNull(m['tokens']),
      walltimeSeconds: _intOr(m['walltime_seconds'], 0),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'calls': calls,
        if (tokens != null) 'tokens': tokens,
        'walltime_seconds': walltimeSeconds,
      };

  @override
  bool operator ==(Object other) =>
      other is RalphTokenOverall &&
      other.calls == calls &&
      other.tokens == tokens &&
      other.walltimeSeconds == walltimeSeconds;

  @override
  int get hashCode => Object.hash(calls, tokens, walltimeSeconds);

  @override
  String toString() => 'RalphTokenOverall(calls=$calls, tokens=$tokens)';
}

/// Decoded `GET /api/v1/ralph/tokens` response — token usage by model/role.
@immutable
class RalphTokenUsage {
  const RalphTokenUsage({
    required this.loopId,
    required this.overall,
    this.byModelRole = const <RalphTokenRow>[],
  });

  final String loopId;
  final RalphTokenOverall overall;
  final List<RalphTokenRow> byModelRole;

  /// Count of rows with null tokens (subscription models).
  int get tokensUnknownCount => byModelRole
      .where((row) => row.tokens == null)
      .fold<int>(0, (sum, row) => sum + row.tokensUnknownCount);

  factory RalphTokenUsage.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return RalphTokenUsage(
      loopId: _strOr(m['loop_id'], ''),
      overall: RalphTokenOverall.fromJson(m['overall']),
      byModelRole: RalphTokenRow.listFromJson(m['by_model_role']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'loop_id': loopId,
        'overall': overall.toJson(),
        'by_model_role':
            byModelRole.map((r) => r.toJson()).toList(growable: false),
      };

  @override
  bool operator ==(Object other) =>
      other is RalphTokenUsage &&
      other.loopId == loopId &&
      other.overall == overall &&
      listEquals(other.byModelRole, byModelRole);

  @override
  int get hashCode =>
      Object.hash(loopId, overall, Object.hashAll(byModelRole));

  @override
  String toString() =>
      'RalphTokenUsage($loopId, overall=${overall.calls} calls)';
}

// ─── The client ─────────────────────────────────────────────────────

/// Typed client for the server-side Ralph API. One method per REST
/// endpoint (PRD §5.2). Inject a `Dio` that already carries the auth
/// interceptor (see [ralphApiProvider]).
class RalphApi {
  RalphApi({required Dio dio}) : _dio = dio;

  final Dio _dio;

  static const String _prefix = '/api/v1/ralph';

  /// `POST /ralph/start` — kick off a loop. [prdMarkdown] is the RAW PRD
  /// text; it is base64-encoded into the request body for the caller.
  Future<RalphStartResult> start({
    required String baseUrl,
    required String projectId,
    required String prdMarkdown,
    String? branchSuffix,
    String? modelOverride,
    int? maxIter,
    String runnerKind = 'claude-tmux',
    String? stackOverride,
  }) async {
    final body = <String, dynamic>{
      'project_id': projectId,
      'prd_markdown': base64Encode(utf8.encode(prdMarkdown)),
      'branch_suffix': branchSuffix,
      'model_override': modelOverride,
      'max_iter': maxIter,
      'runner_kind': runnerKind,
      'stack_override': stackOverride,
    };
    final data = await _post('$_prefix/start', baseUrl, body);
    return RalphStartResult.fromJson(data);
  }

  /// `GET /ralph/status` — the cheap dashboard poll.
  Future<RalphStatus> status({
    required String baseUrl,
    required String projectId,
  }) async {
    final data = await _get('$_prefix/status', baseUrl,
        query: <String, dynamic>{'project_id': projectId});
    return RalphStatus.fromJson(data);
  }

  /// `GET /ralph/progress` — the rich morning-after report.
  Future<RalphProgress> progress({
    required String baseUrl,
    required String projectId,
  }) async {
    final data = await _get('$_prefix/progress', baseUrl,
        query: <String, dynamic>{'project_id': projectId});
    return RalphProgress.fromJson(data);
  }

  /// `GET /ralph/stream` — opens the SSE stream and yields decoded
  /// events. The returned future completes once the connection is open
  /// (so a 404/429 surfaces as a thrown [RalphApiException] before any
  /// event); listen to the resulting stream to consume events.
  Future<Stream<RalphStreamEvent>> stream({
    required String baseUrl,
    required String projectId,
    int durationSec = 1800,
    int intervalSec = 3,
    int lines = 80,
  }) async {
    final normalized = _normalize(baseUrl);
    try {
      final response = await _dio.get<ResponseBody>(
        '$normalized$_prefix/stream',
        queryParameters: <String, dynamic>{
          'project_id': projectId,
          'duration_sec': durationSec,
          'interval_sec': intervalSec,
          'lines': lines,
        },
        options: Options(
          responseType: ResponseType.stream,
          validateStatus: (_) => true,
          headers: <String, dynamic>{'Accept': 'text/event-stream'},
        ),
      );
      final code = response.statusCode ?? 0;
      final stream = response.data;
      if (code < 200 || code >= 300 || stream == null) {
        throw RalphApiException(
          code,
          _statusMessage(code, 'ralph stream'),
        );
      }
      return parseSseStream(stream.stream);
    } on DioException catch (e) {
      throw RalphApiException(0, _humanize(e));
    }
  }

  /// `POST /ralph/stop` — graceful stop (`.ralph/STOP`) or hard kill.
  Future<void> stop({
    required String baseUrl,
    required String projectId,
    bool graceful = true,
  }) async {
    await _post('$_prefix/stop', baseUrl, <String, dynamic>{
      'project_id': projectId,
      'graceful': graceful,
    });
  }

  /// `POST /ralph/answer` — resolve a pending question.
  Future<void> answer({
    required String baseUrl,
    required String projectId,
    required String questionId,
    required String answerMarkdown,
  }) async {
    await _post('$_prefix/answer', baseUrl, <String, dynamic>{
      'project_id': projectId,
      'question_id': questionId,
      'answer_markdown': answerMarkdown,
    });
  }

  /// `GET /ralph/queue` — list pending queued PRDs.
  Future<RalphQueue> queueList({
    required String baseUrl,
    required String projectId,
  }) async {
    final data = await _get('$_prefix/queue', baseUrl,
        query: <String, dynamic>{'project_id': projectId});
    return RalphQueue.fromJson(data);
  }

  /// `POST /ralph/queue/add` — append a PRD to the queue. [prdMarkdown]
  /// is the RAW PRD text; base64-encoded into the body for the caller.
  Future<RalphQueueEntry> queueAdd({
    required String baseUrl,
    required String projectId,
    required String prdMarkdown,
    required String prdFilename,
    List<String> initArgs = const <String>[],
  }) async {
    final data = await _post('$_prefix/queue/add', baseUrl, <String, dynamic>{
      'project_id': projectId,
      'prd_markdown': base64Encode(utf8.encode(prdMarkdown)),
      'prd_filename': prdFilename,
      'init_args': initArgs,
    });
    return RalphQueueEntry.fromJson(data) ??
        (throw const RalphApiException(200, 'Malformed queue entry response'));
  }

  /// `POST /ralph/queue/remove` — remove by 1-based position OR entry id.
  Future<RalphQueueEntry> queueRemove({
    required String baseUrl,
    required String projectId,
    required String target,
  }) async {
    final data = await _post('$_prefix/queue/remove', baseUrl, <String, dynamic>{
      'project_id': projectId,
      'target': target,
    });
    // The endpoint returns `{removed: <entry>, entries: [...]}` — accept
    // either the wrapped or the bare entry shape.
    final m = _map(data);
    final removed = m != null && m['removed'] != null ? m['removed'] : data;
    return RalphQueueEntry.fromJson(removed) ??
        (throw const RalphApiException(200, 'Malformed queue entry response'));
  }

  /// `POST /ralph/queue/clear` — empty the queue. Returns the prior
  /// pending-entry count.
  Future<int> queueClear({
    required String baseUrl,
    required String projectId,
  }) async {
    final data = await _post('$_prefix/queue/clear', baseUrl,
        <String, dynamic>{'project_id': projectId});
    return _intOr(_map(data)?['cleared'], 0);
  }

  /// `POST /ralph/queue/reorder` — persist a new order for the PENDING
  /// queue entries (PRD §4.3). [orderedIds] is the new front-to-back order
  /// of the pending entry ids; the active PRD is pinned server-side and
  /// must NOT appear in the list (the server 400s if it does). Returns the
  /// full updated queue, same shape as [queueList].
  Future<RalphQueue> queueReorder({
    required String baseUrl,
    required String projectId,
    required List<String> orderedIds,
  }) async {
    final data = await _post('$_prefix/queue/reorder', baseUrl,
        <String, dynamic>{
          'project_id': projectId,
          'ordered_ids': orderedIds,
        });
    return RalphQueue.fromJson(data);
  }

  /// `GET /ralph/review` — with [archive] omitted, returns the archive
  /// list; with [archive] set, returns that archive's progress report.
  Future<RalphReviewResult> review({
    required String baseUrl,
    required String projectId,
    String? archive,
  }) async {
    final data = await _get('$_prefix/review', baseUrl,
        query: <String, dynamic>{
          'project_id': projectId,
          'archive': ?archive,
        });
    if (archive == null) {
      final m = _map(data) ?? const <String, dynamic>{};
      return RalphReviewArchiveList(
        _strOr(m['project_id'], projectId),
        RalphArchive.listFromJson(m['archives']),
      );
    }
    return RalphReviewReport(RalphProgress.fromJson(data));
  }

  /// `POST /ralph/synthesize` — turn a plain [message] into a checkbox PRD
  /// AND auto-start a Ralph loop on [conversationId] (PRD §6 Phase 3). The
  /// server uses the caller's active LLM profile for the synthesis turn and
  /// the per-user default runner kind for the loop. Returns the loop id + the
  /// synthesized PRD (held for an on-demand "View PRD" sheet — never shown
  /// unprompted, PRD §3.2 step 4).
  Future<RalphSynthesisResult> synthesize({
    required String baseUrl,
    required String message,
    required String conversationId,
    String? selectedRepository,
  }) async {
    final data = await _post('$_prefix/synthesize', baseUrl, <String, dynamic>{
      'message': message,
      'conversation_id': conversationId,
      'selected_repository': ?selectedRepository,
    });
    return RalphSynthesisResult.fromJson(data);
  }

  /// `GET /ralph/prd` — fetch the persisted PRD markdown for the "View PRD"
  /// sheet. A 404 surfaces as a [RalphApiException] when no PRD has been
  /// persisted for the project yet.
  Future<RalphPrdDocument> prd({
    required String baseUrl,
    required String projectId,
  }) async {
    final data = await _get('$_prefix/prd', baseUrl,
        query: <String, dynamic>{'project_id': projectId});
    return RalphPrdDocument.fromJson(data);
  }

  /// `GET /ralph/active` — the caller's currently-running loops. A
  /// read-only, per-user projection (Remote Autopilot Launch PRD §5.1)
  /// the Active Runs screen uses to DISCOVER loops it did not launch
  /// itself (IDE-launched loops carry a server-generated id), and to read
  /// each loop's `origin`/`ide` for the "Launched from `<IDE>`" badge.
  Future<List<RalphActiveLoop>> active({required String baseUrl}) async {
    final data = await _get('$_prefix/active', baseUrl);
    return RalphActiveLoop.listFromJson(data);
  }

  /// `GET /ralph/tokens` — token usage by model/role (worker/oracle/oracle_prime).
  /// Per-user scoped. Returns overall totals + per-model/role rows. Tokens may
  /// be null for subscription models (e.g. Anthropic via PTY bridge); fallback
  /// to calls + walltime as the "who did the work" signal when tokens are unknown.
  Future<RalphTokenUsage> tokens({
    required String baseUrl,
    required String projectId,
  }) async {
    final data = await _get('$_prefix/tokens', baseUrl,
        query: <String, dynamic>{'project_id': projectId});
    return RalphTokenUsage.fromJson(data);
  }

  // ── SSE parsing ───────────────────────────────────────────────────

  /// Parses a raw byte stream of `text/event-stream` frames into decoded
  /// [RalphStreamEvent]s. Each frame is `event: <type>` + one or more
  /// `data:` lines, terminated by a blank line. `data: [DONE]` decodes
  /// to a [RalphStreamEnd]. Exposed (and `static`) so it can be unit
  /// tested against a synthetic byte stream without a live server.
  static Stream<RalphStreamEvent> parseSseStream(
      Stream<List<int>> byteStream) async* {
    // `.cast` normalises the element type — Dio hands us a
    // `Stream<Uint8List>`, which `utf8.decoder` won't bind to directly.
    final lines = byteStream
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    String? event;
    final dataBuf = StringBuffer();

    RalphStreamEvent? flush() {
      if (dataBuf.isEmpty) {
        event = null;
        return null;
      }
      final dataStr = dataBuf.toString();
      dataBuf.clear();
      final ev = event ?? 'message';
      event = null;
      if (dataStr.trim() == '[DONE]') {
        return const RalphStreamEnd(reason: 'done');
      }
      Object? parsed;
      try {
        parsed = jsonDecode(dataStr);
      } catch (_) {
        return null;
      }
      return RalphStreamEvent.fromSse(ev, parsed);
    }

    await for (final line in lines) {
      if (line.isEmpty) {
        final ev = flush();
        if (ev != null) yield ev;
        continue;
      }
      if (line.startsWith(':')) continue; // SSE comment / keep-alive.
      if (line.startsWith('event:')) {
        event = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        if (dataBuf.isNotEmpty) dataBuf.write('\n');
        dataBuf.write(line.substring(5).trimLeft());
      }
    }
    final tail = flush();
    if (tail != null) yield tail;
  }

  // ── HTTP plumbing ─────────────────────────────────────────────────

  Future<Object?> _get(String path, String baseUrl,
      {Map<String, dynamic>? query}) async {
    final normalized = _normalize(baseUrl);
    try {
      final response = await _dio.get<dynamic>(
        '$normalized$path',
        queryParameters: query,
        options: _jsonOptions(),
      );
      return _unwrap(response, path);
    } on DioException catch (e) {
      throw RalphApiException(0, _humanize(e));
    }
  }

  Future<Object?> _post(
      String path, String baseUrl, Map<String, dynamic> body) async {
    final normalized = _normalize(baseUrl);
    try {
      final response = await _dio.post<dynamic>(
        '$normalized$path',
        data: body,
        options: _jsonOptions(),
      );
      return _unwrap(response, path);
    } on DioException catch (e) {
      throw RalphApiException(0, _humanize(e));
    }
  }

  static Options _jsonOptions() => Options(
        validateStatus: (_) => true,
        sendTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 30),
      );

  /// Returns the decoded body on 2xx, else throws a [RalphApiException]
  /// carrying the server's `reason`/`detail` when present.
  static Object? _unwrap(Response<dynamic> response, String path) {
    final code = response.statusCode ?? 0;
    if (code >= 200 && code < 300) return response.data;
    final body = _map(response.data);
    final reason = _str(body?['reason']);
    final detail = _str(body?['detail']) ?? _str(body?['message']);
    throw RalphApiException(
      code,
      detail ?? _statusMessage(code, path),
      reason: reason,
    );
  }

  static String _statusMessage(int code, String path) {
    switch (code) {
      case 0:
        return 'Could not reach the Autopilot server.';
      case 403:
        return 'You do not have permission for this Autopilot action.';
      case 404:
        return 'No Autopilot loop found for this project.';
      case 409:
        return 'An Autopilot loop is already running for this project.';
      case 422:
        return 'The PRD has no extractable task checkboxes.';
      case 429:
        return 'An Autopilot stream is already open for this project.';
      default:
        return 'Autopilot server replied with HTTP $code.';
    }
  }

  static String _normalize(String baseUrl) {
    final n = ApiClient.normalizeBaseUrl(baseUrl);
    if (n == null) {
      throw const RalphApiException(0, 'Server URL is not configured.');
    }
    return n;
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
/// so every Ralph request carries the active account's JWT.
final ralphApiProvider = Provider<RalphApi>((ref) {
  return RalphApi(dio: ref.watch(authenticatedDioProvider));
});
