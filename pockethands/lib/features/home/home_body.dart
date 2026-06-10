// HomeBody — the post-onboarding landing surface body (PRD §7.1).
//
// Layout (professional two-pane "resume your work" home):
//   - TOP HALF (~50% of the available height, only when there is at
//     least one recent chat): "Recent chats" across ALL projects, newest
//     first, in its own scrollable list. Tapping a row resumes that
//     conversation. This lets the user pick up exactly where they left
//     off without first drilling into a project.
//   - BOTTOM HALF: "Projects" — every repo the user can open, sorted by
//     most-recently-worked-in (derived from the recent-chats timeline)
//     and then by the server's push order. Tapping a row opens the
//     project's detail screen where they can browse its chats / start a
//     new one.
//
// When there are NO chats yet the top section is omitted entirely (it
// would just be an empty box) and the projects list takes the full
// height. When there are no projects either, a friendly empty state with
// a "Browse projects" CTA is shown so the screen is never a dead end.
//
// Both panes share a single pull-to-refresh that re-fetches chats and
// repos together.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/server/server_config.dart';
import '../../services/push_notification_service.dart' show sourceLabelFor;
import '../conversations/chat_screen.dart';
import '../ide_chats/external_ide_chat_screen.dart';
import '../ide_chats/ide_chats_service.dart';
import '../local_models/local_chat_providers.dart';
import '../local_models/local_chat_repository.dart';
import '../projects/app_conversation.dart';
import '../projects/app_conversations_service.dart';
import '../projects/git_repositories_service.dart';
import '../projects/project_detail_screen.dart';
import '../projects/project_list_screen.dart';
import '../projects/repository.dart';
import '../../screens/ralph_dashboard_screen.dart';
import '../../services/home_search_service.dart';
import '../../widgets/ralph_status_tile.dart';
import '../settings/linked_providers/linked_provider.dart';
import '../settings/linked_providers/linked_providers_controller.dart';
import 'home_recents_expanded.dart';
import 'home_search_bar.dart';
import 'home_search_service_provider.dart';

/// How many recent chats to pull for the top pane. Plenty to fill the
/// ~50%-height list on any phone without paging.
const int kHomeRecentChatsLimit = 25;

/// GOCODE_HOME_UX §2.6: the home page renders at most this many projects.
/// When there are more, a "Browse all N projects →" row links to the full
/// [ProjectListScreen]. Keeps the home projects section glanceable instead of
/// growing unbounded.
const int kHomeProjectsCap = 8;

/// GOCODE_HOME_UX §3.1: the AI-search fallback only fires once the query is
/// at least this many characters long (avoids burning a network round-trip
/// on a one- or two-letter prefix that the user is still typing).
const int kHomeAiSearchMinChars = 3;

/// GOCODE_HOME_UX §3.1/§3.3: how long the local results must stay empty
/// before the AI fallback fires. Restarts on every keystroke, so the call
/// only goes out once the user pauses typing.
const Duration kHomeAiSearchDebounce = Duration(milliseconds: 600);

/// GOCODE_HOME_UX §3.3: an AI match at or above this confidence is treated
/// as "confident" — the matched chat/project auto-navigates after
/// [kHomeAiAutoNavigateDelay]. A match below it (down to 0.3) is still shown
/// in the "AI suggested" section but requires a manual tap (no auto-nav).
const double kHomeAiConfidentThreshold = 0.5;

/// GOCODE_HOME_UX §3.3: how long the cancel toast stays up before a confident
/// AI match auto-navigates. Tapping "Cancel" on the toast aborts the jump.
const Duration kHomeAiAutoNavigateDelay = Duration(milliseconds: 1200);

/// How often the home body silently re-fetches recent chats + projects in
/// the background while the user is sitting on the home screen. The refresh
/// is invisible: because the list renders from `chatsAsync.valueOrNull` and
/// only shows a spinner when there's no prior value, an invalidate-driven
/// refetch keeps the existing rows on screen and swaps them only once newer
/// data arrives. This is what makes a chat that finishes server-side appear
/// without the user having to pull-to-refresh (user request 2026-06-04).
const Duration kHomeBackgroundRefreshInterval = Duration(minutes: 2);

/// A row in the home "Recent chats" surface (T-N4 / FUTURE_PRD_IDE_CHAT_LINK).
///
/// The home list interleaves two kinds of recents by recency: normal in-app
/// [AppConversation]s ([HomeRecentChat]) and read-only synced IDE transcripts
/// ([HomeRecentSyncedChat]) uploaded by the optional `@trygocode/sync`
/// companion. A synced row is clearly badged read-only and taps through to the
/// [ExternalIdeChatScreen] viewer instead of the live chat screen.
@immutable
sealed class HomeRecentItem {
  const HomeRecentItem();

  /// The recency timestamp used to sort the merged list (newest first). Rows
  /// without a timestamp sink to the bottom (mirrors the chat-only sort).
  DateTime? get timestamp;
}

/// A normal in-app conversation row.
class HomeRecentChat extends HomeRecentItem {
  const HomeRecentChat(this.conv);
  final AppConversation conv;

  @override
  DateTime? get timestamp => conv.lastUpdatedAt;
}

/// A read-only synced IDE transcript row (badged, taps to the viewer).
class HomeRecentSyncedChat extends HomeRecentItem {
  const HomeRecentSyncedChat(this.summary);
  final IdeChatSummary summary;

  @override
  DateTime? get timestamp => summary.updatedAt;
}

/// Merge normal chats + synced IDE transcripts into a single recency-sorted
/// home list (newest first; null timestamps sink to the bottom, preserving
/// chats-before-synced order within the undated tail). Pure + top-level so the
/// ordering is exhaustively unit-testable without the widget tree.
List<HomeRecentItem> mergeHomeRecentItems(
  List<AppConversation> chats,
  List<IdeChatSummary> synced,
) {
  final items = <HomeRecentItem>[
    for (final c in chats) HomeRecentChat(c),
    for (final s in synced) HomeRecentSyncedChat(s),
  ];
  // Stable sort: newest-first by timestamp; undated rows sink to the bottom
  // keeping their relative (chats-then-synced) insertion order.
  mergeSortHomeRecents(items);
  return items;
}

/// In-place stable newest-first sort shared by [mergeHomeRecentItems]. Split
/// out so the null-timestamp tie-breaking is directly testable.
void mergeSortHomeRecents(List<HomeRecentItem> items) {
  final indexed = <MapEntry<int, HomeRecentItem>>[
    for (var i = 0; i < items.length; i++) MapEntry(i, items[i]),
  ];
  indexed.sort((a, b) {
    final at = a.value.timestamp;
    final bt = b.value.timestamp;
    if (at == null && bt == null) return a.key.compareTo(b.key);
    if (at == null) return 1;
    if (bt == null) return -1;
    final cmp = bt.compareTo(at);
    return cmp != 0 ? cmp : a.key.compareTo(b.key);
  });
  for (var i = 0; i < indexed.length; i++) {
    items[i] = indexed[i].value;
  }
}

