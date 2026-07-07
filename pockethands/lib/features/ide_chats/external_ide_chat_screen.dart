// ExternalIdeChatScreen — the READ-ONLY viewer for an IDE chat synced from the
// user's computer via the optional `@trygocode/sync` companion
// (FUTURE_PRD_IDE_CHAT_LINK). Clearly badged "Read-only · from <Source> on your
// computer"; there is NO composer — this is a continuity/view feature, not a
// live chat (the PRD is explicit that true "resume" is out of scope).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/cache/app_database.dart' show appDatabaseProvider;
import '../../core/cache/cache_scope.dart';
import '../../core/connectivity/connectivity_controller.dart';
import '../../core/diagnostics/perf_log.dart';
import '../../core/server/server_config.dart';
import '../../services/push_notification_service.dart' show sourceLabelFor;
import '../conversations/chat_screen.dart' show ChatScreen;
import '../conversations/new_chat/open_fresh_chat.dart';
import '../conversations/new_chat/sandbox_warmup_controller.dart'
    show generateConversationUuidV4;
import '../conversations/profiles_service.dart' show LlmProfile, ProfileKind;
import '../local_models/local_chat_providers.dart'
    show localChatRepositoryProvider, selectedModelProfileProvider;
import '../local_models/model_manager_screen.dart' show ModelManagerScreen;
import '../projects/git_repositories_service.dart';
import '../projects/repository.dart';
import '../settings/linked_providers/linked_providers_controller.dart';
import 'ide_chat_cache_repository.dart';
import 'ide_chats_list_screen.dart';
import 'offline_continue_decision.dart';
import 'ide_chats_service.dart';
import 'resume_seed.dart' show ResumeSeed, resumeSeedProvider;

class ExternalIdeChatScreen extends ConsumerStatefulWidget {
  const ExternalIdeChatScreen({super.key, required this.externalChatId});

  static const String routeName = 'ide-chat';
  static const String routePath = '/ide-chat/:id';

  final String externalChatId;

  @override
  ConsumerState<ExternalIdeChatScreen> createState() =>
      _ExternalIdeChatScreenState();
}

class _ExternalIdeChatScreenState extends ConsumerState<ExternalIdeChatScreen> {
  IdeChatDetailResult? _result;
  bool _loading = true;

  /// True while "Continue in GoCode" is resolving the repo + staging the resume
  /// seed before navigating. Drives the inline button spinner + disabled state
  /// so the ~3s resolve no longer looks like a frozen tap (UX 2026-06-18).
  bool _continuing = false;

  /// Eager repo-resolution started the moment the transcript loads (UX
  /// 2026-06-18 "keep it in memory so Continue is instant"). When the user taps
  /// Continue we await THIS future instead of starting a fresh resolve — so the
  /// common case (resolve already finished) is instant. Best-effort: a failure
  /// resolves to null and Continue falls back to a live resolve / the picker.
  Future<Repository?>? _repoPrefetch;

  final ScrollController _scrollController = ScrollController();

  // PRD §2.1 (deliverable 1, T3): a synced IDE transcript opens anchored to the
  // NEWEST message at the bottom — "where they left off" — rather than the
  // oldest at the top. One-shot, guarded by [_didInitialJump] so a later
  // Refresh never yanks a user who has scrolled up to re-read history.
  bool _didInitialJump = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  /// Cache-first load (D4.1 "loads instantly + works offline"):
  ///   1. Read the on-device [IdeChatCache] FIRST and paint it immediately, so a
  ///      previously-opened IDE chat shows its transcript with zero network wait
  ///      (and renders fine fully offline).
  ///   2. Fire the live server fetch in the BACKGROUND. On success, repaint with
  ///      the fresh copy and upsert it into the cache (stale-while-revalidate).
  ///      On failure WHILE we already have a cached copy, keep the cache (don't
  ///      flip a working offline view into an error). With NO cache, surface the
  ///      fetch result as before (loading spinner → result/error).
  Future<void> _load() async {
    // Times opening a synced IDE chat: cache lookup → cache-hit paint →
    // network refresh → done. Tells you whether opens are instant (cache hit)
    // or blocked on the server, and surfaces load errors in the [PERF] stream.
    final span = PerfLog.start('ide_chat.open', fields: {
      'chat': _shortIde(widget.externalChatId),
    });
    final accountId = ref.read(cacheScopeProvider);
    final cacheRepo = ref.read(ideChatCacheRepositoryProvider);

    // 1. Cache-first paint.
    IdeChatDetail? cached;
    if (accountId != null) {
      cached = await cacheRepo.get(accountId, widget.externalChatId);
    }
    if (!mounted) {
      span.stop(phase: 'unmounted');
      return;
    }
    if (cached != null) {
      span.mark('cache-hit', fields: {'messages': cached.messages.length});
      setState(() {
        _result = IdeChatDetailOk(cached!);
        _loading = false;
      });
      _scheduleInitialJump();
      _warmRepoPrefetch(cached);
    } else {
      span.mark('cache-miss');
      setState(() => _loading = true);
    }

    // 2. Background refresh (skip the spinner if we already painted a cache hit).
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final result = await ref.read(ideChatsServiceProvider).getChat(
          baseUrl: baseUrl,
          externalChatId: widget.externalChatId,
        );
    if (!mounted) {
      span.stop(phase: 'unmounted');
      return;
    }

    if (result is IdeChatDetailOk) {
      span.stop(phase: 'done', fields: {
        'source': 'network',
        'messages': result.detail.messages.length,
      });
      setState(() {
        _result = result;
        _loading = false;
      });
      _scheduleInitialJump();
      _warmRepoPrefetch(result.detail);
      // Persist the fresh copy so the NEXT open is instant + offline-capable.
      if (accountId != null) {
        unawaited(cacheRepo.put(accountId, result.detail).catchError((_) {}));
      }
      return;
    }

    // Refresh failed. If we already painted a cached copy, KEEP it — a network
    // hiccup must never turn a working (offline) transcript into an error page.
    if (cached != null) {
      // Served from cache; the network refresh failed but didn't degrade UX.
      span.stop(phase: 'done', fields: {'source': 'cache', 'refresh': 'failed'});
      setState(() => _loading = false);
      return;
    }
    // No cache AND network failed → this is the user-visible error page.
    span.fail(_loadErrorOf(result), phase: 'failed');
    setState(() {
      _result = result;
      _loading = false;
    });
  }

