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
import '../chat_screen.dart';
import 'app_conversation_start_task.dart';
import 'new_app_conversation_service.dart';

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
  });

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
  final _branchController = TextEditingController();
  final _messageController = TextEditingController();

  @override
  void dispose() {
    _branchController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  NewChatKey get _key => NewChatKey(
        fullName: widget.fullName,
        gitProvider: widget.gitProvider,
      );

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(newChatControllerProvider(_key));

    // Side-effect: once the controller has a conversation id, navigate
    // to the ChatScreen. `pushReplacementNamed` so back-from-chat
    // returns to the project detail screen, not this transient form.
    ref.listen<NewChatState>(
      newChatControllerProvider(_key),
      (prev, next) {
        if (next.phase == NewChatPhase.ready &&
            next.conversationId != null &&
            (prev?.conversationId != next.conversationId)) {
          // Defer to a post-frame callback so we don't run navigation
          // inside the build/notify pipeline.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            GoRouter.of(context).pushReplacementNamed(
              ChatScreen.routeName,
              pathParameters: {'id': next.conversationId!},
            );
          });
        }
      },
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(
          'New chat — ${widget.fullName}',
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: switch (s.phase) {
        NewChatPhase.idle =>
          _Form(
            fullName: widget.fullName,
            branchController: _branchController,
            messageController: _messageController,
            errorMessage: s.errorMessage,
            onStart: () => _onStart(s),
          ),
        NewChatPhase.streaming || NewChatPhase.ready =>
          _Progress(
            updates: s.updates,
            retryMessage: s.retryMessage,
            onCancel: _onCancel,
          ),
        NewChatPhase.unauthorized => const _Unauthorized(),
        NewChatPhase.error =>
          _ErrorView(
            message: s.errorMessage ?? 'Could not start the chat.',
            updates: s.updates,
            onRetry: () => _onStart(s),
            onBack: () => _onCancel(),
          ),
      },
    );
  }

  void _onStart(NewChatState s) {
    final notifier = ref.read(newChatControllerProvider(_key).notifier);
    notifier.start(
      branch: _branchController.text,
      initialMessage: _messageController.text,
    );
  }

  void _onCancel() {
    ref.read(newChatControllerProvider(_key).notifier).cancel();
  }
}

class _Form extends StatelessWidget {
  const _Form({
    required this.fullName,
    required this.branchController,
    required this.messageController,
    required this.errorMessage,
    required this.onStart,
  });

  final String fullName;
  final TextEditingController branchController;
  final TextEditingController messageController;
  final String? errorMessage;
  final VoidCallback onStart;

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
          TextField(
            key: const ValueKey('new-chat-branch'),
            controller: branchController,
            decoration: const InputDecoration(
              labelText: 'Branch (optional)',
              hintText: 'Leave blank for the default branch',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('new-chat-initial-message'),
            controller: messageController,
            decoration: const InputDecoration(
              labelText: 'First message (optional)',
              hintText: "What should the agent do?",
              border: OutlineInputBorder(),
            ),
            maxLines: 5,
            minLines: 3,
          ),
          if (errorMessage != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(Icons.error_outline, color: scheme.onErrorContainer),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      errorMessage!,
                      style: text.bodyMedium
                          ?.copyWith(color: scheme.onErrorContainer),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const ValueKey('new-chat-start'),
            onPressed: onStart,
            icon: const Icon(Icons.rocket_launch_outlined),
            label: const Text('Start chat'),
          ),
        ],
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({
    required this.updates,
    required this.onCancel,
    this.retryMessage,
  });
  final List<StartTaskUpdate> updates;
  final VoidCallback onCancel;

  /// Non-null while a transient failure is being retried.
  final String? retryMessage;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final current = updates.isEmpty ? null : updates.last;
    final label = current == null
        ? 'Queued'
        : startTaskStatusLabel(current.status);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 3),
                ),
                const SizedBox(width: 12),
                Text(label, style: text.titleMedium),
              ],
            ),
            const SizedBox(height: 16),
            Text('Starting your chat', style: text.titleLarge),
            const SizedBox(height: 4),
            Text(
              "The server is booting a sandbox, cloning the repo, and "
              "preparing the agent. This usually takes 20–60 seconds.",
              style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (retryMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                key: const ValueKey('new-chat-retry-banner'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        retryMessage!,
                        style: text.bodyMedium
                            ?.copyWith(color: scheme.onSecondaryContainer),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            Expanded(
              child: updates.isEmpty
                  ? const _ProgressIdle()
                  : ListView.separated(
                      itemBuilder: (context, i) {
                        final u = updates[i];
                        return ListTile(
                          key: ValueKey('progress-row-$i'),
                          dense: true,
                          leading: Icon(
                            u.isFailed
                                ? Icons.error_outline
                                : Icons.radio_button_checked,
                            color: u.isFailed ? scheme.error : scheme.primary,
                          ),
                          title: Text(startTaskStatusLabel(u.status)),
                          subtitle: u.message != null
                              ? Text(u.message!)
                              : null,
                        );
                      },
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemCount: updates.length,
                    ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const ValueKey('new-chat-cancel'),
              onPressed: onCancel,
              icon: const Icon(Icons.close),
              label: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProgressIdle extends StatelessWidget {
  const _ProgressIdle();
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'Waiting for the first progress update from the server…',
          textAlign: TextAlign.center,
          style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _Unauthorized extends StatelessWidget {
  const _Unauthorized();
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 96),
        Icon(Icons.lock_person_outlined,
            size: 64, color: scheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Center(child: Text('Sign-in required', style: text.titleMedium)),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            "Your session expired. We'll send you back to sign in.",
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({
    required this.message,
    required this.updates,
    required this.onRetry,
    required this.onBack,
  });

  final String message;
  final List<StartTaskUpdate> updates;
  final VoidCallback onRetry;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(Icons.error_outline, size: 56, color: scheme.error),
            const SizedBox(height: 12),
            Text(
              "Couldn't start the chat",
              style: text.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              message,
              style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: onBack,
                  icon: const Icon(Icons.arrow_back),
                  label: const Text('Back'),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  key: const ValueKey('new-chat-retry'),
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Try again'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