/// The "resume your work" home body. Lives below the [FirstSignInBanner]
/// in [HomeScreen].
class HomeBody extends ConsumerStatefulWidget {
  const HomeBody({super.key});

  @override
  ConsumerState<HomeBody> createState() => _HomeBodyState();
}

class _HomeBodyState extends ConsumerState<HomeBody> with WidgetsBindingObserver {
  Timer? _backgroundRefreshTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startBackgroundRefresh();
  }

  @override
  void dispose() {
    _backgroundRefreshTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Pause the silent poll while backgrounded (no point fetching when the
    // user can't see it); fire one immediate refresh on resume so the list
    // is fresh the moment they come back, then resume the cadence.
    if (state == AppLifecycleState.resumed) {
      _silentRefresh();
      _startBackgroundRefresh();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _backgroundRefreshTimer?.cancel();
    }
  }

  void _startBackgroundRefresh() {
    _backgroundRefreshTimer?.cancel();
    _backgroundRefreshTimer = Timer.periodic(
      kHomeBackgroundRefreshInterval,
      (_) => _silentRefresh(),
    );
  }

  /// Invalidate the home providers WITHOUT awaiting or toggling any loading
  /// chrome. The render path keeps the prior value (`valueOrNull` +
  /// `hasValue`), so this is invisible until the fresh data lands — and the
  /// list only visibly changes if something actually changed.
  void _silentRefresh() {
    if (!mounted) return;
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final chatsQuery = AppConversationsQuery(
      baseUrl: baseUrl,
      limit: kHomeRecentChatsLimit,
    );
    final reposQuery = GitRepositoriesAllProvidersQuery(
      baseUrl: baseUrl,
      providers: homeLinkedProviderKinds(ref),
    );
    ref.invalidate(appConversationsSearchProvider(chatsQuery));
    ref.invalidate(gitRepositoriesAllProvidersSearchProvider(reposQuery));
    // T-N4: keep the synced-IDE-chats surface fresh on the same silent cadence.
    ref.invalidate(homeSyncedIdeChatsProvider(baseUrl));
  }

  @override
  Widget build(BuildContext context) {
    final baseUrl = ref.watch(serverConfigProvider).baseUrl;

    // Recent chats across ALL projects (no `selected_repository` filter →
    // the server returns "list mine", scoped to the active account).
    final chatsQuery = AppConversationsQuery(
      baseUrl: baseUrl,
      limit: kHomeRecentChatsLimit,
    );
    final chatsAsync = ref.watch(appConversationsSearchProvider(chatsQuery));

    // T-N4: the signed-in account's synced IDE chats, surfaced read-only on the
    // home Recent list. Fails safe to an empty list (see [homeSyncedIdeChatsProvider]),
    // so this can never break the home screen or block first paint.
    final syncedAsync = ref.watch(homeSyncedIdeChatsProvider(baseUrl));

    // T-L6b1: the active account's on-device ("local") chats, unioned into the
    // SAME recent-chats list and badged "On-device". Fails safe to an empty
    // list (no account / no local chats), so this never alters the home for a
    // user who hasn't created a local chat — non-local rows stay byte-for-byte
    // unchanged.
    final localChatsAsync = ref.watch(localHomeConversationsProvider);

    // Projects: fan out across every linked provider so GitHub + GitLab
    // repos both show (T14a). We GATE the repo fetch on the linked-providers
    // list having resolved. Previously the build fell back to a GitHub-only
    // query while the linked list was still loading and then swapped to the
    // combined query once it resolved; because the repo family is
    // `autoDispose` (re-fetch on every provider-set change, no cache) the
    // GitHub-only result rendered first and GitLab repos "sometimes" didn't
    // appear until a manual Projects→GitLab visit. Watching the linked list
    // as an `AsyncValue` lets us hold the projects section in a loading state
    // until the FULL provider set is known, then fetch once with every kind —
    // so GitLab eager-loads on home mount. If the linked list errors we still
    // fall back to the GitHub-only query (GitHub is always present once
    // signed in) so the projects section never gets stuck loading.
    final linkedAsync = ref.watch(linkedProvidersControllerProvider);
    final providers = homeLinkedProviderKinds(ref);
    final reposQuery = GitRepositoriesAllProvidersQuery(
      baseUrl: baseUrl,
      providers: providers,
    );
    final AsyncValue<GitRepositoriesResult> reposAsync =
        linkedAsync.isLoading && !linkedAsync.hasValue
            ? const AsyncValue<GitRepositoriesResult>.loading()
            : ref.watch(gitRepositoriesAllProvidersSearchProvider(reposQuery));

    Future<void> refresh() async {
      ref.invalidate(appConversationsSearchProvider(chatsQuery));
      ref.invalidate(gitRepositoriesAllProvidersSearchProvider(reposQuery));
      ref.invalidate(homeSyncedIdeChatsProvider(baseUrl));
      await Future.wait([
        ref.read(appConversationsSearchProvider(chatsQuery).future),
        ref
            .read(gitRepositoriesAllProvidersSearchProvider(reposQuery).future)
            .catchError((_) => GitRepositoriesOk(const <Repository>[])),
        // Synced fetch never rejects (fails safe to []), but guard anyway so a
        // pull-to-refresh future never throws.
        ref
            .read(homeSyncedIdeChatsProvider(baseUrl).future)
            .catchError((_) => const <IdeChatSummary>[]),
      ]);
    }

    // GOCODE_HOME_UX §3.1: the [HomeSearchBar] is pinned in [HomeScreen]'s
    // chrome Column (above this body), so it stays put while the results
    // scroll. HomeBody just watches the shared query: while it's non-empty
    // the body swaps the normal "recent chats + projects" content for the
    // locally fuzzy-filtered results ([_SearchResults]); clearing the query
    // restores the normal content (and its pull-to-refresh).
    final query = ref.watch(homeSearchQueryProvider);
    if (query.trim().isNotEmpty) {
      // GOCODE_HOME_UX §3.6: the scope chips narrow the search to chats-only
      // or projects-only. Watched here and passed down so a chip toggle
      // re-evaluates the (filtered) results + AI fallback via
      // didUpdateWidget.
      final scope = ref.watch(homeSearchScopeProvider);
      return _SearchResults(
        chatsAsync: chatsAsync,
        reposAsync: reposAsync,
        query: query,
        scope: scope,
      );
    }

    return RefreshIndicator(
      onRefresh: refresh,
      child: _HomeContent(
        chatsAsync: chatsAsync,
        syncedAsync: syncedAsync,
        localChatsAsync: localChatsAsync,
        reposAsync: reposAsync,
        onBrowseProjects: () =>
            context.pushNamed(ProjectListScreen.routeName),
      ),
    );
  }

}

