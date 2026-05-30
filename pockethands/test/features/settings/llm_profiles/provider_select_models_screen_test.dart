// Widget tests for ProviderSelectModelsScreen (PRD POCKETHANDS LLM Profiles
// overhaul, T-LP-8 / AC-4 / AC-6 / §4.1).
//
// Covers what the tracker line requires:
//   - Renders a checkbox per discovered model.
//   - "Create profiles" creates one profile per selected model via N
//     sequential POSTs (AC-4) with names auto-derived from the model id.
//   - Collision suffixes (-2/-3) produce unique names against the pre-flight
//     profiles list (AC-6).
//   - "Select all" toggle is dropped for >50 entries (§4.1).
//   - Debounced search filters the list.
//   - "Switch to manual model entry" link reveals a freeform field that
//     creates a single profile (AC-4 fall-back).

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/server/server_config.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/settings/llm_profiles/llm_provider.dart';
import 'package:pockethands/features/settings/llm_profiles/model_discovery_service.dart';
import 'package:pockethands/features/settings/llm_profiles/provider_select_models_screen.dart';

/// Records [saveProfile] calls and returns Ok without touching the network.
/// [existing] seeds the pre-flight `list` so collision tests can assert
/// suffixing.
class _FakeProfiles extends ProfilesService {
  _FakeProfiles({
    this.existing = const <String>[],
    this.existingProfiles = const <LlmProfile>[],
  }) : super(dio: Dio());

  /// Existing profile NAMES only (no model/base url) — used by the
  /// name-collision suffix test.
  final List<String> existing;

  /// Existing profiles WITH model + base url — used by the
  /// exact-duplicate-skip test.
  final List<LlmProfile> existingProfiles;

  final List<({String name, String? model})> saved =
      <({String name, String? model})>[];

  @override
  Future<ListProfilesResult> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async =>
      ListProfilesOk(
        profiles: [
          ...existing.map((n) => LlmProfile(name: n)),
          ...existingProfiles,
        ],
      );

  @override
  Future<SaveProfileResult> saveProfile({
    required String baseUrl,
    required String name,
    String? model,
    String? profileBaseUrl,
    String? apiKey,
    CancelToken? cancelToken,
  }) async {
    saved.add((name: name, model: model));
    return const SaveProfileOk();
  }
}

