// Tests for [ProjectSettingsController] (GoCode Project Settings PRD §5.3 /
// Phase-2 controller).
//
// The acceptance criteria are the StateNotifier's OPTIMISTIC + REVERT contract
// over BOTH scopes:
//
//   1. Initial load adopts the server blob — the global defaults in global
//      mode, the effective merge (+ overridden leaf set) in per-project mode.
//   2. A setter reflects the new value in `state` IMMEDIATELY (before the PUT
//      resolves), sends only the MINIMAL partial leaf diff, then:
//        • global  → adopts the server's canonical merged blob;
//        • project → keeps the optimistic blob and folds the changed leaf into
//          `overridden`, adopting the override row's fresh metadata.
//   3. On error / unauthorized the prior blob + overridden + metadata are
//      RESTORED so the UI never lies; `lastError`/`unauthorized` are surfaced.
//   4. `revertToGlobal` drops the whole override then re-reads the inherited
//      effective blob.
//
// Exercised against an in-memory [ProjectSettingsService] subclass injected via
// a Riverpod override; the base ctor wants a `Dio` we pass but never touch.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/project_settings/project_settings_controller.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_model.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_service.dart';

/// In-memory `ProjectSettingsService` — returns canned results and captures the
/// diffs / params the controller sent, so each test drives the optimistic +
/// revert flow without any wire.
class _FakeService extends ProjectSettingsService {
  _FakeService() : super(dio: Dio());

  // ---- GET (effective / global) ----
  EffectiveSettingsLoad effectiveResult = EffectiveSettingsLoadOk(
    EffectiveProjectSettings(settings: ProjectSettings.defaults()),
  );
  GlobalSettingsLoad globalResult = GlobalSettingsLoadOk(
    GlobalProjectSettings(settings: ProjectSettings.defaults()),
  );
  int effectiveCalls = 0;
  int globalCalls = 0;
  String? lastEffectiveRepoKey;

  // ---- PUT (override / global) ----
  ProjectSettingsOverrideWrite putResult = ProjectSettingsOverrideWriteOk(
    const ProjectSettingsOverride(repoKey: 'k', repoLabel: 'owner/repo'),
  );
  GlobalSettingsLoad putGlobalResult = GlobalSettingsLoadOk(
    GlobalProjectSettings(settings: ProjectSettings.defaults()),
  );
  Completer<void>? writeGate;
  final List<Map<String, dynamic>> sentDiffs = <Map<String, dynamic>>[];
  String? lastPutRepoKey;

  // ---- DELETE ----
  ProjectSettingsOverrideDelete deleteResult =
      const ProjectSettingsOverrideDeleteOk();
  int deleteCalls = 0;

  @override
  Future<EffectiveSettingsLoad> getEffectiveSettings({
    required String baseUrl,
    String? repoKey,
    CancelToken? cancelToken,
  }) async {
    effectiveCalls++;
    lastEffectiveRepoKey = repoKey;
    return effectiveResult;
  }