  /// Warm the repo resolution for "Continue in GoCode" so the tap is instant
  /// (UX 2026-06-18). Best-effort + cached on the future; a failure (offline /
  /// no match) resolves to null and Continue degrades to a live resolve / picker.
  void _warmRepoPrefetch(IdeChatDetail detail) {
    if (detail.repoLabel != null && detail.repoLabel!.trim().isNotEmpty) {
      _repoPrefetch =
          _tryAutoResolveRepo(detail.repoLabel!, detail.gitProvider)
              .catchError((Object _) => null);
    }
  }

  /// Schedule the one-shot post-frame jump to the bottom of the transcript.
  /// Runs only once per screen lifetime (the first load that has messages);
  /// no-op once [_didInitialJump] is set so a Refresh leaves the scroll where
  /// the user put it.
  void _scheduleInitialJump() {
    if (_didInitialJump) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _didInitialJump) return;
      if (!_scrollController.hasClients) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      _didInitialJump = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final detail = result is IdeChatDetailOk ? result.detail : null;
    final sourceLabel =
        detail != null ? (sourceLabelFor(detail.source) ?? 'your IDE') : 'your IDE';

    return Scaffold(
      appBar: AppBar(
        title: Text(_ideChatTitle(detail, sourceLabel)),
        actions: [
          IconButton(
            key: const Key('ide_chat_refresh'),
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _buildBody(context, result, sourceLabel),
    );
  }

  /// Promote this read-only transcript into a live GoCode chat. The synced chat
  /// already captured the git repo it ran against, so we auto-resolve that to
  /// one of the user's GoCode-visible repos and jump STRAIGHT into the live
  /// [ChatScreen] (via [openFreshChat]) — no "which project?" picker, no
  /// middle-man launcher page. The transcript is pre-filled in the (editable)
  /// composer so the user can add voice / photos / docs and review before
  /// sending; the agent then receives the full transcript as opening context so
  /// it can pick up where they left off. Branch = the conversation's branch when
  /// known, else the repo default ("main").
  ///
  /// Only when the repo genuinely can't be matched to one the user can access
  /// (private/no-access repo, a non-git folder, etc.) do we fall back to the
  /// picker so they can choose a project explicitly.
  Future<void> _continueInGoCode(
    BuildContext context,
    IdeChatDetail detail,
    String sourceLabel,
  ) async {
    if (_continuing) return; // guard double-taps while resolving
    // Times the Continue-in-GoCode handoff: tap → repo resolve → open the live
    // chat. The biggest "why is Continue slow?" contributor is repo resolution
    // (the ~3s gap), which this span isolates.
    final span = PerfLog.start('ide_chat.continue', fields: {
      'chat': _shortIde(widget.externalChatId),
    });
    // Capture the router BEFORE the await so we never touch a possibly-defunct
    // BuildContext across the async gap (analyzer-clean + correct).
    final router = GoRouter.of(context);

    // The imported transcript becomes a RESUME SEED (UX 2026-06-18): the new
    // chat shows it as read-only history bubbles + an EMPTY composer; the
    // transcript is folded into the model's context on the first send. This
    // replaces the old "dump the transcript into the composer prompt" flow.
    // Merge consecutive same-role records into ONE message per turn — exactly
    // what the read-only viewer does (see the [ListView] below) — BEFORE staging
    // the seed. A raw Cursor transcript stores a single agent turn as many small
    // records (text, tool call, more text, …); without merging the resumed chat
    // renders dozens of tiny bubbles, which is both visually choppy AND much
    // slower to lay out (more widgets → the auto-scroll-to-bottom has to measure
    // far more before it can settle). Merging cuts bubble count dramatically and
    // makes the resumed view match the viewer the user just saw.
    final resumeSeed = ResumeSeed(
      sourceLabel: sourceLabel,
      messages: _mergeConsecutiveByRole(detail.messages),
      title: detail.title,
    );

    // OFFLINE FALLBACK (D4.1): "Continue in GoCode" normally warms a SERVER
    // sandbox, which needs the network. When the device is offline we instead
    // open a LOCAL on-device chat seeded with the (cached) transcript, routed to
    // an on-device model — so a previously-opened IDE chat can be continued with
    // no connection. The transcript itself is already available offline via the
    // IdeChatCache (we cache-first on open). Online → unchanged (server lane).
    if (ref.read(connectivityControllerProvider).isOffline) {
      span.mark('offline-branch');
      await _continueOffline(router, detail, resumeSeed);
      span.stop(phase: 'offline-done');
      return;
    }

    // Inline spinner + disable while we resolve the repo (the ~3s gap the user
    // saw with no feedback). Cleared on every exit path (return / picker
    // cancel / navigate).
    setState(() => _continuing = true);

    Repository? repo;
    try {
      // UX 2026-06-17: AUTO-PROCEED. The synced chat already captured the git
      // repo it was running against (repo_label + git_provider), so resolve it
      // to one of the user's GoCode-visible repos and skip the picker. Only when
      // it genuinely can't be matched do we fall back to the picker.
      // UX 2026-06-18: prefer the eager prefetch started on load (usually
      // already resolved → instant); only resolve live if there's no prefetch.
      if (detail.repoLabel != null && detail.repoLabel!.trim().isNotEmpty) {
        repo = await (_repoPrefetch ??
            _tryAutoResolveRepo(detail.repoLabel!, detail.gitProvider));
      }
    } finally {
      if (mounted) setState(() => _continuing = false);
    }
    if (!mounted) {
      span.stop(phase: 'unmounted');
      return;
    }

    if (repo != null) {
      span.mark('repo-resolved', fields: {'repo': repo.fullName});
      // Auto-resolved — jump STRAIGHT into the live chat (no launcher page).
      // Branch: the conversation's branch when known, else the repo DEFAULT.
      // Hands off to the warming chat; sandbox.warmup span takes over timing.
      span.stop(phase: 'handoff', fields: {'lane': 'auto-repo'});
      unawaited(openFreshChat(
        ref: ref,
        router: router,
        fullName: repo.fullName,
        gitProvider: repo.gitProvider,
        branch: detail.branch,
        resumeSeed: resumeSeed,
      ));
      return;
    }

    // Genuinely couldn't match a repo the user can access — fall back to the
    // picker so they can choose an existing project (or it'll be created on
    // clone). Carry a "From <repo>" provenance hint.
    final hint = (detail.repoLabel != null && detail.repoLabel!.trim().isNotEmpty)
        ? 'From ${detail.repoLabel} — pick the project to continue in'
        : null;
    span.mark('picker-shown');
    final picked = await _showRepoPicker(hint);
    if (picked == null) {
      span.stop(phase: 'picker-cancelled');
      return;
    }
    if (!mounted) {
      span.stop(phase: 'unmounted');
      return;
    }

    span.stop(phase: 'handoff', fields: {'lane': 'picker'});
    unawaited(openFreshChat(
      ref: ref,
      router: router,
      fullName: picked.fullName,
      gitProvider: picked.gitProvider,
      branch: detail.branch,
      resumeSeed: resumeSeed,
    ));
  }

  /// Offline "Continue in GoCode" (D4.1): open a LOCAL on-device chat seeded
  /// with the transcript instead of warming a server sandbox (which needs the
  /// network). Resolves an on-device model (default local profile if set, else
  /// the first downloaded model). With NO downloaded model an offline continue
  /// is impossible — we surface a clear "download a local model / reconnect"
  /// prompt with a one-tap route to the Model Manager.
  Future<void> _continueOffline(
    GoRouter router,
    IdeChatDetail detail,
    ResumeSeed resumeSeed,
  ) async {
    final accountId = ref.read(cacheScopeProvider);

    // Resolve the on-device model list (most-preferred first: today that's the
    // first downloaded model). A read failure ⇒ treat as "no models" so the
    // decision falls through to the "get a model" prompt rather than wedging.
    setState(() => _continuing = true);
    List<String> downloadedModelIds = const <String>[];
    try {
      final models = await ref.read(appDatabaseProvider).localModelsDao.all();
      downloadedModelIds = models.map((m) => m.id).toList(growable: false);
    } catch (_) {
      downloadedModelIds = const <String>[];
    } finally {
      if (mounted) setState(() => _continuing = false);
    }
    if (!mounted) return;

    final decision = decideOfflineContinue(
      accountId: accountId,
      downloadedModelIds: downloadedModelIds,
    );

    switch (decision.action) {
      case OfflineContinueAction.signInRequired:
        _showSnack('Sign in to continue this chat.');
        return;
      case OfflineContinueAction.getModel:
        // No on-device model → can't continue offline. Tell the user + offer the
        // Model Manager so they can download one (or reconnect for the server).
        final messenger = ScaffoldMessenger.maybeOf(context);
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: const Text(
                "You're offline. Download an on-device model to continue this "
                'chat offline, or reconnect to continue on the server.',
              ),
              action: SnackBarAction(
                label: 'Get a model',
                onPressed: () => router.pushNamed(ModelManagerScreen.routeName),
              ),
              duration: const Duration(seconds: 8),
            ),
          );
        return;
      case OfflineContinueAction.openLocalChat:
        break; // fall through to create the local chat below
    }

    // [accountId]/[modelId] are guaranteed non-null on the openLocalChat path.
    final modelId = decision.modelId!;

    // Create the local conversation, stage the resume seed under its id, select
    // the on-device model for it (so the chat routes to the LOCAL lane), and
    // open it. The transcript is shown as read-only history bubbles and folded
    // into the model's context on the first send (handled by ChatScreen).
    final repo = ref.read(localChatRepositoryProvider);
    final localId = await repo.startConversation(
      accountId: accountId!,
      id: generateConversationUuidV4(),
      repoKey: detail.repoKey,
      title: detail.title,
      modelId: modelId,
    );
    if (!mounted) return;

    ref.read(resumeSeedProvider(localId).notifier).state = resumeSeed;
    ref.read(selectedModelProfileProvider(localId).notifier).state = LlmProfile(
      name: modelId,
      model: modelId,
      kind: ProfileKind.local,
      localModelId: modelId,
    );

    router.pushNamed(
      ChatScreen.routeName,
      pathParameters: {'id': localId},
    );
  }

