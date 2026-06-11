// Tests for RalphTokensSection widget (T-RP-K3.x, PRD §7.2).
//
// Covers:
//   - null/empty usage → widget renders nothing (SizedBox.shrink)
//   - collapsed state: headline shows tokens + calls + top model
//   - tap headline → expands to table
//   - null tokens shown as "n/a"
//   - section hides when no data

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/services/ralph_api.dart';
import 'package:pockethands/widgets/ralph_tokens_section.dart';

void main() {
  group('RalphTokensSection', () {
    testWidgets('renders nothing when usage is null', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: RalphTokensSection(usage: null),
          ),
        ),
      );
      expect(find.text('Token Usage'), findsNothing);
      expect(find.text('tokens'), findsNothing);
    });

    testWidgets('renders nothing when byModelRole is empty', (tester) async {
      final usage = RalphTokenUsage(
        loopId: 'loop-1',
        overall: const RalphTokenOverall(calls: 0),
        byModelRole: const <RalphTokenRow>[],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RalphTokensSection(usage: usage),
          ),
        ),
      );
      expect(find.text('Token Usage'), findsNothing);
      expect(find.byKey(const Key('ralph-tokens-section-collapsed')),
          findsNothing);
    });

    testWidgets('collapsed state shows headline with tokens + calls + top model',
        (tester) async {
      final rows = <RalphTokenRow>[
        const RalphTokenRow(
          model: 'glm-4.6',
          role: 'worker',
          calls: 85,
          tokens: 1050000,
        ),
        const RalphTokenRow(
          model: 'cp/claude-sonnet-4-6',
          role: 'oracle',
          calls: 15,
          tokens: null,
        ),
      ];
      final usage = RalphTokenUsage(
        loopId: 'loop-1',
        overall: RalphTokenOverall(
          calls: 100,
          tokens: 1234567,
        ),
        byModelRole: rows,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RalphTokensSection(usage: usage),
          ),
        ),
      );
      // Should show headline (collapsed).
      expect(
          find.byKey(const Key('ralph-tokens-section-collapsed')), findsOne);
      // Should show formatted token count.
      expect(find.text('1.2M tokens'), findsOne);
      // Should show call count.
      expect(find.text('100 calls · top: glm-4.6'), findsOne);
      // Table should NOT be visible yet.
      expect(find.byKey(const Key('ralph-tokens-section-expanded')),
          findsNothing);
    });

    testWidgets('tap headline expands to table', (tester) async {
      final rows = <RalphTokenRow>[
        const RalphTokenRow(
          model: 'glm-4.6',
          role: 'worker',
          calls: 42,
          tokens: 50000,
        ),
      ];
      final usage = RalphTokenUsage(
        loopId: 'loop-1',
        overall: RalphTokenOverall(
          calls: 42,
          tokens: 50000,
        ),
        byModelRole: rows,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RalphTokensSection(usage: usage),
          ),
        ),
      );
      // Initially collapsed.
      expect(
          find.byKey(const Key('ralph-tokens-section-collapsed')), findsOne);
      expect(find.byKey(const Key('ralph-tokens-section-expanded')),
          findsNothing);
      // Tap to expand.
      await tester.tap(
          find.byKey(const Key('ralph-tokens-section-collapsed')));
      await tester.pumpAndSettle();
      // Now table should be visible.
      expect(
          find.byKey(const Key('ralph-tokens-section-expanded')), findsOne);
      expect(find.text('Token Usage'), findsOne);
      // Headline should be hidden.
      expect(find.byKey(const Key('ralph-tokens-section-collapsed')),
          findsNothing);
    });

    testWidgets('close button collapses the table', (tester) async {
      final rows = <RalphTokenRow>[
        const RalphTokenRow(
          model: 'glm-4.6',
          role: 'worker',
          calls: 42,
          tokens: 50000,
        ),
      ];
      final usage = RalphTokenUsage(
        loopId: 'loop-1',
        overall: RalphTokenOverall(
          calls: 42,
          tokens: 50000,
        ),
        byModelRole: rows,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RalphTokensSection(usage: usage),
          ),
        ),
      );
      // Expand.
      await tester.tap(
          find.byKey(const Key('ralph-tokens-section-collapsed')));
      await tester.pumpAndSettle();
      expect(find.text('Token Usage'), findsOne);
      // Tap close.
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      // Back to collapsed.
      expect(
          find.byKey(const Key('ralph-tokens-section-collapsed')), findsOne);
      expect(find.text('Token Usage'), findsNothing);
    });

    testWidgets('null tokens displayed as "n/a"', (tester) async {
      final rows = <RalphTokenRow>[
        const RalphTokenRow(
          model: 'cp/claude-sonnet-4-6',
          role: 'oracle',
          calls: 10,
          tokens: null,
        ),
      ];
      final usage = RalphTokenUsage(
        loopId: 'loop-1',
        overall: RalphTokenOverall(
          calls: 10,
          tokens: null,
        ),
        byModelRole: rows,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RalphTokensSection(usage: usage),
          ),
        ),
      );
      // Headline should say "n/a — subscription".
      expect(find.text('n/a — subscription'), findsOne);
      // Expand.
      await tester.tap(
          find.byKey(const Key('ralph-tokens-section-collapsed')));
      await tester.pumpAndSettle();
      // Table should show "n/a" for the null tokens.
      expect(find.text('n/a'), findsOne);
    });

    testWidgets('token count formatting', (tester) async {
      // Test K suffix.
      final rows1 = <RalphTokenRow>[
        const RalphTokenRow(
          model: 'model-1',
          role: 'worker',
          calls: 1,
          tokens: 5000,
        ),
      ];
      final usage1 = RalphTokenUsage(
        loopId: 'loop-1',
        overall: RalphTokenOverall(calls: 1, tokens: 5000),
        byModelRole: rows1,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RalphTokensSection(usage: usage1),
          ),
        ),
      );
      expect(find.text('5.0K tokens'), findsOne);

      // Test M suffix.
      final rows2 = <RalphTokenRow>[
        const RalphTokenRow(
          model: 'model-1',
          role: 'worker',
          calls: 1,
          tokens: 1500000,
        ),
      ];
      final usage2 = RalphTokenUsage(
        loopId: 'loop-2',
        overall: RalphTokenOverall(calls: 1, tokens: 1500000),
        byModelRole: rows2,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RalphTokensSection(usage: usage2),
          ),
        ),
      );
      expect(find.text('1.5M tokens'), findsOne);
    });
  });
}
