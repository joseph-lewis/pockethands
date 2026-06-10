// Thin client for `POST /api/v1/app-conversations/stream-start`
// (PRD §4.2 — the streaming variant of `/app-conversations`).
//
// The endpoint is auth-gated: the auth interceptor attaches the active
// account's JWT and OpenHands scopes the resulting conversation (and
// the sandbox container it boots) to that user (PRD §3.6, §5.3).
//
// The response is line-delimited JSON: each `\n`-terminated chunk is
// parsed via [StartTaskUpdate.fromJson]. We expose the parsed updates
// as a broadcast `Stream<StartTaskUpdate>` so the screen can both
// render them as a progress list AND watch for the terminal
// `conversation_id` to navigate.
//
// Deliberate scope cuts (NOT in this task per the tracker line — they
// belong to later M4/M5/M7 items):
//   - Composer / `/send-message`: the next tracker line.
//   - Optimistic user bubble reconciliation: M4 sibling line.
//   - WebSocket upgrade to the agent_server: PRD §4.3 Option B, v2.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import 'app_conversation_start_task.dart';

/// Outcome of [NewAppConversationService.start]. Mirrors the typed
/// result pattern used by the other services in this codebase so the
/// screen can branch on auth-expired vs network error vs success
/// without inspecting [DioException].
sealed class StartConversationResult {
  const StartConversationResult();
}

/// The stream-start call returned a stream of updates. Subscribers
/// should consume [updates] until it closes; the final update with a
/// non-empty `conversationId` is the signal to navigate to the
/// ChatScreen. The [done] future resolves when the stream closes
/// (success OR error).
class StartConversationStreaming extends StartConversationResult {
  StartConversationStreaming({
    required this.updates,
    required this.done,
    required this.cancel,
  });

  /// Broadcast stream of parsed updates.
  final Stream<StartTaskUpdate> updates;

  /// Resolves when the underlying HTTP stream closes. The value is
  /// the very last update seen (or null when the stream closed with
  /// no updates at all).
  final Future<StartTaskUpdate?> done;

  /// Cancel the in-flight request. Safe to call multiple times.
  final void Function() cancel;
}

class StartConversationUnauthorized extends StartConversationResult {
  const StartConversationUnauthorized();
}

class StartConversationError extends StartConversationResult {
  const StartConversationError(
    this.message, {
    this.statusCode,
    this.retryable = false,
  });

  final String message;

  /// HTTP status code when the failure was an HTTP response (null for
  /// pre-flight / transport errors). Lets the caller distinguish a
  /// deterministic 4xx (e.g. 422 — retrying won't help) from a transient
  /// 5xx (worth retrying while the sandbox host warms up).
  final int? statusCode;

  /// True when re-issuing the same request has a reasonable chance of
  /// succeeding — transient transport errors (timeouts, connection
  /// resets) and 5xx server errors. Deterministic failures (4xx,
  /// validation 422) are NOT retryable.
  final bool retryable;
}

/// Body of the `POST /app-conversations/stream-start` request
/// (PRD §4.2 — only the fields this iteration sends).
@immutable
class StartConversationRequest {
  const StartConversationRequest({
    this.selectedRepository,
    this.conversationId,
    this.selectedBranch,
    this.gitProvider = 'github',
    this.initialMessage,
    this.llmModel,
    this.systemMessageSuffix,
  });

  /// Client-generated conversation UUID (lowercase 32-hex, no dashes is
  /// also accepted by the server). When supplied, the server's
  /// `AppConversationStartRequest.conversation_id` honours it instead of
  /// minting its own (verified: `live_status_app_conversation_service.py`
  /// `conversation_id = request.conversation_id or uuid4()`). This is what
  /// lets the new-chat flow open the real ChatScreen IMMEDIATELY — the
  /// client knows the id up-front and warms the sandbox in the background
  /// (Issue 8 "warm up while typing") rather than blocking on a progress
  /// page. Optional: omit it and the server mints one (legacy behaviour).
  final String? conversationId;