  void _showSnack(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Try to auto-resolve a repo label + provider against the user's linked
  /// repos. Returns the matching [Repository], or null if no confident match.
  ///
  /// Matching is intentionally SMART (UX 2026-06-17) so a synced chat almost
  /// always auto-proceeds. We enumerate the user's full repo list (empty query
  /// → the server's recent/cached repos, then all pages) rather than a text
  /// search for the raw `owner/repo` string (which GitHub often fails to match
  /// for org / collaborator repos), then match in this priority order:
  ///   1. exact `owner/repo` (case-sensitive),
  ///   2. exact `owner/repo` (case-insensitive),
  ///   3. repo-NAME only (the part after `/`, case-insensitive) — handles the
  ///      common case where the owner differs (fork / org rename / SSO alias)
  ///      but it's clearly the same project, AND only when that name is
  ///      UNAMBIGUOUS (exactly one repo with that name) so we never silently
  ///      pick the wrong one.
  Future<Repository?> _tryAutoResolveRepo(
    String repoLabel,
    String? gitProvider,
  ) async {
    final baseUrl = ref.read(serverConfigProvider).baseUrl;

    // Linked providers — await .future so we get the resolved list (a sync read
    // can catch it mid-load and yield an empty list, wrongly skipping resolve).
    final linkedProviders =
        (await ref.read(linkedProvidersControllerProvider.future))
            .map((p) => p.kind)
            .toList();
    if (linkedProviders.isEmpty) return null;

    // Search the chat's own provider first (if linked), then the rest. Use an
    // EMPTY query so we get the user's repo list (server recent/cached + paged)
    // and match locally — far more reliable than a remote text search for the
    // full `owner/repo` string. We call the SERVICE directly (not the cached
    // `gitRepositoriesSearchProvider`) so resolution is deterministic and not
    // gated by the connectivity/cache layer.
    final ordered = <String>[
      if (gitProvider != null && linkedProviders.contains(gitProvider))
        gitProvider,
      ...linkedProviders.where((p) => p != gitProvider),
    ];

    final service = ref.read(gitRepositoriesServiceProvider);
    final all = <Repository>[];
    for (final provider in ordered) {
      final result = await service.search(baseUrl: baseUrl, provider: provider);
      if (result is GitRepositoriesOk) all.addAll(result.items);
    }
    if (all.isEmpty) return null;

    final wanted = repoLabel.trim();
    final wantedLower = wanted.toLowerCase();

    // 1. Exact (case-sensitive).
    for (final r in all) {
      if (r.fullName == wanted) return r;
    }
    // 2. Exact (case-insensitive).
    for (final r in all) {
      if (r.fullName.toLowerCase() == wantedLower) return r;
    }
    // 3. Repo-name-only, but ONLY when unambiguous.
    final wantedName = wanted.contains('/')
        ? wanted.split('/').last.toLowerCase()
        : wantedLower;
    final nameMatches = all
        .where((r) =>
            (r.fullName.contains('/')
                ? r.fullName.split('/').last.toLowerCase()
                : r.fullName.toLowerCase()) ==
            wantedName)
        .toList();
    if (nameMatches.length == 1) return nameMatches.first;

    return null;
  }

  /// Show the manual repo picker bottom sheet. The [mounted] check sits
  /// immediately before the [context] use with NO await between them, so the
  /// State's context is provably valid (satisfies use_build_context_synchronously).
  Future<Repository?> _showRepoPicker(String? hint) async {
    if (!mounted) return null;
    return showModalBottomSheet<Repository>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _RepoPickerSheet(hint: hint),
    );
  }

