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
import 'package:flutter/services.dart';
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

    // T-NV-H2 — About section (build version + tappable OpenHands docs link).
    group('About section (T-NV-H2)', () {
      testWidgets('shows the build version mirrored from pubspec',
          (tester) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: SettingsHubScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // About sits at the bottom of the scrollable hub — scroll to it.
        await tester.scrollUntilVisible(
          find.text('Version'),
          300,
          scrollable: find.byType(Scrollable).first,
        );

        expect(find.text('ABOUT'), findsOneWidget,
            reason: 'section header is uppercased by _SectionHeader');
        expect(find.text('Version'), findsOneWidget);
        // Mirrors pubspec.yaml `version: 1.0.0+1`.
        expect(find.text('1.0.0 (build 1)'), findsOneWidget);
      });

      testWidgets('tapping the docs row copies the URL and shows a SnackBar',
          (tester) async {
        // Capture what gets written to the platform clipboard channel.
        String? copied;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return null;
          },
        );
        addTearDown(() => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null));

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: SettingsHubScreen()),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('GoCode Docs'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('GoCode Docs'));
        await tester.pumpAndSettle();

        expect(copied, 'https://docs.all-hands.dev/');
        expect(find.text('Docs link copied to clipboard'), findsOneWidget);
      });

      testWidgets('tapping the Licenses row opens the LicensePage',
          (tester) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: SettingsHubScreen()),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('Open-source Licenses'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          find.text('Attribution for OpenHands and bundled Dart packages'),
          findsOneWidget,
        );

        await tester.tap(find.text('Open-source Licenses'));
        // LicensePage does async license-collection work before it can
        // settle; pump a few frames instead of pumpAndSettle to avoid
        // hanging on that background Future.
        await tester.pumpAndSettle(const Duration(seconds: 2));

        expect(find.byType(LicensePage), findsOneWidget);
        expect(find.text('GoCode'), findsWidgets);
      });
    });

    // T-NV-S3 — the orphaned Active Runs route (QA W3) is wired into the
    // Diagnostics section so it is reachable from the hub.
    group('Diagnostics → Active Runs (T-NV-S3)', () {
      testWidgets('renders an Active Runs row in the Diagnostics section',
          (tester) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: SettingsHubScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // Diagnostics sits below the fold on the default test viewport.
        await tester.scrollUntilVisible(
          find.text('Active Runs'),
          300,
          scrollable: find.byType(Scrollable).first,
        );

        expect(find.text('DIAGNOSTICS'), findsOneWidget,
            reason: 'section header is uppercased by _SectionHeader');
        expect(find.text('Active Runs'), findsOneWidget);
        expect(find.text('Conversations currently running'), findsOneWidget);
      });
    });

    // T-RC-6 — "My MCP servers" is the promoted, primary MCP entry point at
    // the top of the AI & Agents section (renamed from "MCP — Global").
    group('AI & Agents → My MCP servers (T-RC-6)', () {
      testWidgets('renders the "My MCP servers" tile with the new label',
          (tester) async {
        // Wide viewport → two-column layout builds every row eagerly, so the
        // tile is findable without scrolling.
        tester.view.physicalSize = const Size(800, 2000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: SettingsHubScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('My MCP servers'), findsOneWidget);
        // The old label is gone.
        expect(find.text('MCP — Global'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    });

    // T-NV-H3 — responsive layout: single column on phones, two columns on
    // tablet-width (>= 768dp) viewports. The two layouts carry distinct keys
    // so the test can assert which one is active at each width.
    group('responsive layout (T-NV-H3)', () {
      testWidgets('uses a single column on a 360dp narrow viewport',
          (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: SettingsHubScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(
            find.byKey(const Key('settingsHubSingleColumn')), findsOneWidget);
        expect(find.byKey(const Key('settingsHubTwoColumn')), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('uses two columns on a 768dp tablet viewport',
          (tester) async {
        tester.view.physicalSize = const Size(768, 1024);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: SettingsHubScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('settingsHubTwoColumn')), findsOneWidget);
        expect(
            find.byKey(const Key('settingsHubSingleColumn')), findsNothing);
        expect(tester.takeException(), isNull);
        // Both layouts render the same destinations — spot-check rows from
        // sections that the balanced split places in different columns.
        expect(find.text('Linked Providers'), findsOneWidget);
        expect(find.text('LLM Profiles'), findsOneWidget);
      });
    });
  });
}
