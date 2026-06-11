// NewChatScreen — start a fresh app-conversation against a repo
// (PRD §6.3 route `/projects/:repo/chat/new`, §7.3 "+ New chat in this
// project" FAB, §4.2 `/app-conversations/stream-start`).
//
// What this iteration ships (tracker M4 line: "NewChatScreen → POST
// /app-conversations with stream-start for the progress UI"):
//   - A minimal form: read-only repo banner (passed in via route),
//     optional branch text field, optional initial-message text
//     field, "Start chat" button.
//   - When the user hits "Start chat" we POST
//     `/app-conversations/stream-start` and switch to a progress view
//     that surfaces each streamed update as a row in a timeline
//     ("Queued" → "Booting sandbox" → "Cloning repo" → "Ready").
//   - On the terminal update (a `ready` event carrying a
//     conversation_id) we `pushReplacementNamed` to the ChatScreen so
//     the user lands in the live chat. The "Back" button on the chat
//     returns to the project detail screen, not this transient form.
//   - On failure (network, 5xx, or an `error` update from the server)
//     we surface the error inline with a "Try again" button.
//
// Deliberate scope cuts (NOT in this task — other tracker lines):
//   - Composer + `/send-message` to send follow-ups: next tracker
//     line ("Composer with plain text send + /send-message").
//   - Branch dropdown via `/git/branches/search`: a free-text branch
//     input is enough for v1; the dropdown is its own future task
//     under PRD §7.3.
//   - LLM profile picker: M5 ("Model badge in chat app bar → bottom
//     sheet → switch_profile"). For now the server picks the user's
//     active profile.
//   - Image/file attachments on the initial message: M7.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/server/server_config.dart';
import '../../ide_chats/continue_in_gocode.dart';
import '../chat_screen.dart';
import '../git_branches_service.dart';
import '../last_used_model_store.dart';
import '../profiles_service.dart';
import 'app_conversation_start_task.dart';
import 'new_app_conversation_service.dart';
import 'sandbox_warmup_controller.dart';

/// Family-keyed controller. The key is the repo `owner/repo` — one
/// controller per open NewChatScreen. `autoDispose` ensures the
/// streamed start task is cancelled if the user navigates away
/// mid-boot.
final newChatControllerProvider = AutoDisposeStateNotifierProvider.family<
    NewChatController, NewChatState, NewChatKey>((ref, key) {
  final controller = NewChatController(
    ref: ref,
    fullName: key.fullName,
    gitProvider: key.gitProvider,
    maxAttempts: ref.watch(newChatMaxAttemptsProvider),
    backoff: ref.watch(newChatBackoffProvider),
  );
  ref.onDispose(controller.disposeStream);
  return controller;
});

/// Number of start attempts before giving up (overridable in tests so a
/// retry sequence doesn't have to wait out the real backoff).
final newChatMaxAttemptsProvider = Provider<int>((_) => 4);

/// Backoff between retries (overridable in tests). The Nth retry waits
/// `backoff[min(N-1, backoff.length-1)]`.
final newChatBackoffProvider = Provider<List<Duration>>(
  (_) => const <Duration>[
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
  ],
);

/// Composite key for [newChatControllerProvider]. The Riverpod family
/// keys on (fullName, gitProvider) so a hypothetical same-name repo on
/// different providers (`foo/bar` on GitHub vs. on GitLab) gets its own
/// controller — though in practice the route only ever opens one at a
/// time.
@immutable
class NewChatKey {
  const NewChatKey({required this.fullName, required this.gitProvider});
  final String fullName;
  final String gitProvider;

  @override
  bool operator ==(Object other) =>
      other is NewChatKey &&
      other.fullName == fullName &&
      other.gitProvider == gitProvider;

  @override
  int get hashCode => Object.hash(fullName, gitProvider);
}

class NewChatController extends StateNotifier<NewChatState> {
  NewChatController({
    required Ref ref,
    required this.fullName,
    required this.gitProvider,
    int maxAttempts = 4,
    List<Duration> backoff = const <Duration>[
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
    ],
  })  : _ref = ref,
        _maxAttempts = maxAttempts,
        _backoff = backoff,
        super(const NewChatState.initial());

  final Ref _ref;
  final String fullName;
  final String gitProvider;

  StreamSubscription<StartTaskUpdate>? _sub;
  void Function()? _cancelCurrent;

