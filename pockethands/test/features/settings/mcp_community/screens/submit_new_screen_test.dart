// Widget test for the "Submit New" surface's back-button behaviour
// (POCKETHANDS_NAV_OVERHAUL §4 T-NV-S2).
//
// T-NV-S2 mirrors T-NV-S1: ensure `submit_new_screen.dart` has an AppBar with a
// back button "if missing". It is NOT missing: `SubmitNewScreen` is a tab BODY
// hosted inside `McpCommunityScreen`, which owns the `Scaffold` + `AppBar` + the
// platform back arrow. The shell is reached via `pushNamed`, so the default
// `automaticallyImplyLeading: true` renders the back button. Adding an AppBar to
// the tab body would nest a second AppBar inside the `TabBarView` (a layout
// regression). This test:
//   1. locks in that the SubmitNewScreen tab body introduces NO AppBar of its
//      own (guards against a future "fix" that nests one), and
//   2. proves that when the shell is pushed and the "Submit New" tab is active,
//      a back arrow appears and tapping it pops back (AC-1/AC-14 for this
//      surface).
//
// Hang-free harness mirrors my_submissions_screen_test.dart (T-NV-S1): a bare
// Navigator.push of a MaterialPageRoute, no GoRouter. The shell's two
// network-touching providers are overridden so nothing hits the wire and
// pumpAndSettle settles immediately:
//   - `mySubmissionsControllerProvider`: a fake whose `refresh()` is a no-op
//     (tab 0 is pre-built by the TabBarView even when "Submit New" is active).
//   - `isAdminProbeProvider`: resolved to `false` so the Admin tab stays hidden.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp_community/mcp_community_screen.dart';
import 'package:pockethands/features/settings/mcp_community/mcp_community_state.dart';
import 'package:pockethands/features/settings/mcp_community/screens/submit_new_screen.dart';

/// No-op `refresh()` so the My Submissions tab — pre-built alongside Submit New
/// by the `TabBarView` — renders without a network call, keeping the widget
/// test deterministic and hang-free.
class _FakeMySubmissionsController extends MySubmissionsController {
  _FakeMySubmissionsController(Ref ref) : super(ref: ref);

  @override
  Future<void> refresh() async {}
}

void main() {
  group('Submit New back navigation (T-NV-S2)', () {
    List<Override> overrides() => [
          mySubmissionsControllerProvider
              .overrideWith((ref) => _FakeMySubmissionsController(ref)),
          isAdminProbeProvider.overrideWith((ref) async => false),
        ];

    testWidgets('SubmitNewScreen tab body introduces no AppBar of its own',
        (tester) async {
      // Render the tab body the way the shell hosts it: inside a Scaffold body
      // with NO AppBar. If the screen wrongly added its own AppBar this would
      // find one.
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(body: SubmitNewScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppBar), findsNothing,
          reason: 'the Submit New tab body must not nest its own AppBar — the '
              'McpCommunityScreen shell owns the only AppBar');
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'pushed shell on the Submit New tab shows a back button that pops',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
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
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('open community mcps'));
      await tester.pumpAndSettle();

      // Activate the "Submit New" tab.
      await tester.tap(find.text('Submit New'));
      await tester.pumpAndSettle();

      // Sanity: we are on the Submit New surface.
      expect(find.text('Submit a community MCP'), findsOneWidget);

      // Reached via push → the shell's AppBar exposes the platform back arrow
      // via the default automaticallyImplyLeading; still exactly one AppBar.
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Community MCPs'), findsOneWidget);
      final backButton = find.byType(BackButton);
      expect(backButton, findsOneWidget,
          reason: 'the pushed Community MCPs shell must expose a back arrow '
              'while the Submit New tab is active');

      // BackButton.onPressed defaults to Navigator.maybePop (AC-14).
      await tester.tap(backButton);
      await tester.pumpAndSettle();

      expect(find.text('open community mcps'), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Community MCPs'), findsNothing,
          reason: 'back button must pop the Community MCPs shell off the stack');
    });
  });
}
