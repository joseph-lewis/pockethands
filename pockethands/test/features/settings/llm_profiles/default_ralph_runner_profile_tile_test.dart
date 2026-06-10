// Widget tests for the "Default Ralph Wiggums Loop Model" tile —
// MULTI_MODEL_RUNNER PRD §7.6 / §10.3 (T-D1..T-D4) and §12 acceptance:
// "The Flutter app's LLM Profiles screen shows the new 'Default Ralph
// Wiggums Loop Model' tile with the exact label string (case + wording
// matters)."
//
//   - T-D1: the tile renders on AutopilotModelsScreen with the exact label
//     "Default Ralph Wiggums Loop Model" and the "Not set" subtitle when
//     the server has no default yet.
//   - T-D2: tapping it opens a bottom-sheet listing every profile + a
//     "Use my active profile" row, with the current selection check-marked.
//   - T-D3: picking a profile calls
//     settingsService.updateField('default_ralph_runner_profile', X) and
//     re-renders the subtitle as 'Currently: X'.
//   - T-D4: picking "Use my active profile" writes null and the subtitle
//     reads 'Not set — Ralph will use your active profile'.
//
// Strategy: override the two service providers the screen's controllers
// read ([settingsServiceProvider], [profilesServiceProvider]) with thin
// fakes so no real Dio / auth interceptor / network is touched. The fakes
// subclass the concrete services (a cheap throwaway Dio) and override only
// the two methods the tile exercises. The default ServerConfig base URL is
// fine — the fakes ignore it.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/settings/llm_profiles/autopilot_models_screen.dart';
import 'package:pockethands/features/settings/system_prompt/settings_service.dart';

class _FakeSettingsService extends SettingsService {
  _FakeSettingsService({this.initial, this.oracleInitial, this.primeInitial})
      : super(dio: Dio());

  /// Value `GET /settings` reports for `default_ralph_runner_profile`.
  final String? initial;

  /// Value `GET /settings` reports for `default_ralph_oracle_profile`
  /// (oracle-split §5.1). Null = "Same as worker".
  final String? oracleInitial;

  /// Value `GET /settings` reports for `default_ralph_oracle_prime_profile`
  /// (Oracle-Prime §5). Null = "Same as Oracle".
  final String? primeInitial;

  /// Records every updateField call so tests can assert the write.
  final List<({String field, Object? value})> updates =
      <({String field, Object? value})>[];

  /// Result the next updateField returns (default: success).
  SaveSettingsResult updateResult = const SaveSettingsOk();

