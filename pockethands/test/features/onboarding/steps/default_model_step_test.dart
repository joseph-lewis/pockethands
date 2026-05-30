// Widget tests for DefaultModelStep (LLM Profiles overhaul, T-LP-13 /
// PRD §6 Phase G) + the profile-aware onboarding fix.
//
// Covers:
//   1. New user (no profiles) → the "Add an LLM provider" card renders
//      with chevron alongside the "Finish setup" primary CTA.
//   2. Navigation intent — tapping the card invokes the entry point into
//      the Add-LLM-provider flow (injected `onAddProvider` seam).
//   3. Thin-entry-point guarantee — the step builds with nothing but a
//      ProviderScope (+ a stubbed profiles service so it doesn't hit the
//      network).
//   4. RETURNING user (has profiles) → NO "Add an LLM provider" prompt;
//      instead a confirmation card listing their existing models. This is
//      the regression guard for the duplicate-profile bug: a returning
//      user must not be nudged to re-add a model they already have.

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
  void Function(BuildContext context)? onAddProvider,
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
        body: DefaultModelStep(onAddProvider: onAddProvider),
      ),
    ),
  );
}

void main() {
  group('DefaultModelStep — new user (no profiles)', () {
    testWidgets('renders the Add-LLM-provider card and Finish setup CTA',
        (tester) async {
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();

      expect(find.text('Add an LLM provider'), findsOneWidget);
      expect(find.byKey(const ValueKey('add-llm-provider-card')),
          findsOneWidget);
      expect(find.byIcon(Icons.chevron_right), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Finish setup'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping the card dispatches the add-provider entry point',
        (tester) async {
      var taps = 0;
      await tester.pumpWidget(_host(onAddProvider: (_) => taps++));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('add-llm-provider-card')));
      await tester.pumpAndSettle();

      expect(taps, 1);
    });

    testWidgets('renders without any router or auth overrides', (tester) async {
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();

      expect(find.byType(DefaultModelStep), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('DefaultModelStep — returning user (has profiles)', () {
    testWidgets(
        'shows the existing-profiles confirmation, NOT the add-provider prompt',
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

      // The duplicate-causing prompt must NOT be shown to a returning user.
      expect(find.byKey(const ValueKey('add-llm-provider-card')), findsNothing);
      expect(find.text('Add an LLM provider'), findsNothing);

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
      expect(find.byKey(const ValueKey('add-llm-provider-card')), findsNothing);
    });
  });
}