  @override
  Future<GlobalSettingsLoad> getGlobalSettings({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    globalCalls++;
    return globalResult;
  }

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
    lastPutRepoKey = repoKey;
    if (writeGate != null) await writeGate!.future;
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
    if (writeGate != null) await writeGate!.future;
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

ProviderContainer _container(_FakeService fake) {
  final c = ProviderContainer(overrides: <Override>[
    projectSettingsServiceProvider.overrideWithValue(fake),
  ]);
  addTearDown(c.dispose);
  return c;
}

EffectiveSettingsLoadOk _effOk(
  ProjectSettings settings, {
  Set<String> overridden = const <String>{},
  String updatedBy = 'app',
  DateTime? updatedAt,
}) {
  return EffectiveSettingsLoadOk(EffectiveProjectSettings(
    settings: settings,
    overridden: overridden,
    updatedBy: updatedBy,
    updatedAt: updatedAt,
  ));
}

void main() {
  group('refresh', () {
    test('global mode adopts the global defaults blob', () async {
      final fake = _FakeService();
      fake.globalResult = GlobalSettingsLoadOk(GlobalProjectSettings(
        settings: ProjectSettings.defaults().copyWith(
          gitPublish:
              const GitPublishSettings(mode: GitPublishMode.createPr),
        ),
        updatedBy: 'cli:MacBook',
        updatedAt: DateTime.utc(2026, 6, 3, 1),
      ));
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);

      await ctrl.refresh();

      final s = c.read(projectSettingsControllerProvider);
      expect(s.isLoading, false);
      expect(s.scope, ProjectSettingsScope.global);
      expect(s.settings.gitPublish.mode, GitPublishMode.createPr);
      expect(s.overridden, isEmpty);
      expect(s.updatedBy, 'cli:MacBook');
      expect(fake.globalCalls, 1);
      expect(fake.effectiveCalls, 0);
    });

    test('per-project mode adopts the effective merge + overridden set',
        () async {
      final fake = _FakeService();
      fake.effectiveResult = _effOk(
        ProjectSettings.defaults().copyWith(
          gitPublish:
              const GitPublishSettings(defaultBranch: 'dev', autoOnFinish: true),
        ),
        overridden: const <String>{
          'git_publish.default_branch',
          'git_publish.auto_on_finish'
        },
      );
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);

      await ctrl.refresh(repoKey: 'abc123', repoLabel: 'owner/repo');

      final s = c.read(projectSettingsControllerProvider);
      expect(s.scope, ProjectSettingsScope.project);
      expect(s.repoKey, 'abc123');
      expect(s.settings.gitPublish.defaultBranch, 'dev');
      expect(s.isOverridden('git_publish.default_branch'), true);
      expect(s.isOverridden('git_publish.mode'), false);
      expect(fake.lastEffectiveRepoKey, 'abc123');
    });

    test('remembers repo scope across a bare refresh', () async {
      final fake = _FakeService();
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);

      await ctrl.refresh(repoKey: 'abc123', repoLabel: 'owner/repo');
      await ctrl.refresh(); // pull-to-refresh keeps the per-repo scope
      expect(fake.lastEffectiveRepoKey, 'abc123');
      expect(c.read(projectSettingsControllerProvider).scope,
          ProjectSettingsScope.project);
    });

    test('401 surfaces unauthorized + sign-in hint', () async {
      final fake = _FakeService()
        ..globalResult = const GlobalSettingsLoadUnauthorized();
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);

      await ctrl.refresh();

      final s = c.read(projectSettingsControllerProvider);
      expect(s.unauthorized, true);
      expect(s.isLoading, false);
      expect(s.lastError, contains('session expired'));
    });

