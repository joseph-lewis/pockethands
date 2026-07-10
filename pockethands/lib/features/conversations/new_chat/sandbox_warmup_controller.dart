// SandboxWarmupController — background sandbox warmup for the optimistic
// new-chat flow (Issue 8 "warm up while typing", batch 2026-06-04).
//
// The old new-chat flow blocked on a full-screen progress page until the
// sandbox reported READY, then navigated to the chat. The new flow generates
// the conversation UUID *client-side* (the server honours a supplied
// `conversation_id` — verified in `live_status_app_conversation_service.py`:
// `conversation_id = request.conversation_id or uuid4()`), opens the REAL
// ChatScreen immediately, and warms the sandbox in the BACKGROUND via this
// controller. The composer is usable right away (type / voice / attach); the
// first send is held until [SandboxWarmupPhase.ready] and then flushed.
//
// Why a dedicated controller (not the existing NewChatController):
//   - NewChatController owns a 4-phase *screen* state machine (idle → form →
//     progress → ready/error) that drives a whole Scaffold. The optimistic
//     flow doesn't have a progress screen — it only needs the warmup *signal*
//     surfaced as an inline pill over the live chat. Keeping that signal in a
//     small family-keyed StateNotifier (keyed by the pre-generated id) lets
//     ChatScreen read it without pulling in the form/progress widgets.
//   - It reuses the exact same `newAppConversationServiceProvider` +
//     `StartConversationRequest` (now carrying `conversationId`) so the wire
//     contract and retry-on-transient behaviour stay single-sourced.

import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/diagnostics/perf_log.dart';
import '../../../core/server/server_config.dart';
import 'app_conversation_start_task.dart';
import 'new_app_conversation_service.dart';

/// Generate a RFC-4122 v4 UUID (8-4-4-4-12 lowercase hex) using a
/// cryptographically-secure RNG — no `uuid` package dependency needed. Used to
/// pre-mint the conversation id client-side so the optimistic new-chat flow can
/// open the real ChatScreen before the server has finished booting the sandbox
/// (the server honours a supplied `conversation_id`). Falls back to a non-secure
/// RNG only if the platform has no secure source (never on mobile).
String generateConversationUuidV4() {
  final Random rng;
  try {
    rng = Random.secure();
  } catch (_) {
    return _formatV4(Random());
  }
  return _formatV4(rng);
}

String _formatV4(Random rng) {
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  // Set version (4) and variant (RFC 4122) bits.
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  String hex(int b) => b.toRadixString(16).padLeft(2, '0');
  final h = bytes.map(hex).toList();
  return '${h[0]}${h[1]}${h[2]}${h[3]}-${h[4]}${h[5]}-${h[6]}${h[7]}-'
      '${h[8]}${h[9]}-${h[10]}${h[11]}${h[12]}${h[13]}${h[14]}${h[15]}';
}

/// Coarse warmup phase surfaced to the chat UI.
enum SandboxWarmupPhase {
  /// Stream-start POSTed; sandbox booting / cloning / starting conversation.
  warming,

  /// Sandbox reported READY — the conversation is live, sends go through.
  ready,

  /// Warmup failed terminally (auth, 4xx, or retries exhausted). The chat is
  /// still openable but a send will fail until the user retries.
  failed,
}

/// Immutable warmup state for one (pre-generated) conversation id.
class SandboxWarmupState {
  const SandboxWarmupState({
    required this.phase,
    this.latestMessage,
    this.errorMessage,
    this.unauthorized = false,
  });

  const SandboxWarmupState.initial()
      : phase = SandboxWarmupPhase.warming,
        latestMessage = null,
        errorMessage = null,
        unauthorized = false;

  final SandboxWarmupPhase phase;

  /// Human-readable latest progress line ("Booting sandbox", "Cloning repo",
  /// …) for the inline warming pill. Null before the first update.
  final String? latestMessage;

  /// Terminal error copy when [phase] is [SandboxWarmupPhase.failed].
  final String? errorMessage;

  /// True when warmup failed because the session is unauthorized — the chat
  /// screen's own auth handling takes over (router bounces to onboarding).
  final bool unauthorized;

  bool get isReady => phase == SandboxWarmupPhase.ready;
  bool get isWarming => phase == SandboxWarmupPhase.warming;
  bool get isFailed => phase == SandboxWarmupPhase.failed;

  SandboxWarmupState copyWith({
    SandboxWarmupPhase? phase,
    String? latestMessage,
    String? errorMessage,
    bool? unauthorized,
  }) {
    return SandboxWarmupState(
      phase: phase ?? this.phase,
      latestMessage: latestMessage ?? this.latestMessage,
      errorMessage: errorMessage ?? this.errorMessage,
      unauthorized: unauthorized ?? this.unauthorized,
    );
  }
}

