// Widget tests for [CurrentPlanBadge] — the in-app current-plan reflection
// (Commercial Launch PRD §4 T-C2 acceptance: "badge renders per tier").

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/billing/current_plan_badge.dart';
import 'package:pockethands/features/billing/plan.dart';

Widget _wrap(Widget child) => MaterialApp(
      home: Scaffold(body: Center(child: child)),
    );

Plan _plan(BillingTier tier, String label, {String status = 'active'}) => Plan(
      tier: tier,
      label: label,
      status: status,
      limits: const PlanLimits(),
    );

void main() {
  group('CurrentPlanBadge renders per tier', () {
    testWidgets('Free', (tester) async {
      await tester.pumpWidget(
        _wrap(CurrentPlanBadge(plan: _plan(BillingTier.free, 'Free'))),
      );
      expect(find.byKey(const ValueKey('current_plan_badge')), findsOneWidget);
      expect(find.text('Free'), findsOneWidget);
    });

    testWidgets('Pro', (tester) async {
      await tester.pumpWidget(
        _wrap(CurrentPlanBadge(plan: _plan(BillingTier.pro, 'Pro'))),
      );
      expect(find.text('Pro'), findsOneWidget);
    });

    testWidgets('Power', (tester) async {
      await tester.pumpWidget(
        _wrap(CurrentPlanBadge(plan: _plan(BillingTier.power, 'Power'))),
      );
      expect(find.text('Power'), findsOneWidget);
    });

    testWidgets('Team uses server label', (tester) async {
      await tester.pumpWidget(
        _wrap(CurrentPlanBadge(
            plan: _plan(BillingTier.team, 'Team/Enterprise'))),
      );
      expect(find.text('Team/Enterprise'), findsOneWidget);
    });

    testWidgets('unknown tier falls back to a generic label', (tester) async {
      // Empty server label + unknown tier → fallback "Plan".
      await tester.pumpWidget(
        _wrap(CurrentPlanBadge(plan: _plan(BillingTier.unknown, ''))),
      );
      expect(find.text('Plan'), findsOneWidget);
    });
  });

  group('CurrentPlanBadge surfaces lapsed status', () {
    testWidgets('past_due annotates the label', (tester) async {
      await tester.pumpWidget(
        _wrap(CurrentPlanBadge(
            plan: _plan(BillingTier.pro, 'Pro', status: 'past_due'))),
      );
      expect(find.text('Pro · payment due'), findsOneWidget);
    });

    testWidgets('canceled annotates the label', (tester) async {
      await tester.pumpWidget(
        _wrap(CurrentPlanBadge(
            plan: _plan(BillingTier.pro, 'Pro', status: 'canceled'))),
      );
      expect(find.text('Pro · canceled'), findsOneWidget);
    });
  });

  group('CurrentPlanBadge interactivity', () {
    testWidgets('inert (Chip) when onTap is null', (tester) async {
      await tester.pumpWidget(
        _wrap(CurrentPlanBadge(plan: _plan(BillingTier.free, 'Free'))),
      );
      expect(find.byType(Chip), findsOneWidget);
      expect(find.byType(ActionChip), findsNothing);
    });

    testWidgets('tappable (ActionChip) fires onTap', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _wrap(CurrentPlanBadge(
          plan: _plan(BillingTier.free, 'Free'),
          onTap: () => taps++,
        )),
      );
      expect(find.byType(ActionChip), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('current_plan_badge')));
      expect(taps, 1);
    });
  });
}
