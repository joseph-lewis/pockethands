// Tests for the M8 tracker line:
//   "Theme toggle (System / Light / Dark) in Settings → Server (see §7.8)"
//
// Covers:
//   1. Encode/decode round-trip for ThemeMode ↔ on-disk string.
//   2. ThemeModeController.build() loads the persisted value via the
//      injected ThemeModeStore.
//   3. setMode flips the in-memory state AND writes through to the
//      store.
//   4. themeModeProvider falls back to the default while the
//      AsyncNotifier is still loading.
//   5. ServerSettingsScreen renders three radio rows and tapping one
//      persists via the store + updates the selection.
//   6. MaterialApp.themeMode is wired to themeModeProvider — flipping
//      the controller changes the runtime ThemeMode.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/server/server_settings_screen.dart';
import 'package:pockethands/features/settings/theme/theme_controller.dart';

/// In-memory [ThemeModeStore] fake. Records the last `save()` call
/// for assertions and lets tests pre-seed an initial value to verify
/// the loading path.
class _FakeThemeModeStore implements ThemeModeStore {
  _FakeThemeModeStore({this.initial = kDefaultThemeMode});
  ThemeMode initial;
  ThemeMode? lastSaved;
  int saveCount = 0;
  int loadCount = 0;

  @override
  Future<ThemeMode> load() async {
    loadCount += 1;
    return initial;
  }

  @override
  Future<void> save(ThemeMode mode) async {
    saveCount += 1;
    lastSaved = mode;
    initial = mode; // simulate persistence so a subsequent load sees it.
  }
}

