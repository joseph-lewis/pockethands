// Widget tests for [NotifyProjectOverridesScreen]
// (GOCODE_NOTIFY_ENHANCEMENT PRD §5.2 item 2 / T-A5).
//
// Covers: listing per-repo overrides (with a per-row summary), the empty state,
// a list-fetch error + retry, editing a row (a PARTIAL `auto_push` overrides
// PUT that updates the row), and removing a row (DELETE → revert to global,
// confirmed in a dialog; cancelling does NOT delete).
//
// Driven against an in-memory [NotifySettingsService] injected via a Riverpod
// override, mirroring the notify_settings_screen test harness — no real
// network/auth is touched.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/notify/notify_project_overrides_screen.dart';
import 'package:pockethands/features/settings/notify/notify_settings.dart';
import 'package:pockethands/features/settings/notify/notify_settings_service.dart';

class _FakeNotifyService extends NotifySettingsService {
  _FakeNotifyService() : super(dio: Dio());

  ProjectOverridesLoad listResult =
      const ProjectOverridesLoadOk(<NotifyProjectOverride>[]);
  ProjectOverrideWrite writeResult = const ProjectOverrideWriteOk(
    NotifyProjectOverride(repoKey: '', repoLabel: ''),
  );
  ProjectOverrideDelete deleteResult = const ProjectOverrideDeleteOk();

  final List<({String repoKey, Map<String, dynamic> overrides})> puts =
      <({String repoKey, Map<String, dynamic> overrides})>[];
  final List<String> deletes = <String>[];

  @override
  Future<ProjectOverridesLoad> listProjectOverrides({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async =>
      listResult;

  @override
  Future<ProjectOverrideWrite> putProjectOverride({
    required String baseUrl,
    required String repoKey,
    required Map<String, dynamic> overrides,
    String? repoLabel,
    String updatedBy = 'app',
    CancelToken? cancelToken,
  }) async {
    puts.add((repoKey: repoKey, overrides: overrides));
    return writeResult;
  }

  @override
  Future<ProjectOverrideDelete> deleteProjectOverride({
    required String baseUrl,
    required String repoKey,
    CancelToken? cancelToken,
  }) async {
    deletes.add(repoKey);
    return deleteResult;
  }
}

NotifyProjectOverride _override(
  String repoKey,
  String repoLabel, {
  bool? enabled,
  String? branch,
}) {
  final autoPush = <String, dynamic>{};
  if (enabled != null) autoPush['enabled'] = enabled;
  if (branch != null) autoPush['default_branch'] = branch;
  return NotifyProjectOverride(
    repoKey: repoKey,
    repoLabel: repoLabel,
    overrides: autoPush.isEmpty
        ? const <String, dynamic>{}
        : <String, dynamic>{'auto_push': autoPush},
  );
}

Future<void> _pump(WidgetTester tester, _FakeNotifyService fake) async {
  tester.view.physicalSize = const Size(1200, 3000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        notifySettingsServiceProvider.overrideWithValue(fake),
      ],
      child: const MaterialApp(home: NotifyProjectOverridesScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('renders one row per override with a summary', (tester) async {
    final fake = _FakeNotifyService()
      ..listResult = ProjectOverridesLoadOk(<NotifyProjectOverride>[
        _override('k1', 'octo/app', enabled: true, branch: 'dev'),
        _override('k2', 'octo/lib', enabled: false),
      ]);
    await _pump(tester, fake);

    expect(find.byKey(const ValueKey('notify-override-k1')), findsOneWidget);
    expect(find.byKey(const ValueKey('notify-override-k2')), findsOneWidget);
    expect(find.text('octo/app'), findsOneWidget);
    expect(find.textContaining('Auto-push on'), findsOneWidget);
    expect(find.textContaining('Branch: dev'), findsOneWidget);
    expect(find.textContaining('Auto-push off'), findsOneWidget);
  });

  testWidgets('empty list renders the empty state', (tester) async {
    await _pump(tester, _FakeNotifyService());

    expect(
        find.byKey(const ValueKey('notify-overrides-empty')), findsOneWidget);
  });

  testWidgets('list-fetch error shows the error body; retry re-fetches',
      (tester) async {
    final fake = _FakeNotifyService()
      ..listResult = const ProjectOverridesLoadError('Server unavailable.');
    await _pump(tester, fake);

    expect(find.text('Server unavailable.'), findsOneWidget);

    fake.listResult = ProjectOverridesLoadOk(<NotifyProjectOverride>[
      _override('k1', 'octo/app', enabled: true),
    ]);
    await tester.tap(find.byKey(const ValueKey('notify-overrides-retry')));
    await tester.pumpAndSettle();

    expect(find.text('octo/app'), findsOneWidget);
  });

  testWidgets('editing a row PUTs the auto_push overrides and updates the row',
      (tester) async {
    final fake = _FakeNotifyService()
      ..listResult = ProjectOverridesLoadOk(<NotifyProjectOverride>[
        _override('k1', 'octo/app', enabled: false),
      ])
      ..writeResult = ProjectOverrideWriteOk(
        _override('k1', 'octo/app', enabled: true, branch: 'release'),
      );
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-override-k1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notify-override-enabled-switch')),
        findsOneWidget);

    await tester
        .tap(find.byKey(const ValueKey('notify-override-enabled-switch')));
    await tester.enterText(
        find.byKey(const ValueKey('notify-override-branch-field')), 'release');
    await tester.tap(find.byKey(const ValueKey('notify-override-save')));
    await tester.pumpAndSettle();

    expect(fake.puts.single.repoKey, 'k1');
    expect(fake.puts.single.overrides, <String, dynamic>{
      'auto_push': <String, dynamic>{
        'enabled': true,
        'default_branch': 'release',
      },
    });
    expect(find.textContaining('Branch: release'), findsOneWidget);
  });

  testWidgets('blank branch in the editor sends default_branch null',
      (tester) async {
    final fake = _FakeNotifyService()
      ..listResult = ProjectOverridesLoadOk(<NotifyProjectOverride>[
        _override('k1', 'octo/app', enabled: true, branch: 'dev'),
      ]);
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-override-k1')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('notify-override-branch-field')), '');
    await tester.tap(find.byKey(const ValueKey('notify-override-save')));
    await tester.pumpAndSettle();

    expect(fake.puts.single.overrides, <String, dynamic>{
      'auto_push': <String, dynamic>{
        'enabled': true,
        'default_branch': null,
      },
    });
  });

  testWidgets('removing a row: confirm DELETEs and drops the row',
      (tester) async {
    final fake = _FakeNotifyService()
      ..listResult = ProjectOverridesLoadOk(<NotifyProjectOverride>[
        _override('k1', 'octo/app', enabled: true),
        _override('k2', 'octo/lib', enabled: true),
      ]);
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-override-remove-k1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notify-override-remove-dialog')),
        findsOneWidget);

    await tester
        .tap(find.byKey(const ValueKey('notify-override-remove-confirm')));
    await tester.pumpAndSettle();

    expect(fake.deletes, <String>['k1']);
    expect(find.text('octo/app'), findsNothing);
    expect(find.text('octo/lib'), findsOneWidget);
  });

  testWidgets('removing a row: cancel does NOT DELETE', (tester) async {
    final fake = _FakeNotifyService()
      ..listResult = ProjectOverridesLoadOk(<NotifyProjectOverride>[
        _override('k1', 'octo/app', enabled: true),
      ]);
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-override-remove-k1')));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('notify-override-remove-cancel')));
    await tester.pumpAndSettle();

    expect(fake.deletes, isEmpty);
    expect(find.text('octo/app'), findsOneWidget);
  });
}