/// GOCODE_HOME_UX §3.1–§3.2: the locally fuzzy-filtered search results,
/// shown in place of the normal home content while the search query is
/// non-empty. Chats and projects are filtered independently
/// ([fuzzyFilterChats] / [fuzzyFilterRepos]) and rendered in a single
/// scroll under "Chats" / "Projects" section headers — reusing the same
/// [_RecentChatRow] / [_ProjectRow] rows as the normal home so a tapped
/// result navigates identically.
///
/// Scope note: this layer ships the LOCAL fuzzy results PLUS the AI-search
/// *trigger* (§3.3): when local search returns zero matches and the query is
/// at least [kHomeAiSearchMinChars] long, a [kHomeAiSearchDebounce] timer
/// fires the AI fallback (`HomeSearchService.aiSearch*`) and the result is
/// rendered in an "AI suggested" section. On a **confident** match
/// (`confidence >= kHomeAiConfidentThreshold`) the row is shown AND a cancel
/// toast appears that auto-navigates to it after [kHomeAiAutoNavigateDelay]
/// (§3.3) — tapping "Cancel" aborts the jump. A lower-confidence match
/// (0.3–0.5) is shown as a tappable row only. When neither local nor AI
/// search finds anything, a red no-results snackbar carrying the query text
/// is shown (§3.5, [_maybeShowNoResultsSnackBar]).
class _SearchResults extends ConsumerStatefulWidget {
  const _SearchResults({
    required this.chatsAsync,
    required this.reposAsync,
    required this.query,
    required this.scope,
  });

  final AsyncValue<AppConversationsResult> chatsAsync;
  final AsyncValue<GitRepositoriesResult> reposAsync;
  final String query;

  /// GOCODE_HOME_UX §3.6: which result kinds are in scope (chats / projects).
  /// A kind that's out of scope contributes no local results AND skips its AI
  /// fallback call.
  final HomeSearchScope scope;

  @override
  ConsumerState<_SearchResults> createState() => _SearchResultsState();
}

/// Phase of the AI fallback for the [_SearchResultsState._aiTarget] query.
enum _AiPhase { idle, debouncing, loading, done }

class _SearchResultsState extends ConsumerState<_SearchResults> {
  Timer? _debounce;

  /// Pending auto-navigate to a confident AI match (§3.3). Non-null only
  /// while the cancel toast is up; cancelled when the query changes, when
  /// the user taps "Cancel", or on dispose.
  Timer? _autoNav;

  /// The query the AI fallback is currently handling (debouncing / loading /
  /// done). Null when no AI search is in flight for the visible query — e.g.
  /// local matches exist, or the query is too short.
  String? _aiTarget;

