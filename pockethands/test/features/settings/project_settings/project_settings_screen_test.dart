// Widget tests for [ProjectSettingsScreen] (GoCode Project Settings PRD §5.2 /
// Phase-3). Covers the Models + Git-publishing groups built in this task:
//
//   • Default posture — global scope renders Create PR OFF (Merge & push
//     selected) and auto-publish OFF, matching the §3.1 authoritative defaults.
//   • First-enable confirm — flipping auto-publish ON shows the confirmation
//     dialog; cancelling does NOT persist, confirming DOES (one PUT, leaf diff).
//   • Override + revert — in per-project mode a changed field shows the
//     "Override" chip; "Revert all to global" drops the whole override
//     (delegates to the controller's whole-override DELETE) and re-reads.
//
// Driven against the same in-memory [ProjectSettingsService] subclass the
// controller test uses, injected via a Riverpod override; `serverConfigProvider`
// keeps its default (the fake ignores baseUrl), so no wire is touched.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/settings/global_mcps_screen.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_model.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_screen.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_service.dart';

/// In-memory service: canned GET results, captured PUT/DELETE diffs/params.
class _FakeService extends ProjectSettingsService {
  _FakeService() : super(dio: Dio());

  EffectiveSettingsLoad effectiveResult = EffectiveSettingsLoadOk(
    EffectiveProjectSettings(settings: ProjectSettings.defaults()),
  );
  GlobalSettingsLoad globalResult = GlobalSettingsLoadOk(
    GlobalProjectSettings(settings: ProjectSettings.defaults()),
  );

  ProjectSettingsOverrideWrite putResult = ProjectSettingsOverrideWriteOk(
    const ProjectSettingsOverride(repoKey: 'k', repoLabel: 'owner/repo'),
  );
  GlobalSettingsLoad putGlobalResult = GlobalSettingsLoadOk(
    GlobalProjectSettings(settings: ProjectSettings.defaults()),
  );
  ProjectSettingsOverrideDelete deleteResult =
      const ProjectSettingsOverrideDeleteOk();

  final List<Map<String, dynamic>> sentDiffs = <Map<String, dynamic>>[];
  int deleteCalls = 0;
  int effectiveCalls = 0;

  @override
  Future<EffectiveSettingsLoad> getEffectiveSettings({
    required String baseUrl,
    String? repoKey,
    CancelToken? cancelToken,
  }) async {
    effectiveCalls++;
    return effectiveResult;
  }

