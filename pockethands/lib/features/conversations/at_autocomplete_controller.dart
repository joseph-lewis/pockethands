// `@` file autocomplete controller (PRD §7.8 — tracker line
// "@ autocomplete with pagination + ignore patterns + cache
// invalidation"). Built on top of [SandboxFsService] (paginated
// directory listing) so the controller only has to own the
// composer-trigger state, the in-memory cache, the ignore filter,
// and the fuzzy-rank logic. Networking is delegated.
//
// Trigger model:
//   The composer text field reports its full text + cursor offset
//   via [onTextChanged]. We detect a `@` at the cursor that sits at
//   a word boundary (start-of-string or preceded by whitespace) and
//   scan from there to the cursor; anything from `@` up to the
//   cursor (sans whitespace) is the query string. Any whitespace
//   after the `@` dismisses the overlay — typing past a chip's
//   space character means the user moved on.
//
// Browsing model:
//   `currentDirectory` starts at the conversation's repo root
//   (best-effort `/workspace/project` per PRD §2; the caller can
//   override via [setInitialDirectory]). Tapping a directory in the
//   overlay calls [descend], which sets `currentDirectory` and
//   triggers a fresh page-0 fetch. Tapping a file calls [select],
//   which replaces the `@<query>` slice in the composer text with
//   the file's full sandbox path and dismisses the overlay.
//
// Pagination:
//   First fetch sends `offset=0, limit=50`. When the user scrolls
//   to the bottom of the overlay list, [loadMore] fetches the next
//   page (offset += limit) and appends. `hasMore` is sourced from
//   the service result.
//
// Cache & invalidation:
//   We cache `Map<dirPath, List<SandboxFsEntry>>` keyed by sandbox
//   path. Re-opening the overlay on the same directory hits the
//   cache instantly. The cache is keyed by conversation id (the
//   controller itself is autoDispose family-keyed by conversation
//   id) AND by a "revision" — the latest commit SHA / branch
//   pointer observed from `/app-conversations/{id}`. The composer
//   bumps the revision via [bumpRevision] when it observes a
//   `write_file` / `create_file` / `delete_file` observation in
//   the event stream. PRD §7.8: "Invalidate the cache when the
//   agent sends an observation event for a write_file /
//   create_file / delete_file action — keeps it fresh without
//   polling."
//
// Ignore patterns:
//   A small set of hard-coded ignores covers the 90% case PRD §7.8
//   calls out: `.git`, `node_modules`, `build`, `.dart_tool`,
//   `dist`, `.next`, `__pycache__`, `.idea`, `.vscode`, `.DS_Store`.
//   Custom patterns can be supplied by the embedder (a future
//   tracker line will wire these from `.gitignore` + `.openhands/
//   ignore`). [showIgnored] flips a runtime toggle so power users
//   can see hidden entries (PRD §7.8 "Toggle in Settings → 'Show
//   hidden in @file' for power users" — the toggle UI is a future
//   tracker line; we expose the state knob today).
//
// Out of scope (per PRD §7.8 and tracker order):
//   - Multi-select (long-press → "Insert 3 files"). One-tap insert
//     is the v1 contract.
//   - `.gitignore` parsing. Hard-coded defaults are documented
//     above as the 90% solution; full semantics deferred until a
//     standalone matcher utility is needed elsewhere (see oracle
//     answer Q-20260518T171250Z-iter20-hung.md, "Open follow-ups").
//   - Server-tree pre-warming. We fetch on first `@`.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import 'sandbox_fs_service.dart';

/// Per-conversation revision key. Bumped by the chat event poller
/// whenever an `observation` event corresponding to a file mutation
/// is observed. The autocomplete controller listens to its
/// conversation's revision and clears the cache when it changes.
final atAutocompleteRevisionProvider =
    StateProvider.family<int, String>((ref, conversationId) => 0);

/// Family-keyed autoDispose StateNotifier. Mirrors the rest of the
/// conversations/* controllers in shape (auto-dispose so it tears
/// down with the ChatScreen).
final atAutocompleteControllerProvider = AutoDisposeStateNotifierProvider
    .family<AtAutocompleteController, AtAutocompleteState, String>(
  (ref, conversationId) {
    return AtAutocompleteController(
      ref: ref,
      conversationId: conversationId,
    );
  },
);