  /// The scope ([HomeSearchScope]) the in-flight/last AI fallback was armed
  /// for. Tracked alongside [_aiTarget] so toggling a scope chip (§3.6)
  /// re-arms the fallback — e.g. re-selecting "Projects" after it was off
  /// must fire the repo AI search that the earlier run skipped.
  HomeSearchScope? _aiScope;
  _AiPhase _phase = _AiPhase.idle;
  HomeAiSearchResult _aiChat = HomeAiSearchResult.none;
  HomeAiSearchResult _aiRepo = HomeAiSearchResult.none;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _evaluate();
  }

  @override
  void didUpdateWidget(covariant _SearchResults oldWidget) {
    super.didUpdateWidget(oldWidget);
    _evaluate();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _autoNav?.cancel();
    super.dispose();
  }

  // GOCODE_HOME_UX §3.6: a kind that's out of scope contributes no local
  // results (the chip narrows the search), so the section is omitted and the
  // AI fallback for it is skipped.
  List<AppConversation> get _localChats => widget.scope.chats
      ? fuzzyFilterChats(
          widget.query, _HomeContent._chatsFrom(widget.chatsAsync))
      : const <AppConversation>[];

  List<Repository> get _localRepos => widget.scope.projects
      ? fuzzyFilterRepos(
          widget.query, _HomeContent._reposFrom(widget.reposAsync))
      : const <Repository>[];

  /// Decide whether the AI fallback should (re)arm for the current query.
  /// Called from [didChangeDependencies]/[didUpdateWidget] (NOT [build]), so
  /// the field mutations are picked up by the build that always follows —
  /// no `setState` needed here. The async timer callback does its own
  /// `setState` once it lands.
  void _evaluate() {
    final q = widget.query.trim();
    final qualifies = _localChats.isEmpty &&
        _localRepos.isEmpty &&
        q.length >= kHomeAiSearchMinChars;

    if (!qualifies) {
      // Local matches appeared (or the query got too short) → stand down.
      _debounce?.cancel();
      _debounce = null;
      _cancelAutoNav();
      _aiTarget = null;
      _aiScope = null;
      _phase = _AiPhase.idle;
      _aiChat = HomeAiSearchResult.none;
      _aiRepo = HomeAiSearchResult.none;
      return;
    }

    // Already debouncing / loading / done for exactly this query AND scope →
    // leave it. A scope change (§3.6) re-arms so the newly-included kind's AI
    // fallback fires.
    if (_aiTarget == widget.query && _aiScope == widget.scope) return;

    // New qualifying query (or scope) → restart the debounce window (and drop
    // any cancel toast / pending auto-nav left over from the previous query).
    _debounce?.cancel();
    _cancelAutoNav();
    _aiTarget = widget.query;
    _aiScope = widget.scope;
    _phase = _AiPhase.debouncing;
    _aiChat = HomeAiSearchResult.none;
    _aiRepo = HomeAiSearchResult.none;
    _debounce = Timer(
        kHomeAiSearchDebounce, () => _runAiSearch(widget.query, widget.scope));
  }

  Future<void> _runAiSearch(String q, HomeSearchScope scope) async {
    if (!mounted || _aiTarget != q || _aiScope != scope) return;
    setState(() => _phase = _AiPhase.loading);

    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(homeSearchServiceProvider);
    // Chat + repo fallbacks run together — the unified results list shows
    // whichever the LLM is confident about (§3.3/§3.4). A kind that's out of
    // scope (§3.6) skips its call and stays [HomeAiSearchResult.none].
    final results = await Future.wait([
      scope.chats
          ? service.aiSearchChats(baseUrl: baseUrl, query: q)
          : Future.value(HomeAiSearchResult.none),
      scope.projects
          ? service.aiSearchRepos(baseUrl: baseUrl, query: q)
          : Future.value(HomeAiSearchResult.none),
    ]);

    // Bail if the query/scope moved on (or we were disposed) while in flight.
    if (!mounted || _aiTarget != q || _aiScope != scope) return;
    setState(() {
      _aiChat = results[0];
      _aiRepo = results[1];
      _phase = _AiPhase.done;
    });
    // GOCODE_HOME_UX §3.3: a confident match auto-navigates after a short,
    // cancellable delay. Scheduled here (the one-shot moment the result
    // lands) rather than in build so a rebuild never re-arms it.
    _maybeScheduleAutoNav();
    // GOCODE_HOME_UX §3.5: when neither local fuzzy nor the AI fallback found
    // anything, surface the red no-results snackbar. Same one-shot moment as
    // the auto-nav, so a rebuild never re-fires it.
    _maybeShowNoResultsSnackBar();
  }

  /// GOCODE_HOME_UX §3.5: the no-results red snackbar. Fires once, from
  /// [_runAiSearch] (the one-shot moment the AI result lands) when BOTH the
  /// local fuzzy search AND the AI fallback turned up nothing for the current
  /// query — local is guaranteed empty on the AI path, so the only extra test
  /// is that neither the chat nor the repo AI result matched. No-op when the
  /// AI surfaced any match (it's shown as a tappable "AI suggested" row
  /// instead).
  void _maybeShowNoResultsSnackBar() {
    if (!mounted) return;
    if (_aiChat.hasMatch || _aiRepo.hasMatch) return;
    final scheme = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          key: const ValueKey('home-search-no-results-snackbar'),
          behavior: SnackBarBehavior.floating,
          backgroundColor: scheme.error,
          content: Text(
            'No results found for "${widget.query}"',
            style: TextStyle(color: scheme.onError),
          ),
        ),
      );
  }

  /// Cancel any pending auto-navigate and dismiss its cancel toast.
  void _cancelAutoNav() {
    if (_autoNav == null) return;
    _autoNav!.cancel();
    _autoNav = null;
    if (mounted) ScaffoldMessenger.of(context).hideCurrentSnackBar();
  }

  /// The confident AI match to auto-navigate to (GOCODE_HOME_UX §3.3), or
  /// null when neither the chat nor the repo result clears
  /// [kHomeAiConfidentThreshold]. Chat wins a tie; a strictly more confident
  /// repo wins outright.
  ({String label, void Function(BuildContext) go})? _confidentTarget() {
    final chatOk =
        _aiChat.hasMatch && _aiChat.confidence >= kHomeAiConfidentThreshold;
    final repoOk =
        _aiRepo.hasMatch && _aiRepo.confidence >= kHomeAiConfidentThreshold;
    if (!chatOk && !repoOk) return null;

    final preferRepo =
        repoOk && (!chatOk || _aiRepo.confidence > _aiChat.confidence);
    if (preferRepo) {
      final repo = _resolveAiRepo(_aiRepo.id!);
      return (
        label: repo.fullName,
        go: (ctx) => ctx.pushNamed(
          ProjectDetailScreen.routeName,
          queryParameters: {
            'repo': repo.fullName,
            'gitProvider': repo.gitProvider,
          },
        ),
      );
    }
    final chat = _resolveAiChat(_aiChat.id!);
    return (
      label: chat.title,
      go: (ctx) => ctx.pushNamed(
        ChatScreen.routeName,
        pathParameters: {'id': chat.id},
      ),
    );
  }

  /// Show the "Opening … — Cancel" toast and arm the auto-navigate timer
  /// for a confident AI match. No-op when there is no confident match.
  void _maybeScheduleAutoNav() {
    final target = _confidentTarget();
    if (target == null) return;

    _autoNav?.cancel();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          key: const ValueKey('home-search-autonav-toast'),
          behavior: SnackBarBehavior.floating,
          duration: kHomeAiAutoNavigateDelay,
          content: Text('Opening "${target.label}"…'),
          action: SnackBarAction(
            label: 'Cancel',
            onPressed: _cancelAutoNav,
          ),
        ),
      );

    _autoNav = Timer(kHomeAiAutoNavigateDelay, () {
      if (!mounted) return;
      _autoNav = null;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      target.go(context);
      // Clearing the query restores the normal home content behind the
      // pushed screen, so the device back button lands on a clean home.
      ref.read(homeSearchQueryProvider.notifier).state = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final chats = _localChats;
    final repos = _localRepos;
    final now = DateTime.now();
    final hasLocal = chats.isNotEmpty || repos.isNotEmpty;

    final children = <Widget>[];
    if (chats.isNotEmpty) {
      children.add(const _SectionHeader(icon: Icons.history, label: 'Chats'));
      for (var i = 0; i < chats.length; i++) {
        if (i > 0) children.add(const Divider(height: 1));
        children.add(_RecentChatRow(conv: chats[i], now: now));
      }
    }
    if (repos.isNotEmpty) {
      if (children.isNotEmpty) children.add(const Divider(height: 1));
      children.add(
        const _SectionHeader(icon: Icons.folder_outlined, label: 'Projects'),
      );
      for (var i = 0; i < repos.length; i++) {
        if (i > 0) children.add(const Divider(height: 1));
        children.add(_ProjectRow(repo: repos[i]));
      }
    }

    if (!hasLocal) {
      children.addAll(_aiChildren(context, now));
    }

    return ListView(
      key: const ValueKey('home-search-results'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 16),
      children: children,
    );
  }

  /// The AI-fallback portion of the results, shown only when there are no
  /// local matches. Drives the four phases: too-short query / no AI →
  /// inline "No matches"; debouncing or loading → the "Searching with AI…"
  /// shimmer row; done with a match → an "AI suggested" section; done with
  /// no match → the inline "No matches" placeholder.
  List<Widget> _aiChildren(BuildContext context, DateTime now) {
    final scheme = Theme.of(context).colorScheme;
    final isForThisQuery = _aiTarget == widget.query;

    Widget noMatch() => Padding(
          key: const ValueKey('home-search-no-match'),
          padding: const EdgeInsets.only(top: 48),
          child: Center(
            child: Text(
              'No matches for "${widget.query}"',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ),
        );

    if (!isForThisQuery) {
      // Query too short for the AI fallback → nothing to wait on.
      return [noMatch()];
    }

    switch (_phase) {
      case _AiPhase.idle:
        return [noMatch()];
      case _AiPhase.debouncing:
      case _AiPhase.loading:
        return [
          ListTile(
            key: const ValueKey('home-search-ai-loading'),
            leading: const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            title: const Text('Searching with AI…'),
            textColor: scheme.onSurfaceVariant,
          ),
        ];
      case _AiPhase.done:
        final rows = <Widget>[];
        final chat = _aiChat.hasMatch
            ? _resolveAiChat(_aiChat.id!)
            : null;
        final repo = _aiRepo.hasMatch
            ? _resolveAiRepo(_aiRepo.id!)
            : null;
        if (chat == null && repo == null) {
          return [noMatch()];
        }
        rows.add(
          const _SectionHeader(
            icon: Icons.auto_awesome,
            label: 'AI suggested',
          ),
        );
        if (chat != null) {
          rows.add(_RecentChatRow(conv: chat, now: now));
        }
        if (repo != null) {
          if (chat != null) rows.add(const Divider(height: 1));
          rows.add(_ProjectRow(repo: repo));
        }
        return rows;
    }
  }

  /// Resolve an AI-matched conversation id against the loaded recent chats so
  /// the row renders with its real title/status; falls back to a minimal
  /// conversation (id only) when it isn't in the loaded window — the row
  /// still navigates to the right [ChatScreen].
  AppConversation _resolveAiChat(String id) {
    for (final c in _HomeContent._chatsFrom(widget.chatsAsync)) {
      if (c.id == id) return c;
    }
    return AppConversation(id: id, title: id);
  }

  /// Resolve an AI-matched repo `full_name` against the loaded repos so the
  /// row carries the right provider/visibility; falls back to a minimal
  /// [Repository] (full_name only) when it isn't in the loaded window.
  Repository _resolveAiRepo(String fullName) {
    for (final r in _HomeContent._reposFrom(widget.reposAsync)) {
      if (r.fullName == fullName) return r;
    }
    return Repository(fullName: fullName);
  }
}

/// Build the provider list to fan repo search out across. Uses the
/// linked-providers list when resolved; otherwise GitHub-only (the
/// always-present provider once signed in).
///
/// Public (and top-level) so other home surfaces — e.g. the greeting
/// card's project count (GOCODE_HOME_UX §2.3) — can build the SAME
/// [GitRepositoriesAllProvidersQuery]. Because that query is value-equal,
/// watching an identical one shares the cached provider instance instead
/// of firing a second repo fetch.
List<String> homeLinkedProviderKinds(WidgetRef ref) {
  final linked = ref.watch(linkedProvidersControllerProvider).valueOrNull;
  if (linked == null || linked.isEmpty) return const ['github'];
  final kinds = <String>[];
  for (final LinkedProvider p in linked) {
    final k = p.kind.trim().toLowerCase();
    if (k.isNotEmpty && !kinds.contains(k)) kinds.add(k);
  }
  return kinds.isEmpty ? const ['github'] : kinds;
}

/// The conversation whose Ralph loop the home status strip should track:
/// the most-recently-updated chat (newest `lastUpdatedAt`; rows without a
/// timestamp rank last). Returns `null` when there are no chats — there is
/// then no project context to poll, so the strip renders nothing at all.
///
/// GOCODE_HOME_UX §7 step 4: "use the conversationId of the most-recently-
/// active chat as the projectId if available; otherwise omit the tile
/// entirely (no blank space)."
String? mostRecentChatProjectId(List<AppConversation> chats) {
  AppConversation? best;
  for (final c in chats) {
    if (best == null) {
      best = c;
      continue;
    }
    final ct = c.lastUpdatedAt;
    if (ct == null) continue;
    final bt = best.lastUpdatedAt;
    if (bt == null || ct.isAfter(bt)) best = c;
  }
  return best?.id;
}

/// GOCODE_HOME_UX §2.7: the Ralph status strip on the home screen.
///
/// Drops the existing [RalphStatusTile] between the greeting card and the
/// "Recent chats" section. It resolves the tile's `projectId` to the
/// most-recently-active conversation id ([mostRecentChatProjectId]) read
/// from the SAME value-equal chats query [HomeBody] / `HomeGreetingCard`
/// already watch — so it shares the cached result and adds no extra fetch.
///
/// Visibility (tracker §2.7 — "appears between greeting and chats when a
/// loop is running; absent (zero height) otherwise"):
///   - No chats → no project context → the strip renders `SizedBox.shrink()`.
///   - A chat exists but its project has no running loop → [RalphStatusTile]
///     self-collapses to `SizedBox.shrink()` (server 404 / idle status).
///   - A loop is running → the compact tile shows, between greeting + chats.
class HomeRalphStrip extends ConsumerWidget {
  const HomeRalphStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final baseUrl = ref.watch(serverConfigProvider).baseUrl;
    // SAME query object HomeBody builds → same cached provider instance.
    final chatsAsync = ref.watch(
      appConversationsSearchProvider(
        AppConversationsQuery(baseUrl: baseUrl, limit: kHomeRecentChatsLimit),
      ),
    );
    final chats = switch (chatsAsync.valueOrNull) {
      final AppConversationsOk ok => ok.items,
      _ => const <AppConversation>[],
    };
    final projectId = mostRecentChatProjectId(chats);
    if (projectId == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: RalphStatusTile(
        projectId: projectId,
        onTap: () => context.pushNamed(
          RalphDashboardScreen.routeName,
          pathParameters: {'projectId': projectId},
        ),
      ),
    );
  }
}