void main() {
  Widget harness(
    _FakeProfiles fake,
    List<DiscoveredModel> models,
  ) {
    return ProviderScope(
      overrides: [
        profilesServiceProvider.overrideWith((ref) => fake),
        serverConfigProvider.overrideWith(ServerConfigController.new),
      ],
      child: MaterialApp(
        home: ProviderSelectModelsScreen(
          provider: LlmProvider.openai,
          baseUrl: 'https://api.openai.com/v1',
          apiKey: 'sk-test',
          models: models,
        ),
      ),
    );
  }

  group('ProviderSelectModelsScreen', () {
    testWidgets('renders a checkbox per discovered model', (tester) async {
      await tester.pumpWidget(harness(
        _FakeProfiles(),
        const [DiscoveredModel(id: 'gpt-5'), DiscoveredModel(id: 'gpt-4o')],
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('select-models-tile-gpt-5')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('select-models-tile-gpt-4o')),
          findsOneWidget);
    });

    testWidgets('Create profiles → one POST per selected model (AC-4)',
        (tester) async {
      final fake = _FakeProfiles();
      await tester.pumpWidget(harness(
        fake,
        const [
          DiscoveredModel(id: 'gpt-5'),
          DiscoveredModel(id: 'gpt-4o'),
          DiscoveredModel(id: 'o3'),
        ],
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('select-models-tile-gpt-5')));
      await tester.tap(find.byKey(const ValueKey('select-models-tile-o3')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('select-models-create')));
      await tester.pumpAndSettle();

      expect(fake.saved.map((s) => s.model), ['gpt-5', 'o3']);
      expect(fake.saved.map((s) => s.name), ['gpt-5', 'o3']);
    });

    testWidgets('collision suffix produces unique names (AC-6)',
        (tester) async {
      // One name already exists server-side, and two selected models derive
      // the same base name → expect gpt-4o-2 then gpt-4o-3.
      final fake = _FakeProfiles(existing: const ['gpt-4o']);
      await tester.pumpWidget(harness(
        fake,
        const [
          DiscoveredModel(id: 'openai/gpt-4o'),
          DiscoveredModel(id: 'mirror/gpt-4o'),
        ],
      ));
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('select-models-tile-openai/gpt-4o')));
      await tester
          .tap(find.byKey(const ValueKey('select-models-tile-mirror/gpt-4o')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('select-models-create')));
      await tester.pumpAndSettle();

      expect(fake.saved.map((s) => s.name), ['gpt-4o-2', 'gpt-4o-3']);
    });

    testWidgets(
        'skips re-creating a model the user already has (same model + base url)',
        (tester) async {
      // The user already has a profile for openai/gpt-4o at this exact
      // base URL. Re-selecting it must be a no-op (no `-2` duplicate),
      // while a genuinely new model (o3) is still created.
      final fake = _FakeProfiles(
        existingProfiles: const [
          LlmProfile(
            name: 'gpt-4o',
            model: 'openai/gpt-4o',
            baseUrl: 'https://api.openai.com/v1',
          ),
        ],
      );
      await tester.pumpWidget(harness(
        fake,
        const [
          DiscoveredModel(id: 'openai/gpt-4o'),
          DiscoveredModel(id: 'o3'),
        ],
      ));
      await tester.pumpAndSettle();

      await tester.tap(
          find.byKey(const ValueKey('select-models-tile-openai/gpt-4o')));
      await tester.tap(find.byKey(const ValueKey('select-models-tile-o3')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('select-models-create')));
      await tester.pumpAndSettle();

      // Only the new model was saved; the duplicate was skipped.
      expect(fake.saved.map((s) => s.model), ['o3']);
      expect(
        fake.saved.where((s) => s.model == 'openai/gpt-4o'),
        isEmpty,
        reason: 'an already-present model must not be re-created as a -2 '
            'variant',
      );
    });

    testWidgets('Select all is hidden for lists > 50 entries (§4.1)',
        (tester) async {
      final big = List.generate(51, (i) => DiscoveredModel(id: 'm$i'));
      await tester.pumpWidget(harness(_FakeProfiles(), big));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('select-models-select-all')),
          findsNothing);

      await tester.pumpWidget(harness(
        _FakeProfiles(),
        const [DiscoveredModel(id: 'gpt-5')],
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('select-models-select-all')),
          findsOneWidget);
    });

    testWidgets('debounced search filters the list', (tester) async {
      await tester.pumpWidget(harness(
        _FakeProfiles(),
        const [DiscoveredModel(id: 'gpt-5'), DiscoveredModel(id: 'claude-x')],
      ));
      await tester.pumpAndSettle();

      await tester.enterText(
          find.byKey(const ValueKey('select-models-search')), 'claude');
      // Past the 250ms debounce so the trailing-edge filter applies.
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const ValueKey('select-models-tile-claude-x')),
          findsOneWidget);
      expect(
          find.byKey(const ValueKey('select-models-tile-gpt-5')), findsNothing);
    });

    testWidgets('manual link reveals a field that creates one profile',
        (tester) async {
      final fake = _FakeProfiles();
      await tester.pumpWidget(harness(
        fake,
        const [DiscoveredModel(id: 'gpt-5')],
      ));
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('select-models-manual-link')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('select-models-manual-model')),
          findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('select-models-manual-model')),
        'my-custom-model',
      );
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('select-models-manual-create')));
      await tester.pumpAndSettle();

      expect(fake.saved, hasLength(1));
      expect(fake.saved.single.model, 'my-custom-model');
      expect(fake.saved.single.name, 'my-custom-model');
    });
  });
}
