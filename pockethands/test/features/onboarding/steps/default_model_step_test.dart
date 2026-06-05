// Widget tests for DefaultModelStep — the T-F4 onboarding reframe (Free
// Cloud Models BYO-key PRD §5).
//
// Covers:
//   1. New user (no profiles) → the explicit THREE-choice surface:
//      ⚡ Quick free setup / 🔑 Use your own key or endpoint / Skip for now.
//      Free-first framing is present and the skip affordance lets a
//      notify-only user finish WITHOUT a model.
//   2. Navigation intent — tapping "Quick free setup" fires the
//      quick-free seam; tapping "Use your own key" fires the BYOK seam.
//      The two are distinct entry points (free-scoped picker vs. full picker).
//   3. Thin-entry-point guarantee — the step builds with nothing but a
//      ProviderScope (+ a stubbed profiles service so it doesn't hit the
//      network).
//   4. RETURNING user (has profiles) → NO choice cards and NO skip button;
//      instead a confirmation card listing their existing models + a
//      "Finish setup" CTA (unchanged). Regression guard for the
//      duplicate-profile bug.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/onboarding/steps/default_model_step.dart';

/// Stub [ProfilesService] that returns a fixed list result without any
/// network I/O. `dio` is unused but the base ctor requires one.
class _StubProfilesService extends ProfilesService {
  _StubProfilesService(this._result) : super(dio: Dio());
  final ListProfilesResult _result;

  @override
  Future<ListProfilesResult> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async =>
      _result;
}

Widget _host({
  void Function(BuildContext context)? onQuickFreeSetup,
  void Function(BuildContext context)? onBringYourOwnKey,
  ListProfilesResult? profiles,
}) {
  return ProviderScope(
    overrides: [
      profilesServiceProvider.overrideWithValue(
        _StubProfilesService(
          profiles ?? const ListProfilesOk(profiles: <LlmProfile>[]),
        ),
      ),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: DefaultModelStep(
          onQuickFreeSetup: onQuickFreeSetup,
          onBringYourOwnKey: onBringYourOwnKey,
        ),
      ),
    ),
  );
}

void main() {
  group('DefaultModelStep — new user (no profiles): three choices', () {
    testWidgets('renders the three distinct choices with free-first framing',
        (tester) async {
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();

      // Choice 1 — Quick free setup (the free, no-card path).
      expect(find.byKey(const ValueKey('onboarding-quick-free-card')),
          findsOneWidget);
      expect(find.text('Quick free setup'), findsOneWidget);

      // Choice 2 — Use your own key / endpoint.
      expect(
          find.byKey(const ValueKey('onboarding-byok-card')), findsOneWidget);
      expect(find.text('Use your own key or endpoint'), findsOneWidget);

      // Choice 3 — Skip for now (notify-only exit).
      expect(find.byKey(const ValueKey('onboarding-skip-model')),
          findsOneWidget);
      expect(find.text('Skip for now — just use notifications'),
          findsOneWidget);

      // Free-first framing is surfaced; the returning-user CTA is NOT.
      expect(find.textContaining('no credit card'), findsWidgets);
      expect(find.widgetWithText(FilledButton, 'Finish setup'), findsNothing);

      // The old single "Add an LLM provider" card is gone.
      expect(find.text('Add an LLM provider'), findsNothing);
      expect(find.byKey(const ValueKey('add-llm-provider-card')), findsNothing);

      expect(tester.takeException(), isNull);
    });

    testWidgets('"Quick free setup" fires the quick-free seam only',
        (tester) async {
      var quickFree = 0;
      var byok = 0;
      await tester.pumpWidget(_host(
        onQuickFreeSetup: (_) => quickFree++,
        onBringYourOwnKey: (_) => byok++,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('onboarding-quick-free-card')));
      await tester.pumpAndSettle();

      expect(quickFree, 1);
      expect(byok, 0);
    });

    testWidgets('"Use your own key" fires the BYOK seam only', (tester) async {
      var quickFree = 0;
      var byok = 0;
      await tester.pumpWidget(_host(
        onQuickFreeSetup: (_) => quickFree++,
        onBringYourOwnKey: (_) => byok++,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('onboarding-byok-card')));
      await tester.pumpAndSettle();

      expect(byok, 1);
      expect(quickFree, 0);
    });

    testWidgets('renders without any router or auth overrides', (tester) async {
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();

      expect(find.byType(DefaultModelStep), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('DefaultModelStep — returning user (has profiles)', () {
    testWidgets('shows the existing-profiles confirmation, NOT the choices',
        (tester) async {
      await tester.pumpWidget(
        _host(
          profiles: const ListProfilesOk(
            profiles: [
              LlmProfile(name: 'claude-opus-4-8', model: 'anthropic/claude'),
              LlmProfile(name: 'gpt-4o', model: 'openai/gpt-4o'),
            ],
            activeProfile: 'claude-opus-4-8',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // None of the new-user choice cards / skip are shown to a returning user.
      expect(find.byKey(const ValueKey('onboarding-quick-free-card')),
          findsNothing);
      expect(find.byKey(const ValueKey('onboarding-byok-card')), findsNothing);
      expect(
          find.byKey(const ValueKey('onboarding-skip-model')), findsNothing);

      // Instead, a confirmation card listing their models.
      expect(
          find.byKey(const ValueKey('existing-profiles-card')), findsOneWidget);
      expect(find.text('Your 2 models are already set up'), findsOneWidget);
      expect(find.widgetWithText(Chip, 'claude-opus-4-8'), findsOneWidget);
      expect(find.widgetWithText(Chip, 'gpt-4o'), findsOneWidget);
      // Finish CTA still present.
      expect(find.widgetWithText(FilledButton, 'Finish setup'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('single profile uses the singular heading', (tester) async {
      await tester.pumpWidget(
        _host(
          profiles: const ListProfilesOk(
            profiles: [LlmProfile(name: 'claude-opus-4-8')],
            activeProfile: 'claude-opus-4-8',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Your model is already set up'), findsOneWidget);
      expect(find.byKey(const ValueKey('onboarding-quick-free-card')),
          findsNothing);
    });
  });
}