/// Lays out the two panes from the resolved (or still-loading) async
/// values. Kept stateless + pure so the parent owns all the watching.
class _HomeContent extends StatelessWidget {
  const _HomeContent({
    required this.chatsAsync,
    required this.syncedAsync,
    required this.localChatsAsync,
    required this.reposAsync,
    required this.onBrowseProjects,
  });

  final AsyncValue<AppConversationsResult> chatsAsync;
  final AsyncValue<List<IdeChatSummary>> syncedAsync;
  final AsyncValue<List<AppConversation>> localChatsAsync;
  final AsyncValue<GitRepositoriesResult> reposAsync;
  final VoidCallback onBrowseProjects;

  @override
  Widget build(BuildContext context) {
    final chats = _chatsFrom(chatsAsync);
    // T-L6b1: on-device chats join the SAME recents list (badged "On-device"
    // via their `local:` id prefix in [_RecentChatRow]). Empty ⇒ no change.
    final localChats = localChatsAsync.valueOrNull ?? const <AppConversation>[];
    final synced = _syncedFrom(syncedAsync);
    // T-N4 / T-L6b1: interleave server chats, on-device chats, and synced IDE
    // transcripts into one recency-sorted list (newest first).
    final recents = mergeHomeRecentItems([...chats, ...localChats], synced);
    final repos = _reposFrom(reposAsync);
    final chatsLoading = chatsAsync.isLoading && !chatsAsync.hasValue;
    final reposLoading = reposAsync.isLoading && !reposAsync.hasValue;

    // While the very first load is in flight (nothing cached yet), show a
    // single centered spinner rather than two half-height skeletons.
    if (chatsLoading && reposLoading) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 140),
          Center(child: CircularProgressIndicator()),
          SizedBox(height: 16),
          Center(child: Text('Loading your work…')),
        ],
      );
    }

    // "Recents" now spans normal chats AND synced IDE transcripts (T-N4), so
    // the top pane shows whenever EITHER source has a row.
    final hasRecents = recents.isNotEmpty;
    // Project recency is still derived from in-app chats only (synced
    // transcripts carry a bare folder name, not the `owner/repo` repos sort by).
    final orderedRepos = _sortReposByRecency(repos, chats);

    // No recents AND no projects → friendly dead-end-free empty state.
    if (!hasRecents && orderedRepos.isEmpty && !reposLoading) {
      return _EmptyState(onBrowseProjects: onBrowseProjects);
    }

    // No recents → projects take the full height (no empty top box).
    if (!hasRecents) {
      return _ProjectsPane(
        repos: orderedRepos,
        loading: reposLoading,
        fillHeight: true,
      );
    }

    // Both panes in a SINGLE scrollable column (GOCODE_HOME_UX §2.5): the
    // "Recent chats" section is collapsible (5 by default, expandable to
    // all), and the projects list follows below. Replaces the old rigid
    // 50/50 `Expanded` split so a few chats no longer waste half the screen.
    return _RecentAndProjects(
      recents: recents,
      repos: orderedRepos,
      reposLoading: reposLoading,
    );
  }

  static List<IdeChatSummary> _syncedFrom(
      AsyncValue<List<IdeChatSummary>> async) {
    return async.valueOrNull ?? const <IdeChatSummary>[];
  }

  static List<AppConversation> _chatsFrom(
      AsyncValue<AppConversationsResult> async) {
    final r = async.valueOrNull;
    if (r is AppConversationsOk) {
      final items = [...r.items];
      // Newest first. Rows without a timestamp sink to the bottom.
      items.sort((a, b) {
        final at = a.lastUpdatedAt;
        final bt = b.lastUpdatedAt;
        if (at == null && bt == null) return 0;
        if (at == null) return 1;
        if (bt == null) return -1;
        return bt.compareTo(at);
      });
      return items;
    }
    return const <AppConversation>[];
  }

  static List<Repository> _reposFrom(AsyncValue<GitRepositoriesResult> async) {
    final r = async.valueOrNull;
    if (r is GitRepositoriesOk) return r.items;
    return const <Repository>[];
  }

  /// Sort projects by "last worked in": projects that have a recent chat
  /// float to the top (ordered by that chat's timestamp), then the rest
  /// keep the server's order (which is already `pushed`-desc).
  static List<Repository> _sortReposByRecency(
    List<Repository> repos,
    List<AppConversation> chats,
  ) {
    if (repos.isEmpty) return repos;
    // repo full_name -> most-recent chat timestamp.
    final recency = <String, DateTime>{};
    for (final c in chats) {
      final repo = c.selectedRepository;
      final ts = c.lastUpdatedAt;
      if (repo == null || ts == null) continue;
      final existing = recency[repo];
      if (existing == null || ts.isAfter(existing)) recency[repo] = ts;
    }
    if (recency.isEmpty) return repos;
    // Stable sort that preserves server order within each bucket.
    final indexed = <MapEntry<int, Repository>>[
      for (var i = 0; i < repos.length; i++) MapEntry(i, repos[i]),
    ];
    indexed.sort((a, b) {
      final ra = recency[a.value.fullName];
      final rb = recency[b.value.fullName];
      if (ra != null && rb != null) {
        final cmp = rb.compareTo(ra);
        if (cmp != 0) return cmp;
      } else if (ra != null) {
        return -1;
      } else if (rb != null) {
        return 1;
      }
      // Same bucket → preserve original (server) order.
      return a.key.compareTo(b.key);
    });
    return [for (final e in indexed) e.value];
  }
}