    test('load error surfaces the server message', () async {
      final fake = _FakeService()
        ..globalResult = const GlobalSettingsLoadError('boom');
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);

      await ctrl.refresh();
      expect(c.read(projectSettingsControllerProvider).lastError, 'boom');
    });
  });

  group('optimistic + adopt — global scope', () {
    test('reflects the new value immediately, then adopts the server blob',
        () async {
      final fake = _FakeService();
      fake.putGlobalResult = GlobalSettingsLoadOk(GlobalProjectSettings(
        settings: ProjectSettings.defaults().copyWith(
          gitPublish:
              const GitPublishSettings(mode: GitPublishMode.createPr),
        ),
        updatedBy: 'app',
        updatedAt: DateTime.utc(2026, 6, 3, 2),
      ));
      fake.writeGate = Completer<void>();
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);
      await ctrl.refresh(); // global, merge_push
      expect(c.read(projectSettingsControllerProvider).settings.gitPublish.mode,
          GitPublishMode.mergePush);

      final future = ctrl.setPublishMode(GitPublishMode.createPr);

      // Optimistic mid-flight: state shows create_pr, saving true.
      final mid = c.read(projectSettingsControllerProvider);
      expect(mid.settings.gitPublish.mode, GitPublishMode.createPr);
      expect(mid.saving, true);
      // Minimal leaf diff only.
      expect(fake.sentDiffs.single, <String, dynamic>{
        'git_publish': <String, dynamic>{'mode': 'create_pr'},
      });

      fake.writeGate!.complete();
      await future;
      final done = c.read(projectSettingsControllerProvider);
      expect(done.saving, false);
      expect(done.settings.gitPublish.mode, GitPublishMode.createPr);
      expect(done.updatedBy, 'app');
      expect(done.updatedAt, DateTime.utc(2026, 6, 3, 2));
    });

    test('reverts to the prior value on a save error', () async {
      final fake = _FakeService()
        ..putGlobalResult = const GlobalSettingsLoadError('server said no');
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);
      await ctrl.refresh();

      await ctrl.setAutoOnFinish(true);

      final s = c.read(projectSettingsControllerProvider);
      expect(s.settings.gitPublish.autoOnFinish, false); // reverted
      expect(s.saving, false);
      expect(s.lastError, 'server said no');
    });

    test('reverts + flags unauthorized on a 401 save', () async {
      final fake = _FakeService()
        ..putGlobalResult = const GlobalSettingsLoadUnauthorized();
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);
      await ctrl.refresh();

      await ctrl.setAllowProtectedBranch(true);

      final s = c.read(projectSettingsControllerProvider);
      expect(s.settings.gitPublish.allowProtectedBranch, false); // reverted
      expect(s.unauthorized, true);
      expect(s.lastError, contains('session expired'));
    });
  });

  group('optimistic + adopt — per-project scope', () {
    test('keeps optimistic blob, marks the leaf overridden, adopts metadata',
        () async {
      final fake = _FakeService();
      fake.putResult = ProjectSettingsOverrideWriteOk(ProjectSettingsOverride(
        repoKey: 'abc123',
        repoLabel: 'owner/repo',
        overrides: const <String, dynamic>{
          'git_publish': <String, dynamic>{'mode': 'create_pr'}
        },
        updatedBy: 'app',
        updatedAt: DateTime.utc(2026, 6, 3, 3),
      ));
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);
      await ctrl.refresh(repoKey: 'abc123', repoLabel: 'owner/repo');
      expect(c.read(projectSettingsControllerProvider)
          .isOverridden('git_publish.mode'), false);

      await ctrl.setPublishMode(GitPublishMode.createPr);

      final s = c.read(projectSettingsControllerProvider);
      expect(s.settings.gitPublish.mode, GitPublishMode.createPr);
      expect(s.isOverridden('git_publish.mode'), true);
      expect(s.updatedBy, 'app');
      expect(s.updatedAt, DateTime.utc(2026, 6, 3, 3));
      // Routed to the per-repo PUT, minimal diff.
      expect(fake.lastPutRepoKey, 'abc123');
      expect(fake.sentDiffs.single, <String, dynamic>{
        'git_publish': <String, dynamic>{'mode': 'create_pr'},
      });
    });

    test('reverts settings + overridden set on a save error', () async {
      final fake = _FakeService();
      fake.effectiveResult = _effOk(
        ProjectSettings.defaults(),
        overridden: const <String>{'git_publish.default_branch'},
      );
      fake.putResult = const ProjectSettingsOverrideWriteError('nope');
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);
      await ctrl.refresh(repoKey: 'abc123');

      await ctrl.setAutoOnFinish(true);

      final s = c.read(projectSettingsControllerProvider);
      expect(s.settings.gitPublish.autoOnFinish, false); // reverted
      // overridden set is exactly what it was — the failed leaf was NOT folded in.
      expect(s.overridden, <String>{'git_publish.default_branch'});
      expect(s.isOverridden('git_publish.auto_on_finish'), false);
      expect(s.lastError, 'nope');
    });
  });

  group('minimal partial diffs per setter', () {
    late _FakeService fake;
    late ProjectSettingsController ctrl;

    setUp(() async {
      fake = _FakeService();
      final c = _container(fake);
      ctrl = c.read(projectSettingsControllerProvider.notifier);
      await ctrl.refresh(); // global scope
    });

    test('setDefaultBranch sends the trimmed branch', () async {
      await ctrl.setDefaultBranch('  dev  ');
      expect(fake.sentDiffs.last, <String, dynamic>{
        'git_publish': <String, dynamic>{'default_branch': 'dev'},
      });
    });

    test('setDefaultBranch(blank) clears to JSON null', () async {
      await ctrl.setDefaultBranch('   ');
      expect(fake.sentDiffs.last, <String, dynamic>{
        'git_publish': <String, dynamic>{'default_branch': null},
      });
    });

    test('setAutoOnFinish sends only the leaf', () async {
      await ctrl.setAutoOnFinish(true);
      expect(fake.sentDiffs.last, <String, dynamic>{
        'git_publish': <String, dynamic>{'auto_on_finish': true},
      });
    });

    test('setPushChatReply sends only the leaf', () async {
      await ctrl.setPushChatReply(false);
      expect(fake.sentDiffs.last, <String, dynamic>{
        'push': <String, dynamic>{'chat_reply': false},
      });
    });

    test('setPushQuietHours sends the full window block', () async {
      await ctrl.setPushQuietHours(
        const PushQuietHours(start: '22:00', end: '06:00', tz: 'Europe/London'),
      );
      final diff = fake.sentDiffs.last;
      expect(diff.keys.single, 'push');
      final qh = (diff['push'] as Map)['quiet_hours'] as Map;
      expect(qh['start'], '22:00');
      expect(qh['tz'], 'Europe/London');
    });

    test('setPushQuietHours(null) clears to JSON null', () async {
      await ctrl.setPushQuietHours(null);
      expect(fake.sentDiffs.last, <String, dynamic>{
        'push': <String, dynamic>{'quiet_hours': null},
      });
    });

    test('setDefaultAutopilotProfile sends the trimmed profile name', () async {
      await ctrl.setDefaultAutopilotProfile('  fast-opus  ');
      expect(fake.sentDiffs.last, <String, dynamic>{
        'llm': <String, dynamic>{'default_autopilot_profile': 'fast-opus'},
      });
    });

    test('setDefaultProfile(blank) clears to JSON null (inherit)', () async {
      await ctrl.setDefaultProfile('  ');
      expect(fake.sentDiffs.last, <String, dynamic>{
        'llm': <String, dynamic>{'default_profile': null},
      });
    });
  });

  group('revertToGlobal', () {
    test('deletes the override then re-reads the inherited effective blob',
        () async {
      final fake = _FakeService();
      // After the delete, the effective blob is fully inherited (no overrides).
      fake.effectiveResult = _effOk(ProjectSettings.defaults());
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);
      await ctrl.refresh(repoKey: 'abc123');
      final effCallsAfterLoad = fake.effectiveCalls;

      await ctrl.revertToGlobal();

      final s = c.read(projectSettingsControllerProvider);
      expect(fake.deleteCalls, 1);
      expect(fake.effectiveCalls, effCallsAfterLoad + 1); // re-fetched
      expect(s.overridden, isEmpty);
      expect(s.saving, false);
      expect(s.lastError, isNull);
    });

    test('no-op in global mode', () async {
      final fake = _FakeService();
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);
      await ctrl.refresh(); // global

      await ctrl.revertToGlobal();
      expect(fake.deleteCalls, 0);
    });

    test('surfaces an error without wiping the current view', () async {
      final fake = _FakeService();
      fake.effectiveResult = _effOk(
        ProjectSettings.defaults().copyWith(
          gitPublish: const GitPublishSettings(defaultBranch: 'dev'),
        ),
        overridden: const <String>{'git_publish.default_branch'},
      );
      fake.deleteResult = const ProjectSettingsOverrideDeleteError('cannot');
      final c = _container(fake);
      final ctrl = c.read(projectSettingsControllerProvider.notifier);
      await ctrl.refresh(repoKey: 'abc123');

      await ctrl.revertToGlobal();

      final s = c.read(projectSettingsControllerProvider);
      expect(s.lastError, 'cannot');
      expect(s.saving, false);
      // The override view is intact (delete failed).
      expect(s.settings.gitPublish.defaultBranch, 'dev');
      expect(s.isOverridden('git_publish.default_branch'), true);
    });
  });
}