  /// `owner/repo` — the repo to clone into the sandbox. Optional: omit it
  /// (null) to start a LOCAL-FIRST chat with NO repo (PRD §2.6 / deliverable
  /// 6) — the sandbox boots empty and a real `git init` is done afterwards via
  /// `POST /api/v1/git/local-init`. When non-null the sandbox clones it as
  /// before.
  final String? selectedRepository;

  /// Branch to check out after clone. Optional — server defaults to
  /// the repo's default branch when omitted.
  final String? selectedBranch;

  /// Git provider name. Always `"github"` today (PRD §3.6 / §4.6).
  final String gitProvider;

  /// First user message — sent to the agent as soon as the sandbox is
  /// ready. Optional: a chat can start blank and the user can type the
  /// first message later via the composer.
  final String? initialMessage;

  /// LLM profile name. Optional — server falls back to the user's
  /// active profile (PRD §4.1).
  final String? llmModel;

  /// Per-conversation system-prompt suffix (PRD §4.2). Optional.
  final String? systemMessageSuffix;

  Map<String, Object> toJson() {
    final out = <String, Object>{
      'git_provider': gitProvider,
    };
    // Omit `selected_repository` entirely for a local-first (no-repo) start so
    // the server boots an empty sandbox instead of trying to clone (PRD §2.6).
    final repo = selectedRepository?.trim();
    if (repo != null && repo.isNotEmpty) out['selected_repository'] = repo;
    final cid = conversationId?.trim();
    if (cid != null && cid.isNotEmpty) out['conversation_id'] = cid;
    final b = selectedBranch?.trim();
    if (b != null && b.isNotEmpty) out['selected_branch'] = b;
    final m = initialMessage?.trim();
    if (m != null && m.isNotEmpty) {
      // The server's `AppConversationStartRequest.initial_message` is a
      // `SendMessageRequest` object — NOT a bare string. Sending a plain
      // string gets rejected by Pydantic with HTTP 422. Shape it as the
      // SDK expects: a user-role message whose content is a single text
      // block, with `run: true` so the agent starts processing it as
      // soon as the sandbox is ready.
      //   { role, content: [ { type: "text", text } ], run }
      out['initial_message'] = <String, Object>{
        'role': 'user',
        'content': <Object>[
          <String, Object>{'type': 'text', 'text': m},
        ],
        'run': true,
      };
    }
    final llm = llmModel?.trim();
    if (llm != null && llm.isNotEmpty) out['llm_model'] = llm;
    final sys = systemMessageSuffix?.trim();
    if (sys != null && sys.isNotEmpty) out['system_message_suffix'] = sys;
    return out;
  }
}

class NewAppConversationService {
  NewAppConversationService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  // Pre-compiled once (not per stream line) — these run in the streaming hot
  // path for every progress/heartbeat frame.
  static final RegExp _arrayFrameLead = RegExp(r'^[\[,]\s*');
  static final RegExp _arrayFrameTrail = RegExp(r'\s*[,\]]$');

  /// Strip the JSON-*array* framing the OpenHands stream-start endpoint
  /// emits. The endpoint streams an array item-by-item: it yields `[`, then
  /// each task's `model_dump_json()` joined by `,`, then `]`. Once split on
  /// newlines, a single element therefore arrives as one of: `[`, `{obj}`,
  /// `{obj},`, `,{obj}`, `{obj}]`, or `]`. We remove a single leading `[`/`,`
  /// and a single trailing `,`/`]` so each object decodes cleanly.
  ///
  /// WITHOUT this, every object line carries a trailing comma, `jsonDecode`
  /// throws, the line is skipped, the terminal READY frame is never parsed,
  /// and the stream "closes" with no terminal update — surfacing to the user
  /// as "Server closed the stream before the sandbox was ready" even though
  /// the server reached READY. (Diagnosed 2026-06-01 from on-device logs that
  /// showed 15 events received but "Last status: none".)
  static String _stripArrayFraming(String payload) => payload
      .replaceFirst(_arrayFrameLead, '')
      .replaceFirst(_arrayFrameTrail, '')
      .trim();

