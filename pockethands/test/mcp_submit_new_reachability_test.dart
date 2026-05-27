// Widget test for the Submit-New reachability fix (PRD §5 T-MP-16/T-MP-17,
// AC-SUB-4). T-MP-16 added a "Request a new MCP" FAB to `MySubmissionsScreen`
// that `pushNamed`s `SubmitNewScreen.routeName`, de-orphaning the standalone
// `/settings/mcp-community/submit` deep-link route (the W-class finding). This
// test locks that wiring in: tapping the FAB pushes the Submit-New surface and
// the navigator can pop back to My Submissions.
//
// Harness: a minimal `GoRouter` with two routes — My Submissions at the root
// and Submit New at its real `routePath`/`routeName`. The push therefore goes
// through the exact `context.pushNamed(SubmitNewScreen.routeName)` call the FAB
// makes. The Submit-New route builder wraps the screen in a `Scaffold` because
// `SubmitNewScreen` is a tab BODY (no Scaffold of its own); the production
// standalone route at `app.dart:249` renders it bare, which is a separate
// nav-overlay concern filed in `docs/follow_ups.md` (PRD §2 forbids nav fixes
// here). `mySubmissionsControllerProvider` is overridden with a no-op-refresh
// fake so the list renders its empty state without a network call.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/features/settings/mcp_community/mcp_community_state.dart';
import 'package:pockethands/features/settings/mcp_community/screens/my_submissions_screen.dart';
import 'package:pockethands/features/settings/mcp_community/screens/submit_new_screen.dart';

/// No-op `refresh()` so the My Submissions tab renders its empty state with no
/// `mcpCommunityServiceProvider` call and no network — keeping the test
/// deterministic and hang-free.
class _FakeMySubmissionsController extends MySubmissionsController {
  _FakeMySubmissionsController(Ref ref) : super(ref: ref);

  @override
  Future<void> refresh() async {}
}

void main() {
  GoRouter buildRouter() => GoRouter(
        initialLocation: '/my-submissions',
        routes: [
          GoRoute(
            path: '/my-submissions',
            name: 'my-submissions-test-root',
            builder: (context, state) => const MySubmissionsScreen(),
          ),
          GoRoute(
            path: SubmitNewScreen.routePath,
            name: SubmitNewScreen.routeName,
            // Wrapped in a Scaffold so the bare tab-body form has a Material
            // ancestor in this standalone-route harness (see file header).
            builder: (context, state) =>
                const Scaffold(body: SubmitNewScreen()),
          ),
        ],
      );

  Widget harness(GoRouter router) => ProviderScope(
        overrides: [
          mySubmissionsControllerProvider
              .overrideWith((ref) => _FakeMySubmissionsController(ref)),
        ],
        child: MaterialApp.router(routerConfig: router),
      );

  testWidgets('the FAB pushes SubmitNewScreen and the stack can pop back',
      (tester) async {
    final router = buildRouter();
    await tester.pumpWidget(harness(router));
    await tester.pumpAndSettle();

    // Start on My Submissions; the FAB is present; nothing to pop yet.
    expect(find.byType(MySubmissionsScreen), findsOneWidget);
    expect(find.widgetWithText(FloatingActionButton, 'Request a new MCP'),
        findsOneWidget);
    expect(router.canPop(), isFalse,
        reason: 'at the root there is nothing to pop back to');

    // Tap the FAB → context.pushNamed(SubmitNewScreen.routeName).
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();

    // Now on the Submit-New form (route was reachable — no longer orphaned).
    expect(find.byType(SubmitNewScreen), findsOneWidget);
    expect(find.text('Submit a community MCP'), findsOneWidget);

    // It was *pushed* (not replaced), so the navigator can pop back.
    expect(router.canPop(), isTrue,
        reason: 'the FAB must push (not replace) so the user can go back');

    // Popping returns to My Submissions.
    router.pop();
    await tester.pumpAndSettle();
    expect(find.byType(MySubmissionsScreen), findsOneWidget);
    expect(find.byType(SubmitNewScreen), findsNothing);
  });
}
