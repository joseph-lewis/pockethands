// Widget tests for the "About Sentinel" info affordance on the
// "Default Sentinel Review Model" tile — SENTINEL_EXPLAINER PRD §2 (AC-1,
// AC-2, AC-5).
//
//   - AC-1: the tile carries a compact info button keyed
//     ValueKey('default_sentinel_review_profile_info').
//   - AC-2: tapping that button opens a dialog titled "About Sentinel" whose
//     body preserves the three core ideas (independent / separate model /
//     catches mistakes the agent missed).
//   - AC-5 (tap isolation): tapping the info button opens the explainer and
//     does NOT navigate to the model picker (no profile-pick rows appear, and
//     the settings write that a pick would issue never fires).
//
// Strategy mirrors default_ralph_runner_profile_tile_test.dart: override the
// service providers the tile's controllers read with thin fakes subclassing
// the concrete services (a throwaway Dio), so no real network/auth is touched.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/settings/llm_profiles/llm_profiles_screen.dart';
import 'package:pockethands/features/settings/llm_profiles/sentinel_strings.dart';
import 'package:pockethands/features/settings/system_prompt/settings_service.dart';

class _FakeSettingsService extends SettingsService {
  _FakeSettingsService({this.initial}) : super(dio: Dio());

  /// Value `GET /settings` reports for `default_sentinel_review_profile`.
  final String? initial;

  /// Records every updateField call so tests can assert NOTHING was written
  /// when only the info button is tapped (tap isolation).
  final List<({String field, Object? value})> updates =
      <({String field, Object? value})>[];

  @override
  Future<GetSettingsResult> getSettings({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    return GetSettingsOk(
      UserSettings(defaultSentinelReviewProfile: initial),
    );
  }

  @override
  Future<SaveSettingsResult> updateField(
    String field,
    Object? value, {
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    updates.add((field: field, value: value));
    return const SaveSettingsOk();
  }
}

class _FakeProfilesService extends ProfilesService {
  _FakeProfilesService(this._profiles, {this.active}) : super(dio: Dio());

  final List<LlmProfile> _profiles;
  final String? active;

  @override
  Future<ListProfilesResult> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    return ListProfilesOk(profiles: _profiles, activeProfile: active);
  }
}

Widget _harness({
  required SettingsService settings,
  required ProfilesService profiles,
}) {
  return ProviderScope(
    overrides: [
      settingsServiceProvider.overrideWithValue(settings),
      profilesServiceProvider.overrideWithValue(profiles),
    ],
    // The tile alone is enough to exercise the info affordance; a Scaffold
    // gives it a Material ancestor + a navigator for showDialog.
    child: const MaterialApp(
      home: Scaffold(body: DefaultSentinelReviewProfileTile()),
    ),
  );
}

const _twoProfiles = <LlmProfile>[
  LlmProfile(name: 'opus', model: 'openai/cp/claude-opus-4-7'),
  LlmProfile(name: 'haiku', model: 'anthropic/claude-haiku'),
];

void main() {
  group('DefaultSentinelReviewProfileTile info affordance', () {
    testWidgets('AC-1: the info button exists by its ValueKey', (tester) async {
      await tester.pumpWidget(
        _harness(
          settings: _FakeSettingsService(initial: null),
          profiles: _FakeProfilesService(_twoProfiles),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('default_sentinel_review_profile_info')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-2: tapping the info button shows the "About Sentinel" '
        'dialog with the explainer copy', (tester) async {
      await tester.pumpWidget(
        _harness(
          settings: _FakeSettingsService(initial: null),
          profiles: _FakeProfilesService(_twoProfiles),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('default_sentinel_review_profile_info')),
      );
      await tester.pumpAndSettle();

      // Dialog title.
      expect(find.text(SentinelStrings.infoTitle), findsOneWidget);
      expect(find.text('About Sentinel'), findsOneWidget);
      // Both explainer paragraphs + the dismiss button render.
      expect(find.text(SentinelStrings.infoParagraph1), findsOneWidget);
      expect(find.text(SentinelStrings.infoParagraph2), findsOneWidget);
      expect(find.text(SentinelStrings.infoDismiss), findsOneWidget);

      // Dismiss closes it again.
      await tester.tap(find.text(SentinelStrings.infoDismiss));
      await tester.pumpAndSettle();
      expect(find.text(SentinelStrings.infoTitle), findsNothing);
    });

    testWidgets('AC-5: tapping the info button does NOT open the model '
        'picker (tap isolation)', (tester) async {
      final settings = _FakeSettingsService(initial: null);
      await tester.pumpWidget(
        _harness(
          settings: settings,
          profiles: _FakeProfilesService(_twoProfiles, active: 'opus'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('default_sentinel_review_profile_info')),
      );
      await tester.pumpAndSettle();

      // The explainer is up...
      expect(find.text(SentinelStrings.infoTitle), findsOneWidget);
      // ...and the picker's profile rows are NOT — the info tap did not fall
      // through to _pickSentinelProfile.
      expect(
        find.byKey(const ValueKey('sentinel-profile-pick-active')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('sentinel-profile-pick-opus')),
        findsNothing,
      );
      // And no settings write was issued (a pick would have called updateField).
      expect(settings.updates, isEmpty);
    });
  });
}