/// Public reuse hook (GOCODE_CHAT_HOME_UX §2.5): sort [repos] by "last worked
/// in" using the SAME logic the home projects section applies, so the new-chat
/// picker page (`NewChatPickerScreen`) and Home always agree on project order
/// (§2.5 acceptance: "Project sort matches the home page's recency ordering").
/// Delegates to the single implementation `_HomeContent` uses on Home — do NOT
/// reimplement the sort elsewhere.
List<Repository> sortReposByRecency(
  List<Repository> repos,
  List<AppConversation> chats,
) =>
    _HomeContent._sortReposByRecency(repos, chats);

/// The single-scroll "recent chats + projects" body (GOCODE_HOME_UX §2.5).
///
/// Recent chats render at the top as a COLLAPSIBLE section: the
/// [kHomeRecentsCollapsedCount] most-recent chats by default, expandable to
/// all of them via a header chevron or the "Show N more" button. The
/// collapsed/expanded choice is persisted across app restarts via
/// [homeRecentsExpandedControllerProvider] (prefs key
/// `home.recents_expanded`). Projects follow below in the same scroll.
class _RecentAndProjects extends ConsumerWidget {
  const _RecentAndProjects({
    required this.recents,
    required this.repos,
    required this.reposLoading,
  });

  /// Recent items (normal chats + synced IDE transcripts), already merged and
  /// sorted newest-first by [_HomeContent] via [mergeHomeRecentItems].
  final List<HomeRecentItem> recents;
  final List<Repository> repos;
  final bool reposLoading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = DateTime.now();
    final expanded = ref.watch(homeRecentsExpandedControllerProvider);
    final canToggle = recents.length > kHomeRecentsCollapsedCount;
    final showAll = expanded || !canToggle;
    final visibleRecents =
        showAll ? recents : recents.take(kHomeRecentsCollapsedCount).toList();

    void toggle() =>
        ref.read(homeRecentsExpandedControllerProvider.notifier).toggle();

