// Tests for the manual "Run as Dynamic Workflow" composer action (Dynamic
// Workflows PRD §3.2 Lane B, T-DW4).
//
// Covers the pure launch helpers ([suggestMaxAgents], [buildRunWorkflowMessage])
// and the two presentational affordances — the overflow entry
// [DynamicWorkflowOverflowMenuItem] and the cost-guardrail confirm sheet
// [showDynamicWorkflowConfirmSheet]. The widgets own no state and make no
// network calls, so these tests stand up nothing but a `MaterialApp` wrapper and
// pin down the contract the chat screen relies on.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/manual_dynamic_workflow_action.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('suggestMaxAgents', () {
    test('uses the largest explicit count in the ask', () {
      expect(suggestMaxAgents('generate 100 compliance controls'), 100);
      // The biggest count wins when several appear.
      expect(suggestMaxAgents('split 12 modules into 30 checks'), 30);
    });

    test('clamps an explicit count to the hard ceiling', () {
      expect(suggestMaxAgents('audit 200 files'),
          kDynamicWorkflowMaxAgentsCeiling);
    });

    test('falls back to the default for a wide but unquantified sweep', () {
      expect(suggestMaxAgents('audit every screen for accessibility'),
          kDynamicWorkflowDefaultMaxAgents);
      expect(suggestMaxAgents('review all the modules'),
          kDynamicWorkflowDefaultMaxAgents);
    });

    test('suggests a small handful for a narrow ask', () {
      expect(suggestMaxAgents('rename this variable'), 8);
    });

    test('a lone "1" / year-like token is not treated as a count', () {
      // "1" is below the count threshold → narrow-ask fallback.
      expect(suggestMaxAgents('fix bug 1'), 8);
    });

    test('respects a lowered per-user ceiling', () {
      // An explicit 200 with a ceiling of 10 clamps to 10 (T-DW6 forward-compat).
      expect(suggestMaxAgents('audit 200 files', ceiling: 10), 10);
    });

    test('never returns below the floor', () {
      expect(suggestMaxAgents('do it', ceiling: 1), kDynamicWorkflowMinAgents);
    });
  });

  group('buildRunWorkflowMessage', () {
    test('names run_workflow, carries maxAgents, and appends the task', () {
      final msg = buildRunWorkflowMessage('audit X', maxAgents: 42);
      expect(msg, contains('run_workflow'));
      expect(msg, contains('maxAgents: 42'));
      expect(msg, endsWith('audit X'));
    });

    test('trims the task before embedding it', () {
      final msg = buildRunWorkflowMessage('   audit X   ', maxAgents: 5);
      expect(msg, endsWith('audit X'));
      expect(msg, isNot(contains('   audit X')));
    });
  });

  group('DynamicWorkflowOverflowMenuItem', () {
    testWidgets('tapping the overflow entry fires onRunWorkflow',
        (tester) async {
      var ran = 0;
      await tester.pumpWidget(_wrap(DynamicWorkflowOverflowMenuItem(
        onRunWorkflow: () => ran++,
      )));

      expect(find.byKey(kWorkflowOverflowItemKey), findsOneWidget);
      expect(find.text('Run as Dynamic Workflow'), findsOneWidget);

      await tester.tap(find.byKey(kWorkflowOverflowItemKey));
      await tester.pump();

      expect(ran, 1);
    });
  });

  group('showDynamicWorkflowConfirmSheet', () {
    testWidgets('shows the maxAgents cap and returns it on confirm',
        (tester) async {
      int? confirmed;
      await tester.pumpWidget(_wrap(Builder(
        builder: (context) => ElevatedButton(
          onPressed: () async {
            confirmed = await showDynamicWorkflowConfirmSheet(
              context,
              task: 'audit 100 files',
            );
          },
          child: const Text('open'),
        ),
      )));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // The cost-guardrail line surfaces the suggested cap (100 workers).
      expect(find.byKey(kWorkflowConfirmSheetKey), findsOneWidget);
      expect(find.textContaining('up to 100 workers'), findsOneWidget);

      await tester.tap(find.byKey(kWorkflowConfirmButtonKey));
      await tester.pumpAndSettle();

      expect(confirmed, 100);
    });

    testWidgets('cancel returns null (no launch)', (tester) async {
      int? confirmed = -1;
      await tester.pumpWidget(_wrap(Builder(
        builder: (context) => ElevatedButton(
          onPressed: () async {
            confirmed = await showDynamicWorkflowConfirmSheet(
              context,
              task: 'audit every file',
            );
          },
          child: const Text('open'),
        ),
      )));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(kWorkflowConfirmSheetKey), findsOneWidget);

      await tester.tap(find.byKey(kWorkflowCancelButtonKey));
      await tester.pumpAndSettle();

      expect(confirmed, isNull);
    });
  });
}