  Widget _buildBody(
    BuildContext context,
    IdeChatDetailResult? result,
    String sourceLabel,
  ) {
    if (result is IdeChatDetailNotFound) {
      // The deep-link points at a synced chat that isn't in your library. The
      // usual cause is timing: the notification fired before the companion
      // `@trygocode/sync` finished uploading this turn (or sync is off / not
      // installed for that machine). Rather than dead-end, offer a Retry (works
      // once the upload lands) and a path to the full synced-chat list.
      return _Centered(
        icon: Icons.cloud_off,
        title: 'Chat hasn\u2019t synced yet',
        body: 'This chat isn\u2019t in your synced library yet. It may still be '
            'uploading from your computer, or sync isn\u2019t enabled for that '
            'machine. Tap Retry in a moment, or browse your synced chats.',
        onRetry: _load,
        secondaryLabel: 'View synced chats',
        onSecondary: () => context.goNamed(IdeChatsListScreen.routeName),
      );
    }
    if (result is IdeChatDetailError) {
      return _Centered(
        icon: Icons.error_outline,
        title: 'Couldn\u2019t load chat',
        body: result.message,
        onRetry: _load,
      );
    }
    if (result is! IdeChatDetailOk) {
      return const SizedBox.shrink();
    }
    final detail = result.detail;
    final theme = Theme.of(context);

    return Column(
      children: [
        // Read-only provenance banner (PRD: "clearly badged read-only").
        Container(
          key: const Key('ide_chat_readonly_banner'),
          width: double.infinity,
          color: theme.colorScheme.secondaryContainer,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.lock_outline,
                  size: 18, color: theme.colorScheme.onSecondaryContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Read-only \u00b7 synced from $sourceLabel on your computer',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
              if (detail.autopilot) ...[
                const SizedBox(width: 8),
                _AutopilotDetailBadge(),
              ],
            ],
          ),
        ),
        // "Continue in GoCode" — promote this read-only transcript into a REAL
        // live GoCode chat (own sandbox, full composer/voice/image) seeded with
        // this transcript as context. NOT a literal "resume" of the IDE session
        // (impossible — see continue_in_gocode.dart) — a new seeded chat.
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  key: const Key('ide_chat_continue_in_gocode'),
                  icon: _continuing
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_circle_outline, size: 18),
                  label: Text(_continuing ? 'Opening…' : 'Continue in GoCode'),
                  // Disabled while resolving so the ~3s gap no longer looks like
                  // a frozen tap, and to guard double-taps.
                  onPressed: _continuing
                      ? null
                      : () => _continueInGoCode(context, detail, sourceLabel),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: detail.messages.isEmpty
              ? _Centered(
                  icon: Icons.forum_outlined,
                  title: 'No messages',
                  body: 'This chat has no messages yet.',
                )
              : Builder(builder: (context) {
                  // Merge consecutive same-role messages into ONE bubble so a
                  // single agent turn (which the IDE may store as several
                  // records — text, tool call, more text, …) reads as one
                  // continuous response like any normal AI chat, instead of
                  // being chopped into many little bubbles.
                  final merged = _mergeConsecutiveByRole(detail.messages);
                  return ListView.builder(
                    key: const Key('ide_chat_message_list'),
                    controller: _scrollController,
                    padding: const EdgeInsets.all(12),
                    itemCount: merged.length,
                    itemBuilder: (context, i) =>
                        _MessageBubble(message: merged[i]),
                  );
                }),
        ),
      ],
    );
  }
}

