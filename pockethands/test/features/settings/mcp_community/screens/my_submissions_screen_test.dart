// Widget test for the "My Submissions" surface's back-button behaviour
// (POCKETHANDS_NAV_OVERHAUL §4 T-NV-S1).
//
// T-NV-S1 asks us to ensure `my_submissions_screen.dart` has an AppBar with a
// back button "if missing". It is NOT missing: `MySubmissionsScreen` is a tab
// BODY hosted inside `McpCommunityScreen`, which owns the `Scaffold` + `AppBar`
// + the platform back arrow. The shell is reached via `pushNamed`, so the
// default `automaticallyImplyLeading: true` renders the back button. Adding an
// AppBar to the tab body would nest a second AppBar inside the `TabBarView`
// (a layout regression). This test:
//   1. locks in that the shell renders exactly ONE AppBar (guards against a
//      future "fix" that adds a nested AppBar to a tab body), and
//   2. proves that when the shell is pushed, a back arrow appears and tapping
//      it pops back (AC-1/AC-14 for this surface).
//
// Hang-free harness mirrors settings_hub_screen_test.dart (T-NV-F3) and
// linked_providers_screen_test.dart (T-NV-M3): a bare Navigator.push of a
// MaterialPageRoute, no GoRouter. Both network-touching providers are
// overridden so nothing hits the wire and pumpAndSettle settles immediately:
//   - `mySubmissionsControllerProvider`: a fake whose `refresh()` is a no-op,
//     so the tab-0 body renders its empty state without a network call.
//   - `isAdminProbeProvider`: resolved to `false` so the Admin tab stays
//     hidden and no admin-list probe runs.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp_community/mcp_community_screen.dart';
import 'package:pockethands/features/settings/mcp_community/mcp_community_state.dart';

/// No-op `refresh()` so the My Submissions tab renders its empty state with no
/// `serverConfigProvider` read, no `mcpCommunityServiceProvider` call, and no
/// network — keeping the widget test deterministic and hang-free.
class _FakeMySubmissionsController extends MySubmissionsController {
  _FakeMySubmissionsController(Ref ref) : super(ref: ref);

  @override
  Future<void> refresh() async {}
}

void main() {
  group('My Submissions back navigation (T-NV-S1)', () {
    List<Override> overrides() => [
          mySubmissionsControllerProvider
              .overrideWith((ref) => _FakeMySubmissionsController(ref)),
          isAdminProbeProvider.overrideWith((ref) async => false),
        ];

    Widget harness() => ProviderScope(
          overrides: overrides(),
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const McpCommunityScreen(),
                      ),
                    ),
                    child: const Text('open community mcps'),
                  ),
                ),
              ),
            ),
          ),
        );

    testWidgets(
        'shell renders exactly one AppBar — tab bodies add no nested AppBar',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: overrides(),
          child: const MaterialApp(home: McpCommunityScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // The shell owns the only AppBar; MySubmissionsScreen / SubmitNewScreen
      // tab bodies must NOT introduce their own (would double-stack).
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Community MCPs'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // At the root there is nothing to pop back to → no back arrow.
      expect(find.byType(BackButton), findsNothing);
    });

    testWidgets('shows a back button when pushed, and tapping it pops back',
        (tester) async {
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      await tester.tap(find.text('open community mcps'));
      await tester.pumpAndSettle();

      // Reached via push → automaticallyImplyLeading (default true, never
      // overridden on the shell's AppBar) renders the platform back arrow.
      expect(find.widgetWithText(AppBar, 'Community MCPs'), findsOneWidget);
      final backButton = find.byType(BackButton);
      expect(backButton, findsOneWidget,
          reason: 'the pushed Community MCPs shell must expose a back arrow '
              'via the default automaticallyImplyLeading');

      // BackButton.onPressed defaults to Navigator.maybePop (AC-14).
      await tester.tap(backButton);
      await tester.pumpAndSettle();

      expect(find.text('open community mcps'), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Community MCPs'), findsNothing,
          reason: 'back button must pop the Community MCPs shell off the stack');
    });
  });
}
