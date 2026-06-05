// Widget tests for [PlansScreen] (Commercial Launch PRD §4 T-C5 acceptance:
// "card rendering, cycle toggle, current-plan highlight, CTA → service call
// (mock)").

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/billing/billing_api.dart';
import 'package:pockethands/features/billing/billing_url_opener.dart';
import 'package:pockethands/features/billing/plan.dart';
import 'package:pockethands/features/billing/plans_screen.dart';

/// Records the (tier, cycle) the screen asked to check out / whether the portal
/// was opened, and returns canned URLs without any network.
class _FakeBillingApi extends BillingApi {
  _FakeBillingApi() : super(dio: Dio());

  BillingTier? checkoutTier;
  BillingCycle? checkoutCycle;
  int portalCalls = 0;
  Object? portalError;

  @override
  Future<String> createCheckoutSession({
    required String baseUrl,
    required BillingTier tier,
    required BillingCycle cycle,
  }) async {
    checkoutTier = tier;
    checkoutCycle = cycle;
    return 'https://checkout.test/session';
  }

  @override
  Future<String> createPortalSession({required String baseUrl}) async {
    portalCalls++;
    if (portalError != null) throw portalError!;
    return 'https://portal.test/session';
  }
}

/// All three cards are tall enough to overflow the default 800×600 test
/// viewport, and a lazy [ListView] won't build off-screen cards — so give the
/// surface plenty of height so every card + CTA is laid out and hittable.
void _tallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1000, 3000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pump(
  WidgetTester tester, {
  required Plan currentPlan,
  required _FakeBillingApi api,
  required List<String> opened,
}) async {
  _tallSurface(tester);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        billingApiProvider.overrideWithValue(api),
        currentPlanProvider.overrideWith((ref) async => currentPlan),
        billingUrlOpenerProvider.overrideWithValue((context, url) async {
          opened.add(url);
          return true;
        }),
      ],
      child: const MaterialApp(home: PlansScreen()),
    ),
  );
  // Let the currentPlanProvider future resolve.
  await tester.pumpAndSettle();
}

Plan _plan(BillingTier tier, {String? label, String status = 'active'}) => Plan(
      tier: tier,
      label: label ?? tier.name,
      status: status,
      limits: const PlanLimits(),
    );

void main() {
  testWidgets('renders a card for Free, Pro and Power', (tester) async {
    final api = _FakeBillingApi();
    await _pump(tester,
        currentPlan: _plan(BillingTier.free), api: api, opened: <String>[]);

    expect(find.byKey(const ValueKey('plan_card_free')), findsOneWidget);
    expect(find.byKey(const ValueKey('plan_card_pro')), findsOneWidget);
    expect(find.byKey(const ValueKey('plan_card_power')), findsOneWidget);
  });

  testWidgets('cycle toggle switches the displayed price', (tester) async {
    final api = _FakeBillingApi();
    await _pump(tester,
        currentPlan: _plan(BillingTier.free), api: api, opened: <String>[]);

    // Monthly default: Pro shows $9/mo, not the yearly figure.
    expect(find.text(r'$9/mo'), findsOneWidget);
    expect(find.text(r'$90/yr'), findsNothing);

    await tester.tap(find.text('Yearly'));
    await tester.pumpAndSettle();

    expect(find.text(r'$90/yr'), findsOneWidget);
    expect(find.text(r'$240/yr'), findsOneWidget);
    expect(find.text(r'$9/mo'), findsNothing);
  });

  testWidgets('current-plan card is marked', (tester) async {
    final api = _FakeBillingApi();
    await _pump(tester,
        currentPlan: _plan(BillingTier.pro), api: api, opened: <String>[]);

    expect(find.byKey(const ValueKey('current_plan_marker_pro')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('current_plan_marker_free')),
        findsNothing);
  });

  testWidgets('Upgrade CTA calls checkout and opens the returned URL',
      (tester) async {
    final api = _FakeBillingApi();
    final opened = <String>[];
    await _pump(tester,
        currentPlan: _plan(BillingTier.free), api: api, opened: opened);

    await tester.tap(find.byKey(const ValueKey('upgrade_button_pro')));
    await tester.pumpAndSettle();

    expect(api.checkoutTier, BillingTier.pro);
    expect(api.checkoutCycle, BillingCycle.monthly);
    expect(opened, <String>['https://checkout.test/session']);
  });

  testWidgets('Upgrade respects the selected cycle', (tester) async {
    final api = _FakeBillingApi();
    await _pump(tester,
        currentPlan: _plan(BillingTier.free), api: api, opened: <String>[]);

    await tester.tap(find.text('Yearly'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('upgrade_button_power')));
    await tester.pumpAndSettle();

    expect(api.checkoutTier, BillingTier.power);
    expect(api.checkoutCycle, BillingCycle.yearly);
  });

  testWidgets('paid current plan shows Manage billing → portal call',
      (tester) async {
    final api = _FakeBillingApi();
    final opened = <String>[];
    await _pump(tester,
        currentPlan: _plan(BillingTier.pro), api: api, opened: opened);

    // The current (Pro) card shows Manage billing, not Upgrade.
    expect(find.byKey(const ValueKey('manage_billing_button')), findsOneWidget);
    expect(find.byKey(const ValueKey('upgrade_button_pro')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('manage_billing_button')));
    await tester.pumpAndSettle();

    expect(api.portalCalls, 1);
    expect(opened, <String>['https://portal.test/session']);
  });

  testWidgets('Free plan never offers Manage billing', (tester) async {
    final api = _FakeBillingApi();
    await _pump(tester,
        currentPlan: _plan(BillingTier.free), api: api, opened: <String>[]);

    expect(find.byKey(const ValueKey('manage_billing_button')), findsNothing);
  });

  testWidgets('a checkout error surfaces a SnackBar and does not open a URL',
      (tester) async {
    final opened = <String>[];
    _tallSurface(tester);
    // Override checkout to throw a typed error.
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          billingApiProvider.overrideWithValue(_ThrowingApi()),
          currentPlanProvider
              .overrideWith((ref) async => _plan(BillingTier.free)),
          billingUrlOpenerProvider.overrideWithValue((context, url) async {
            opened.add(url);
            return true;
          }),
        ],
        child: const MaterialApp(home: PlansScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('upgrade_button_pro')));
    await tester.pumpAndSettle();

    expect(find.text('billing not configured'), findsOneWidget);
    expect(opened, isEmpty);
  });
}

/// A BillingApi whose checkout always fails with a typed exception.
class _ThrowingApi extends BillingApi {
  _ThrowingApi() : super(dio: Dio());

  @override
  Future<String> createCheckoutSession({
    required String baseUrl,
    required BillingTier tier,
    required BillingCycle cycle,
  }) async {
    throw const BillingApiException(503, 'billing not configured');
  }
}