  /// Whether the current sequence of attempts has been abandoned (the
  /// user cancelled, or the screen was disposed). Guards the async retry
  /// loop so a backoff `Future.delayed` that resolves after cancellation
  /// doesn't resurrect a dead flow.
  bool _abandoned = false;

  /// Cold sandbox boots are slow and the proxy in front of the server
  /// sometimes closes a long-lived stream before the sandbox reports
  /// ready. Rather than bouncing the user straight to an error screen,
  /// we transparently retry transient failures a few times with a short
  /// backoff — the progress view stays up showing "warming up".
  final int _maxAttempts;

  final List<Duration> _backoff;

  /// Kick off the stream-start POST and route updates into state.
  /// [branch] / [initialMessage] are trimmed and folded into the
  /// request body by the service. Transient failures are retried
  /// transparently (see [_maxAttempts]); deterministic ones (auth /
  /// 4xx validation) surface immediately.
  Future<void> start({
    required String branch,
    required String initialMessage,
  }) async {
    if (state.isInFlight) return; // Ignore double-taps.
    _abandoned = false;
    // Cancel any prior attempt (e.g. retry after error).
    _cancelCurrent?.call();
    _sub?.cancel();
    state = state.copyWith(
      phase: NewChatPhase.streaming,
      updates: const <StartTaskUpdate>[],
      clearError: true,
      conversationId: null,
      attempt: 1,
    );

    final request = StartConversationRequest(
      selectedRepository: fullName,
      gitProvider: gitProvider,
      selectedBranch: branch.trim().isEmpty ? null : branch.trim(),
      initialMessage:
          initialMessage.trim().isEmpty ? null : initialMessage.trim(),
    );

    await _attempt(request, attempt: 1);
  }

