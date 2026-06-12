import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/deploy/presentation/timing_breakdown.dart';

Widget _wrap(Widget child) {
  return MaterialApp(home: Scaffold(body: child));
}

void main() {
  group('TimingBreakdown', () {
    testWidgets('renders nothing when timingsMs is empty', (tester) async {
      await tester.pumpWidget(_wrap(
        const TimingBreakdown(timingsMs: {}),
      ));
      await tester.pump();

      expect(find.byKey(const Key('timing-breakdown')), findsNothing);
      expect(find.text('Stage timings'), findsNothing);
    });

    testWidgets('shows stage label and formatted ms value', (tester) async {
      await tester.pumpWidget(_wrap(
        const TimingBreakdown(timingsMs: {'clone': 350}),
      ));
      await tester.pump();

      expect(find.text('clone'), findsOneWidget);
      expect(find.text('350ms'), findsOneWidget);
    });

    testWidgets('formats ms >= 1000 as seconds', (tester) async {
      await tester.pumpWidget(_wrap(
        const TimingBreakdown(timingsMs: {'build': 12500}),
      ));
      await tester.pump();

      expect(find.text('build'), findsOneWidget);
      expect(find.text('12.5s'), findsOneWidget);
    });

    testWidgets('shows all five canonical stages in order', (tester) async {
      const timings = {
        'publish': 800,
        'clone': 200,
        'install': 3000,
        'detect': 150,
        'build': 9000,
      };

      await tester.pumpWidget(_wrap(
        const TimingBreakdown(timingsMs: timings),
      ));
      await tester.pump();

      expect(find.text('Stage timings'), findsOneWidget);
      expect(find.text('clone'), findsOneWidget);
      expect(find.text('detect'), findsOneWidget);
      expect(find.text('install'), findsOneWidget);
      expect(find.text('build'), findsOneWidget);
      expect(find.text('publish'), findsOneWidget);

      // Verify canonical order: clone before detect before install before build before publish
      final cloneOffset = tester.getTopLeft(find.text('clone')).dy;
      final detectOffset = tester.getTopLeft(find.text('detect')).dy;
      final installOffset = tester.getTopLeft(find.text('install')).dy;
      final buildOffset = tester.getTopLeft(find.text('build')).dy;
      final publishOffset = tester.getTopLeft(find.text('publish')).dy;

      expect(cloneOffset, lessThan(detectOffset));
      expect(detectOffset, lessThan(installOffset));
      expect(installOffset, lessThan(buildOffset));
      expect(buildOffset, lessThan(publishOffset));
    });

    testWidgets('shows timing-breakdown key when non-empty', (tester) async {
      await tester.pumpWidget(_wrap(
        const TimingBreakdown(timingsMs: {'clone': 100}),
      ));
      await tester.pump();

      expect(find.byKey(const Key('timing-breakdown')), findsOneWidget);
    });
  });
}