    final children = <Widget>[
      // Recent chats header — carries the total count in parens and (when
      // there are more than the collapsed cap) a chevron toggle.
      _SectionHeader(
        icon: Icons.history,
        label: 'Recent chats (${recents.length})',
        trailing: canToggle
            ? IconButton(
                key: const ValueKey('home-recents-toggle'),
                icon: Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                ),
                tooltip: expanded ? 'Collapse' : 'Expand',
                visualDensity: VisualDensity.compact,
                onPressed: toggle,
              )
            : null,
      ),
    ];

    for (var i = 0; i < visibleRecents.length; i++) {
      if (i > 0) children.add(const Divider(height: 1));
      final item = visibleRecents[i];
      children.add(switch (item) {
        HomeRecentChat(:final conv) => _RecentChatRow(conv: conv, now: now),
        HomeRecentSyncedChat(:final summary) =>
          _SyncedChatRow(summary: summary, now: now),
      });
    }

    // "Show N more" / "Show less" — the alternative affordance to the header
    // chevron (PRD §2.5). Only present when there are more than the cap.
    if (canToggle) {
      final remaining = recents.length - kHomeRecentsCollapsedCount;
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('home-recents-show-more'),
              onPressed: toggle,
              icon: Icon(
                expanded ? Icons.expand_less : Icons.expand_more,
                size: 18,
              ),
              label: Text(expanded ? 'Show less' : 'Show $remaining more'),
            ),
          ),
        ),
      );
    }

    children.add(const Divider(height: 1));

    // Projects section (kept in the same scroll; the dedicated full-list
    // treatment + 8-item cap is a later tracker task).
    children.add(
      _SectionHeader(
        icon: Icons.folder_outlined,
        label: 'Projects',
        trailing: TextButton(
          onPressed: () => context.pushNamed(ProjectListScreen.routeName),
          child: const Text('Browse all'),
        ),
      ),
    );
    children.addAll(_projectChildren(context, repos, reposLoading));

    return ListView(
      key: const ValueKey('home-scroll'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 16),
      children: children,
    );
  }

  /// Project rows (or the loading / empty placeholder) rendered as inline
  /// children of the outer scroll — never a nested scrollable.
  List<Widget> _projectChildren(
    BuildContext context,
    List<Repository> repos,
    bool loading,
  ) {
    if (repos.isEmpty && loading) {
      return const [
        SizedBox(height: 60),
        Center(child: CircularProgressIndicator()),
      ];
    }
    if (repos.isEmpty) {
      final scheme = Theme.of(context).colorScheme;
      return [
        const SizedBox(height: 48),
        Center(
          child: Text(
            'No projects found.',
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
        const SizedBox(height: 12),
        Center(
          child: FilledButton.tonalIcon(
            onPressed: () => context.pushNamed(ProjectListScreen.routeName),
            icon: const Icon(Icons.search),
            label: const Text('Browse projects'),
          ),
        ),
      ];
    }
    // GOCODE_HOME_UX §2.6: cap the home projects section at
    // [kHomeProjectsCap]; if there are more, append a "Browse all N
    // projects →" row that opens the full list.
    final visible = repos.take(kHomeProjectsCap).toList();
    final rows = <Widget>[];
    for (var i = 0; i < visible.length; i++) {
      if (i > 0) rows.add(const Divider(height: 1));
      rows.add(_ProjectRow(repo: visible[i]));
    }
    if (repos.length > kHomeProjectsCap) {
      rows.add(const Divider(height: 1));
      rows.add(_BrowseAllProjectsRow(total: repos.length));
    }
    return rows;
  }
}

class _RecentChatRow extends StatelessWidget {
  const _RecentChatRow({required this.conv, required this.now});
  final AppConversation conv;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final subtitleParts = <String>[
      if (conv.selectedRepository != null) conv.selectedRepository!,
      if (conv.lastUpdatedAt != null)
        _relativeTime(conv.lastUpdatedAt!, now),
    ];
    // T-L6b1: an on-device ("local:"-prefixed) chat is badged "On-device" so
    // the user can tell it never leaves the phone. Server rows keep the plain
    // text title verbatim (byte-for-byte unchanged).
    final isLocal = LocalChatRepository.isLocalId(conv.id);
    final titleText = Text(
      conv.title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: text.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
    );
    return ListTile(
      key: ValueKey('home-chat-${conv.id}'),
      leading: _StatusDot(status: conv.status),
      title: isLocal
          ? Row(
              children: [
                Flexible(child: titleText),
                const SizedBox(width: 8),
                _OnDeviceBadge(),
              ],
            )
          : titleText,
      subtitle: subtitleParts.isEmpty
          ? null
          : Text(
              subtitleParts.join('  ·  '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
      // Trailing pair: an entry point into this conversation's Ralph
      // dashboard (PRD §6 Phase 1, tracker T07 — projectId == conv.id)
      // plus the usual "open chat" chevron. The dashboard button has
      // its own tap handler so it doesn't fall through to the row's
      // onTap (which resumes the chat).
      // UX fix batch 2026-06-04 (#3): the per-row "Autopilot dashboard"
      // quick-select IconButton was removed — tapping the row simply opens the
      // chat. The Autopilot dashboard is reached from the chat screen instead
      // (and only surfaced when a loop is actually running; see issues #4/#6).
      trailing: Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
      onTap: () => context.pushNamed(
        ChatScreen.routeName,
        pathParameters: {'id': conv.id},
      ),
    );
  }
}

/// A read-only synced IDE-transcript row in the home Recent list (T-N4).
///
/// Distinguished from a live chat by a sync leading icon and a "Synced"
/// read-only badge, so the user knows it mirrors a Cursor / Claude Code /
/// OpenCode conversation from their computer (not an in-app chat). Tapping it
/// opens the [ExternalIdeChatScreen] viewer — the SAME destination an external
/// IDE notification deep-links to (T-N5), so the home surface and the push land
/// in the same place.
class _SyncedChatRow extends StatelessWidget {
  const _SyncedChatRow({required this.summary, required this.now});
  final IdeChatSummary summary;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final sourceLabel = sourceLabelFor(summary.source) ?? summary.source;
    final title = summary.title?.trim().isNotEmpty == true
        ? summary.title!.trim()
        : (summary.project?.trim().isNotEmpty == true
            ? '$sourceLabel \u00b7 ${summary.project!.trim()}'
            : '$sourceLabel chat');
    final subtitleParts = <String>[
      if (sourceLabel.isNotEmpty) sourceLabel,
      if (summary.updatedAt != null) _relativeTime(summary.updatedAt!, now),
    ];
    return ListTile(
      key: ValueKey('home-synced-chat-${summary.externalChatId}'),
      leading: Icon(Icons.cloud_sync_outlined, color: scheme.onSurfaceVariant),
      title: Row(
        children: [
          Flexible(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 8),
          _SyncedBadge(),
          if (summary.autopilot) ...[
            const SizedBox(width: 8),
            _AutopilotBadge(),
          ],
        ],
      ),
      subtitle: subtitleParts.isEmpty
          ? null
          : Text(
              subtitleParts.join('  ·  '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
      trailing: Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
      onTap: () => context.pushNamed(
        ExternalIdeChatScreen.routeName,
        pathParameters: {'id': summary.externalChatId},
      ),
    );
  }
}

/// The small "Synced" read-only marker on a [_SyncedChatRow] (T-N4).
class _SyncedBadge extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('home-synced-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Text(
        'Synced',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }
}

/// "Autopilot" badge for synced chats that originated from an autonomous
/// loop (Ralph/Homer). Matches the notification badge styling.
class _AutopilotBadge extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('home-autopilot-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Text(
        'Autopilot',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: scheme.onSecondaryContainer,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }
}

/// The small "On-device" marker on a local-chat [_RecentChatRow] (T-L6b1).
/// Mirrors [_SyncedBadge]'s visual treatment so the home list reads as one
/// coherent surface; tells the user this chat persists only on the phone and
/// never syncs to the server (PRD §4.7).
class _OnDeviceBadge extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('home-ondevice-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Text(
        'On-device',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }
}