  /// One start attempt. On a *retryable* failure (transient transport
  /// error, 5xx, or a stream that closed before `ready`) and while we
  /// still have attempts left, schedules the next attempt after a
  /// backoff WITHOUT leaving the progress view. Non-retryable failures
  /// transition straight to the error/unauthorized phase.
  Future<void> _attempt(
    StartConversationRequest request, {
    required int attempt,
  }) async {
    if (_abandoned) return;
    final service = _ref.read(newAppConversationServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.start(baseUrl: baseUrl, request: request);
    if (_abandoned) {
      // Cancelled mid-flight — make sure we don't leak the stream.
      if (result is StartConversationStreaming) result.cancel();
      return;
    }
    switch (result) {
      case StartConversationUnauthorized():
        // Deterministic — never retry an expired session.
        state = state.copyWith(phase: NewChatPhase.unauthorized);
      case StartConversationError(:final message, :final retryable):
        await _handleFailure(
          request,
          attempt: attempt,
          message: message,
          retryable: retryable,
        );
      case StartConversationStreaming():
        _cancelCurrent = result.cancel;
        _sub = result.updates.listen(
          (u) {
            final next = List<StartTaskUpdate>.of(state.updates)..add(u);
            // A fresh update means the new attempt is making progress —
            // drop any "retrying…" banner.
            state = state.copyWith(updates: next, clearRetryMessage: true);
            if (u.isFailed) {
              // A server-reported failure inside the stream is
              // deterministic for this request — surface it.
              state = state.copyWith(
                phase: NewChatPhase.error,
                errorMessage:
                    u.error ?? u.message ?? 'The server reported a failure.',
              );
            } else if (u.isTerminal) {
              state = state.copyWith(
                phase: NewChatPhase.ready,
                conversationId: u.conversationId,
              );
            }
          },
          onError: (Object e, StackTrace st) {
            // A mid-stream transport error is transient — retry.
            unawaited(_handleFailure(
              request,
              attempt: attempt,
              message: e.toString(),
              retryable: true,
            ));
          },
          onDone: () {
            // If the stream closed without a terminal update the sandbox
            // never reported ready. This is the "Server closed the stream
            // before the sandbox was ready" case — almost always a
            // proxy/timeout race on a cold boot, so retry rather than
            // dead-end the user.
            if (state.phase == NewChatPhase.streaming) {
              unawaited(_handleFailure(
                request,
                attempt: attempt,
                message:
                    'Server closed the stream before the sandbox was ready.',
                retryable: true,
              ));
            }
          },
        );
    }
  }

  /// Decide whether to retry after a failed attempt. Retryable + attempts
  /// remaining → surface a transient "warming up, retrying" status and
  /// schedule the next attempt after a backoff. Otherwise → error phase.
  Future<void> _handleFailure(
    StartConversationRequest request, {
    required int attempt,
    required String message,
    required bool retryable,
  }) async {
    if (_abandoned) return;
    _sub?.cancel();
    _sub = null;
    _cancelCurrent = null;

    final canRetry = retryable && attempt < _maxAttempts;
    if (!canRetry) {
      state = state.copyWith(
        phase: NewChatPhase.error,
        errorMessage: message,
      );
      return;
    }

    final nextAttempt = attempt + 1;
    final delay = _backoff.isEmpty
        ? Duration.zero
        : _backoff[(attempt - 1).clamp(0, _backoff.length - 1)];
    // Keep the user on the progress view; show that we're still working.
    state = state.copyWith(
      phase: NewChatPhase.streaming,
      retryMessage: 'The sandbox is still warming up — retrying '
          '($nextAttempt/$_maxAttempts)…',
      attempt: nextAttempt,
    );
    // PRD §5/T4 log #5 — before each retry of `_attempt`. Records which
    // attempt is about to fire and the backoff it waited so a flaky
    // cold-boot retry sequence is visible in `flutter run` output.
    debugPrint('[NewChatController] Starting attempt '
        '$nextAttempt/$_maxAttempts after ${delay.inSeconds}s delay');
    await Future<void>.delayed(delay);
    if (_abandoned) return;
    await _attempt(request, attempt: nextAttempt);
  }

  /// Cancel an in-flight start (used by the cancel button on the
  /// progress view). Also aborts any pending backoff/retry.
  void cancel() {
    _abandoned = true;
    _cancelCurrent?.call();
    _sub?.cancel();
    _sub = null;
    _cancelCurrent = null;
    if (state.phase == NewChatPhase.streaming) {
      state = state.copyWith(
        phase: NewChatPhase.idle,
        clearError: true,
        clearRetryMessage: true,
      );
    }
  }

  /// Hook for the screen's `autoDispose` callback — kills the
  /// in-flight stream so the user popping the screen doesn't leak a
  /// background HTTP read or a queued retry.
  void disposeStream() {
    _abandoned = true;
    _cancelCurrent?.call();
    _sub?.cancel();
    _sub = null;
    _cancelCurrent = null;
  }

  @override
  void dispose() {
    disposeStream();
    super.dispose();
  }
}

/// High-level phase of the new-chat flow.
enum NewChatPhase {
  /// Showing the form, no request in flight.
  idle,

  /// POST sent, streaming updates back from the server.
  streaming,

  /// Sandbox ready — about to navigate to the ChatScreen.
  ready,

  /// Auth expired — the auth interceptor will route us back to
  /// onboarding; we render a placeholder in the meantime.
  unauthorized,

  /// The start failed. [NewChatState.errorMessage] holds the reason.
  error,
}

class NewChatState {
  const NewChatState({
    required this.phase,
    required this.updates,
    this.conversationId,
    this.errorMessage,
    this.retryMessage,
    this.attempt = 0,
  });

  const NewChatState.initial()
      : phase = NewChatPhase.idle,
        updates = const <StartTaskUpdate>[],
        conversationId = null,
        errorMessage = null,
        retryMessage = null,
        attempt = 0;

  final NewChatPhase phase;
  final List<StartTaskUpdate> updates;
  final String? conversationId;
  final String? errorMessage;

  /// Set while a transient failure is being retried — shown on the
  /// progress view so the user knows we're still working rather than
  /// dead-ended. Cleared once a fresh attempt produces updates.
  final String? retryMessage;

  /// 1-based attempt counter for the current start sequence (0 before
  /// any attempt). Surfaced to the progress UI.
  final int attempt;

  bool get isInFlight => phase == NewChatPhase.streaming;