/// Best AppBar title for a synced IDE chat. Prefers the (now capture-derived)
/// title; otherwise builds a friendly `Source · project` so the user never
/// sees a bare "IDE chat". Falls back to `Source chat` when there's no
/// project either.
String _ideChatTitle(IdeChatDetail? detail, String sourceLabel) {
  final t = detail?.title?.trim();
  if (t != null && t.isNotEmpty) return t;
  final proj = detail?.project?.trim();
  if (proj != null && proj.isNotEmpty) return '$sourceLabel \u00b7 $proj';
  return '$sourceLabel chat';
}

/// Short, greppable id for the [PerfLog] lines.
String _shortIde(String id) => id.length <= 10 ? id : id.substring(0, 10);

/// Extract a human-readable error string from a failed detail load for the
/// [PerfLog] ERROR field.
String _loadErrorOf(IdeChatDetailResult result) => switch (result) {
      IdeChatDetailError(:final message) => message,
      IdeChatDetailNotFound() => 'not found',
      _ => 'load failed',
    };

/// Collapse a message's role into the "speaker bucket" used for merging.
/// `tool` records belong to the assistant's turn (they're the agent's own
/// tool calls/results), so they merge into the surrounding assistant bubble
/// instead of spawning a standalone "Tool" bubble that chops up the response.
String _bubbleBucket(String role) => role == 'tool' ? 'assistant' : role;

