// Value types for the response of `POST /app-conversations/stream-start`
// (PRD §4.2 "Conversations").
//
// The stream-start endpoint exists specifically so the phone can show
// "Waiting for sandbox… Cloning repo… Ready" while the server boots a
// new Docker sandbox (PRD §4.2 cell for `/app-conversations/stream-start`).
// The response is a JSON array streamed item-by-item; each element is an
// OpenHands `AppConversationStartTask` serialised via `model_dump_json()`,
// so a single progress update looks like:
//
//   {"id":"<task-id>","status":"WORKING", ...}
//   {"id":"<task-id>","status":"WAITING_FOR_SANDBOX", ...}
//   {"id":"<task-id>","status":"READY","app_conversation_id":"<conv-id>", ...}
//
// (The array framing — `[`, `,`, `]` — arrives as its own non-JSON lines,
// which the line-by-line parser harmlessly skips.)
//
// To stay tolerant we accept:
//   - `status` / `state` / `stage` strings — folded to a small enum
//     so the progress UI can render a coloured pill. The server uses
//     UPPER_SNAKE values (READY, WAITING_FOR_SANDBOX, …).
//   - `message` / `detail` / `progress` / `step` strings — free-form,
//     shown verbatim under the pill.
//   - `app_conversation_id` (the canonical conversation id, populated only
//     once the task reaches READY) — also tolerating `appConversationId` /
//     `conversation_id` / `conversationId` for forward-compat. **`id` is the
//     TASK id, NOT the conversation id**, and is deliberately NOT accepted
//     as a conversation-id fallback — doing so was the 2026-06-01 bug that
//     made every new chat fail with "Server closed the stream before the
//     sandbox was ready". The screen uses the conversation id to push
//     `/conversations/<id>`.
//   - `error` / `error_message` — signals a failed start (sandbox
//     boot failed, image pull failed, allow-list rejection, etc.).
//
// Unknown JSON keys are silently ignored.

import 'package:flutter/foundation.dart';

/// Coarse-grained progress kind. Mirrors the textual statuses the
/// server emits today, but is intentionally lossy — anything we don't
/// recognise lands in [unknown] so the UI never crashes on a new
/// server status value.
enum StartTaskStatus {
  /// The very first update — the request was accepted, no sandbox
  /// work has started yet. Default when the server omits `status`.
  pending,

  /// Sandbox container is being launched.
  starting,

  /// Cloning the selected repository into the sandbox.
  cloning,

  /// Sandbox boot finished and the conversation is ready to use —
  /// the screen should now navigate to `/conversations/<id>`.
  ready,

  /// Sandbox boot failed. Caller should surface [StartTaskUpdate.error].
  error,

  /// Server emitted something we don't recognise. Treated as
  /// "still working" by the UI.
  unknown,
}

@immutable
class StartTaskUpdate {
  const StartTaskUpdate({
    required this.status,
    this.message,
    this.conversationId,
    this.error,
  });

  /// Folded status — see [StartTaskStatus].
  final StartTaskStatus status;

  /// Optional free-form description shown to the user. May be null when
  /// the server emits a bare `{"status":"ready", "conversation_id":...}`.
  final String? message;

  /// Final conversation id — non-null on the `ready` update.
  final String? conversationId;

  /// Server-reported error message — non-null on the `error` update.
  final String? error;

  /// True when this update signals the sandbox is ready and we have a
  /// conversation id we can navigate to.
  bool get isTerminal =>
      status == StartTaskStatus.ready && (conversationId?.isNotEmpty ?? false);

  /// True when this update signals the start task failed.
  bool get isFailed =>
      status == StartTaskStatus.error || (error?.isNotEmpty ?? false);

