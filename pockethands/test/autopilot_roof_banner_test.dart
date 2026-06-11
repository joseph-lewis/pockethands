import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/autopilot_roof_banner.dart';
import 'package:pockethands/services/ralph_api.dart';

void main() {
  group('AutopilotRoofBanner', () {
    /// Helper to build the banner in a test context.
    Widget buildBanner(RalphStatus? loopStatus) {
      return MaterialApp(
        home: Scaffold(
          body: AutopilotRoofBanner(
            conversationId: 'test-conv-123',
            loopStatus: loopStatus,
          ),
        ),
      );
    }

    testWidgets(
      'shows nothing when loopStatus is null',
      (WidgetTester tester) async {
        await tester.pumpWidget(buildBanner(null));
        expect(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')),
            findsNothing);
      },
    );

    testWidgets(
      'shows nothing when loop is in terminal state (completed)',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'completed',
          iterCurrent: 5,
          iterTotalDone: 5,
          iterTotalFailed: 0,
          trackerDone: 10,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        expect(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')),
            findsNothing);
      },
    );

    testWidgets(
      'shows banner when loop is active (running)',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 3,
          iterTotalDone: 2,
          iterTotalFailed: 0,
          trackerDone: 5,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        expect(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')),
            findsOneWidget);
      },
    );

    testWidgets(
      'displays status label correctly',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 1,
          iterTotalDone: 0,
          iterTotalFailed: 0,
          trackerDone: 0,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        expect(find.text('Running'), findsOneWidget);
      },
    );

    testWidgets(
      'displays status label for paused_question',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'paused_question',
          iterCurrent: 2,
          iterTotalDone: 1,
          iterTotalFailed: 0,
          trackerDone: 3,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        expect(find.text('Paused'), findsOneWidget);
      },
    );

    testWidgets(
      'displays status label for blocked',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'blocked',
          iterCurrent: 2,
          iterTotalDone: 1,
          iterTotalFailed: 1,
          trackerDone: 3,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        expect(find.text('Blocked'), findsOneWidget);
      },
    );

    testWidgets(
      'displays progress bar with correct value',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 5,
          iterTotalDone: 5,
          iterTotalFailed: 0,
          trackerDone: 7,
          trackerTotal: 10, // 70% progress
        );
        await tester.pumpWidget(buildBanner(status));
        // LinearProgressIndicator should be present with ~70% progress
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        final progressIndicator =
            find.byType(LinearProgressIndicator).evaluate().first.widget
                as LinearProgressIndicator;
        expect(progressIndicator.value, closeTo(0.7, 0.01));
      },
    );

    testWidgets(
      'displays iter number correctly',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 12,
          iterTotalDone: 10,
          iterTotalFailed: 1,
          trackerDone: 8,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        expect(find.text('iter 12'), findsOneWidget);
      },
    );

    testWidgets(
      'shows zero progress when tracker total is zero',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 1,
          iterTotalDone: 0,
          iterTotalFailed: 0,
          trackerDone: 0,
          trackerTotal: 0, // No tasks yet
        );
        await tester.pumpWidget(buildBanner(status));
        final progressIndicator =
            find.byType(LinearProgressIndicator).evaluate().first.widget
                as LinearProgressIndicator;
        expect(progressIndicator.value, equals(0.0));
      },
    );

    testWidgets(
      'shows chevron icon for expand affordance',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 1,
          iterTotalDone: 0,
          iterTotalFailed: 0,
          trackerDone: 0,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        expect(find.byIcon(Icons.expand_more), findsOneWidget);
      },
    );

    testWidgets(
      'is visible for paused_oracle_failures status',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'paused_oracle_failures',
          iterCurrent: 1,
          iterTotalDone: 0,
          iterTotalFailed: 0,
          trackerDone: 1,
          trackerTotal: 5,
        );
        await tester.pumpWidget(buildBanner(status));
        expect(
          find.byKey(const ValueKey('autopilot-roof-banner-collapsed')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'maintains consistent layout with long iter numbers',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 999, // Very long iter number
          iterTotalDone: 500,
          iterTotalFailed: 100,
          trackerDone: 8,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        expect(find.text('iter 999'), findsOneWidget);
        // Verify the banner still renders without overflow
        expect(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')),
            findsOneWidget);
      },
    );

    // D4.2: Expanded state tests
    testWidgets(
      'tapping collapsed banner expands it',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 3,
          iterTotalDone: 2,
          iterTotalFailed: 0,
          trackerDone: 5,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        // Initially collapsed
        expect(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('autopilot-roof-banner-expanded')),
            findsNothing);
        // Tap to expand
        await tester.tap(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')));
        await tester.pumpAndSettle();
        // Now expanded
        expect(find.byKey(const ValueKey('autopilot-roof-banner-expanded')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')),
            findsNothing);
      },
    );

    testWidgets(
      'expanded banner shows analytics sections',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 3,
          iterTotalDone: 2,
          iterTotalFailed: 0,
          trackerDone: 5,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        // Expand
        await tester.tap(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')));
        await tester.pumpAndSettle();
        // Check for analytics sections
        expect(find.text('Autopilot Analytics'), findsOneWidget);
        expect(find.text('Progress'), findsOneWidget);
        expect(find.text('Tasks'), findsOneWidget);
        expect(find.text('Tokens'), findsOneWidget);
        expect(find.text('50%'), findsOneWidget); // 5/10 = 50%
        expect(find.text('5 / 10 tasks completed'), findsOneWidget);
      },
    );

    testWidgets(
      'expanded banner shows blocker reason when blocked',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'blocked',
          iterCurrent: 5,
          iterTotalDone: 2,
          iterTotalFailed: 1,
          trackerDone: 3,
          trackerTotal: 10,
          blockedReason: 'Waiting for user input',
        );
        await tester.pumpWidget(buildBanner(status));
        // Expand
        await tester.tap(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')));
        await tester.pumpAndSettle();
        // Check blocker is shown
        expect(find.text('Blocker'), findsOneWidget);
        expect(find.text('Waiting for user input'), findsOneWidget);
      },
    );

    testWidgets(
      'expanded banner hides blocker reason when not blocked',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 3,
          iterTotalDone: 2,
          iterTotalFailed: 0,
          trackerDone: 5,
          trackerTotal: 10,
          blockedReason: null, // No blocker
        );
        await tester.pumpWidget(buildBanner(status));
        // Expand
        await tester.tap(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')));
        await tester.pumpAndSettle();
        // Blocker section should not be present
        expect(find.text('Blocker'), findsNothing);
      },
    );

    testWidgets(
      'collapse button in expanded panel collapses it',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 3,
          iterTotalDone: 2,
          iterTotalFailed: 0,
          trackerDone: 5,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        // Expand
        await tester.tap(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')));
        await tester.pumpAndSettle();
        // Now expanded — find the collapse button
        expect(find.byKey(const ValueKey('autopilot-roof-banner-expanded')),
            findsOneWidget);
        // Tap collapse button (the expand_less icon in the expanded panel)
        await tester.tap(find.byIcon(Icons.expand_less));
        await tester.pumpAndSettle();
        // Back to collapsed
        expect(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('autopilot-roof-banner-expanded')),
            findsNothing);
      },
    );

    testWidgets(
      'expanded panel shows "Full Report" button',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 3,
          iterTotalDone: 2,
          iterTotalFailed: 0,
          trackerDone: 5,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        // Expand
        await tester.tap(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')));
        await tester.pumpAndSettle();
        // Check for Full Report button
        expect(find.text('Full Report'), findsOneWidget);
      },
    );

    testWidgets(
      'expanded panel shows "Stop" button',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'running',
          iterCurrent: 3,
          iterTotalDone: 2,
          iterTotalFailed: 0,
          trackerDone: 5,
          trackerTotal: 10,
        );
        await tester.pumpWidget(buildBanner(status));
        // Expand
        await tester.tap(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')));
        await tester.pumpAndSettle();
        // Check for Stop button
        expect(find.text('Stop'), findsOneWidget);
      },
    );

    testWidgets(
      'expanded panel scrolls content when needed',
      (WidgetTester tester) async {
        final status = RalphStatus(
          loopId: 'test-loop',
          status: 'blocked',
          iterCurrent: 50, // High iter count
          iterTotalDone: 25,
          iterTotalFailed: 10,
          trackerDone: 8,
          trackerTotal: 10,
          blockedReason: 'A very long blocker reason that might cause wrapping or scrolling',
        );
        await tester.pumpWidget(buildBanner(status));
        // Expand
        await tester.tap(find.byKey(const ValueKey('autopilot-roof-banner-collapsed')));
        await tester.pumpAndSettle();
        // The SingleChildScrollView should be present and functional
        expect(find.byType(SingleChildScrollView), findsOneWidget);
      },
    );
  });
}