  NewChatState copyWith({
    NewChatPhase? phase,
    List<StartTaskUpdate>? updates,
    String? conversationId,
    String? errorMessage,
    String? retryMessage,
    int? attempt,
    bool clearError = false,
    bool clearRetryMessage = false,
  }) {
    return NewChatState(
      phase: phase ?? this.phase,
      updates: updates ?? this.updates,
      conversationId: conversationId ?? this.conversationId,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      retryMessage:
          clearRetryMessage ? null : (retryMessage ?? this.retryMessage),
      attempt: attempt ?? this.attempt,
    );
  }
}

class NewChatScreen extends ConsumerStatefulWidget {
  const NewChatScreen({
    super.key,
    required this.fullName,
    this.gitProvider = 'github',
    this.initialMessage,
  });

  /// Optional pre-filled first message. Used by "Continue in GoCode" (promote an
  /// imported IDE chat) to seed the composer with the prior transcript as
  /// context. When null, the screen also looks at [pendingIdeSeedProvider] in
  /// `initState` (a transient one-shot the IDE-chat screen stages before
  /// navigating here) — so a large seed doesn't have to ride a query param.
  final String? initialMessage;

  /// `owner/repo` — passed in via the route's `repo` query parameter.
  final String fullName;

  /// Provider hosting [fullName] — passed in via the route's
  /// `gitProvider` query parameter. Defaults to `'github'` so existing
  /// deep links keep working; new navigations from a GitLab repo pass
  /// `'gitlab'`.
  final String gitProvider;

  /// Route path. Repo is passed as a query parameter (same as
  /// ProjectDetailScreen) because GitHub names contain `/`.
  static const String routePath = '/projects/repo/new-chat';
  static const String routeName = 'new-chat';

  @override
  ConsumerState<NewChatScreen> createState() => _NewChatScreenState();
}

class _NewChatScreenState extends ConsumerState<NewChatScreen> {
  final _messageController = TextEditingController();

  // --- Optimistic-open state (Issues 7+8+9, batch 2026-06-04) ---------------
  // We pre-mint the conversation id so we can open the REAL ChatScreen
  // immediately and warm the sandbox in the background. The id is generated
  // once per screen instance.
  late final String _conversationId = generateConversationUuidV4();

  /// Selected branch (null/empty = repo default). Driven by the branch picker.
  String? _selectedBranch;

  /// Whether background warmup has been kicked off yet (we start it
  /// optimistically once the default branch resolves, or on first explicit
  /// branch pick / first keystroke — whichever comes first).
  bool _warmupStarted = false;

  /// Last-used LLM profile to start this new chat on (T13a). Null = let the
  /// server pick the user's active profile (resolved in [_resolveDefaultModel]).
  String? _llmModel;

  /// Resolution gates: the optimistic warmup waits for BOTH the default branch
  /// and the default model to resolve so the start request carries them — UNLESS
  /// the user taps "Open chat" first (forced start, see [_maybeStartWarmup]).
  bool _branchResolved = false;
  bool _modelResolved = false;

