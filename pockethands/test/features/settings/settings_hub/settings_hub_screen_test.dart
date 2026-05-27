// Widget tests for SettingsHubScreen (POCKETHANDS_NAV_OVERHAUL §4 T-NV-F3).
//
// Proves the three things the tracker line requires:
//   1. The screen renders (Scaffold + AppBar titled "Settings").
//   2. The AppBar shows a back button when the screen is PUSHED onto a
//      navigator (so users reaching it from the Home gear icon can get back).
//   3. Tapping that back button pops the route (BackButton.onPressed defaults
//      to Navigator.maybePop — satisfies AC-14's maybePop requirement).
//
// The screen is a ConsumerWidget but its build() only reads Theme.of(context);
// the per-tile context.pushNamed(...) calls fire only on tap, which these
// tests never trigger. So a bare ProviderScope + MaterialApp harness is enough
// — no provider overrides and no GoRouter needed.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/settings_hub/settings_hub_screen.dart';

void main() {
  group('SettingsHubScreen', () {
    testWidgets('renders a Scaffold with an AppBar titled "Settings"',
        (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: SettingsHubScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SettingsHubScreen), findsOneWidget);
      expect(find.byType(Scaffold), findsOneWidget);
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Settings'), findsOneWidget);
      // No render exception (e.g. overflow) on the default viewport.
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows NO back button when it is the root route',
        (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: SettingsHubScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Nothing below it on the stack → automaticallyImplyLeading produces
      // no BackButton.
      expect(find.byType(BackButton), findsNothing);
    });

    testWidgets(
        'shows a back button when pushed, and tapping it pops back',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const SettingsHubScreen(),
                      ),
                    ),
                    child: const Text('open settings'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Push the Settings hub onto the navigator.
      await tester.tap(find.text('open settings'));
      await tester.pumpAndSettle();

      // The hub is now on top, with a back button in the AppBar leading slot.
      expect(find.widgetWithText(AppBar, 'Settings'), findsOneWidget);
      final backButton = find.byType(BackButton);
      expect(backButton, findsOneWidget,
          reason: 'pushed screen must expose a back arrow via '
              'automaticallyImplyLeading');

      // Tapping the back button pops back to the launcher screen.
      await tester.tap(backButton);
      await tester.pumpAndSettle();

      expect(find.text('open settings'), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Settings'), findsNothing,
          reason: 'back button must pop the Settings hub off the stack');
    });
  });
}
