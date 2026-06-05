// Widget + unit tests for the free-tier "get a free key in ~60s" wizard
// (Free Cloud Models BYO-key PRD, T-F3).
//
// Covers what the tracker line requires:
//   - A freeTier provider (Groq) renders the wizard (explainer + caveat +
//     get-a-key affordance + paste field + "Validate & save") instead of the
//     raw form.
//   - "Get a free key" surfaces the template keyHelpUrl (observed via the
//     onOpenKeyPage seam).
//   - Happy path: paste key → Validate → discovery Ok → saveProfile is called
//     with the template base URL + curated defaultModelId + the typed key.
//   - Blank key is rejected with a clear message; saveProfile is NOT called.
//   - Validation failure (401) surfaces a friendly inline error; no save.
//   - A non-free provider (OpenAI) still shows the standard Connect form (the
//     wizard is gated on freeTier) — regression guard.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/settings/llm_profiles/llm_provider.dart';
import 'package:pockethands/features/settings/llm_profiles/model_discovery_service.dart';
import 'package:pockethands/features/settings/llm_profiles/provider_credentials_screen.dart';

/// Returns a fixed [ModelDiscoveryResult] without touching the network.
class _FakeDiscovery extends ModelDiscoveryService {
  _FakeDiscovery(this.result) : super(dio: Dio());
  final ModelDiscoveryResult result;
  int calls = 0;

  @override
  Future<ModelDiscoveryResult> discover({
    required LlmProvider provider,
    required String baseUrl,
    required String apiKey,
    CancelToken? cancelToken,
  }) async {
    calls++;
    return result;
  }
}

/// Records the last [saveProfile] call so tests can assert the exact triple.
class _RecordingProfilesService extends ProfilesService {
  _RecordingProfilesService(this.result) : super(dio: Dio());
  final SaveProfileResult result;

  int saveCalls = 0;
  String? lastModel;
  String? lastProfileBaseUrl;
  String? lastApiKey;
  String? lastName;

  @override
  Future<SaveProfileResult> saveProfile({
    required String baseUrl,
    required String name,
    String? model,
    String? profileBaseUrl,
    String? apiKey,
    CancelToken? cancelToken,
  }) async {
    saveCalls++;
    lastName = name;
    lastModel = model;
    lastProfileBaseUrl = profileBaseUrl;
    lastApiKey = apiKey;
    return result;
  }
}

