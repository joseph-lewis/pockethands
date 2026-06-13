// Widget test for ProjectDetailSubAppBar (F8a).
//
// Verifies the slim half-height PreferredSize toolbar renders a long project
// name without overflow/error.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/projects/widgets/project_detail_sub_app_bar.dart';

void main() {
  group('ProjectDetailSubAppBar (F8a)', () {
    testWidgets('renders long project name without overflow error',
        (tester) async {
      const longName = 'a-very-long-organization-name/a-very-long-repository-name-that-should-definitely-trigger-overflow-if-not-handled';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              bottom: const ProjectDetailSubAppBar(fullName: longName),
            ),
            body: const SizedBox(),
          ),
        ),
      );

      // The sub-app-bar must be present
      expect(find.byType(ProjectDetailSubAppBar), findsOneWidget);

      // The long name text must be rendered (even if ellipsized)
      expect(find.text(longName), findsOneWidget);

      // Verify it's a slim PreferredSize with 44 height
      final subAppBar = tester.widget<ProjectDetailSubAppBar>(
        find.byType(ProjectDetailSubAppBar),
      );
      expect(subAppBar.preferredSize.height, equals(44));

      // No FlutterError (overflow) should have been thrown
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders short project name correctly', (tester) async {
      const shortName = 'owner/repo';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              bottom: const ProjectDetailSubAppBar(fullName: shortName),
            ),
            body: const SizedBox(),
          ),
        ),
      );

      // Must be present
      expect(find.byType(ProjectDetailSubAppBar), findsOneWidget);

      // Text must be visible
      expect(find.text(shortName), findsOneWidget);

      // No overflow errors
      expect(tester.takeException(), isNull);
    });
  });
}
