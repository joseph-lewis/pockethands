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
  });
}
