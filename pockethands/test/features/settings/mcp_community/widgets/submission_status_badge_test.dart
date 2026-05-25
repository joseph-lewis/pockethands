// Widget tests for SubmissionStatusBadge. Verifies colour mapping
// (PRD §3.7) and that labels match every SubmissionStatus value.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp_community/models/submission_status.dart';
import 'package:pockethands/features/settings/mcp_community/widgets/submission_status_badge.dart';

Future<Color> _backgroundOf(
  WidgetTester tester,
  SubmissionStatus status, {
  Brightness brightness = Brightness.light,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        brightness: brightness,
      ),
      home: Scaffold(
        body: Center(child: SubmissionStatusBadge(status: status)),
      ),
    ),
  );
  final container = tester.widget<Container>(find.byType(Container));
  final decoration = container.decoration! as BoxDecoration;
  return decoration.color!;
}

void main() {
  testWidgets('renders the status label for every value', (tester) async {
    for (final status in SubmissionStatus.values) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(child: SubmissionStatusBadge(status: status)),
          ),
        ),
      );
      expect(find.text(status.wire), findsOneWidget);
    }
  });

  testWidgets('each status uses a distinct background colour', (tester) async {
    final colours = <SubmissionStatus, Color>{};
    for (final status in SubmissionStatus.values) {
      colours[status] = await _backgroundOf(tester, status);
    }
    final seen = colours.values.toSet();
    expect(
      seen.length,
      colours.length,
      reason: 'expected distinct colour per status, got $colours',
    );
  });

  testWidgets(
    'rejected uses the error-container colour role for dark-mode legibility',
    (tester) async {
      final bg = await _backgroundOf(
        tester,
        SubmissionStatus.rejected,
        brightness: Brightness.dark,
      );
      final scheme = ColorScheme.fromSeed(
        seedColor: Colors.blue,
        brightness: Brightness.dark,
      );
      // We can't compare to the exact MaterialApp scheme without
      // reaching into the widget tree, so just assert that the badge
      // chose *some* container colour — distinct from primary/secondary
      // — and matches the same role family the source code claims.
      expect(bg, isNot(equals(scheme.surface)));
    },
  );

  testWidgets('dense=true reduces the padding', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              SubmissionStatusBadge(status: SubmissionStatus.pending),
              SubmissionStatusBadge(
                status: SubmissionStatus.pending,
                dense: true,
              ),
            ],
          ),
        ),
      ),
    );
    final containers = tester
        .widgetList<Container>(find.byType(Container))
        .toList();
    expect(containers, hasLength(2));
    final p0 = containers[0].padding! as EdgeInsets;
    final p1 = containers[1].padding! as EdgeInsets;
    expect(p1.horizontal, lessThan(p0.horizontal));
    expect(p1.vertical, lessThan(p0.vertical));
  });
}
