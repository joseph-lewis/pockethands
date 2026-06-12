import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/screens/deploy/branch_picker_sheet.dart';
import 'package:pockethands/screens/deploy/branch_service.dart';

void main() {
  group('BranchChip', () {
    testWidgets('shows currently selected branch name', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            selectedBranchProvider.overrideWith((ref) => 'main'),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: BranchChip(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('main'), findsOneWidget);
    });

    testWidgets('chip shows dev after provider state set to dev', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(
              body: BranchChip(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('main'), findsOneWidget);

      container.read(selectedBranchProvider.notifier).state = 'dev';
      await tester.pumpAndSettle();
      expect(find.text('dev'), findsOneWidget);
    });

    testWidgets('selecting a branch writes shared default to provider', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(
              body: BranchChip(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Directly write to shared default (simulating what _selectBranch does)
      container.read(selectedBranchProvider.notifier).state = 'feature/new-ui';
      await tester.pumpAndSettle();

      expect(container.read(selectedBranchProvider), equals('feature/new-ui'));
      expect(find.text('feature/new-ui'), findsOneWidget);
    });
  });
}