/// Merge consecutive messages that share a bubble bucket into a single
/// [IdeChatMessage] so one logical turn renders as one bubble. Content is
/// joined with a blank line; the merged bubble keeps the first record's real
/// role (so a run of assistant+tool records is labelled "Assistant").
List<IdeChatMessage> _mergeConsecutiveByRole(List<IdeChatMessage> messages) {
  final out = <IdeChatMessage>[];
  for (final m in messages) {
    if (out.isNotEmpty &&
        _bubbleBucket(out.last.role) == _bubbleBucket(m.role)) {
      final prev = out.removeLast();
      // Keep a human role label: prefer the non-tool role for the merged turn.
      final mergedRole = prev.role == 'tool' ? m.role : prev.role;
      out.add(IdeChatMessage(
        role: mergedRole,
        content: '${prev.content}\n\n${m.content}',
        ts: prev.ts ?? m.ts,
      ));
    } else {
      out.add(m);
    }
  }
  return out;
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message});

  final IdeChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isUser = message.role == 'user';
    final align = isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    final bg = isUser
        ? theme.colorScheme.primaryContainer
        : theme.colorScheme.surfaceContainerHighest;
    final fg = isUser
        ? theme.colorScheme.onPrimaryContainer
        : theme.colorScheme.onSurface;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: align,
        children: [
          Text(
            _roleLabel(message.role),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Container(
            constraints: const BoxConstraints(maxWidth: 560),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(12),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            // Render the synced markdown with full formatting (headings, bold,
            // fenced code blocks, lists, links) — at parity with the live chat
            // bubble (`message_bubble.dart`). The content is still preserved
            // verbatim by the server; this only changes how it's DISPLAYED.
            // `selectable: true` so users can long-press to copy a snippet.
            child: _IdeChatMarkdown(text: message.content, textColor: fg),
          ),
        ],
      ),
    );
  }

  static String _roleLabel(String role) {
    switch (role) {
      case 'user':
        return 'You';
      case 'assistant':
        return 'Assistant';
      case 'system':
        return 'System';
      case 'tool':
        return 'Tool';
      default:
        return role;
    }
  }
}

/// "Autopilot" badge shown on the read-only banner when the synced chat
/// originated from an autonomous loop (Ralph/Homer). Matches the home-row
/// `_AutopilotBadge` styling.
class _AutopilotDetailBadge extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const Key('ide-chat-autopilot-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Text(
        'Autopilot',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: scheme.onTertiaryContainer,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }
}

/// Match a tool-call line: `\u200b[tool: <name>]`
final RegExp _kToolCallLine = RegExp(r'^\u200b\[tool: ([^\]]+)\]');

/// Match a tool-result line: `\u200b[tool result]`
final RegExp _kToolResultLine = RegExp(r'^\u200b\[tool result\]');

/// A single segment of a message — either plain markdown text or a group
/// of consecutive tool-call/tool-result chip lines.
sealed class _MessageSegment {}

class _TextSegment extends _MessageSegment {
  _TextSegment(this.text);
  final String text;
}

class _ToolChipsSegment extends _MessageSegment {
  _ToolChipsSegment(this.chips);
  /// Each entry: (isToolCall: true → tool name; isToolCall: false → null for
  /// tool result)
  final List<({bool isToolCall, String? toolName})> chips;
}

/// Split raw message content into segments. Lines matching the sentinel
/// pattern are grouped into [_ToolChipsSegment]s; all other content becomes
/// [_TextSegment]s (preserving empty lines, markdown, etc.).
List<_MessageSegment> _parseMessageSegments(String text) {
  final lines = text.split('\n');
  final segments = <_MessageSegment>[];
  final pendingText = <String>[];
  final pendingChips = <({bool isToolCall, String? toolName})>[];

  void flushText() {
    if (pendingText.isNotEmpty) {
      // Trim trailing blank lines from the text block.
      while (pendingText.isNotEmpty && pendingText.last.trim().isEmpty) {
        pendingText.removeLast();
      }
      if (pendingText.isNotEmpty) {
        segments.add(_TextSegment(pendingText.join('\n')));
      }
      pendingText.clear();
    }
  }

  void flushChips() {
    if (pendingChips.isNotEmpty) {
      segments.add(_ToolChipsSegment(List.of(pendingChips)));
      pendingChips.clear();
    }
  }

  for (final line in lines) {
    final toolCallMatch = _kToolCallLine.firstMatch(line);
    final isToolResult = _kToolResultLine.hasMatch(line);

    if (toolCallMatch != null) {
      flushText();
      pendingChips.add((isToolCall: true, toolName: toolCallMatch.group(1)));
    } else if (isToolResult) {
      flushText();
      pendingChips.add((isToolCall: false, toolName: null));
    } else {
      flushChips();
      pendingText.add(line);
    }
  }
  flushText();
  flushChips();
  return segments;
}

/// Compact chip widget for a single tool call or tool result.
class _IdeToolChip extends StatelessWidget {
  const _IdeToolChip({required this.toolName, required this.isResult});

