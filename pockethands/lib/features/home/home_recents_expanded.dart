// Persisted "Recent chats section is expanded" flag (GOCODE_HOME_UX §2.5).
//
// Tracker line: "Recent chats section shows 5 items by default; 'Show N
// more' expands to all. Collapsed/expanded state persists across app
// restarts."
//
// The PRD's verbatim spec (§2.5):
//   "State: persisted locally via `shared_preferences` key
//    `home.recents_expanded` (bool). Defaults to `false` (collapsed)."
//
// Design notes (mirrors `composer_mode.dart` / `onboarding_completion_store.dart`):
//   - The persistence surface is hidden behind a small
//     [HomeRecentsExpandedStore] abstraction so widget/unit tests inject an
//     in-memory fake instead of bootstrapping the `shared_preferences` mock
//     channel.
//   - The flag is exposed through a [StateNotifier] whose in-memory state
//     starts at the safe default (`false` — collapsed) and is reconciled with
//     the persisted value on the next tick via [_bootstrap]. [setExpanded] /
//     [toggle] flip the state immediately (responsive UI) and persist
//     transactionally. A late bootstrap never clobbers an explicit user
//     choice.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persistence key under which the collapsed/expanded flag is stored.
/// Verbatim from PRD §2.5.
const String kHomeRecentsExpandedPrefsKey = 'home.recents_expanded';

/// How many recent chats to show while the section is collapsed (PRD §2.5
/// — "shows the 5 most-recent chats" by default).
const int kHomeRecentsCollapsedCount = 5;

/// Minimal persistence surface so tests can swap the
/// `shared_preferences`-backed implementation for an in-memory fake.
abstract class HomeRecentsExpandedStore {
  /// Read the persisted flag. Returns `false` (collapsed — the default) if
  /// nothing has been stored yet.
  Future<bool> load();

  /// Persist [expanded]. Idempotent.
  Future<void> save(bool expanded);
}

/// Production [HomeRecentsExpandedStore] backed by `shared_preferences`.
class PrefsHomeRecentsExpandedStore implements HomeRecentsExpandedStore {
  const PrefsHomeRecentsExpandedStore();

  @override
  Future<bool> load() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(kHomeRecentsExpandedPrefsKey) ?? false;
  }

  @override
  Future<void> save(bool expanded) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kHomeRecentsExpandedPrefsKey, expanded);
  }
}

/// In-memory [HomeRecentsExpandedStore] for widget/unit tests so they don't
/// have to bootstrap the `shared_preferences` mock channel. Construct with
/// `initial: true` to simulate a returning user who expanded the section in a
/// previous session.
class InMemoryHomeRecentsExpandedStore implements HomeRecentsExpandedStore {
  InMemoryHomeRecentsExpandedStore({bool initial = false})
      : _expanded = initial;

  bool _expanded;

  /// Synchronous accessor for tests that want to assert on the persisted
  /// state without awaiting [load].
  bool get expandedForTest => _expanded;

  @override
  Future<bool> load() async => _expanded;

  @override
  Future<void> save(bool expanded) async {
    _expanded = expanded;
  }
}

/// Injectable store provider. Tests override with an
/// [InMemoryHomeRecentsExpandedStore].
final homeRecentsExpandedStoreProvider =
    Provider<HomeRecentsExpandedStore>(
  (ref) => const PrefsHomeRecentsExpandedStore(),
);

/// Controller owning the home "Recent chats" collapsed/expanded flag. The
/// in-memory state starts at `false` (collapsed — the safe default) and is
/// then reconciled with the persisted value on the next tick via
/// [_bootstrap]. [setExpanded] flips the in-memory state immediately (so the
/// UI is responsive) and persists transactionally.
///
/// Why StateNotifier (not a plain StateProvider): the flag is persisted and
/// has a side-effecting setter — the same shape as `ComposerModeController`.
class HomeRecentsExpandedController extends StateNotifier<bool> {
  HomeRecentsExpandedController({required HomeRecentsExpandedStore store})
      : _store = store,
        super(false) {
    _bootstrap();
  }

  final HomeRecentsExpandedStore _store;

  /// Set once the user explicitly toggles via [setExpanded]/[toggle]. The
  /// async [_bootstrap] must NOT clobber an explicit choice that lands while
  /// the persisted load is still in flight.
  bool _userTouched = false;

  Future<void> _bootstrap() async {
    bool persisted;
    try {
      persisted = await _store.load();
    } catch (_) {
      // Best-effort reconciliation; the safe fallback (collapsed) is already
      // the current state. Swallow load failures so a flaky prefs channel
      // never surfaces as an unhandled async error from this fire-and-forget
      // constructor call.
      return;
    }
    if (!mounted) return;
    if (!_userTouched && persisted != state) {
      state = persisted;
    }
  }

  /// Set the expanded flag, persisting it. Idempotent. Marks the controller
  /// as user-touched so a late [_bootstrap] won't override it.
  Future<void> setExpanded(bool expanded) async {
    _userTouched = true;
    state = expanded;
    await _store.save(expanded);
  }

  /// Flip collapsed ⇄ expanded.
  Future<void> toggle() => setExpanded(!state);
}

/// Riverpod provider for the home recents-expanded flag.
final homeRecentsExpandedControllerProvider =
    StateNotifierProvider<HomeRecentsExpandedController, bool>((ref) {
  return HomeRecentsExpandedController(
    store: ref.watch(homeRecentsExpandedStoreProvider),
  );
});

/// Test guard so a rename of the prefs key flips a unit test red.
@visibleForTesting
String homeRecentsExpandedPrefsKeyForTest() => kHomeRecentsExpandedPrefsKey;