void main() {
  group('encodeThemeMode / decodeThemeMode', () {
    test('round-trips each ThemeMode value', () {
      for (final mode in ThemeMode.values) {
        expect(decodeThemeMode(encodeThemeMode(mode)), mode);
      }
    });

    test('decodeThemeMode returns null for unknown strings', () {
      expect(decodeThemeMode(null), isNull);
      expect(decodeThemeMode(''), isNull);
      expect(decodeThemeMode('SYSTEM'), isNull); // case-sensitive on disk.
      expect(decodeThemeMode('twilight'), isNull);
    });

    test('encodeThemeMode emits the documented lowercase enum names',
        () {
      expect(encodeThemeMode(ThemeMode.system), 'system');
      expect(encodeThemeMode(ThemeMode.light), 'light');
      expect(encodeThemeMode(ThemeMode.dark), 'dark');
    });
  });

  group('ThemeModeController', () {
    test('build() loads from the injected store', () async {
      final store = _FakeThemeModeStore(initial: ThemeMode.light);
      final container = ProviderContainer(
        overrides: [
          themeModeStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      final loaded = await container.read(
        themeModeControllerProvider.future,
      );
      expect(loaded, ThemeMode.light);
      expect(store.loadCount, 1);
    });

    test('setMode writes through to the store and updates the projection',
        () async {
      final store = _FakeThemeModeStore(initial: ThemeMode.dark);
      final container = ProviderContainer(
        overrides: [
          themeModeStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      // Wait for the initial load to settle.
      await container.read(themeModeControllerProvider.future);
      expect(container.read(themeModeProvider), ThemeMode.dark);

      // Flip to light.
      await container
          .read(themeModeControllerProvider.notifier)
          .setMode(ThemeMode.light);
      expect(container.read(themeModeProvider), ThemeMode.light);
      expect(store.lastSaved, ThemeMode.light);
      expect(store.saveCount, 1);

      // Flip to system.
      await container
          .read(themeModeControllerProvider.notifier)
          .setMode(ThemeMode.system);
      expect(container.read(themeModeProvider), ThemeMode.system);
      expect(store.lastSaved, ThemeMode.system);
      expect(store.saveCount, 2);
    });

    test(
        'themeModeProvider falls back to the default while loading '
        '(preserves PRD §6.1 "dark by default" on cold start)', () async {
      // A store whose load() hangs simulates the cold-start window
      // BEFORE shared_preferences resolves.
      final completer = Completer<ThemeMode>();
      final hangingStore = _HangingThemeModeStore(completer);
      final container = ProviderContainer(
        overrides: [
          themeModeStoreProvider.overrideWithValue(hangingStore),
        ],
      );
      addTearDown(container.dispose);

      // Read once to kick off `build()`; do NOT await.
      // Ignoring the future is intentional: we only need the
      // controller initialised so its async state is `loading`.
      // ignore: unawaited_futures
      container.read(themeModeControllerProvider.future);

      // While loading, the projection MUST be the default.
      expect(container.read(themeModeProvider), kDefaultThemeMode);
      expect(kDefaultThemeMode, ThemeMode.dark);

      // Unblock the load so the test can tear down cleanly.
      completer.complete(ThemeMode.light);
      await container.read(themeModeControllerProvider.future);
      expect(container.read(themeModeProvider), ThemeMode.light);
    });
  });

  group('ServerSettingsScreen', () {
    Widget harness(ThemeModeStore store) {
      return ProviderScope(
        overrides: [
          themeModeStoreProvider.overrideWithValue(store),
        ],
        child: const MaterialApp(home: ServerSettingsScreen()),
      );
    }

    testWidgets(
        'renders three radio rows reflecting the persisted theme mode',
        (tester) async {
      final store = _FakeThemeModeStore(initial: ThemeMode.light);
      await tester.pumpWidget(harness(store));
      await tester.pumpAndSettle();

      expect(find.text('Appearance'), findsOneWidget);
      expect(find.text('System'), findsOneWidget);
      expect(find.text('Light'), findsOneWidget);
      expect(find.text('Dark'), findsOneWidget);

      // The "Light" radio is selected, the others aren't.
      final lightTile = tester.widget<RadioListTile<ThemeMode>>(
        find.widgetWithText(RadioListTile<ThemeMode>, 'Light'),
      );
      // ignore: deprecated_member_use
      expect(lightTile.groupValue, ThemeMode.light);
      expect(lightTile.value, ThemeMode.light);
    });

    testWidgets('tapping the System row writes through to the store',
        (tester) async {
      final store = _FakeThemeModeStore(initial: ThemeMode.dark);
      await tester.pumpWidget(harness(store));
      await tester.pumpAndSettle();

      await tester.tap(find.text('System'));
      await tester.pumpAndSettle();

      expect(store.lastSaved, ThemeMode.system);
      expect(store.saveCount, 1);

      // Selection moved: the System row's groupValue is now system.
      final systemTile = tester.widget<RadioListTile<ThemeMode>>(
        find.widgetWithText(RadioListTile<ThemeMode>, 'System'),
      );
      // ignore: deprecated_member_use
      expect(systemTile.groupValue, ThemeMode.system);
    });

    testWidgets(
        'tapping Light then Dark persists each step and reflects in the UI',
        (tester) async {
      final store = _FakeThemeModeStore(initial: ThemeMode.system);
      await tester.pumpWidget(harness(store));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Light'));
      await tester.pumpAndSettle();
      expect(store.lastSaved, ThemeMode.light);

      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(store.lastSaved, ThemeMode.dark);
      expect(store.saveCount, 2);
    });
  });

  group('MaterialApp.themeMode wiring', () {
    testWidgets(
        'themeModeProvider drives MaterialApp.themeMode and reacts to changes',
        (tester) async {
      final store = _FakeThemeModeStore(initial: ThemeMode.light);
      late WidgetRef capturedRef;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            themeModeStoreProvider.overrideWithValue(store),
          ],
          child: Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              final mode = ref.watch(themeModeProvider);
              return MaterialApp(
                themeMode: mode,
                theme: ThemeData.light(),
                darkTheme: ThemeData.dark(),
                home: const Scaffold(body: Text('hi')),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Once the persisted value loads, MaterialApp picks it up.
      MaterialApp app =
          tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.light);

      // Flipping the controller updates the rendered MaterialApp.
      await capturedRef
          .read(themeModeControllerProvider.notifier)
          .setMode(ThemeMode.dark);
      await tester.pumpAndSettle();

      app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.dark);
    });
  });
}

/// Helper [ThemeModeStore] that never resolves until the test
/// explicitly completes its future. Lets us assert what
/// `themeModeProvider` returns while the AsyncNotifier is still in
/// the loading state.
class _HangingThemeModeStore implements ThemeModeStore {
  _HangingThemeModeStore(this._loadCompleter);
  final Completer<ThemeMode> _loadCompleter;

  @override
  Future<ThemeMode> load() => _loadCompleter.future;

  @override
  Future<void> save(ThemeMode mode) async {}
}
