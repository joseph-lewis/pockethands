// Client-side model of the caller's current subscription plan
// (Commercial Launch PRD §4 T-C2 / G2).
//
// Mirror of the server's `PlanOut` wire shape from
// `.pockethands-patches/v0/openhands/server/billing/tier_routes.py`
// (`GET /api/billing/me/entitlements`). The app only ever *reflects* this —
// it never asserts a tier (PRD §5 rule 3); enforcement is server-side. A user
// with no stored row reads as Free/active (PRD §5 rule 6), so [Plan.free] is
// the safe fallback whenever the fetch fails or the body is malformed.
//
// Parsing is deliberately tolerant (same defensive posture as `ralph_api.dart`
// / `git_ops_api.dart`): the server may add or omit fields without breaking the
// client, and an unrecognised tier string degrades to [BillingTier.unknown]
// rather than throwing.

import 'package:flutter/foundation.dart';

/// The canonical tiers (PRD §0). [unknown] is the forward-compat sink for a
/// tier string this build of the app doesn't recognise yet.
enum BillingTier { free, pro, power, team, unknown }

/// The two purchase cadences offered for the paid tiers (mirrors the server's
/// `BillingCycle = Literal['monthly', 'yearly']` in `schemas.py`).
enum BillingCycle { monthly, yearly }

/// The wire string the server's `CheckoutRequest.tier` Literal accepts. Only
/// the self-serve paid tiers are purchasable — Free is $0 (no checkout) and
/// Team is contact-us — so anything else returns `null` (caller must guard).
String? purchasableTierToWire(BillingTier tier) {
  switch (tier) {
    case BillingTier.pro:
      return 'pro';
    case BillingTier.power:
      return 'power';
    case BillingTier.free:
    case BillingTier.team:
    case BillingTier.unknown:
      return null;
  }
}

/// The wire string the server's `CheckoutRequest.cycle` Literal accepts.
String billingCycleToWire(BillingCycle cycle) =>
    cycle == BillingCycle.yearly ? 'yearly' : 'monthly';

/// Parse a wire `tier` string (`"free"`, `" Pro "`, …) to a [BillingTier].
/// Case-insensitive + whitespace-tolerant; anything else → [BillingTier.unknown].
BillingTier billingTierFromString(Object? raw) {
  if (raw is! String) return BillingTier.unknown;
  switch (raw.trim().toLowerCase()) {
    case 'free':
      return BillingTier.free;
    case 'pro':
      return BillingTier.pro;
    case 'power':
      return BillingTier.power;
    case 'team':
      return BillingTier.team;
    default:
      return BillingTier.unknown;
  }
}

int? _intOrNull(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}

bool _boolOr(Object? v, bool fallback) => v is bool ? v : fallback;

String _strOr(Object? v, String fallback) =>
    v is String && v.isNotEmpty ? v : fallback;

DateTime? _dateTime(Object? v) =>
    v is String && v.isNotEmpty ? DateTime.tryParse(v) : null;

Map<String, dynamic>? _map(Object? v) =>
    v is Map ? v.cast<String, dynamic>() : null;

/// The §0 limit bundle for a tier, as reflected by the app. `null` sentinels
/// mirror the server: [storageGb]/[concurrentLoops] null = custom (Team),
/// [idleHibernateMinutes] null = always-warm, [historyDays] null = unlimited.
@immutable
class PlanLimits {
  const PlanLimits({
    this.storageGb,
    this.idleHibernateMinutes,
    this.historyDays,
    this.concurrentLoops,
    this.privateMcps = false,
    this.alwaysWarm = false,
    this.unlimitedHistory = false,
  });

  final int? storageGb;
  final int? idleHibernateMinutes;
  final int? historyDays;
  final int? concurrentLoops;
  final bool privateMcps;
  final bool alwaysWarm;
  final bool unlimitedHistory;

