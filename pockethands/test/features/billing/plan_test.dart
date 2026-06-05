// Tests for the [Plan] / [PlanLimits] model parse (Commercial Launch PRD §4
// T-C2). Mirrors the server `PlanOut` wire shape and asserts the tolerant
// fallbacks (PRD §5 rule 6 — a malformed/absent body reads as Free).

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/billing/plan.dart';

void main() {
  group('billingTierFromString', () {
    test('canonical + tolerant inputs', () {
      expect(billingTierFromString('free'), BillingTier.free);
      expect(billingTierFromString(' Pro '), BillingTier.pro);
      expect(billingTierFromString('POWER'), BillingTier.power);
      expect(billingTierFromString('team'), BillingTier.team);
    });

    test('unknown / non-string → unknown', () {
      expect(billingTierFromString('enterprise'), BillingTier.unknown);
      expect(billingTierFromString(null), BillingTier.unknown);
      expect(billingTierFromString(42), BillingTier.unknown);
    });
  });

  group('Plan.fromJson', () {
    test('parses a full Pro plan with §0 limits', () {
      final plan = Plan.fromJson(<String, dynamic>{
        'tier': 'pro',
        'label': 'Pro',
        'status': 'active',
        'price_monthly_usd': 9,
        'price_yearly_usd': 90,
        'current_period_end': '2026-12-31T00:00:00+00:00',
        'limits': <String, dynamic>{
          'storage_gb': 10,
          'idle_hibernate_minutes': 30,
          'history_days': null,
          'concurrent_loops': 3,
          'private_mcps': true,
          'always_warm': false,
          'unlimited_history': true,
        },
      });
      expect(plan.tier, BillingTier.pro);
      expect(plan.label, 'Pro');
      expect(plan.status, 'active');
      expect(plan.priceMonthlyUsd, 9);
      expect(plan.priceYearlyUsd, 90);
      expect(plan.currentPeriodEnd, DateTime.utc(2026, 12, 31));
      expect(plan.isPaid, isTrue);
      expect(plan.limits.storageGb, 10);
      expect(plan.limits.idleHibernateMinutes, 30);
      expect(plan.limits.historyDays, isNull);
      expect(plan.limits.concurrentLoops, 3);
      expect(plan.limits.privateMcps, isTrue);
      expect(plan.limits.unlimitedHistory, isTrue);
    });

    test('Power always-warm sentinel parses', () {
      final plan = Plan.fromJson(<String, dynamic>{
        'tier': 'power',
        'label': 'Power',
        'status': 'active',
        'limits': <String, dynamic>{
          'idle_hibernate_minutes': null,
          'always_warm': true,
          'concurrent_loops': 10,
        },
      });
      expect(plan.tier, BillingTier.power);
      expect(plan.limits.idleHibernateMinutes, isNull);
      expect(plan.limits.alwaysWarm, isTrue);
      expect(plan.limits.concurrentLoops, 10);
    });

    test('malformed / null body degrades to Free (PRD §5 rule 6)', () {
      expect(Plan.fromJson(null), Plan.free);
      expect(Plan.fromJson('garbage'), Plan.free);
      expect(Plan.fromJson(<String, dynamic>{}).tier, BillingTier.free);
    });

    test('Plan.free has §0 Free limits', () {
      expect(Plan.free.tier, BillingTier.free);
      expect(Plan.free.isPaid, isFalse);
      expect(Plan.free.limits.storageGb, 1);
      expect(Plan.free.limits.idleHibernateMinutes, 10);
      expect(Plan.free.limits.historyDays, 30);
      expect(Plan.free.limits.concurrentLoops, 1);
    });
  });
}