void main() {
  Widget harness({
    required LlmProvider provider,
    required ModelDiscoveryService discovery,
    required ProfilesService profiles,
    void Function(String)? onOpenKeyPage,
    void Function(String)? onWizardSaved,
  }) {
    return ProviderScope(
      overrides: [
        modelDiscoveryServiceProvider.overrideWithValue(discovery),
        profilesServiceProvider.overrideWithValue(profiles),
      ],
      child: MaterialApp(
        home: ProviderCredentialsScreen(
          provider: provider,
          onOpenKeyPage: onOpenKeyPage,
          onWizardSaved: onWizardSaved,
        ),
      ),
    );
  }

  final groq = templateFor(LlmProvider.groq);

  group('Free-key wizard (T-F3)', () {
    testWidgets('freeTier provider renders the wizard (explainer + caveat)',
        (tester) async {
      await tester.pumpWidget(harness(
        provider: LlmProvider.groq,
        discovery: _FakeDiscovery(const ModelDiscoveryOk(<DiscoveredModel>[])),
        profiles: _RecordingProfilesService(const SaveProfileOk()),
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('free-key-wizard-explainer')),
          findsOneWidget);
      expect(
          find.byKey(const ValueKey('free-key-wizard-caveat')), findsOneWidget);
      expect(find.text(groq.caveat), findsOneWidget);
      expect(find.byKey(const ValueKey('free-key-wizard-open-key-page')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('free-key-wizard-validate')),
          findsOneWidget);
      // The standard "Connect" button is NOT the primary surface here.
      expect(find.byKey(const ValueKey('provider-credentials-connect')),
          findsNothing);
    });

    testWidgets('"Get a free key" surfaces the template keyHelpUrl',
        (tester) async {
      final opened = <String>[];
      await tester.pumpWidget(harness(
        provider: LlmProvider.groq,
        discovery: _FakeDiscovery(const ModelDiscoveryOk(<DiscoveredModel>[])),
        profiles: _RecordingProfilesService(const SaveProfileOk()),
        onOpenKeyPage: opened.add,
      ));
      await tester.pumpAndSettle();

      await tester.tap(
          find.byKey(const ValueKey('free-key-wizard-open-key-page')));
      await tester.pumpAndSettle();

      expect(opened, [groq.keyHelpUrl]);
      expect(groq.keyHelpUrl, isNotEmpty);
    });

    testWidgets(
        'happy path: paste key → Validate → save uses base URL + default '
        'model + typed key', (tester) async {
      final profiles = _RecordingProfilesService(const SaveProfileOk());
      final discovery = _FakeDiscovery(
        const ModelDiscoveryOk(<DiscoveredModel>[DiscoveredModel(id: 'x')]),
      );
      final saved = <String>[];
      await tester.pumpWidget(harness(
        provider: LlmProvider.groq,
        discovery: discovery,
        profiles: profiles,
        onWizardSaved: saved.add,
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('provider-credentials-api-key')),
        'gsk-test-key',
      );
      await tester.tap(find.byKey(const ValueKey('free-key-wizard-validate')));
      await tester.pumpAndSettle();

      expect(discovery.calls, 1, reason: 'key is validated before save');
      expect(profiles.saveCalls, 1);
      expect(profiles.lastProfileBaseUrl, groq.defaultBaseUrl);
      expect(profiles.lastModel, groq.defaultModelId);
      expect(profiles.lastApiKey, 'gsk-test-key');
      expect(saved, hasLength(1));
    });

    testWidgets('blank key is rejected with a clear message; no save',
        (tester) async {
      final profiles = _RecordingProfilesService(const SaveProfileOk());
      final discovery =
          _FakeDiscovery(const ModelDiscoveryOk(<DiscoveredModel>[]));
      await tester.pumpWidget(harness(
        provider: LlmProvider.groq,
        discovery: discovery,
        profiles: profiles,
      ));
      await tester.pumpAndSettle();

      // Tap Validate without typing a key.
      await tester.tap(find.byKey(const ValueKey('free-key-wizard-validate')));
      await tester.pumpAndSettle();

      expect(
          find.byKey(const ValueKey('free-key-wizard-error')), findsOneWidget);
      expect(find.textContaining('Paste your free'), findsOneWidget);
      expect(discovery.calls, 0, reason: 'nothing to validate');
      expect(profiles.saveCalls, 0);
    });

    testWidgets('validation failure (401) surfaces a friendly error; no save',
        (tester) async {
      final profiles = _RecordingProfilesService(const SaveProfileOk());
      final discovery = _FakeDiscovery(
        const ModelDiscoveryUnauthorized('API key rejected.'),
      );
      await tester.pumpWidget(harness(
        provider: LlmProvider.groq,
        discovery: discovery,
        profiles: profiles,
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('provider-credentials-api-key')),
        'bad-key',
      );
      await tester.tap(find.byKey(const ValueKey('free-key-wizard-validate')));
      await tester.pumpAndSettle();

      expect(
          find.byKey(const ValueKey('free-key-wizard-error')), findsOneWidget);
      expect(find.text('API key rejected.'), findsOneWidget);
      expect(discovery.calls, 1);
      expect(profiles.saveCalls, 0, reason: 'a rejected key is never saved');
    });

    testWidgets('non-free provider (OpenAI) still shows the standard form',
        (tester) async {
      await tester.pumpWidget(harness(
        provider: LlmProvider.openai,
        discovery: _FakeDiscovery(const ModelDiscoveryOk(<DiscoveredModel>[])),
        profiles: _RecordingProfilesService(const SaveProfileOk()),
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('provider-credentials-connect')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('free-key-wizard-validate')),
          findsNothing);
      expect(find.byKey(const ValueKey('free-key-wizard-explainer')),
          findsNothing);
    });
  });
}