/// Default ignore patterns applied to every directory listing per
/// PRD §7.8. Match is leaf-name-based (substring exact) — keep it
/// simple; `.gitignore` parsing is explicitly out of scope.
const Set<String> kDefaultIgnoredNames = <String>{
  '.git',
  '.gitignore', // shown only with showIgnored=true; ignore by default
  'node_modules',
  'build',
  '.dart_tool',
  'dist',
  '.next',
  '__pycache__',
  '.idea',
  '.vscode',
  '.DS_Store',
};

/// Page size — PRD §7.8: "request 50 entries at a time".
const int kAtAutocompletePageSize = 50;

/// Default starting directory before the controller knows the
/// repo's checkout location. PRD §2 says the agent clones to
/// `/workspace/project/<repo>`. We start at `/workspace/project`
/// (the parent) so the user sees a list of repo folders if the
/// sandbox has more than one. Callers with a known repo full_name
/// should override via [AtAutocompleteController.setInitialDirectory].
const String kDefaultSandboxRoot = '/workspace/project';

@immutable
class AtAutocompleteState {
  const AtAutocompleteState({
    this.visible = false,
    this.query = '',
    this.triggerStart = -1,
    this.cursor = -1,
    this.currentDirectory = kDefaultSandboxRoot,
    this.entries = const <SandboxFsEntry>[],
    this.isLoading = false,
    this.hasMore = false,
    this.errorMessage,
    this.showIgnored = false,
  });

  /// True when the overlay should render.
  final bool visible;

  /// The query string typed AFTER the `@` (excluding the `@`
  /// itself). Used for fuzzy ranking + the overlay's header label.
  final String query;

  /// Offset in the composer text where the `@` sits.
  final int triggerStart;

  /// Cursor offset in the composer text at the time of the latest
  /// change. The replacement range is `[triggerStart, cursor)`.
  final int cursor;

  /// Sandbox path currently being browsed.
  final String currentDirectory;

  /// Entries loaded so far for [currentDirectory], post-ignore.
  /// Pagination appends to this list.
  final List<SandboxFsEntry> entries;

  /// True while a page fetch is in flight (initial OR `loadMore`).
  final bool isLoading;

  /// True when there's at least one more page to fetch.
  final bool hasMore;

  /// Non-null when the latest fetch failed; rendered as an inline
  /// "Couldn't load workspace files — tap to retry" banner per PRD
  /// §7.8. Cleared on next successful fetch.
  final String? errorMessage;

  /// Power-user toggle (PRD §7.8 "Toggle in Settings → 'Show hidden
  /// in @file' for power users"). False by default; flip via
  /// [AtAutocompleteController.setShowIgnored].
  final bool showIgnored;

  /// Fuzzy-filtered + ranked view over [entries] suitable for
  /// rendering. Folders surface above files at the same rank, and
  /// shorter names beat longer names at the same rank (so
  /// `lib/` beats `lib_helper/` for query `lib`). Empty query
  /// shows everything in original order.
  List<SandboxFsEntry> get filteredEntries {
    if (query.isEmpty) return entries;
    final q = query.toLowerCase();
    final scored = <_ScoredEntry>[];
    for (final e in entries) {
      final n = e.name.toLowerCase();
      if (!_fuzzyMatch(n, q)) continue;
      scored.add(_ScoredEntry(e, _fuzzyScore(n, q)));
    }
    scored.sort((a, b) {
      // Higher score first.
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      // Directories first.
      if (a.entry.isDirectory != b.entry.isDirectory) {
        return a.entry.isDirectory ? -1 : 1;
      }
      // Shorter names first.
      final byLen = a.entry.name.length.compareTo(b.entry.name.length);
      if (byLen != 0) return byLen;
      // Stable alphabetical tie-breaker.
      return a.entry.name.compareTo(b.entry.name);
    });
    return [for (final s in scored) s.entry];
  }

  AtAutocompleteState copyWith({
    bool? visible,
    String? query,
    int? triggerStart,
    int? cursor,
    String? currentDirectory,
    List<SandboxFsEntry>? entries,
    bool? isLoading,
    bool? hasMore,
    Object? errorMessage = _sentinel,
    bool? showIgnored,
  }) {
    return AtAutocompleteState(
      visible: visible ?? this.visible,
      query: query ?? this.query,
      triggerStart: triggerStart ?? this.triggerStart,
      cursor: cursor ?? this.cursor,
      currentDirectory: currentDirectory ?? this.currentDirectory,
      entries: entries ?? this.entries,
      isLoading: isLoading ?? this.isLoading,
      hasMore: hasMore ?? this.hasMore,
      errorMessage: identical(errorMessage, _sentinel)
          ? this.errorMessage
          : errorMessage as String?,
      showIgnored: showIgnored ?? this.showIgnored,
    );
  }