  @override
  Future<GlobalSettingsLoad> getGlobalSettings({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async =>
      globalResult;

  @override
  Future<ProjectSettingsOverrideWrite> putProjectOverride({
    required String baseUrl,
    required String repoKey,
    required Map<String, dynamic> overrides,
    String? repoLabel,
    String updatedBy = 'app',
    CancelToken? cancelToken,
  }) async {
    sentDiffs.add(overrides);
    return putResult;
  }

  @override
  Future<GlobalSettingsLoad> updateGlobalSettings({
    required String baseUrl,
    required Map<String, dynamic> diff,
    String updatedBy = 'app',
    CancelToken? cancelToken,
  }) async {
    sentDiffs.add(diff);
    return putGlobalResult;
  }

  @override
  Future<ProjectSettingsOverrideDelete> deleteProjectOverride({
    required String baseUrl,
    required String repoKey,
    CancelToken? cancelToken,
  }) async {
    deleteCalls++;
    return deleteResult;
  }
}

/// In-memory profiles service for the T20 model-picker sheet. Returns a canned
/// list (or an error) without touching the wire.
class _FakeProfilesService extends ProfilesService {
  _FakeProfilesService() : super(dio: Dio());

  ListProfilesResult listResult = const ListProfilesOk(
    profiles: <LlmProfile>[
      LlmProfile(name: 'opus', model: 'anthropic/claude-opus'),
      LlmProfile(name: 'haiku', model: 'anthropic/claude-haiku'),
    ],
    activeProfile: 'opus',
  );
  int listCalls = 0;

  @override
  Future<ListProfilesResult> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    listCalls++;
    return listResult;
  }
}

Widget _wrap(
  _FakeService fake, {
  String? repoKey,
  String? repoLabel,
  _FakeProfilesService? profiles,
}) {
  return ProviderScope(
    overrides: <Override>[
      projectSettingsServiceProvider.overrideWithValue(fake),
      profilesServiceProvider.overrideWithValue(profiles ?? _FakeProfilesService()),
    ],
    child: MaterialApp(
      home: ProjectSettingsScreen(repoKey: repoKey, repoLabel: repoLabel),
    ),
  );
}

/// Pump the screen onto a TALL surface so every section (Models + the whole
/// git-publishing group) is laid out on-screen and hittable — the default
/// 800×600 test window pushes the auto-publish switch / mode chip just below the
/// fold, where they're built (cache extent) but not tappable.
Future<void> _pumpScreen(
  WidgetTester tester,
  _FakeService fake, {
  String? repoKey,
  String? repoLabel,
  _FakeProfilesService? profiles,
}) async {
  tester.view.physicalSize = const Size(1200, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_wrap(fake,
      repoKey: repoKey, repoLabel: repoLabel, profiles: profiles));
  await tester.pumpAndSettle();
}

EffectiveSettingsLoadOk _effOk(
  ProjectSettings settings, {
  Set<String> overridden = const <String>{},
}) {
  return EffectiveSettingsLoadOk(EffectiveProjectSettings(
    settings: settings,
    overridden: overridden,
  ));
}

void main() {
  group('default posture (global scope)', () {
    testWidgets('Create PR off (Merge & push selected) + auto-publish off',
        (tester) async {
      final fake = _FakeService();
      await _pumpScreen(tester, fake);

      // The segmented control exists and Merge & push is the selected segment.
      final segmented = tester.widget<SegmentedButton<GitPublishMode>>(
        find.byKey(const ValueKey('project-settings-publish-mode-segmented')),
      );
      expect(segmented.selected, <GitPublishMode>{GitPublishMode.mergePush});

      // Auto-publish + protected-branch guard both OFF.
      final autoSwitch = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('project-settings-autopublish-switch')),
      );
      expect(autoSwitch.value, false);
      final protectedSwitch = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('project-settings-allow-protected-switch')),
      );
      expect(protectedSwitch.value, false);

      // Global scope shows NO inherit chips and NO scope banner.
      expect(find.byKey(const ValueKey('project-settings-scope-banner')),
          findsNothing);
      expect(find.byKey(const ValueKey('project-settings-chip-git_publish.mode')),
          findsNothing);
    });
  });

  group('auto-publish first-enable confirm (global scope)', () {
    testWidgets('cancelling the dialog does NOT persist', (tester) async {
      final fake = _FakeService();
      await _pumpScreen(tester, fake);

      await tester.tap(
        find.byKey(const ValueKey('project-settings-autopublish-switch')),
      );
      await tester.pumpAndSettle();

      // Confirmation dialog is up.
      expect(
        find.byKey(const ValueKey('project-settings-confirm-enable-dialog')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('project-settings-confirm-enable-cancel')),
      );
      await tester.pumpAndSettle();

      // Nothing was written.
      expect(fake.sentDiffs, isEmpty);
      final autoSwitch = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('project-settings-autopublish-switch')),
      );
      expect(autoSwitch.value, false);
    });

    testWidgets('confirming persists exactly the leaf diff', (tester) async {
      final fake = _FakeService();
      fake.putGlobalResult = GlobalSettingsLoadOk(GlobalProjectSettings(
        settings: ProjectSettings.defaults().copyWith(
          gitPublish: const GitPublishSettings(autoOnFinish: true),
        ),
      ));
      await _pumpScreen(tester, fake);

      await tester.tap(
        find.byKey(const ValueKey('project-settings-autopublish-switch')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('project-settings-confirm-enable-confirm')),
      );
      await tester.pumpAndSettle();

      expect(fake.sentDiffs.single, <String, dynamic>{
        'git_publish': <String, dynamic>{'auto_on_finish': true},
      });
      final autoSwitch = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('project-settings-autopublish-switch')),
      );
      expect(autoSwitch.value, true);
    });
  });

  group('override + revert (per-project scope)', () {
    testWidgets('changing a field shows the Override chip', (tester) async {
      final fake = _FakeService();
      await _pumpScreen(tester, fake, repoKey: 'abc123', repoLabel: 'owner/repo');

      // Inherited initially → "Inheriting global" chip for the publish mode.
      expect(
        find.byKey(const ValueKey('project-settings-chip-git_publish.mode')),
        findsOneWidget,
      );

      // Select Create PR → optimistic override.
      await tester.tap(find.text('Create PR'));
      await tester.pumpAndSettle();

      // The leaf is now marked overridden (chip text flips to "Override").
      final chip = tester.widget<Chip>(
        find.byKey(const ValueKey('project-settings-chip-git_publish.mode')),
      );
      expect((chip.label as Text).data, 'Override');
      expect(fake.sentDiffs.single, <String, dynamic>{
        'git_publish': <String, dynamic>{'mode': 'create_pr'},
      });
    });

    testWidgets('Revert all to global drops the whole override', (tester) async {
      final fake = _FakeService();
      // Load an effective view that already has one override → banner + button.
      fake.effectiveResult = _effOk(
        ProjectSettings.defaults().copyWith(
          gitPublish:
              const GitPublishSettings(mode: GitPublishMode.createPr),
        ),
        overridden: const <String>{'git_publish.mode'},
      );
      await _pumpScreen(tester, fake, repoKey: 'abc123', repoLabel: 'owner/repo');

      // The revert button is present (there is an override).
      expect(
        find.byKey(const ValueKey('project-settings-revert-button')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('project-settings-revert-button')),
      );
      await tester.pumpAndSettle();

      // Confirm the revert.
      await tester.tap(
        find.byKey(const ValueKey('project-settings-revert-confirm')),
      );
      await tester.pumpAndSettle();

      expect(fake.deleteCalls, 1);
      // Re-read happened (initial load + the post-revert refresh).
      expect(fake.effectiveCalls, greaterThanOrEqualTo(2));
    });

    testWidgets('revert button is hidden when nothing is overridden',
        (tester) async {
      final fake = _FakeService();
      await _pumpScreen(tester, fake, repoKey: 'abc123', repoLabel: 'owner/repo');

      expect(find.byKey(const ValueKey('project-settings-scope-banner')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('project-settings-revert-button')),
          findsNothing);
    });
  });

  group('phone notifications (push.*) toggles', () {
    testWidgets('default posture — all four event toggles ON, quiet hours OFF',
        (tester) async {
      final fake = _FakeService();
      await _pumpScreen(tester, fake);

      for (final key in const <String>[
        'project-settings-push-autopilot-finished-switch',
        'project-settings-push-autopilot-halted-switch',
        'project-settings-push-autopilot-question-switch',
        'project-settings-push-chat-reply-switch',
      ]) {
        final sw = tester.widget<SwitchListTile>(find.byKey(ValueKey(key)));
        expect(sw.value, true, reason: '$key should default ON');
      }

      final quiet = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('project-settings-push-quiet-switch')),
      );
      expect(quiet.value, false);
      // No window tiles while quiet hours are off.
      expect(find.byKey(const ValueKey('project-settings-push-quiet-start-tile')),
          findsNothing);
    });

    testWidgets('toggling a push event OFF persists exactly the leaf diff',
        (tester) async {
      final fake = _FakeService();
      fake.putGlobalResult = GlobalSettingsLoadOk(GlobalProjectSettings(
        settings: ProjectSettings.defaults().copyWith(
          push: const PushSettings(autopilotFinished: false),
        ),
      ));
      await _pumpScreen(tester, fake);

      await tester.tap(find.byKey(
          const ValueKey('project-settings-push-autopilot-finished-switch')));
      await tester.pumpAndSettle();

      expect(fake.sentDiffs.single, <String, dynamic>{
        'push': <String, dynamic>{'autopilot_finished': false},
      });
      final sw = tester.widget<SwitchListTile>(find.byKey(
          const ValueKey('project-settings-push-autopilot-finished-switch')));
      expect(sw.value, false);
    });

    testWidgets('enabling quiet hours sends a full default window block',
        (tester) async {
      final fake = _FakeService();
      fake.putGlobalResult = GlobalSettingsLoadOk(GlobalProjectSettings(
        settings: ProjectSettings.defaults().copyWith(
          push: const PushSettings(quietHours: PushQuietHours()),
        ),
      ));
      await _pumpScreen(tester, fake);

      await tester.tap(find
          .byKey(const ValueKey('project-settings-push-quiet-switch')));
      await tester.pumpAndSettle();

      final diff = fake.sentDiffs.single;
      final pushDiff = diff['push'] as Map<String, dynamic>;
      expect(pushDiff['quiet_hours'], isA<Map<String, dynamic>>());
      // The window tiles are now visible.
      expect(find.byKey(const ValueKey('project-settings-push-quiet-start-tile')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('project-settings-push-quiet-end-tile')),
          findsOneWidget);
    });

    testWidgets('per-project: a changed push leaf shows the Override chip',
        (tester) async {
      final fake = _FakeService();
      await _pumpScreen(tester, fake, repoKey: 'abc123', repoLabel: 'owner/repo');

      // Inherited initially.
      final chip = tester.widget<Chip>(find.byKey(
          const ValueKey('project-settings-chip-push.autopilot_finished')));
      expect((chip.label as Text).data, 'Inheriting global');

      await tester.tap(find.byKey(
          const ValueKey('project-settings-push-autopilot-finished-switch')));
      await tester.pumpAndSettle();

      final after = tester.widget<Chip>(find.byKey(
          const ValueKey('project-settings-chip-push.autopilot_finished')));
      expect((after.label as Text).data, 'Override');
      expect(fake.sentDiffs.single, <String, dynamic>{
        'push': <String, dynamic>{'autopilot_finished': false},
      });
    });
  });

  group('Notify section', () {
    testWidgets(
        'degrades to a disabled "coming soon" row when no router is in scope',
        (tester) async {
      // The default harness wraps the screen in a plain MaterialApp (no
      // go_router), so the Notify row must render disabled rather than crash.
      final fake = _FakeService();
      await _pumpScreen(tester, fake);

      final tile = tester.widget<ListTile>(
        find.byKey(const ValueKey('project-settings-notify-tile')),
      );
      expect(tile.enabled, false);
      expect(tile.onTap, isNull);
    });

    testWidgets(
        'T15: one "Notifications" group with two labelled sub-headers + '
        'explainers, both layers co-located', (tester) async {
      final fake = _FakeService();
      await _pumpScreen(tester, fake);

      // Single parent group header.
      expect(find.text('Notifications'), findsOneWidget);
      // The two distinct layers are labelled as sub-headers...
      expect(
        find.byKey(const ValueKey(
            'project-settings-notify-subheader-Git stop-hook (your computer)')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey(
            'project-settings-notify-subheader-Phone alerts (this app, FCM)')),
        findsOneWidget,
      );
      // ...and their toggles are NOT merged — both layers' controls still
      // render (the stop-hook Notify route tile + an FCM push toggle).
      expect(
        find.byKey(const ValueKey('project-settings-notify-tile')),
        findsOneWidget,
      );
      expect(
        find.byKey(
            const ValueKey('project-settings-push-autopilot-finished-switch')),
        findsOneWidget,
      );
      // The old separate top-level section headers are gone.
      expect(find.text('Notify (auto-push / stop hook)'), findsNothing);
      expect(find.text('Phone notifications'), findsNothing);
    });
  });

  group('Models — profile pickers (T20)', () {
    testWidgets('tapping a model row opens a profile picker, not a TextField',
        (tester) async {
      final fake = _FakeService();
      final profiles = _FakeProfilesService();
      await _pumpScreen(tester, fake, profiles: profiles);

      // The "Default model" row is top-level (not inside the Autopilot group).
      await tester.tap(
        find.byKey(const ValueKey('project-settings-llm.default_profile')),
      );
      await tester.pumpAndSettle();

      // A picker list appeared — and it is NOT the old free-text field.
      expect(
        find.byKey(const ValueKey('project-settings-profile-picker-list')),
        findsOneWidget,
      );
      expect(find.byType(TextField), findsNothing);
      // The saved profiles + the inherit option are listed.
      expect(
        find.byKey(const ValueKey('project-settings-profile-picker-inherit')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('project-settings-profile-picker-row-opus')),
        findsOneWidget,
      );
      expect(profiles.listCalls, greaterThanOrEqualTo(1));
    });

    testWidgets('selecting a profile persists exactly the llm leaf diff',
        (tester) async {
      final fake = _FakeService();
      await _pumpScreen(tester, fake, profiles: _FakeProfilesService());

      await tester.tap(
        find.byKey(const ValueKey('project-settings-llm.default_profile')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('project-settings-profile-picker-row-opus')),
      );
      await tester.pumpAndSettle();

      expect(fake.sentDiffs.single, <String, dynamic>{
        'llm': <String, dynamic>{'default_profile': 'opus'},
      });
    });

    testWidgets('Autopilot models group collapses then expands', (tester) async {
      final fake = _FakeService();
      await _pumpScreen(tester, fake, profiles: _FakeProfilesService());

      // The expander is present; its child rows are NOT in the tree while
      // collapsed (ExpansionTile removes children when closed).
      expect(
        find.byKey(
            const ValueKey('project-settings-autopilot-models-group')),
        findsOneWidget,
      );
      expect(
        find.byKey(
            const ValueKey('project-settings-llm.default_autopilot_profile')),
        findsNothing,
      );

      await tester.tap(find.text('Autopilot models'));
      await tester.pumpAndSettle();

      // Now the autopilot rows are visible, including the Worker row (T20:
      // no longer a "coming soon" placeholder — it's a real, persisted
      // override slot rendered as a normal enabled model tile).
      expect(
        find.byKey(
            const ValueKey('project-settings-llm.default_autopilot_profile')),
        findsOneWidget,
      );
      final worker = tester.widget<ListTile>(find.byKey(const ValueKey(
          'project-settings-llm.autopilot_worker_profile')));
      expect(worker.enabled, true);
    });
  });

  group('T21: Agents & integrations opt-out entry', () {
    testWidgets('tile is present under an "Agents & integrations" header',
        (tester) async {
      final fake = _FakeService();
      await _pumpScreen(tester, fake, profiles: _FakeProfilesService());

      // The label appears twice: the section header + the tile title.
      expect(find.text('Agents & integrations'), findsNWidgets(2));
      expect(
        find.byKey(
            const ValueKey('project-settings-agents-integrations-tile')),
        findsOneWidget,
      );
      // The opt-out subtitle (which integrations it covers) is shown.
      expect(find.textContaining('Sentinel, Obsidian, MemPalace'),
          findsOneWidget);
    });

    testWidgets('tapping the tile navigates to the MCP opt-out route',
        (tester) async {
      final fake = _FakeService();
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const ProjectSettingsScreen(),
          ),
          GoRoute(
            path: GlobalMcpsScreen.routePath,
            name: GlobalMcpsScreen.routeName,
            builder: (_, _) => const Scaffold(
              body: Center(child: Text('MCP_OPTOUT_SENTINEL')),
            ),
          ),
        ],
      );

      tester.view.physicalSize = const Size(1200, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            projectSettingsServiceProvider.overrideWithValue(fake),
            profilesServiceProvider
                .overrideWithValue(_FakeProfilesService()),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('MCP_OPTOUT_SENTINEL'), findsNothing);

      await tester.tap(find.byKey(
          const ValueKey('project-settings-agents-integrations-tile')));
      await tester.pumpAndSettle();

      expect(find.text('MCP_OPTOUT_SENTINEL'), findsOneWidget);
    });
  });
}
