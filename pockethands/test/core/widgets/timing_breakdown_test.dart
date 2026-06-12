import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/widgets/timing_breakdown.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('TimingBreakdown', () {
    testWidgets('renders nothing when timingsMs is null', (tester) async {
      await tester.pumpWidget(_wrap(const TimingBreakdown(timingsMs: null)));
      expect(find.byKey(const ValueKey('timing-breakdown')), findsNothing);
    });

    testWidgets('renders nothing when timingsMs is empty', (tester) async {
      await tester.pumpWidget(
          _wrap(const TimingBreakdown(timingsMs: {})));
      expect(find.byKey(const ValueKey('timing-breakdown')), findsNothing);
    });

    testWidgets('renders per-stage rows for known stages', (tester) async {
      await tester.pumpWidget(_wrap(TimingBreakdown(timingsMs: const {
        'clone': 1200,
        'detect': 300,
        'install': 45000,
        'build': 120000,
        'publish': 8000,
      })));

      expect(find.byKey(const ValueKey('timing-breakdown')), findsOneWidget);
      for (final stage in ['clone', 'detect', 'install', 'build', 'publish']) {
        expect(find.byKey(ValueKey('timing-row-$stage')), findsOneWidget);
      }
    });

    testWidgets('formats ms < 1000 as ms and >= 1000 as seconds', (tester) async {
      await tester.pumpWidget(_wrap(TimingBreakdown(timingsMs: const {
        'clone': 500,
        'build': 3500,
      })));

      expect(find.text('500ms'), findsOneWidget);
      expect(find.text('3.5s'), findsOneWidget);
    });

    testWidgets('shows stage label header text', (tester) async {
      await tester.pumpWidget(_wrap(TimingBreakdown(timingsMs: const {
        'build': 1000,
      })));

      expect(find.text('Stage timings'), findsOneWidget);
    });

    testWidgets('capitalises stage names in labels', (tester) async {
      await tester.pumpWidget(_wrap(TimingBreakdown(timingsMs: const {
        'publish': 2000,
      })));

      expect(find.text('Publish'), findsOneWidget);
    });

    testWidgets('handles unknown stage keys gracefully', (tester) async {
      await tester.pumpWidget(_wrap(TimingBreakdown(timingsMs: const {
        'unknown_stage': 999,
      })));

      expect(find.byKey(const ValueKey('timing-row-unknown_stage')),
          findsOneWidget);
      expect(find.text('999ms'), findsOneWidget);
    });
  });
}
