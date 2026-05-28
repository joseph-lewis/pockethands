// Navigation/probe test for ActiveRunsScreen
// (POCKETHANDS_NAV_OVERHAUL §4 T-NV-S3).
//
// T-NV-S3 probes the orphaned QA-W3/W4/W6 routes and wires the still-orphaned
// ones into the Settings hub. The only still-orphaned, real route in that
// family is **Active Runs** (`/active`, W3): the route was registered in
// app.dart but had no in-app caller. T-NV-S3 adds a Diagnostics row that
// pushes it.
//
// This file complements the existing top-level `test/active_runs_screen_test.dart`
// (which exercises the service + the running/empty/unauthorized/error render
// paths through a fake Dio adapter). Here we lock in the two things the
// orphaned-route wiring needs:
//   1. The screen renders without crashing when pushed with a dummy provider
//      state (the T-NV-S3 "confirm it doesn't crash if pushed" probe).
//   2. Reached via push it exposes a platform back arrow whose default
//      onPressed pops the route (AC-1 / AC-8 / AC-14).
//
// The harness mirrors the proven hang-free pattern from
// linked_providers_screen_test.dart (T-NV-M3): a bare Navigator.push of a
// MaterialPageRoute (no GoRouter) plus a fake controller that resolves its
// state synchronously, so no poll timer fires and no real network / serverConfig
// plumbing runs. pumpAndSettle settles immediately.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/active_runs/active_runs_screen.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';

/// Resolves the controller state synchronously to a steady "nothing running"
/// snapshot — no poll timer, no `appConversationsServiceProvider` read, no
/// network. Keeps the widget test deterministic and hang-free.
class _FakeActiveRunsController extends ActiveRunsController {
  @override
  ActiveRunsState build() => const ActiveRunsState(
        isLoading: false,
        isRefreshing: false,
        result: AppConversationsOk([]),
      );
}

void main() {
  group('ActiveRunsScreen nav (T-NV-S3 — W3 orphaned route wired to hub)', () {
    Widget launcher() => ProviderScope(
          overrides: [
            activeRunsControllerProvider
                .overrideWith(_FakeActiveRunsController.new),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const ActiveRunsScreen(),
                      ),
                    ),
                    child: const Text('open active runs'),
                  ),
                ),
              ),
            ),
          ),
        );

    testWidgets(
        'renders without crashing when pushed with a dummy provider state',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeRunsControllerProvider
                .overrideWith(_FakeActiveRunsController.new),
          ],
          child: const MaterialApp(home: ActiveRunsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.widgetWithText(AppBar, 'Active runs'), findsOneWidget);
      expect(find.text('Nothing running'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows a back button when pushed, and tapping it pops back',
        (tester) async {
      await tester.pumpWidget(launcher());
      await tester.pumpAndSettle();

      await tester.tap(find.text('open active runs'));
      await tester.pumpAndSettle();

      // Reached via push → automaticallyImplyLeading (default true, never
      // overridden on ActiveRunsScreen's AppBar) renders the platform back
      // arrow.
      expect(find.widgetWithText(AppBar, 'Active runs'), findsOneWidget);
      final backButton = find.byType(BackButton);
      expect(backButton, findsOneWidget,
          reason: 'a push-reached screen must expose a back arrow via '
              'the default automaticallyImplyLeading');

      // BackButton.onPressed defaults to Navigator.maybePop (AC-14).
      await tester.tap(backButton);
      await tester.pumpAndSettle();

      expect(find.text('open active runs'), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Active runs'), findsNothing,
          reason: 'back button must pop ActiveRunsScreen off the stack');
    });
  });
}