  static const Object _sentinel = Object();
}

class _ScoredEntry {
  const _ScoredEntry(this.entry, this.score);
  final SandboxFsEntry entry;
  final int score;
}

/// Subsequence-match scoring: each in-order char in [q] that's
/// found in [name] earns a point; consecutive matches earn a bonus;
/// a prefix match (the very first char of [name] starts the chain)
/// earns a large bonus. Used by [AtAutocompleteState.filteredEntries].
@visibleForTesting
int fuzzyScoreForTest(String name, String query) => _fuzzyScore(name, query);

@visibleForTesting
bool fuzzyMatchForTest(String name, String query) => _fuzzyMatch(name, query);

bool _fuzzyMatch(String name, String query) {
  if (query.isEmpty) return true;
  var qi = 0;
  for (var i = 0; i < name.length && qi < query.length; i++) {
    if (name.codeUnitAt(i) == query.codeUnitAt(qi)) qi++;
  }
  return qi == query.length;
}

int _fuzzyScore(String name, String query) {
  if (query.isEmpty) return 0;
  var score = 0;
  var qi = 0;
  var lastMatch = -2;
  for (var i = 0; i < name.length && qi < query.length; i++) {
    if (name.codeUnitAt(i) == query.codeUnitAt(qi)) {
      score += 1;
      if (i == 0 && qi == 0) score += 8; // prefix bonus
      if (i == lastMatch + 1) score += 3; // consecutive bonus
      lastMatch = i;
      qi++;
    }
  }
  if (qi < query.length) return 0;
  return score;
}

/// Trigger-detection result returned by [detectTrigger].
@immutable
class AtTrigger {
  const AtTrigger({required this.triggerStart, required this.query});
  final int triggerStart;
  final String query;
}

/// Inspect [text] and [cursor]: is there an active `@…` slice
/// ending at [cursor]? Returns null if the trigger isn't live.
///
/// Rules:
///   - The `@` must sit at the start of [text] OR be preceded by a
///     whitespace character.
///   - Everything from `@` (exclusive) up to [cursor] (exclusive)
///     is the query.
///   - The query must NOT contain whitespace — typing a space
///     dismisses the overlay (the user moved past the mention).
@visibleForTesting
AtTrigger? detectTrigger(String text, int cursor) {
  if (cursor <= 0 || cursor > text.length) return null;
  // Walk back from the cursor looking for `@`. Stop on whitespace
  // (then the trigger is not live).
  var i = cursor - 1;
  while (i >= 0) {
    final c = text.codeUnitAt(i);
    // Whitespace before finding `@` → no live trigger.
    if (_isWhitespace(c)) return null;
    if (c == 0x40 /* @ */) {
      // Verify word-boundary: start-of-string or prev char is space.
      if (i == 0 || _isWhitespace(text.codeUnitAt(i - 1))) {
        return AtTrigger(
          triggerStart: i,
          query: text.substring(i + 1, cursor),
        );
      }
      // `email@domain` — not a mention.
      return null;
    }
    i--;
  }
  return null;
}

bool _isWhitespace(int c) =>
    c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;

/// Replace the `@<query>` slice in [text] with [insertion] (the
/// selected entry's sandbox path) and return the new text + cursor
/// offset. A trailing space is appended after the insertion so the
/// next character the user types starts a fresh word.
@visibleForTesting
({String text, int cursor}) applyInsertion({
  required String text,
  required int triggerStart,
  required int cursor,
  required String insertion,
}) {
  final before = text.substring(0, triggerStart);
  final after = cursor >= text.length ? '' : text.substring(cursor);
  final combined = '$before$insertion $after';
  return (text: combined, cursor: before.length + insertion.length + 1);
}