  /// Decode a single progress update from a JSON map. Returns `null`
  /// when the input isn't a map at all — we drop blank lines and
  /// non-object payloads rather than crash.
  static StartTaskUpdate? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final rawStatus = raw['status'] ?? raw['state'] ?? raw['stage'];
    final message = _stringOrNull(
      raw['message'] ??
          raw['detail'] ??
          raw['progress'] ??
          raw['step'],
    );
    // The server (OpenHands `AppConversationStartTask.model_dump_json()`)
    // carries the real conversation id in `app_conversation_id` (populated
    // only once the task reaches READY). `id` is the *task* id (task-…),
    // NOT the conversation id, so it must NOT be used as a fallback or we
    // navigate to a non-existent conversation. We still tolerate the
    // generic `conversation_id`/`conversationId` shapes for forward-compat.
    final conversationId = _stringOrNull(
      raw['app_conversation_id'] ??
          raw['appConversationId'] ??
          raw['conversation_id'] ??
          raw['conversationId'],
    );
    final error = _stringOrNull(
      raw['error'] ?? raw['error_message'] ?? raw['errorMessage'],
    );
    // If the only meaningful content is an error string with no
    // status, fold to `error`.
    StartTaskStatus status;
    if (rawStatus is String) {
      status = _statusFromString(rawStatus);
    } else if (error != null) {
      status = StartTaskStatus.error;
    } else if (conversationId != null) {
      // Servers sometimes flush a bare `{"conversation_id": "..."}` as
      // the final update without restating the status — treat it as
      // ready so the screen knows to advance.
      status = StartTaskStatus.ready;
    } else {
      status = StartTaskStatus.pending;
    }
    return StartTaskUpdate(
      status: status,
      message: message,
      conversationId: conversationId,
      error: error,
    );
  }

  static StartTaskStatus _statusFromString(String raw) {
    switch (raw.toLowerCase().replaceAll('-', '_')) {
      case 'pending':
      case 'queued':
      case 'accepted':
      case 'waiting':
        return StartTaskStatus.pending;
      case 'starting':
      case 'initializing':
      case 'booting':
      case 'sandbox_starting':
      case 'preparing':
      // OpenHands AppConversationStartTaskStatus values (UPPER_SNAKE on the
      // wire, lower-cased + de-hyphen/underscore-normalised here):
      case 'working':
      case 'waiting_for_sandbox':
        return StartTaskStatus.starting;
      case 'cloning':
      case 'cloning_repo':
      case 'cloning_repository':
      case 'fetching':
      case 'preparing_repository':
      case 'running_setup_script':
      case 'setting_up_git_hooks':
      case 'importing_agent_config':
      case 'setting_up_skills':
      case 'starting_conversation':
        return StartTaskStatus.cloning;
      case 'ready':
      case 'completed':
      case 'running':
      case 'success':
      case 'started':
        return StartTaskStatus.ready;
      case 'error':
      case 'errored':
      case 'failed':
      case 'failure':
        return StartTaskStatus.error;
      default:
        return StartTaskStatus.unknown;
    }
  }

  static String? _stringOrNull(Object? raw) {
    if (raw is String && raw.trim().isNotEmpty) return raw;
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is StartTaskUpdate &&
      other.status == status &&
      other.message == message &&
      other.conversationId == conversationId &&
      other.error == error;

  @override
  int get hashCode => Object.hash(status, message, conversationId, error);

  @override
  String toString() =>
      'StartTaskUpdate($status${conversationId != null ? ', id=$conversationId' : ''}${error != null ? ', error=$error' : ''})';
}

/// Human-readable label for the status pill on the progress UI.
String startTaskStatusLabel(StartTaskStatus s) {
  switch (s) {
    case StartTaskStatus.pending:
      return 'Queued';
    case StartTaskStatus.starting:
      return 'Booting sandbox';
    case StartTaskStatus.cloning:
      return 'Cloning repo';
    case StartTaskStatus.ready:
      return 'Ready';
    case StartTaskStatus.error:
      return 'Failed';
    case StartTaskStatus.unknown:
      return 'Working';
  }
}