  final String? toolName;
  final bool isResult;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final label = isResult ? 'result' : (toolName ?? 'tool');
    // Subtle, modern, quiet: a small low-contrast outline pill — no filled
    // background, no emoji, no monospace. It reads as a faint inline marker of
    // "the agent used a tool here" rather than a chunky coloured badge that
    // visually competes with the conversation text.
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.85);
    return Tooltip(
      message: isResult
          ? 'Output returned by the tool call above — part of the '
              "agent's internal workflow, not something you sent."
          : "The agent ran the '$label' tool as part of its work. "
              'Not sent by you.',
      child: Container(
        key: const ValueKey('ide-chat-tool-chip'),
        margin: const EdgeInsets.only(top: 2, bottom: 2, right: 4),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isResult
                  ? Icons.subdirectory_arrow_right
                  : Icons.bolt_outlined,
              size: 11,
              color: muted,
            ),
            const SizedBox(width: 3),
            Flexible(
              child: Text(
                isResult ? 'result' : label,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 10.5,
                  height: 1.0,
                  letterSpacing: 0.1,
                  color: muted,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Markdown renderer for a synced IDE chat message. Mirrors the live-chat
/// renderer (`message_bubble.dart`'s `_MarkdownBody`) so a synced Claude /
/// Cursor / OpenCode conversation reads identically to a native one:
/// headings, **bold**, *italic*, fenced ```code``` blocks, inline `code`,
/// lists, blockquotes and links all render. The text stays selectable so the
/// user can long-press to copy a snippet. The synced content is preserved
/// verbatim on the server — this widget only governs DISPLAY.
///
/// T2.2: Lines starting with the zero-width-space sentinel (`\u200b[tool: X]`
/// / `\u200b[tool result]`) are rendered as compact labelled chips rather than
/// raw text. Plain markdown content renders as before.
class _IdeChatMarkdown extends StatelessWidget {
  const _IdeChatMarkdown({required this.text, required this.textColor});

  final String text;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final base = theme.textTheme.bodyMedium ??
        const TextStyle(fontSize: 14, height: 1.4);
    final bodyStyle = base.copyWith(color: textColor);

    final codeBg = scheme.surfaceContainerHigh;
    final codeFg = scheme.onSurface;
    const monoFamilies = <String>['Menlo', 'monospace'];

    final codeStyle = bodyStyle.copyWith(
      fontFamilyFallback: monoFamilies,
      fontSize: (base.fontSize ?? 14) - 1,
      color: codeFg,
    );

    final mdStyle = MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: bodyStyle,
      h1: bodyStyle.copyWith(
          fontSize: (base.fontSize ?? 14) + 6, fontWeight: FontWeight.bold),
      h2: bodyStyle.copyWith(
          fontSize: (base.fontSize ?? 14) + 4, fontWeight: FontWeight.bold),
      h3: bodyStyle.copyWith(
          fontSize: (base.fontSize ?? 14) + 2, fontWeight: FontWeight.bold),
      h4: bodyStyle.copyWith(fontWeight: FontWeight.bold),
      h5: bodyStyle.copyWith(fontWeight: FontWeight.bold),
      h6: bodyStyle.copyWith(fontWeight: FontWeight.bold),
      em: bodyStyle.copyWith(fontStyle: FontStyle.italic),
      strong: bodyStyle.copyWith(fontWeight: FontWeight.bold),
      // Blockquote: readable, lightly tinted callout with a left accent
      // bar — NOT flutter_markdown's harsh default blue box. Text colour
      // stays at the bubble's foreground so it's legible on any bubble bg.
      blockquote: bodyStyle.copyWith(
        color: textColor.withValues(alpha: 0.92),
        height: 1.4,
      ),
      blockquoteDecoration: BoxDecoration(
        color: textColor.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
        border: Border(
          left: BorderSide(color: scheme.primary, width: 3),
        ),
      ),
      blockquotePadding:
          const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      a: bodyStyle.copyWith(
        color: scheme.primary,
        decoration: TextDecoration.underline,
      ),
      listBullet: bodyStyle,
      code: codeStyle,
      codeblockDecoration: BoxDecoration(
        color: codeBg,
        borderRadius: BorderRadius.circular(8),
      ),
      codeblockPadding: const EdgeInsets.all(10),
      pPadding: EdgeInsets.zero,
    );

    // T2.2: split the message into text + tool-chip segments.
    final segments = _parseMessageSegments(text.isEmpty ? ' ' : text);

    // Fast path: no tool sentinels — render the whole thing as markdown (the
    // old code path, byte-for-byte identical for messages with no tool lines).
    if (segments.length == 1 && segments.first is _TextSegment) {
      return _buildMarkdown(
          (segments.first as _TextSegment).text, mdStyle, context);
    }

    // Segmented path: mix markdown blocks + chip rows.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final seg in segments)
          switch (seg) {
            _TextSegment(:final text) =>
              _buildMarkdown(text, mdStyle, context),
            _ToolChipsSegment(:final chips) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final chip in chips)
                      _IdeToolChip(
                        toolName: chip.toolName,
                        isResult: !chip.isToolCall,
                      ),
                  ],
                ),
              ),
          },
      ],
    );
  }

  Widget _buildMarkdown(
      String data, MarkdownStyleSheet mdStyle, BuildContext context) {
    return MarkdownBody(
      data: data,
      selectable: true,
      shrinkWrap: true,
      fitContent: true,
      styleSheet: mdStyle,
      // SECURITY: synced transcripts are UNTRUSTED content from the user's IDE.
      // A markdown image (`![x](https://tracker/pixel.png)`) would otherwise be
      // auto-fetched on view, leaking the viewer's IP/device as a tracking
      // beacon. We refuse to make any outbound request: render a neutral inline
      // placeholder for every image instead of loading it. (Links are still
      // shown as text + only open on explicit tap, so they're not a beacon.)
      sizedImageBuilder: (config) {
        final theme = Theme.of(context);
        final alt = config.alt;
        final title = config.title;
        final label = (alt != null && alt.trim().isNotEmpty)
            ? alt.trim()
            : (title != null && title.trim().isNotEmpty
                ? title.trim()
                : 'image');
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.image_not_supported_outlined,
                  size: 16, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '[$label]',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Bottom-sheet repo picker for "Continue in GoCode". The imported transcript
/// has no repo the server can clone (its `workspace_path` is a string from
/// another machine), so the user picks which GoCode-visible repo the seeded
/// chat should run against. Returns the chosen [Repository] (or null if
/// dismissed). Reuses the same `/git/repositories/search` provider the
/// project list uses.
class _RepoPickerSheet extends ConsumerStatefulWidget {
  const _RepoPickerSheet({this.hint});

  final String? hint;

  @override
  ConsumerState<_RepoPickerSheet> createState() => _RepoPickerSheetState();
}

class _RepoPickerSheetState extends ConsumerState<_RepoPickerSheet> {
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final baseUrl = ref.watch(serverConfigProvider).baseUrl;
    // The OpenHands V1 `/git/repositories/search` endpoint declares `provider`
    // as a REQUIRED query param (omitting it returns 422 Unprocessable Entity),
    // so we must always scope the search to a concrete provider — exactly as
    // ProjectListScreen does. When GitLab is also linked we fan out across both
    // providers (resilient: one provider failing doesn't blank the list);
    // otherwise we pin to GitHub. This sheet previously sent `provider: null`,
    // which 422'd and surfaced a misleading "check your sign-in" error even
    // though the Projects tab loaded the same repos fine.
    final gitlabLinked =
        ref.watch(linkedProvidersControllerProvider).maybeWhen(
      data: (providers) => providers.any((p) => p.kind == 'gitlab'),
      orElse: () => false,
    );
    final reposAsync = gitlabLinked
        ? ref.watch(
            gitRepositoriesAllProvidersSearchProvider(
              GitRepositoriesAllProvidersQuery(
                baseUrl: baseUrl,
                providers: const ['github', 'gitlab'],
                query: _query,
              ),
            ),
          )
        : ref.watch(
            gitRepositoriesSearchProvider(
              GitRepositoriesQuery(
                baseUrl: baseUrl,
                query: _query,
                provider: 'github',
              ),
            ),
          );

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: 16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Continue in which project?',
                style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Pick the repo to run this chat against. The imported transcript '
                  'is added as context for the agent.',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                if (widget.hint != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    widget.hint!,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('ide_chat_continue_repo_search'),
              controller: _searchController,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search repositories',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 320,
              child: reposAsync.when(
                loading: () =>
                    const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(
                  child: Text('Could not load repositories.\n$e',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall),
                ),
                data: (result) {
                  if (result is! GitRepositoriesOk) {
                    return Center(
                      child: Text(
                        'Could not load repositories. Check your sign-in and '
                        'linked providers.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall,
                      ),
                    );
                  }
                  final items = result.items;
                  if (items.isEmpty) {
                    return Center(
                      child: Text('No repositories found.',
                          style: theme.textTheme.bodySmall),
                    );
                  }
                  return ListView.builder(
                    key: const Key('ide_chat_continue_repo_list'),
                    itemCount: items.length,
                    itemBuilder: (context, i) {
                      final r = items[i];
                      return ListTile(
                        key: Key('ide_chat_continue_repo_${r.fullName}'),
                        leading: const Icon(Icons.folder_outlined),
                        title: Text(r.fullName,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(r.gitProvider),
                        onTap: () => Navigator.of(context).pop(r),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered({
    required this.icon,
    required this.title,
    required this.body,
    this.onRetry,
    this.secondaryLabel,
    this.onSecondary,
  });

  final IconData icon;
  final String title;
  final String body;
  final VoidCallback? onRetry;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(body,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                )),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              FilledButton.tonal(onPressed: onRetry, child: const Text('Retry')),
            ],
            if (onSecondary != null && secondaryLabel != null) ...[
              const SizedBox(height: 8),
              TextButton(onPressed: onSecondary, child: Text(secondaryLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}