  factory PlanLimits.fromJson(Object? raw) {
    final m = _map(raw) ?? const <String, dynamic>{};
    return PlanLimits(
      storageGb: _intOrNull(m['storage_gb']),
      idleHibernateMinutes: _intOrNull(m['idle_hibernate_minutes']),
      historyDays: _intOrNull(m['history_days']),
      concurrentLoops: _intOrNull(m['concurrent_loops']),
      privateMcps: _boolOr(m['private_mcps'], false),
      alwaysWarm: _boolOr(m['always_warm'], false),
      unlimitedHistory: _boolOr(m['unlimited_history'], false),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PlanLimits &&
      other.storageGb == storageGb &&
      other.idleHibernateMinutes == idleHibernateMinutes &&
      other.historyDays == historyDays &&
      other.concurrentLoops == concurrentLoops &&
      other.privateMcps == privateMcps &&
      other.alwaysWarm == alwaysWarm &&
      other.unlimitedHistory == unlimitedHistory;

  @override
  int get hashCode => Object.hash(storageGb, idleHibernateMinutes, historyDays,
      concurrentLoops, privateMcps, alwaysWarm, unlimitedHistory);
}

/// The caller's current plan + limits (`GET /api/billing/me/entitlements`).
@immutable
class Plan {
  const Plan({
    required this.tier,
    required this.label,
    required this.status,
    required this.limits,
    this.priceMonthlyUsd,
    this.priceYearlyUsd,
    this.currentPeriodEnd,
  });

  final BillingTier tier;

  /// Human-readable tier name from the server (`"Free"`, `"Team/Enterprise"`).
  final String label;

  /// active | past_due | canceled (kept as a raw string; the app reflects it).
  final String status;

  final PlanLimits limits;
  final int? priceMonthlyUsd;
  final int? priceYearlyUsd;
  final DateTime? currentPeriodEnd;

  /// The safe default every caller falls back to (PRD §5 rule 6). Limits match
  /// the §0 Free row so an offline app still gates conservatively.
  static const Plan free = Plan(
    tier: BillingTier.free,
    label: 'Free',
    status: 'active',
    priceMonthlyUsd: 0,
    priceYearlyUsd: 0,
    limits: PlanLimits(
      storageGb: 1,
      idleHibernateMinutes: 10,
      historyDays: 30,
      concurrentLoops: 1,
      privateMcps: false,
      alwaysWarm: false,
      unlimitedHistory: false,
    ),
  );

  factory Plan.fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return Plan.free;
    // A present-but-unrecognised tier string → unknown (forward compat); a
    // missing/null `tier` key → Free (conservative default, PRD §5 rule 6).
    final tier =
        m['tier'] == null ? BillingTier.free : billingTierFromString(m['tier']);
    return Plan(
      tier: tier,
      label: _strOr(m['label'], 'Free'),
      status: _strOr(m['status'], 'active'),
      priceMonthlyUsd: _intOrNull(m['price_monthly_usd']),
      priceYearlyUsd: _intOrNull(m['price_yearly_usd']),
      currentPeriodEnd: _dateTime(m['current_period_end']),
      limits: PlanLimits.fromJson(m['limits']),
    );
  }

  /// True for the paid self-serve tiers (drives "Manage billing" affordances).
  bool get isPaid => tier == BillingTier.pro || tier == BillingTier.power;

  @override
  bool operator ==(Object other) =>
      other is Plan &&
      other.tier == tier &&
      other.label == label &&
      other.status == status &&
      other.limits == limits &&
      other.priceMonthlyUsd == priceMonthlyUsd &&
      other.priceYearlyUsd == priceYearlyUsd &&
      other.currentPeriodEnd == currentPeriodEnd;

  @override
  int get hashCode => Object.hash(tier, label, status, limits, priceMonthlyUsd,
      priceYearlyUsd, currentPeriodEnd);

  @override
  String toString() => 'Plan($label, $status)';
}
