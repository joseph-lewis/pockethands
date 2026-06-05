// Current-plan badge — the in-app reflection of the caller's tier
// (Commercial Launch PRD §4 T-C2 / G2: "shows a current-plan badge").
//
// A small, self-contained chip that renders the user's [Plan] as a coloured
// pill (e.g. "Free", "Pro", "Power"). It reflects server-side truth only
// (PRD §5 rule 3) — it never decides a tier, it just paints what the
// entitlement store returned. When the plan is in a non-active billing state
// (`past_due` / `canceled`) the badge surfaces that so the user notices a
// lapsed subscription.
//
// Kept presentational + dependency-free (takes a [Plan], no service/provider)
// so it can be dropped into the settings hub now and reused by the Plans
// screen later (T-C5), and unit/widget-tested in isolation — mirrors the
// `SentinelSyncChip` pattern.

import 'package:flutter/material.dart';

import 'plan.dart';

/// A compact "current plan" chip for the settings hub / Plans screen.
class CurrentPlanBadge extends StatelessWidget {
  const CurrentPlanBadge({
    super.key,
    required this.plan,
    this.onTap,
  });

  /// The plan to reflect. Use [Plan.free] as the safe default (PRD §5 rule 6).
  final Plan plan;

  /// Optional tap handler — wired to open the Plans screen (T-C5). When null
  /// the badge is inert (pure status display).
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (Color color, IconData icon) = _styleFor(plan.tier, scheme);

    // A lapsed subscription wins the colour so it can't be missed.
    final bool lapsed = plan.status != 'active';
    final Color effectiveColor = lapsed ? scheme.error : color;

    final avatar = Icon(icon, color: effectiveColor, size: 18);
    final label = Text(
      _labelFor(plan, lapsed),
      style: TextStyle(color: effectiveColor, fontWeight: FontWeight.w600),
      overflow: TextOverflow.ellipsis,
    );

    if (onTap != null) {
      return ActionChip(
        key: const ValueKey('current_plan_badge'),
        avatar: avatar,
        label: label,
        onPressed: onTap,
      );
    }
    return Chip(
      key: const ValueKey('current_plan_badge'),
      avatar: avatar,
      label: label,
    );
  }

  /// Label text: the tier name, annotated when the subscription has lapsed.
  static String _labelFor(Plan plan, bool lapsed) {
    final base = plan.label.isNotEmpty ? plan.label : _fallbackLabel(plan.tier);
    if (!lapsed) return base;
    switch (plan.status) {
      case 'past_due':
        return '$base · payment due';
      case 'canceled':
        return '$base · canceled';
      default:
        return '$base · ${plan.status}';
    }
  }

  static String _fallbackLabel(BillingTier tier) {
    switch (tier) {
      case BillingTier.free:
        return 'Free';
      case BillingTier.pro:
        return 'Pro';
      case BillingTier.power:
        return 'Power';
      case BillingTier.team:
        return 'Team';
      case BillingTier.unknown:
        return 'Plan';
    }
  }

  static (Color, IconData) _styleFor(BillingTier tier, ColorScheme scheme) {
    switch (tier) {
      case BillingTier.free:
        return (scheme.onSurfaceVariant, Icons.person_outline);
      case BillingTier.pro:
        return (scheme.primary, Icons.star_outline);
      case BillingTier.power:
        return (Colors.amber.shade800, Icons.bolt);
      case BillingTier.team:
        return (scheme.tertiary, Icons.groups_outlined);
      case BillingTier.unknown:
        return (scheme.onSurfaceVariant, Icons.help_outline);
    }
  }
}