  /// Fire `POST /api/v1/app-conversations/stream-start`. Returns
  /// immediately with a [StartConversationStreaming] result whose
  /// [updates] stream emits each parsed line as it arrives — or one
  /// of the failure result types when the request can't even be
  /// dispatched.
  ///
  /// [baseUrl] is the OpenHands server URL (no trailing slash — see
  /// [ApiClient.normalizeBaseUrl]).
  Future<StartConversationResult> start({
    required String baseUrl,
    required StartConversationRequest request,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const StartConversationError('Server URL is not configured.');
    }
    // A null/empty repository is VALID: it's a local-first (no-repo) start
    // (PRD §2.6) — the sandbox boots empty and is `git init`-ed afterwards.
    final url = '$normalized/api/v1/app-conversations/stream-start';
    final cancelToken = CancelToken();
    // PRD §5/T4 log #1 — before the POST. Makes the request shape visible
    // in `flutter run` / `adb logcat` so a silent-close repro can be tied
    // to the exact repo + message length that triggered it.
    debugPrint('[NewAppConversationService] POST stream-start '
        'repo=${request.selectedRepository ?? "(local-first/no-repo)"} '
        'conv_id=${request.conversationId ?? "(server-minted)"} '
        'msg_len=${request.initialMessage?.length ?? 0}');
    try {
      final response = await _dio.post<ResponseBody>(
        url,
        data: request.toJson(),
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          contentType: 'application/json',
          // Inspect the status code ourselves so 401/403 maps cleanly
          // to `Unauthorized`.
          validateStatus: (_) => true,
          // Sandbox boots routinely take 30–60s — make sure the
          // receive timeout doesn't decapitate the stream.
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(minutes: 5),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401 || code == 403) {
        cancelToken.cancel();
        return const StartConversationUnauthorized();
      }
      if (code < 200 || code >= 300) {
        cancelToken.cancel();
        // 5xx (and 408/429) are transient — the sandbox host may still be
        // warming up or briefly overloaded — so the caller can retry. A
        // 4xx like 422 is a deterministic rejection of THIS request body;
        // retrying it verbatim will just fail again.
        final retryable = code >= 500 || code == 408 || code == 429;
        return StartConversationError(
          'Server replied with HTTP $code.',
          statusCode: code,
          retryable: retryable,
        );
      }
      final body = response.data;
      if (body == null) {
        return const StartConversationError('Server returned an empty body.');
      }
      final controller = StreamController<StartTaskUpdate>.broadcast();
      final doneCompleter = Completer<StartTaskUpdate?>();
      StartTaskUpdate? last;
      // Count of non-blank SSE lines seen — surfaced in the close log so a
      // zero-event silent close (PRD §2) is obvious from the client side.
      var eventCount = 0;
      late StreamSubscription<String> sub;
      // `body.stream` is `Stream<Uint8List>`; `utf8.decoder.bind` accepts
      // it via `Stream<List<int>>`. We use `bind` rather than
      // `.transform(utf8.decoder)` because the latter mis-resolves the
      // type parameter on `Converter.transform` in Dart 3.x.
      final lines = const LineSplitter()
          .bind(utf8.decoder.bind(body.stream.cast<List<int>>()));
      sub = lines.listen(
        (line) {
          final trimmed = line.trim();
          if (trimmed.isEmpty) return;
          eventCount++;
          // PRD §5/T4 log #2 — every SSE event, truncated to 200 chars so
          // we see SOME content without flooding the log.
          debugPrint('[NewAppConversationService] SSE event: '
              '${trimmed.substring(0, min(200, trimmed.length))}');
          // Tolerate SSE-style "data: " prefixes in case a future
          // server flavour decides to switch transports. Strip the
          // prefix; anything else is treated as raw NDJSON.
          var payload = trimmed.startsWith('data:')
              ? trimmed.substring(5).trim()
              : trimmed;
          // Strip the OpenHands JSON-array stream framing (see
          // [_stripArrayFraming]). A bare `[` / `]` / `,` line normalises to
          // empty and is dropped here; anything left should be a single
          // JSON object.
          payload = _stripArrayFraming(payload);
          if (payload.isEmpty) return;
          Object? decoded;
          try {
            decoded = jsonDecode(payload);
          } catch (e) {
            // A line that survived framing-strip but still won't decode is
            // NOT silently swallowed: log it so a future wire-format change
            // is visible in client logs instead of manifesting as the
            // 2026-06-01 "Last status: none" silent close.
            debugPrint('[NewAppConversationService] Dropping undecodable '
                'stream line (${e.runtimeType}): '
                '${payload.substring(0, min(120, payload.length))}');
            return;
          }
          final update = StartTaskUpdate.fromJson(decoded);
          if (update == null) {
            debugPrint('[NewAppConversationService] Dropping stream frame '
                'that parsed but is not a recognised update: '
                '${payload.substring(0, min(120, payload.length))}');
            return;
          }
          last = update;
          if (!controller.isClosed) controller.add(update);
        },
        onError: (Object e, StackTrace st) {
          // PRD §5/T4 log #4 — stream transport error.
          debugPrint('[NewAppConversationService] Stream error: ${e.toString()}');
          if (!controller.isClosed) {
            controller.addError(e, st);
          }
        },
        onDone: () async {
          // PRD §5/T4 log #3 — stream close. A zero-event close here is the
          // "Server closed the stream before the sandbox was ready" case.
          debugPrint('[NewAppConversationService] Stream closed. '
              'Events received: $eventCount, '
              'Last status: ${last?.status.name ?? "none"}');
          await controller.close();
          if (!doneCompleter.isCompleted) doneCompleter.complete(last);
        },
        cancelOnError: false,
      );
      return StartConversationStreaming(
        updates: controller.stream,
        done: doneCompleter.future,
        cancel: () {
          sub.cancel();
          if (!cancelToken.isCancelled) cancelToken.cancel();
          if (!controller.isClosed) controller.close();
          if (!doneCompleter.isCompleted) doneCompleter.complete(last);
        },
      );
    } on DioException catch (e) {
      if (!cancelToken.isCancelled) cancelToken.cancel();
      if (CancelToken.isCancel(e)) {
        // A user-initiated cancel is not a retryable failure.
        return const StartConversationError('Start cancelled.');
      }
      return StartConversationError(_humanize(e), retryable: _isRetryable(e));
    } catch (e) {
      if (!cancelToken.isCancelled) cancelToken.cancel();
      // Unknown pre-flight errors are treated as transient — a retry is
      // cheap and the most common cause is a flaky connection.
      return StartConversationError(e.toString(), retryable: true);
    }
  }

  /// Transport-level errors that are worth retrying: timeouts and
  /// connection drops (Tailscale hiccup, sandbox host still booting, a
  /// proxy that closed the connection mid-stream). A bad TLS cert or a
  /// deterministic bad response is NOT retryable.
  static bool _isRetryable(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        return true;
      case DioExceptionType.badCertificate:
      case DioExceptionType.cancel:
        return false;
      case DioExceptionType.badResponse:
        final code = e.response?.statusCode ?? 0;
        return code >= 500 || code == 408 || code == 429;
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
        return 'Start cancelled.';
      case DioExceptionType.badResponse:
        return 'Server returned an unexpected response.';
      case DioExceptionType.unknown:
        return e.message ?? 'Unknown network error.';
    }
  }
}

/// Riverpod-injectable singleton — built on top of
/// [authenticatedDioProvider] so requests automatically carry the
/// active account's JWT.
final newAppConversationServiceProvider =
    Provider<NewAppConversationService>((ref) {
  return NewAppConversationService(dio: ref.watch(authenticatedDioProvider));
});
