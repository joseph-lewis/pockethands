// Theme-mode controller (PRD §7.8 "Theme toggle (M8)").
//
// Tracker line: "Theme toggle (System / Light / Dark) in Settings →
// Server (see §7.8)". The PRD's verbatim spec:
//
//   - "Settings → Server tab → 'Appearance' row: System (follows OS)
//      | Light | Dark."
//   - "Persist via `shared_preferences`; apply via Riverpod theme
//      provider with `MaterialApp.themeMode`."
//
// Design notes:
//
//   - The store is hidden behind a small [ThemeModeStore] abstraction
//     so widget tests can inject an in-memory fake instead of having
//     to bootstrap the `shared_preferences` mock channel in every
//     test file. The production wiring (`PrefsThemeModeStore`) reads
//     and writes a single string key, `'theme_mode'`, with values
//     `'system' | 'light' | 'dark'`.
//
//   - `themeModeControllerProvider` is an `AsyncNotifier<ThemeMode>`
//     — it starts in the loading state during the very first frame
//     (while the prefs read is in flight) and flips to a data state
//     once `build()` resolves. Callers read `themeModeProvider`
//     instead, which projects the AsyncValue down to a concrete
//     `ThemeMode` (defaulting to `ThemeMode.dark` while loading,
//     matching the PRD's "dark by default" §6.1 invariant — the
//     first frame must NOT flash white on cold start).
//
//   - The on-disk vocabulary is the lowercased enum name. Unknown
//     values fall back to the default. We deliberately do NOT store
//     `ThemeMode.values.indexOf(...)` (which would tie the on-disk
//     format to enum ordering and break on a Flutter SDK bump).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persistence key under which the chosen [ThemeMode] is stored in
/// `shared_preferences`. Exposed so tests can pre-seed the prefs
/// mock with a specific starting state.
const String kThemeModePrefsKey = 'theme_mode';

/// Project default. Matches `MaterialApp.themeMode` in `app.dart`
/// before this iter (PRD §6.1: "this is a developer tool, not a
/// wellness app").
const ThemeMode kDefaultThemeMode = ThemeMode.dark;

/// String encoding of a [ThemeMode] for on-disk persistence.
@visibleForTesting
String encodeThemeMode(ThemeMode mode) {
  switch (mode) {
    case ThemeMode.system:
      return 'system';
    case ThemeMode.light:
      return 'light';
    case ThemeMode.dark:
      return 'dark';
  }
}

/// Inverse of [encodeThemeMode]. Returns `null` if the input does
/// not match a known value — caller is expected to fall back to
/// [kDefaultThemeMode].
@visibleForTesting
ThemeMode? decodeThemeMode(String? raw) {
  switch (raw) {
    case 'system':
      return ThemeMode.system;
    case 'light':
      return ThemeMode.light;
    case 'dark':
      return ThemeMode.dark;
    default:
      return null;
  }
}

/// Minimal persistence surface so tests can swap the
/// `shared_preferences`-backed implementation for an in-memory
/// fake without bootstrapping the platform channel.
abstract class ThemeModeStore {
  Future<ThemeMode> load();
  Future<void> save(ThemeMode mode);
}

/// Production [ThemeModeStore] backed by `shared_preferences`.
class PrefsThemeModeStore implements ThemeModeStore {
  const PrefsThemeModeStore();

  @override
  Future<ThemeMode> load() async {
    final prefs = await SharedPreferences.getInstance();
    return decodeThemeMode(prefs.getString(kThemeModePrefsKey)) ??
        kDefaultThemeMode;
  }

  @override
  Future<void> save(ThemeMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kThemeModePrefsKey, encodeThemeMode(mode));
  }
}

/// Provider for the [ThemeModeStore] implementation. Override in
/// tests with `themeModeStoreProvider.overrideWithValue(FakeStore())`.
final themeModeStoreProvider = Provider<ThemeModeStore>(
  (ref) => const PrefsThemeModeStore(),
);

/// AsyncNotifier holding the user's chosen [ThemeMode]. Loads from
/// the configured [ThemeModeStore] on first build, writes back on
/// every `setMode`.
class ThemeModeController extends AsyncNotifier<ThemeMode> {
  @override
  Future<ThemeMode> build() async {
    final store = ref.watch(themeModeStoreProvider);
    return store.load();
  }

  /// Update the active theme mode AND persist it. Concurrent calls
  /// are serialized by the Notifier framework — only the latest
  /// value wins.
  Future<void> setMode(ThemeMode mode) async {
    // Optimistic update — flip the in-memory state immediately so
    // the UI repaints on the next frame, then persist in the
    // background. If the write fails we keep the optimistic value
    // (a future cold start will fall back to whatever WAS on disk,
    // which is acceptable — the toggle is non-destructive).
    state = AsyncData(mode);
    final store = ref.read(themeModeStoreProvider);
    await store.save(mode);
  }
}

/// Async access to the persisted [ThemeMode]. Most call sites should
/// prefer [themeModeProvider] which projects this to a concrete
/// [ThemeMode] with the [kDefaultThemeMode] fallback.
final themeModeControllerProvider =
    AsyncNotifierProvider<ThemeModeController, ThemeMode>(
  ThemeModeController.new,
);

/// Concrete [ThemeMode] for `MaterialApp.themeMode`. While the
/// AsyncNotifier is still loading from disk on cold start, returns
/// [kDefaultThemeMode] — matches the PRD §6.1 invariant that the
/// app is dark by default and never flashes white on cold start.
final themeModeProvider = Provider<ThemeMode>((ref) {
  final async = ref.watch(themeModeControllerProvider);
  return async.maybeWhen(
    data: (mode) => mode,
    orElse: () => kDefaultThemeMode,
  );
});
