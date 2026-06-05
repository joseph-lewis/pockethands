// Static display catalog for the Plans screen (Commercial PRD §4 T-C5 / G4).
//
// The `/api/billing/me/entitlements` endpoint only returns the *caller's* plan,
// so the Plans screen has nothing to render the other two cards from. This file
// supplies the display-only marketing copy for the three self-serve tiers
// (Free / Pro / Power), mirroring the §0 source-of-truth table.
//
// IMPORTANT scope note (PRD §5 rule 5): these numbers are **presentation copy**,
// not gate inputs. Enforcement gates (loop cap, storage cap, idle→hibernate)
// read the SERVER `billing.tiers` config — never this file. When the live
// [Plan] for the current tier is available it wins for the displayed price; this
// catalog is the fallback / the source for the tiers the caller is NOT on.

import 'plan.dart';

/// One purchasable/visible tier's display descriptor for a Plans card.
class PlanOption {
  const PlanOption({
    required this.tier,
    required this.label,
    required this.tagline,
    required this.priceMonthlyUsd,
    required this.priceYearlyUsd,
    required this.features,
    this.purchasable = true,
  });

  final BillingTier tier;

  /// Card title, e.g. "Pro".
  final String label;

  /// One-line positioning under the title.
  final String tagline;

  /// USD price; `0` for Free. Yearly is the *total* annual charge (§0:
  /// Pro $90/yr, Power $240/yr) so the card can show the per-year figure.
  final int priceMonthlyUsd;
  final int priceYearlyUsd;

  /// Short bullet list of what the tier includes (display copy from §0).
  final List<String> features;

  /// Free is not purchasable via checkout ($0, the default); the others are.
  final bool purchasable;

  /// The price for [cycle] — used by the card's headline figure.
  int priceFor(BillingCycle cycle) =>
      cycle == BillingCycle.yearly ? priceYearlyUsd : priceMonthlyUsd;
}

/// The three self-serve tiers, in upgrade order (PRD §4 T-C5). Team/Enterprise
/// is "contact us" at launch (PRD §2 N6) so it is intentionally NOT a card.
const List<PlanOption> kPlanCatalog = <PlanOption>[
  PlanOption(
    tier: BillingTier.free,
    label: 'Free',
    tagline: 'Get started, no card required',
    priceMonthlyUsd: 0,
    priceYearlyUsd: 0,
    purchasable: false,
    features: <String>[
      '1 GB storage',
      '1 concurrent loop',
      '30-day history',
      'Hibernates after 10 min idle',
    ],
  ),
  PlanOption(
    tier: BillingTier.pro,
    label: 'Pro',
    tagline: 'For regular builders',
    priceMonthlyUsd: 9,
    priceYearlyUsd: 90,
    features: <String>[
      '10 GB storage',
      '3 concurrent loops',
      'Unlimited history',
      'Hibernates after 30 min idle',
      'Private MCPs',
    ],
  ),
  PlanOption(
    tier: BillingTier.power,
    label: 'Power',
    tagline: 'Always-warm, maximum throughput',
    priceMonthlyUsd: 25,
    priceYearlyUsd: 240,
    features: <String>[
      '100 GB storage',
      '10 concurrent loops',
      'Unlimited history',
      'Always-warm (never hibernates)',
      'Private MCPs',
    ],
  ),
];