  @override
  Future<GetSettingsResult> getSettings({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    return GetSettingsOk(
      UserSettings(
        defaultRalphRunnerProfile: initial,
        defaultRalphOracleProfile: oracleInitial,
        defaultRalphOraclePrimeProfile: primeInitial,
      ),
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
    return updateResult;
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
    child: const MaterialApp(home: AutopilotModelsScreen()),
  );
}

const _twoProfiles = <LlmProfile>[
  LlmProfile(name: 'opus', model: 'openai/cp/claude-opus-4-7'),
  LlmProfile(name: 'haiku', model: 'anthropic/claude-haiku'),
];

void main() {
  group('DefaultRalphRunnerProfileTile', () {
    testWidgets('T-D1: renders on the LLM Profiles screen with the exact '
        'label and the "Not set" subtitle when unset', (tester) async {
      await tester.pumpWidget(
        _harness(
          settings: _FakeSettingsService(initial: null),
          profiles: _FakeProfilesService(_twoProfiles),
        ),
      );
      await tester.pumpAndSettle();

      // Worker tile label (oracle-split §5.1 relabel).
      expect(find.text('Default Autopilot Model'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('default-ralph-runner-profile')),
        findsOneWidget,
      );
      expect(
        find.text('Not set — Autopilot will use your active profile'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('T-D2: tapping opens a sheet with every profile, a '
        '"Use my active profile" row, and the current selection marked',
        (tester) async {
      await tester.pumpWidget(
        _harness(
          settings: _FakeSettingsService(initial: 'opus'),
          profiles: _FakeProfilesService(_twoProfiles, active: 'opus'),
        ),
      );
      await tester.pumpAndSettle();

      // Subtitle reflects the current server value.
      expect(find.text('Currently: opus'), findsOneWidget);

      // PER_ROLE_CASCADE: the in-place picker moved to long-press (tap now
      // navigates to the dedicated cascade page, which needs a router).
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-runner-profile')),
      );
      await tester.pumpAndSettle();

      // The sheet lists both profiles + the "use active" escape hatch.
      expect(
        find.byKey(const ValueKey('ralph-profile-pick-active')),
        findsOneWidget,
      );
      expect(find.text('Use my active profile'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('ralph-profile-pick-opus')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('ralph-profile-pick-haiku')),
        findsOneWidget,
      );

      // The currently-selected profile ('opus') is the only checked row.
      expect(find.byIcon(Icons.check), findsOneWidget);
      final checkedTile = find.ancestor(
        of: find.byIcon(Icons.check),
        matching: find.byKey(const ValueKey('ralph-profile-pick-opus')),
      );
      expect(checkedTile, findsOneWidget);
    });

    testWidgets('T-D3: picking a profile writes it and re-renders the '
        'subtitle as "Currently: X"', (tester) async {
      final settings = _FakeSettingsService(initial: 'opus');
      await tester.pumpWidget(
        _harness(
          settings: settings,
          profiles: _FakeProfilesService(_twoProfiles, active: 'opus'),
        ),
      );
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: the in-place picker moved to long-press (tap now
      // navigates to the dedicated cascade page, which needs a router).
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-runner-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('ralph-profile-pick-haiku')),
      );
      await tester.pumpAndSettle();

      // The write went out with the picked profile name. (A background
      // `default_ralph_runner_profile_force=false` write may also land on a
      // clean save — PER_ROLE_CASCADE: assert the profile write specifically
      // rather than the exact call count.)
      final profileWrite = settings.updates
          .where((u) => u.field == 'default_ralph_runner_profile')
          .toList();
      expect(profileWrite, hasLength(1));
      expect(profileWrite.single.value, 'haiku');
      // homer T1.4 snappy-save coverage retained: the force flag is cleared
      // on a clean profile pick.
      final runnerForceWrite = settings.updates
          .where((u) => u.field == 'default_ralph_runner_profile_force')
          .toList();
      expect(runnerForceWrite.single.value, false);

      // Subtitle updated optimistically.
      expect(find.text('Currently: haiku'), findsOneWidget);
    });

    testWidgets('T-D4: picking "Use my active profile" writes null and the '
        'subtitle reads the unset copy', (tester) async {
      final settings = _FakeSettingsService(initial: 'opus');
      await tester.pumpWidget(
        _harness(
          settings: settings,
          profiles: _FakeProfilesService(_twoProfiles, active: 'opus'),
        ),
      );
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: the in-place picker moved to long-press (tap now
      // navigates to the dedicated cascade page, which needs a router).
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-runner-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('ralph-profile-pick-active')),
      );
      await tester.pumpAndSettle();

      expect(settings.updates, hasLength(1));
      expect(settings.updates.single.field, 'default_ralph_runner_profile');
      expect(settings.updates.single.value, isNull);

      expect(
        find.text('Not set — Autopilot will use your active profile'),
        findsOneWidget,
      );
    });
  });

  // ── Oracle-split PRD §5.1 (T8): the worker tile is now joined by a second
  // "Ralph oracle model (overseer)" tile bound to `default_ralph_oracle_profile`.
  // Its picker's top row is "Same as worker" (writes null), not "Use my active
  // profile". The §5.3 cost-education tip sits under the group.
  group('DefaultRalphOracleProfileTile', () {
    testWidgets('T8-O1: both the worker and oracle tiles render, with the '
        'oracle subtitle and §5.3 tip, when both are unset', (tester) async {
      await tester.pumpWidget(
        _harness(
          settings: _FakeSettingsService(initial: null, oracleInitial: null),
          profiles: _FakeProfilesService(_twoProfiles),
        ),
      );
      await tester.pumpAndSettle();

      // Both tiles present.
      expect(
        find.byKey(const ValueKey('default-ralph-runner-profile')),
        findsOneWidget,
      );
      expect(find.text('Default Autopilot Model'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('default-ralph-oracle-profile')),
        findsOneWidget,
      );
      expect(find.text('Autopilot oracle model (overseer)'), findsOneWidget);

      // Oracle subtitle reads the "Same as worker" copy when unset.
      expect(
        find.text('Same as worker — the oracle reuses your worker model'),
        findsOneWidget,
      );

      // §5.3 helper tip is shown under the group.
      expect(
        find.byKey(const ValueKey('ralph-loop-models-helper')),
        findsOneWidget,
      );
      expect(
        find.textContaining('pick a cheap/fast worker and a stronger oracle'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('T8-O2: tapping the oracle tile opens a sheet whose top row is '
        '"Same as worker" (not "Use my active profile") plus every profile',
        (tester) async {
      await tester.pumpWidget(
        _harness(
          settings: _FakeSettingsService(oracleInitial: 'opus'),
          profiles: _FakeProfilesService(_twoProfiles, active: 'haiku'),
        ),
      );
      await tester.pumpAndSettle();

      // Subtitle reflects the current oracle value.
      expect(find.text('Currently: opus'), findsOneWidget);

      // PER_ROLE_CASCADE: picker moved to long-press.
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-oracle-profile')),
      );
      await tester.pumpAndSettle();

      // The oracle picker offers "Same as worker" (§5.1), NOT "Use my active
      // profile", and lists both profiles under the oracle key namespace.
      expect(
        find.byKey(const ValueKey('oracle-profile-pick-active')),
        findsOneWidget,
      );
      expect(find.text('Same as worker'), findsOneWidget);
      expect(find.text('Use my active profile'), findsNothing);
      expect(
        find.byKey(const ValueKey('oracle-profile-pick-opus')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('oracle-profile-pick-haiku')),
        findsOneWidget,
      );

      // The currently-selected oracle profile ('opus') is the only checked row.
      final checkedTile = find.ancestor(
        of: find.byIcon(Icons.check),
        matching: find.byKey(const ValueKey('oracle-profile-pick-opus')),
      );
      expect(checkedTile, findsOneWidget);
    });

    testWidgets('T8-O3: picking a profile writes default_ralph_oracle_profile '
        'with its name and re-renders the subtitle', (tester) async {
      final settings = _FakeSettingsService(oracleInitial: null);
      await tester.pumpWidget(
        _harness(
          settings: settings,
          profiles: _FakeProfilesService(_twoProfiles, active: 'haiku'),
        ),
      );
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: picker moved to long-press.
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-oracle-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('oracle-profile-pick-opus')),
      );
      await tester.pumpAndSettle();

      // The write targeted the ORACLE field with the picked name.
      expect(settings.updates, hasLength(1));
      expect(settings.updates.single.field, 'default_ralph_oracle_profile');
      expect(settings.updates.single.value, 'opus');

      // Subtitle updated optimistically.
      expect(find.text('Currently: opus'), findsOneWidget);
    });

    testWidgets('T8-O4: picking "Same as worker" writes null and the subtitle '
        'reverts to the "Same as worker" copy', (tester) async {
      final settings = _FakeSettingsService(oracleInitial: 'opus');
      await tester.pumpWidget(
        _harness(
          settings: settings,
          profiles: _FakeProfilesService(_twoProfiles, active: 'haiku'),
        ),
      );
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: picker moved to long-press.
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-oracle-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('oracle-profile-pick-active')),
      );
      await tester.pumpAndSettle();

      expect(settings.updates, hasLength(1));
      expect(settings.updates.single.field, 'default_ralph_oracle_profile');
      expect(settings.updates.single.value, isNull);

      expect(
        find.text('Same as worker — the oracle reuses your worker model'),
        findsOneWidget,
      );
    });
  });

  // ── Oracle-Prime PRD §5 (T8): the worker + oracle tiles are now joined by a
  // THIRD "Oracle Prime model (rescuer)" tile bound to
  // `default_ralph_oracle_prime_profile`. Its picker's top row is "Same as
  // Oracle" (writes null), not "Use my active profile" / "Same as worker". The
  // three pickers are independent — each writes its own field.
  group('DefaultRalphOraclePrimeProfileTile', () {
    testWidgets('T8-P1: all THREE tiles render, with the prime subtitle and the '
        'single group helper, when all are unset', (tester) async {
      await tester.pumpWidget(
        _harness(
          settings: _FakeSettingsService(
            initial: null,
            oracleInitial: null,
            primeInitial: null,
          ),
          profiles: _FakeProfilesService(_twoProfiles),
        ),
      );
      await tester.pumpAndSettle();

      // All three tiles present.
      expect(
        find.byKey(const ValueKey('default-ralph-runner-profile')),
        findsOneWidget,
      );
      expect(find.text('Default Autopilot Model'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('default-ralph-oracle-profile')),
        findsOneWidget,
      );
      expect(find.text('Autopilot oracle model (overseer)'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('default-ralph-oracle-prime-profile')),
        findsOneWidget,
      );
      expect(find.text('Oracle Prime model (rescuer)'), findsOneWidget);

      // Prime subtitle reads the "Same as Oracle" copy when unset.
      expect(
        find.text('Same as Oracle — Oracle Prime reuses your oracle model'),
        findsOneWidget,
      );

      // There is exactly ONE group helper line (not one per tile).
      expect(
        find.byKey(const ValueKey('ralph-loop-models-helper')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('T8-P2: tapping the prime tile opens a sheet whose top row is '
        '"Same as Oracle" (not "Use my active profile"/"Same as worker") plus '
        'every profile', (tester) async {
      await tester.pumpWidget(
        _harness(
          settings: _FakeSettingsService(primeInitial: 'opus'),
          profiles: _FakeProfilesService(_twoProfiles, active: 'haiku'),
        ),
      );
      await tester.pumpAndSettle();

      // Subtitle reflects the current prime value.
      expect(find.text('Currently: opus'), findsOneWidget);

      // PER_ROLE_CASCADE: picker moved to long-press.
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-oracle-prime-profile')),
      );
      await tester.pumpAndSettle();

      // The prime picker offers "Same as Oracle" (§5), NOT the other tiles'
      // top-row labels, and lists both profiles under the prime key namespace.
      expect(
        find.byKey(const ValueKey('oracle-prime-profile-pick-active')),
        findsOneWidget,
      );
      expect(find.text('Same as Oracle'), findsOneWidget);
      expect(find.text('Use my active profile'), findsNothing);
      expect(find.text('Same as worker'), findsNothing);
      expect(
        find.byKey(const ValueKey('oracle-prime-profile-pick-opus')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('oracle-prime-profile-pick-haiku')),
        findsOneWidget,
      );

      // The currently-selected prime profile ('opus') is the only checked row.
      final checkedTile = find.ancestor(
        of: find.byIcon(Icons.check),
        matching:
            find.byKey(const ValueKey('oracle-prime-profile-pick-opus')),
      );
      expect(checkedTile, findsOneWidget);
    });

    testWidgets('T8-P3: picking a profile writes '
        'default_ralph_oracle_prime_profile with its name and re-renders the '
        'subtitle', (tester) async {
      final settings = _FakeSettingsService(primeInitial: null);
      await tester.pumpWidget(
        _harness(
          settings: settings,
          profiles: _FakeProfilesService(_twoProfiles, active: 'haiku'),
        ),
      );
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: picker moved to long-press.
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-oracle-prime-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('oracle-prime-profile-pick-opus')),
      );
      await tester.pumpAndSettle();

      // The write targeted the PRIME field with the picked name. (A background
      // `default_ralph_oracle_prime_profile_force=false` write may also land on
      // a clean save — assert the profile write specifically.)
      final primeWrite = settings.updates
          .where((u) => u.field == 'default_ralph_oracle_prime_profile')
          .toList();
      expect(primeWrite, hasLength(1));
      expect(primeWrite.single.value, 'opus');
      // homer T1.4 snappy-save coverage retained: prime force flag cleared.
      final primeForceWrite = settings.updates
          .where((u) => u.field == 'default_ralph_oracle_prime_profile_force')
          .toList();
      expect(primeForceWrite.single.value, false);

      // Subtitle updated optimistically.
      expect(find.text('Currently: opus'), findsOneWidget);
    });

    testWidgets('T8-P4: picking "Same as Oracle" writes null and the subtitle '
        'reverts to the "Same as Oracle" copy', (tester) async {
      final settings = _FakeSettingsService(primeInitial: 'opus');
      await tester.pumpWidget(
        _harness(
          settings: settings,
          profiles: _FakeProfilesService(_twoProfiles, active: 'haiku'),
        ),
      );
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: picker moved to long-press.
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-oracle-prime-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('oracle-prime-profile-pick-active')),
      );
      await tester.pumpAndSettle();

      expect(settings.updates, hasLength(1));
      expect(
        settings.updates.single.field,
        'default_ralph_oracle_prime_profile',
      );
      expect(settings.updates.single.value, isNull);

      expect(
        find.text('Same as Oracle — Oracle Prime reuses your oracle model'),
        findsOneWidget,
      );
    });

    testWidgets('T8-P5: the three pickers are independent — each writes only '
        'its own field', (tester) async {
      final settings = _FakeSettingsService(
        initial: null,
        oracleInitial: null,
        primeInitial: null,
      );
      await tester.pumpWidget(
        _harness(
          settings: settings,
          profiles: _FakeProfilesService(_twoProfiles, active: 'haiku'),
        ),
      );
      await tester.pumpAndSettle();

      // Worker → haiku.
      // PER_ROLE_CASCADE: the in-place picker moved to long-press (tap now
      // navigates to the dedicated cascade page, which needs a router).
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-runner-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ralph-profile-pick-haiku')));
      await tester.pumpAndSettle();

      // Oracle → opus.
      // PER_ROLE_CASCADE: picker moved to long-press.
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-oracle-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('oracle-profile-pick-opus')));
      await tester.pumpAndSettle();

      // Prime → opus.
      // PER_ROLE_CASCADE: picker moved to long-press.
      await tester.longPress(
        find.byKey(const ValueKey('default-ralph-oracle-prime-profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('oracle-prime-profile-pick-opus')),
      );
      await tester.pumpAndSettle();

      // PER_ROLE_CASCADE: each picker writes ONLY its own *profile* field.
      // Filter out the background `*_force` writes (worker + prime emit a
      // `..._force=false` on a clean save) and assert the three profile
      // writes in order — that's what "the pickers are independent" means.
      const profileFields = {
        'default_ralph_runner_profile',
        'default_ralph_oracle_profile',
        'default_ralph_oracle_prime_profile',
      };
      final profileWrites = settings.updates
          .where((u) => profileFields.contains(u.field))
          .toList();
      expect(profileWrites, hasLength(3));
      expect(profileWrites[0],
          (field: 'default_ralph_runner_profile', value: 'haiku'));
      expect(profileWrites[1],
          (field: 'default_ralph_oracle_profile', value: 'opus'));
      expect(profileWrites[2],
          (field: 'default_ralph_oracle_prime_profile', value: 'opus'));
      // homer T1.4 snappy-save coverage retained: worker + prime each clear
      // their force flag (oracle has no force field). Assert by filter rather
      // than absolute index so a reordered background write can't break it.
      final forceWrites = settings.updates
          .where((u) => u.field.endsWith('_force'))
          .map((u) => u.field)
          .toList();
      expect(forceWrites, contains('default_ralph_runner_profile_force'));
      expect(forceWrites, contains('default_ralph_oracle_prime_profile_force'));
    });
  });
}
