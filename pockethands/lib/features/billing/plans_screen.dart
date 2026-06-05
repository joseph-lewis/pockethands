// The in-app "Plans" screen (Commercial PRD §4 T-C5 / G4).
//
// Renders the three self-serve tiers (Free / Pro / Power) as cards with a
// monthly/yearly toggle, highlights the caller's current tier, and wires the
// CTAs:
//   * "Upgrade" → POST /api/billing/checkout → open the hosted Checkout URL.
//   * "Manage billing" → POST /api/billing/portal → open the Customer Portal.
//
// The app only *reflects* the server's entitlement (PRD §5 rule 3): the current
// tier comes from [currentPlanProvider]; this screen never asserts a tier. URL
// opening is delegated to [billingUrlOpenerProvider] (the app's no-url_launcher
// convention — see billing_url_opener.dart) so it is testable + swappable.
//
// Card prices are display copy from [kPlanCatalog] (§0); enforcement numbers
// live in the SERVER config, never here (PRD §5 rule 5).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import 'billing_api.dart';
import 'billing_url_opener.dart';
import 'plan.dart';
import 'plan_catalog.dart';

/// The Plans / upgrade screen. Push it with
/// `Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PlansScreen()))`.
class PlansScreen extends ConsumerStatefulWidget {
  const PlansScreen({super.key});

  @override
  ConsumerState<PlansScreen> createState() => _PlansScreenState();
}

class _PlansScreenState extends ConsumerState<PlansScreen> {
  BillingCycle _cycle = BillingCycle.monthly;
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final planAsync = ref.watch(currentPlanProvider);
    // While loading / on error we conservatively reflect Free (PRD §5 rule 6).
    final Plan currentPlan = planAsync.maybeWhen(
      data: (p) => p,
      orElse: () => Plan.free,
    );

    return Scaffold(
      key: const ValueKey('plans_screen'),
      appBar: AppBar(title: const Text('Plans')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          _CycleToggle(
            cycle: _cycle,
            onChanged:
                _busy ? null : (c) => setState(() => _cycle = c),
          ),
          const SizedBox(height: 16),
          for (final option in kPlanCatalog) ...<Widget>[
            _PlanCard(
              option: option,
              cycle: _cycle,
              isCurrent: option.tier == currentPlan.tier,
              busy: _busy,
              onUpgrade: option.purchasable && option.tier != currentPlan.tier
                  ? () => _startCheckout(option.tier)
                  : null,
              onManage: option.tier == currentPlan.tier && currentPlan.isPaid
                  ? _openPortal
                  : null,
            ),
            const SizedBox(height: 12),
          ],
          const SizedBox(height: 8),
          Text(
            'Plans are billed securely via Stripe. Manage or cancel anytime '
            'from "Manage billing".',
            style: Theme.of(context).textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Future<void> _startCheckout(BillingTier tier) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final baseUrl = ref.read(serverConfigProvider).baseUrl;
      final url = await ref.read(billingApiProvider).createCheckoutSession(
            baseUrl: baseUrl,
            tier: tier,
            cycle: _cycle,
          );
      if (!mounted) return;
      await ref.read(billingUrlOpenerProvider)(context, url);
    } on BillingApiException catch (e) {
      _showError(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openPortal() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final baseUrl = ref.read(serverConfigProvider).baseUrl;
      final url = await ref
          .read(billingApiProvider)
          .createPortalSession(baseUrl: baseUrl);
      if (!mounted) return;
      await ref.read(billingUrlOpenerProvider)(context, url);
    } on BillingApiException catch (e) {
      // 409 = never subscribed; the message from the server already explains.
      _showError(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }
}

/// Monthly ↔ yearly selector. Disabled while a checkout is in flight.
class _CycleToggle extends StatelessWidget {
  const _CycleToggle({required this.cycle, required this.onChanged});

  final BillingCycle cycle;
  final ValueChanged<BillingCycle>? onChanged;

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<BillingCycle>(
      key: const ValueKey('plans_cycle_toggle'),
      segments: const <ButtonSegment<BillingCycle>>[
        ButtonSegment<BillingCycle>(
          value: BillingCycle.monthly,
          label: Text('Monthly'),
        ),
        ButtonSegment<BillingCycle>(
          value: BillingCycle.yearly,
          label: Text('Yearly'),
        ),
      ],
      selected: <BillingCycle>{cycle},
      onSelectionChanged: onChanged == null
          ? null
          : (set) => onChanged!(set.first),
    );
  }
}

/// A single tier card.
class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.option,
    required this.cycle,
    required this.isCurrent,
    required this.busy,
    this.onUpgrade,
    this.onManage,
  });

  final PlanOption option;
  final BillingCycle cycle;
  final bool isCurrent;
  final bool busy;
  final VoidCallback? onUpgrade;
  final VoidCallback? onManage;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final price = option.priceFor(cycle);
    final priceLabel = price == 0
        ? r'$0'
        : cycle == BillingCycle.yearly
            ? '\$$price/yr'
            : '\$$price/mo';

    return Card(
      key: ValueKey('plan_card_${option.tier.name}'),
      shape: isCurrent
          ? RoundedRectangleBorder(
              side: BorderSide(color: scheme.primary, width: 2),
              borderRadius: BorderRadius.circular(12),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(
                  option.label,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(width: 8),
                if (isCurrent)
                  Chip(
                    key: ValueKey('current_plan_marker_${option.tier.name}'),
                    label: const Text('Current plan'),
                    visualDensity: VisualDensity.compact,
                  ),
                const Spacer(),
                Text(
                  priceLabel,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              option.tagline,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            for (final feature in option.features)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(Icons.check, size: 18, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(child: Text(feature)),
                  ],
                ),
              ),
            if (onUpgrade != null || onManage != null) ...<Widget>[
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: onManage != null
                    ? OutlinedButton(
                        key: const ValueKey('manage_billing_button'),
                        onPressed: busy ? null : onManage,
                        child: const Text('Manage billing'),
                      )
                    : FilledButton(
                        key: ValueKey('upgrade_button_${option.tier.name}'),
                        onPressed: busy ? null : onUpgrade,
                        child: Text('Upgrade to ${option.label}'),
                      ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