/// Drives one background warmup. Family-keyed by the pre-generated
/// conversation id so the chat screen can read the matching warmup state.
class SandboxWarmupController extends StateNotifier<SandboxWarmupState> {
  SandboxWarmupController({
    required Ref ref,
    int maxAttempts = 4,
    List<Duration> backoff = const <Duration>[
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
    ],
  })  : _ref = ref,
        _maxAttempts = maxAttempts,
        _backoff = backoff,
        super(const SandboxWarmupState.initial());

  final Ref _ref;
  final int _maxAttempts;
  final List<Duration> _backoff;

  StreamSubscription<StartTaskUpdate>? _sub;
  void Function()? _cancelCurrent;
  bool _abandoned = false;
  bool _started = false;

  /// The pending retry-backoff timer (set in [_handleFailure] between a
  /// transient failure and the next [_attempt]). Held as a field so
  /// [dispose] can cancel it — otherwise the delayed retry outlives the
  /// widget tree and trips flutter_test's "A Timer is still pending even
  /// after the widget tree was disposed" invariant (seen in
  /// `project_detail_screen_test.dart`'s FAB-path test, where the fake
  /// adapter's empty stream closes → transient retry → 2s timer leaks).
  Timer? _retryTimer;

  /// Timing span for the whole warmup (POST → READY/failed). Opened in
  /// [warmUp], closed on the first terminal transition. Null until warmup
  /// starts (and after it ends) so we never double-close.
  PerfSpan? _warmupSpan;

  /// True once [warmUp] (or [retry]) has actually fired for this id. The default
  /// state of a freshly-read family provider is `warming`, which is
  /// INDISTINGUISHABLE from "a real warmup is in-flight" by phase alone — so the
  /// composer's first-send gate (Continue-in-GoCode race, 2026-06-18) reads this
  /// to tell "a sandbox boot is genuinely underway, wait for it" apart from "no
  /// warmup was ever kicked for this id, don't block the send". Reset to false
  /// by [retry] so a re-warm re-arms the gate.
  bool get started => _started;

  /// Kick off the background warmup exactly once for this id. Calling again
  /// is a no-op (the chat screen rebuilds; we must not re-POST).
  void warmUp({
    required String conversationId,
    String? selectedRepository,
    required String gitProvider,
    String? selectedBranch,
    String? initialMessage,
    String? llmModel,
  }) {
    if (_started) return;
    _started = true;
    _abandoned = false;
    // Time the full container warmup (POST stream-start → READY). This is one
    // of the biggest contributors to "why is the first send slow?".
    _warmupSpan = PerfLog.start('sandbox.warmup', fields: {
      'conv': _shortId(conversationId),
      'repo': (selectedRepository?.trim().isEmpty ?? true)
          ? 'local-first'
          : 'repo',
    });
    final request = StartConversationRequest(
      conversationId: conversationId,
      // Null → a local-first (no-repo) warmup: the sandbox boots empty and is
      // `git init`-ed afterwards (PRD §2.6).
      selectedRepository: (selectedRepository?.trim().isEmpty ?? true)
          ? null
          : selectedRepository!.trim(),
      gitProvider: gitProvider,
      selectedBranch: (selectedBranch?.trim().isEmpty ?? true)
          ? null
          : selectedBranch!.trim(),
      initialMessage: (initialMessage?.trim().isEmpty ?? true)
          ? null
          : initialMessage!.trim(),
      // Last-used model default (T13a). Null → server falls back to the user's
      // active profile (current behaviour).
      llmModel: (llmModel?.trim().isEmpty ?? true) ? null : llmModel!.trim(),
    );
    unawaited(_attempt(request, attempt: 1));
  }