/// A tiny coloured dot that mirrors the agent status so the user can
/// see at a glance which chats are still busy / awaiting them.
class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.status});
  final AppConversationStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (status) {
      AppConversationStatus.running => Colors.green,
      AppConversationStatus.awaitingInput => Colors.amber,
      AppConversationStatus.paused => scheme.outline,
      AppConversationStatus.error => scheme.error,
      AppConversationStatus.done => Colors.green,
      AppConversationStatus.idle => scheme.onSurfaceVariant,
      AppConversationStatus.unknown => scheme.onSurfaceVariant,
    };
    return SizedBox(
      width: 24,
      height: 40,
      child: Center(
        child: Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
      ),
    );
  }
}

/// Bottom pane (or full screen when there are no chats) — the project
/// list, sorted by most-recently-worked-in.
class _ProjectsPane extends StatelessWidget {
  const _ProjectsPane({
    required this.repos,
    required this.loading,
    required this.fillHeight,
  });
  final List<Repository> repos;
  final bool loading;

  /// When true this pane owns the whole screen (no chats), so the
  /// "browse all" action is surfaced inline.
  final bool fillHeight;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionHeader(
          icon: Icons.folder_outlined,
          label: 'Projects',
          trailing: TextButton(
            onPressed: () => context.pushNamed(ProjectListScreen.routeName),
            child: const Text('Browse all'),
          ),
        ),
        Expanded(child: _projectsBody(context)),
      ],
    );
  }

  Widget _projectsBody(BuildContext context) {
    if (repos.isEmpty && loading) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 60),
          Center(child: CircularProgressIndicator()),
        ],
      );
    }
    if (repos.isEmpty) {
      // Reachable when chats exist but repo search returned nothing (or
      // failed silently). Keep it scrollable so pull-to-refresh works.
      final scheme = Theme.of(context).colorScheme;
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 48),
          Center(
            child: Text(
              'No projects found.',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: FilledButton.tonalIcon(
              onPressed: () =>
                  context.pushNamed(ProjectListScreen.routeName),
              icon: const Icon(Icons.search),
              label: const Text('Browse projects'),
            ),
          ),
        ],
      );
    }
    // GOCODE_HOME_UX §2.6: same 8-item cap + "Browse all N projects →" row
    // as the chats-present layout, so the no-chats home stays consistent.
    final visible = repos.take(kHomeProjectsCap).toList();
    final children = <Widget>[];
    for (var i = 0; i < visible.length; i++) {
      if (i > 0) children.add(const Divider(height: 1));
      children.add(_ProjectRow(repo: visible[i]));
    }
    if (repos.length > kHomeProjectsCap) {
      children.add(const Divider(height: 1));
      children.add(_BrowseAllProjectsRow(total: repos.length));
    }
    return ListView(
      key: const ValueKey('home-projects-list'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 16),
      children: children,
    );
  }
}

class _ProjectRow extends StatelessWidget {
  const _ProjectRow({required this.repo});
  final Repository repo;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: ValueKey('home-project-${repo.fullName}'),
      leading: Icon(
        repo.isPrivate ? Icons.lock_outline : Icons.folder_outlined,
        color: scheme.onSurfaceVariant,
      ),
      title: Text(
        repo.fullName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: repo.description == null
          ? null
          : Text(
              repo.description!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
      trailing: _ProviderBadge(provider: repo.gitProvider),
      // `pushNamed` (NOT `goNamed`): pushing keeps the Home screen on the
      // navigation stack so the device back button returns here instead of
      // exiting the app. `goNamed` replaced the whole stack, which is what
      // made Android back close GoCode when switching projects.
      onTap: () => context.pushNamed(
        ProjectDetailScreen.routeName,
        queryParameters: {
          'repo': repo.fullName,
          'gitProvider': repo.gitProvider,
        },
      ),
    );
  }
}

/// GOCODE_HOME_UX §2.6: the "Browse all N projects →" row shown at the
/// bottom of the home projects section when there are more than
/// [kHomeProjectsCap] projects. Opens the full [ProjectListScreen].
class _BrowseAllProjectsRow extends StatelessWidget {
  const _BrowseAllProjectsRow({required this.total});

  /// Total number of projects (the full count, not the capped 8).
  final int total;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: const ValueKey('home-projects-browse-all'),
      leading: Icon(Icons.apps_outlined, color: scheme.primary),
      title: Text(
        'Browse all $total projects',
        style: TextStyle(
          fontWeight: FontWeight.w600,
          color: scheme.primary,
        ),
      ),
      trailing: Icon(Icons.arrow_forward, color: scheme.primary),
      onTap: () => context.pushNamed(ProjectListScreen.routeName),
    );
  }
}

/// Compact provider badge (GitHub dark / GitLab orange) — mirrors the
/// one on ProjectListScreen so the two surfaces feel coherent.
class _ProviderBadge extends StatelessWidget {
  const _ProviderBadge({required this.provider});
  final String provider;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = switch (provider.toLowerCase()) {
      'gitlab' => const Color(0xFFFC6D26),
      'github' => scheme.onSurface,
      _ => scheme.outline,
    };
    return Chip(
      label: Text(
        provider,
        style: TextStyle(
          color: scheme.surface,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
      backgroundColor: bg,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      side: BorderSide.none,
      padding: const EdgeInsets.symmetric(horizontal: 6),
    );
  }
}

/// Small section header used above each pane.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.icon,
    required this.label,
    this.trailing,
  });
  final IconData icon;
  final String label;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: text.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// Shown when the user has neither chats nor projects — never a dead end.
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onBrowseProjects});
  final VoidCallback onBrowseProjects;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    // Wrapped in a scroll view so the parent RefreshIndicator still works.
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.chat_bubble_outline,
                        size: 64, color: scheme.onSurfaceVariant),
                    const SizedBox(height: 16),
                    Text('No chats yet',
                        style: text.titleMedium, textAlign: TextAlign.center),
                    const SizedBox(height: 8),
                    Text(
                      'Tap below to pick a Git repo and start a conversation.',
                      style: text.bodyMedium
                          ?.copyWith(color: scheme.onSurfaceVariant),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: onBrowseProjects,
                      icon: const Icon(Icons.folder_open),
                      label: const Text('Browse projects'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Relative "x ago" formatter — same vocabulary as ProjectDetailScreen
/// so the two surfaces read consistently.
String _relativeTime(DateTime when, DateTime now) {
  final diff = now.difference(when);
  if (diff.isNegative) return 'just now';
  if (diff.inSeconds < 60) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  final y = when.year.toString().padLeft(4, '0');
  final m = when.month.toString().padLeft(2, '0');
  final d = when.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}