  @override
  void initState() {
    super.initState();
    // Pre-fill the composer with a seed message when promoting an imported IDE
    // chat ("Continue in GoCode"). Prefer the explicit constructor arg; else
    // consume the transient [pendingIdeSeedProvider] one-shot and clear it so a
    // later blank new-chat doesn't inherit a stale seed. Done in a post-frame
    // callback because we must not mutate a provider during initState/build.
    final explicitSeed = widget.initialMessage?.trim();
    if (explicitSeed != null && explicitSeed.isNotEmpty) {
      _messageController.text = explicitSeed;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final pending = ref.read(pendingIdeSeedProvider);
        // Only consume a seed that was staged FOR THIS repo (self-targeting
        // one-shot) so a seed for another repo can't prefill the wrong chat.
        if (pending != null &&
            pending.repoFullName == widget.fullName &&
            pending.seed.trim().isNotEmpty) {
          _messageController.text = pending.seed.trim();
          // Consume the one-shot so it never leaks into a later new chat.
          ref.read(pendingIdeSeedProvider.notifier).state = null;
        }
      });
    }
    // Resolve the repo default branch in the background so the picker shows a
    // real label ("main") instead of "current", then kick off optimistic
    // warmup. Done post-frame so providers are ready.
    WidgetsBinding.instance.addPostFrameCallback((_) => _resolveDefaultBranch());
    // In parallel, resolve the last-used model default (T13a) so the start
    // request can carry it. Both resolutions gate the optimistic warmup.
    WidgetsBinding.instance.addPostFrameCallback((_) => _resolveDefaultModel());
  }

  @override
  void dispose() {
    _messageController.dispose();
    super.dispose();
  }

  /// Fetch the repo's branches; treat the first as the default. Then start
  /// optimistic warmup (Issue 8) so the sandbox is booting while the user
  /// reads the screen / picks a branch / types their first message.
  Future<void> _resolveDefaultBranch() async {
    if (!mounted) return;
    final service = ref.read(gitBranchesServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await service.search(
      baseUrl: baseUrl,
      repository: widget.fullName,
      provider: widget.gitProvider,
    );
    if (!mounted) return;
    if (result is GitBranchesOk && result.branches.isNotEmpty) {
      setState(() => _selectedBranch ??= result.branches.first);
    }
    _branchResolved = true;
    _maybeStartWarmup();
  }

  /// Resolve the model a new chat should default to (T13a): the user's
  /// last-used profile if it's still one of their saved profiles, else the
  /// server's active profile (null → server chooses). Best-effort — any
  /// failure leaves [_llmModel] null and still un-gates the warmup so the chat
  /// flow never stalls on this optional optimization.
  Future<void> _resolveDefaultModel() async {
    if (!mounted) return;
    try {
      final persisted = await ref.read(lastUsedModelStoreProvider).read();
      if (!mounted) return;
      if (persisted != null && persisted.isNotEmpty) {
        final result = await ref.read(profilesServiceProvider).list(
              baseUrl: ref.read(serverConfigProvider).baseUrl,
            );
        if (!mounted) return;
        if (result is ListProfilesOk) {
          _llmModel = resolveDefaultProfile(
            persisted: persisted,
            available: result.profiles.map((p) => p.name),
            // Null: if the persisted profile is stale, don't pin a model —
            // let the server use its own active default.
            serverDefault: null,
          );
        }
      }
    } catch (_) {
      // Ignore — model default is a best-effort optimization.
    } finally {
      _modelResolved = true;
      _maybeStartWarmup();
    }
  }

  /// Kick off the background sandbox warmup exactly once. Safe to call
  /// repeatedly — the controller guards re-entry. Normally waits for both the
  /// branch and the model default to resolve so the start request carries them;
  /// [force] (the explicit "Open chat" tap) starts immediately with whatever
  /// has resolved so far (worst case: server default model — current behaviour).
  void _maybeStartWarmup({bool force = false}) {
    if (_warmupStarted || !mounted) return;
    if (!force && !(_branchResolved && _modelResolved)) return;
    _warmupStarted = true;
    ref
        .read(sandboxWarmupControllerProvider(_conversationId).notifier)
        .warmUp(
          conversationId: _conversationId,
          selectedRepository: widget.fullName,
          gitProvider: widget.gitProvider,
          selectedBranch: _selectedBranch,
          llmModel: _llmModel,
        );
  }

  /// Open the real ChatScreen for the pre-minted id. Warmup is already running
  /// in the background; the chat shows an inline "warming up" pill until READY
  /// and holds the first send. `pushReplacementNamed` so back-from-chat returns
  /// to the project screen, not this transient launcher.
  void _openChat() {
    // Force the warmup to start even if the branch/model resolves haven't
    // finished — the user has committed to opening the chat. Whatever has
    // resolved so far (possibly server-default model) is used.
    _maybeStartWarmup(force: true);
    final initial = _messageController.text.trim();
    GoRouter.of(context).pushReplacementNamed(
      ChatScreen.routeName,
      pathParameters: {'id': _conversationId},
      extra: NewChatHandoff(
        repository: widget.fullName,
        gitProvider: widget.gitProvider,
        selectedBranch: _selectedBranch,
        initialMessage: initial.isEmpty ? null : initial,
        llmModel: _llmModel,
      ),
    );
  }

  /// Show the branch picker and update the selection (Issue 9).
  Future<void> _pickBranch() async {
    final picked = await showNewChatBranchPicker(
      context,
      repository: widget.fullName,
      gitProvider: widget.gitProvider,
      initial: _selectedBranch,
    );
    if (!mounted || picked == null) return;
    setState(() => _selectedBranch = picked.isEmpty ? null : picked);
  }

  @override
  Widget build(BuildContext context) {
    // Optimistic launcher (Issues 7+8+9): repo header + real branch picker +
    // first-message field. Warmup is already running in the background (started
    // from initState/_resolveDefaultBranch). Tapping "Open chat" jumps straight
    // to the REAL ChatScreen (full composer: voice + attachments + send, with
    // project rules/settings reachable from its app bar) — no blocking progress
    // page. The chat surfaces a "warming up" pill until the sandbox is READY.
    final warm = ref.watch(sandboxWarmupControllerProvider(_conversationId));
    return Scaffold(
      appBar: AppBar(
        title: Text(
          'New chat — ${widget.fullName}',
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: _Launcher(
        fullName: widget.fullName,
        branchLabel: _selectedBranch,
        warmupMessage: warm.isWarming ? warm.latestMessage : null,
        warmupReady: warm.isReady,
        messageController: _messageController,
        onPickBranch: _pickBranch,
        onOpenChat: _openChat,
        onMessageChanged: (_) => _maybeStartWarmup(),
      ),
    );
  }
}


/// Hand-off payload passed as the chat route's `extra` when the optimistic
/// new-chat launcher opens the real ChatScreen. Carries everything the chat
/// needs to (a) read the background warmup state for the same id and (b) flush
/// the first message once the sandbox reports READY. All fields are immutable.
class NewChatHandoff {
  const NewChatHandoff({
    this.repository,
    required this.gitProvider,
    this.selectedBranch,
    this.initialMessage,
    this.llmModel,
    this.localTitleHint,
  });

  /// `owner/repo` the sandbox is cloning — also used to (re)start warmup on a
  /// manual retry from inside the chat. Null ⇒ a LOCAL-FIRST chat (PRD §2.6):
  /// the sandbox boots with no repo and the client `git init`s it once warm
  /// (see [isLocalFirst]).
  final String? repository;

  /// True when this is a local-first (no-repo) chat — the chat screen does a
  /// `POST /api/v1/git/local-init` once the sandbox is READY so the agent has a
  /// real local git repo to create files in (PRD §2.6 / deliverable 6).
  bool get isLocalFirst =>
      repository == null || repository!.trim().isEmpty;

  /// Git provider (`github` / `gitlab`).
  final String gitProvider;

  /// Branch chosen on the launcher (null = repo default).
  final String? selectedBranch;

  /// The first message the user typed on the launcher, if any. The chat holds
  /// it and sends it as soon as warmup reaches READY (Issue 8).
  final String? initialMessage;

  /// Last-used LLM profile to start the conversation on (T13a). Null = server
  /// picks the user's active profile. Carried so a warmup retry from inside the
  /// chat preserves the chosen model.
  final String? llmModel;

  /// Instant, AI-free interim title (<=5 words, derived from [initialMessage])
  /// to show in the chat app bar / list the moment the chat opens — before the
  /// hidden server-side AI title callback lands. Display-only; the server title
  /// supersedes it. Null when there was no first message to derive from.
  final String? localTitleHint;
}

/// Show the new-chat branch picker (Issue 9) and return the chosen branch name
/// (empty string = "use the repo default"), or null if dismissed. Reuses
/// [gitBranchesServiceProvider] (`/git/branches/search`) — the same source the
/// chat-screen [ChatBranchChip] uses — so the branch list is single-sourced.
Future<String?> showNewChatBranchPicker(
  BuildContext context, {
  required String repository,
  required String gitProvider,
  String? initial,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _NewChatBranchPickerSheet(
      repository: repository,
      gitProvider: gitProvider,
      initial: initial,
    ),
  );
}

/// Bottom-sheet branch picker for the new-chat launcher. Lists branches from
/// `/git/branches/search` with a live filter; also lets the user type an exact
/// branch name (free-text fallback) or clear back to the repo default.
class _NewChatBranchPickerSheet extends ConsumerStatefulWidget {
  const _NewChatBranchPickerSheet({
    required this.repository,
    required this.gitProvider,
    this.initial,
  });

  final String repository;
  final String gitProvider;
  final String? initial;

  @override
  ConsumerState<_NewChatBranchPickerSheet> createState() =>
      _NewChatBranchPickerSheetState();
}

class _NewChatBranchPickerSheetState
    extends ConsumerState<_NewChatBranchPickerSheet> {
  late final TextEditingController _field =
      TextEditingController(text: widget.initial ?? '');
  bool _loading = false;
  String? _error;
  List<String> _branches = const <String>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _search());
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final service = ref.read(gitBranchesServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await service.search(
      baseUrl: baseUrl,
      repository: widget.repository,
      provider: widget.gitProvider,
      query: _field.text,
    );
    if (!mounted) return;
    setState(() {
      _loading = false;
      switch (result) {
        case GitBranchesOk(:final branches):
          _branches = branches;
        case GitBranchesUnauthorized():
          _error = 'Your session expired — sign in again.';
        case GitBranchesError(:final message):
          _error = message;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 8,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Choose a branch', style: text.titleMedium),
          const SizedBox(height: 4),
          Text(
            widget.repository,
            style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _field,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.alt_route),
              hintText: 'Search or type an exact branch name',
              border: const OutlineInputBorder(),
              suffixIcon: _loading
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : IconButton(
                      icon: const Icon(Icons.search),
                      onPressed: _search,
                    ),
            ),
            onSubmitted: (_) => _search(),
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => Navigator.of(context).pop(''),
            icon: const Icon(Icons.home_outlined),
            label: const Text('Use the repo default branch'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: scheme.error)),
          ],
          const SizedBox(height: 8),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                if (_field.text.trim().isNotEmpty &&
                    !_branches.contains(_field.text.trim()))
                  ListTile(
                    leading: const Icon(Icons.edit_outlined),
                    title: Text('Use "${_field.text.trim()}"'),
                    subtitle: const Text('Exact branch name'),
                    onTap: () =>
                        Navigator.of(context).pop(_field.text.trim()),
                  ),
                for (final b in _branches)
                  ListTile(
                    leading: Icon(
                      b == widget.initial
                          ? Icons.check_circle
                          : Icons.commit_outlined,
                      color: b == widget.initial ? scheme.primary : null,
                    ),
                    title: Text(b),
                    onTap: () => Navigator.of(context).pop(b),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The optimistic new-chat launcher body (Issues 7+8+9). Repo header, branch
/// picker chip (default auto-selected), a first-message field, and a prominent
/// "Open chat" button. Warmup runs in the background; an inline status line
/// reflects it so the user knows the sandbox is booting while they type.
class _Launcher extends StatelessWidget {
  const _Launcher({
    required this.fullName,
    required this.branchLabel,
    required this.warmupMessage,
    required this.warmupReady,
    required this.messageController,
    required this.onPickBranch,
    required this.onOpenChat,
    required this.onMessageChanged,
  });

  final String fullName;
  final String? branchLabel;
  final String? warmupMessage;
  final bool warmupReady;
  final TextEditingController messageController;
  final VoidCallback onPickBranch;
  final VoidCallback onOpenChat;
  final ValueChanged<String> onMessageChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(Icons.folder_outlined, color: scheme.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      fullName,
                      style: text.titleMedium,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          // Branch picker chip (Issue 9): real branch name + ellipsis, not
          // "current". Tap → branch picker sheet.
          Align(
            alignment: Alignment.centerLeft,
            child: ActionChip(
              key: const ValueKey('new-chat-branch-chip'),
              avatar: const Icon(Icons.alt_route, size: 18),
              label: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 240),
                child: Text(
                  branchLabel?.trim().isNotEmpty == true
                      ? branchLabel!.trim()
                      : 'Default branch',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              onPressed: onPickBranch,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('new-chat-initial-message'),
            controller: messageController,
            onChanged: onMessageChanged,
            decoration: const InputDecoration(
              labelText: 'First message (optional)',
              hintText: 'What should the agent do? (You can also add voice & '
                  'attachments in the chat.)',
              border: OutlineInputBorder(),
            ),
            maxLines: 5,
            minLines: 3,
          ),
          const SizedBox(height: 12),
          // Background-warmup status (Issue 8): non-blocking. Shows a subtle
          // "warming up" line while the sandbox boots, or a ready check.
          Row(
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: warmupReady
                    ? Icon(Icons.check_circle,
                        size: 16, color: scheme.primary)
                    : const CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  warmupReady
                      ? 'Sandbox ready'
                      : (warmupMessage ?? 'Warming up your sandbox…'),
                  style: text.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const ValueKey('new-chat-open'),
            onPressed: onOpenChat,
            icon: const Icon(Icons.chat_bubble_outline),
            label: const Text('Open chat'),
          ),
        ],
      ),
    );
  }
}