  Future<void> _attempt(
    StartConversationRequest request, {
    required int attempt,
  }) async {
    if (_abandoned) return;
    final service = _ref.read(newAppConversationServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.start(baseUrl: baseUrl, request: request);
    if (_abandoned) {
      if (result is StartConversationStreaming) result.cancel();
      return;
    }
    switch (result) {
      case StartConversationUnauthorized():
        _warmupSpan?.fail('unauthorized', phase: 'unauthorized');
        _warmupSpan = null;
        state = state.copyWith(
          phase: SandboxWarmupPhase.failed,
          unauthorized: true,
          errorMessage: 'Your session expired.',
        );
      case StartConversationError(:final message, :final retryable):
        await _handleFailure(request,
            attempt: attempt, message: message, retryable: retryable);
      case StartConversationStreaming():
        _cancelCurrent = result.cancel;
        _sub = result.updates.listen(
          (u) {
            if (u.message != null && u.message!.trim().isNotEmpty) {
              // Each distinct server status line (Booting → Cloning → Running
              // setup → …) marks the span so you can see WHICH phase is slow.
              _warmupSpan?.mark('status', fields: {'msg': u.message!.trim()});
              state = state.copyWith(latestMessage: u.message!.trim());
            }
            if (u.isFailed) {
              _warmupSpan?.fail(
                u.error ?? u.message ?? 'server failure',
                phase: 'failed',
              );
              _warmupSpan = null;
              state = state.copyWith(
                phase: SandboxWarmupPhase.failed,
                errorMessage:
                    u.error ?? u.message ?? 'The server reported a failure.',
              );
            } else if (u.isTerminal) {
              _warmupSpan?.stop(phase: 'ready');
              _warmupSpan = null;
              state = state.copyWith(phase: SandboxWarmupPhase.ready);
            }
          },
          onError: (Object e, StackTrace st) {
            unawaited(_handleFailure(request,
                attempt: attempt, message: e.toString(), retryable: true));
          },
          onDone: () {
            // Stream closed without a terminal READY → transient cold-boot
            // proxy race; retry rather than dead-end.
            if (state.phase == SandboxWarmupPhase.warming) {
              unawaited(_handleFailure(request,
                  attempt: attempt,
                  message:
                      'Server closed the stream before the sandbox was ready.',
                  retryable: true));
            }
          },
        );
    }
  }

  Future<void> _handleFailure(
    StartConversationRequest request, {
    required int attempt,
    required String message,
    required bool retryable,
  }) async {
    if (_abandoned) return;
    if (!retryable || attempt >= _maxAttempts) {
      _warmupSpan?.fail(message, phase: 'failed', fields: {'attempts': attempt});
      _warmupSpan = null;
      state = state.copyWith(
        phase: SandboxWarmupPhase.failed,
        errorMessage: message,
      );
      return;
    }
    // A retryable transient — mark it so the timeline shows the retry cost
    // without closing the span.
    _warmupSpan?.mark('retry', fields: {'attempt': attempt, 'why': message});
    // Keep the warming pill up with a "retrying" hint; back off then retry.
    state = state.copyWith(
      phase: SandboxWarmupPhase.warming,
      latestMessage: 'Still warming up — retrying…',
    );
    final delay = _backoff[(attempt - 1).clamp(0, _backoff.length - 1)];
    // Use a cancelable Timer (not `await Future.delayed`) so [dispose] can
    // cancel the pending retry. A bare `Future.delayed` cannot be cancelled,
    // so if the screen tears down during the backoff window the delayed
    // retry survives the widget tree and trips flutter_test's
    // "!timersPending" invariant.
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      if (_abandoned) return;
      unawaited(_attempt(request, attempt: attempt + 1));
    });
  }

  /// Manual retry after a terminal failure (the warming pill's "Retry").
  void retry({
    required String conversationId,
    String? selectedRepository,
    required String gitProvider,
    String? selectedBranch,
    String? initialMessage,
    String? llmModel,
  }) {
    // Abandon any still-open span from the failed attempt so we don't leak it.
    _warmupSpan?.fail('retry-requested', phase: 'abandoned');
    _warmupSpan = null;
    _started = false;
    state = const SandboxWarmupState.initial();
    warmUp(
      conversationId: conversationId,
      selectedRepository: selectedRepository,
      gitProvider: gitProvider,
      selectedBranch: selectedBranch,
      initialMessage: initialMessage,
      llmModel: llmModel,
    );
  }

  @override
  void dispose() {
    _abandoned = true;
    // If the screen tore down mid-warmup, record that the span ended without a
    // READY (so a "warmup that never finished" is visible, not silently lost).
    if (_warmupSpan != null) {
      _warmupSpan!.stop(phase: 'disposed');
      _warmupSpan = null;
    }
    _retryTimer?.cancel();
    _retryTimer = null;
    _cancelCurrent?.call();
    unawaited(_sub?.cancel());
    super.dispose();
  }
}

/// First 8 chars of a conversation id for compact perf lines.
String _shortId(String id) => id.length <= 8 ? id : id.substring(0, 8);

/// Family-keyed by the pre-generated conversation id. NOT autoDispose — the
/// warmup must outlive transient rebuilds of the chat screen while the sandbox
/// boots; the new-chat entry disposes it explicitly when appropriate.
final sandboxWarmupControllerProvider = StateNotifierProvider.family<
    SandboxWarmupController, SandboxWarmupState, String>((ref, conversationId) {
  return SandboxWarmupController(ref: ref);
});