class AtAutocompleteController extends StateNotifier<AtAutocompleteState> {
  AtAutocompleteController({
    required Ref ref,
    required this.conversationId,
  })  : _ref = ref,
        super(const AtAutocompleteState()) {
    // Listen for revision bumps — clear the cache when the
    // conversation's FS revision changes (PRD §7.8 cache invalidation).
    _revListener = _ref.listen<int>(
      atAutocompleteRevisionProvider(conversationId),
      (prev, next) {
        if (prev == next) return;
        _cache.clear();
        if (state.visible) {
          // Re-fetch the current directory so the user sees fresh
          // data immediately.
          _reload();
        }
      },
    );
  }

  final Ref _ref;
  final String conversationId;

  /// Per-directory cache of paginated entries. Keys are sandbox
  /// paths; values are the accumulated post-ignore entries fetched
  /// so far. We also track the next offset and the latest hasMore
  /// in [_cachePagination].
  final Map<String, List<SandboxFsEntry>> _cache = {};
  final Map<String, _PageMeta> _cachePagination = {};

  late final ProviderSubscription<int> _revListener;
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _revListener.close();
    super.dispose();
  }

  /// Override the starting directory before the first `@` trigger.
  /// Caller should pass the repo's clone path
  /// (`/workspace/project/<repo>`) when known.
  void setInitialDirectory(String directory) {
    if (_disposed) return;
    final normalized = _normalizeDir(directory);
    if (normalized == state.currentDirectory) return;
    state = state.copyWith(currentDirectory: normalized);
  }

  /// Flip the "show ignored entries" power-user toggle.
  void setShowIgnored(bool value) {
    if (_disposed) return;
    if (state.showIgnored == value) return;
    _cache.clear();
    _cachePagination.clear();
    state = state.copyWith(
      showIgnored: value,
      entries: const <SandboxFsEntry>[],
    );
    if (state.visible) _reload();
  }

  /// Composer's `onChanged` should call this with the full text + the
  /// cursor offset. Drives the overlay's visibility + query.
  void onTextChanged(String text, int cursor) {
    if (_disposed) return;
    final trigger = detectTrigger(text, cursor);
    if (trigger == null) {
      if (state.visible) {
        state = state.copyWith(visible: false, triggerStart: -1, query: '');
      }
      return;
    }
    final wasVisible = state.visible;
    state = state.copyWith(
      visible: true,
      query: trigger.query,
      triggerStart: trigger.triggerStart,
      cursor: cursor,
    );
    if (!wasVisible) {
      // First open → load the current directory (cache may hit).
      _loadDirectory(state.currentDirectory, reset: true);
    }
  }

  /// Tap on a directory row in the overlay.
  void descend(SandboxFsEntry entry) {
    if (_disposed || !entry.isDirectory) return;
    final dir = _normalizeDir(entry.path);
    state = state.copyWith(
      currentDirectory: dir,
      entries: const <SandboxFsEntry>[],
      isLoading: true,
      hasMore: false,
      errorMessage: null,
    );
    _loadDirectory(dir, reset: true);
  }

  /// Go up one level. No-op at root.
  void ascend() {
    if (_disposed) return;
    final cur = state.currentDirectory;
    if (cur == '/' || cur.isEmpty) return;
    final idx = cur.lastIndexOf('/');
    final parent = idx <= 0 ? '/' : cur.substring(0, idx);
    final normalized = _normalizeDir(parent);
    if (normalized == cur) return;
    state = state.copyWith(
      currentDirectory: normalized,
      entries: const <SandboxFsEntry>[],
      isLoading: true,
      hasMore: false,
      errorMessage: null,
    );
    _loadDirectory(normalized, reset: true);
  }

  /// Tap a file row — return the data the composer needs to splice
  /// the path into its text and dismiss the overlay. Caller (the
  /// chat screen) wires this through the composer.
  ///
  /// Returns null when the entry is a directory (use [descend]
  /// instead) or when no live trigger range is set.
  ({String text, int cursor})? select({
    required SandboxFsEntry entry,
    required String composerText,
  }) {
    if (_disposed || entry.isDirectory) return null;
    if (state.triggerStart < 0) return null;
    final inserted = applyInsertion(
      text: composerText,
      triggerStart: state.triggerStart,
      cursor: state.cursor.clamp(0, composerText.length),
      insertion: entry.path,
    );
    dismiss();
    return inserted;
  }

  /// Close the overlay without inserting anything.
  void dismiss() {
    if (_disposed) return;
    if (!state.visible) return;
    state = state.copyWith(
      visible: false,
      triggerStart: -1,
      query: '',
      errorMessage: null,
    );
  }

  /// Fetch the next page for the current directory.
  Future<void> loadMore() async {
    if (_disposed || !state.hasMore || state.isLoading) return;
    await _loadDirectory(state.currentDirectory, reset: false);
  }

  /// Force a re-fetch of the current directory (drops the cache for
  /// that directory). Wired to the overlay's "retry" affordance.
  Future<void> reload() async {
    if (_disposed) return;
    _cache.remove(state.currentDirectory);
    _cachePagination.remove(state.currentDirectory);
    await _loadDirectory(state.currentDirectory, reset: true);
  }

  Future<void> _reload() => reload();

  /// Bump the conversation's FS revision — call this from the chat
  /// event poller when a `write_file` / `create_file` / `delete_file`
  /// observation lands. The provider listener (set up in the ctor)
  /// drops the in-memory cache.
  static void bumpRevision(WidgetRef ref, String conversationId) {
    final notifier =
        ref.read(atAutocompleteRevisionProvider(conversationId).notifier);
    notifier.state = notifier.state + 1;
  }

  Future<void> _loadDirectory(String directory, {required bool reset}) async {
    if (_disposed) return;
    final cached = _cache[directory];
    final meta = _cachePagination[directory];
    if (reset && cached != null && cached.isNotEmpty && meta != null) {
      // Cache hit — surface immediately, no fetch.
      state = state.copyWith(
        entries: cached,
        hasMore: meta.hasMore,
        isLoading: false,
        errorMessage: null,
        currentDirectory: directory,
      );
      return;
    }

    state = state.copyWith(isLoading: true, errorMessage: null);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final service = _ref.read(sandboxFsServiceProvider);
    final offset = reset ? 0 : (meta?.nextOffset ?? 0);
    final result = await service.list(
      baseUrl: baseUrl,
      conversationId: conversationId,
      directory: directory,
      limit: kAtAutocompletePageSize,
      offset: offset,
    );
    if (_disposed) return;
    // The user may have navigated away while we were fetching — only
    // commit if the current directory is still the one we asked for.
    if (state.currentDirectory != directory) return;

    if (result is SandboxFsListOk) {
      final filtered = _applyIgnoreFilter(result.entries);
      final existing =
          reset ? const <SandboxFsEntry>[] : (cached ?? const []);
      final merged = <SandboxFsEntry>[...existing, ...filtered];
      _cache[directory] = merged;
      _cachePagination[directory] = _PageMeta(
        nextOffset: offset + result.entries.length,
        hasMore: result.hasMore,
      );
      state = state.copyWith(
        entries: merged,
        hasMore: result.hasMore,
        isLoading: false,
        errorMessage: null,
      );
    } else if (result is SandboxFsListUnauthorized) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: 'Signed out — please sign in again.',
        entries: const <SandboxFsEntry>[],
        hasMore: false,
      );
    } else if (result is SandboxFsListNotFound) {
      // Empty directory state is friendlier than a generic error.
      _cache[directory] = const <SandboxFsEntry>[];
      _cachePagination[directory] =
          const _PageMeta(nextOffset: 0, hasMore: false);
      state = state.copyWith(
        entries: const <SandboxFsEntry>[],
        hasMore: false,
        isLoading: false,
        errorMessage: null,
      );
    } else if (result is SandboxFsListError) {
      state = state.copyWith(
        isLoading: false,
        errorMessage:
            "Couldn't load workspace files — tap to retry. ${result.message}",
      );
    }
  }

  List<SandboxFsEntry> _applyIgnoreFilter(List<SandboxFsEntry> entries) {
    if (state.showIgnored) return entries;
    return [
      for (final e in entries)
        if (!kDefaultIgnoredNames.contains(e.name)) e,
    ];
  }

  /// Normalize a sandbox path: trim trailing slash (except root),
  /// collapse double slashes. Defensive — server responses can
  /// emit either shape.
  static String _normalizeDir(String path) {
    final t = path.trim();
    if (t.isEmpty) return '/';
    var n = t;
    while (n.contains('//')) {
      n = n.replaceAll('//', '/');
    }
    if (n.length > 1 && n.endsWith('/')) {
      n = n.substring(0, n.length - 1);
    }
    return n;
  }
}

class _PageMeta {
  const _PageMeta({required this.nextOffset, required this.hasMore});
  final int nextOffset;
  final bool hasMore;
}
