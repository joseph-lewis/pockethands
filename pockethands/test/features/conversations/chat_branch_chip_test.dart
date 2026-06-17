// Widget tests for [ChatBranchChip] + its branch picker bottom sheet
// (GOCODE_NOTIFY_ENHANCEMENT PRD §5.3 / D3 / T-A7).
//
// Covers: the resolved-branch label, the muted OFF state + its deep-link to the
// Notify settings screen (the required off-state deep-link test), opening the
// picker when auto-push is ON, the searchable `/git/branches/search` list, the
// free-text fallback when the endpoint errors, the per-repo override PUT, the
// global-settings write when no repo_key is supplied, and "use current branch".
//
// Driven against in-memory [NotifySettingsService] + [GitBranchesService]
// injected via Riverpod overrides, mirroring the notify_project_overrides test
// harness — no real network/auth is touched.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/features/conversations/chat_branch_chip.dart';
import 'package:pockethands/features/conversations/git_branches_service.dart';
import 'package:pockethands/features/settings/notify/notify_settings.dart';
import 'package:pockethands/features/settings/notify/notify_settings_service.dart';

NotifySettingsLoad _settings({required bool enabled, String? branch}) {
  return NotifySettingsLoadOk(
    NotifySettingsResult(
      settings: NotifySettings(
        autoPush: AutoPushSettings(enabled: enabled, defaultBranch: branch),
      ),
    ),
  );
}

class _FakeNotifyService extends NotifySettingsService {
  _FakeNotifyService() : super(dio: Dio());

  NotifySettingsLoad getResult = _settings(enabled: false);

  /// When set, a [getSettings] call carrying a non-null [repoKey] returns this
  /// instead of [getResult] — models the per-repo override the chip should pick
  /// up once the conversation's repo identity resolves (T-A7 follow-up).
  NotifySettingsLoad? repoGetResult;
  NotifySettingsLoad updateResult = _settings(enabled: true);
  ProjectOverrideWrite putResult = const ProjectOverrideWriteOk(
    NotifyProjectOverride(repoKey: '', repoLabel: ''),
  );

  final List<Map<String, dynamic>> globalPuts = <Map<String, dynamic>>[];
  final List<({String repoKey, Map<String, dynamic> overrides})> repoPuts =
      <({String repoKey, Map<String, dynamic> overrides})>[];

  @override
  Future<NotifySettingsLoad> getSettings({
    required String baseUrl,
    String? repoKey,
    String? repoLabel,
    CancelToken? cancelToken,
  }) async =>
      (repoKey != null && repoKey.isNotEmpty && repoGetResult != null)
          ? repoGetResult!
          : getResult;

  @override
  Future<NotifySettingsLoad> updateSettings({
    required String baseUrl,
    required Map<String, dynamic> diff,
    String updatedBy = 'app',
    CancelToken? cancelToken,
  }) async {
    globalPuts.add(diff);
    return updateResult;
  }

  @override
  Future<ProjectOverrideWrite> putProjectOverride({
    required String baseUrl,
    required String repoKey,
    required Map<String, dynamic> overrides,
    String? repoLabel,
    String updatedBy = 'app',
    CancelToken? cancelToken,
  }) async {
    repoPuts.add((repoKey: repoKey, overrides: overrides));
    return putResult;
  }
}

class _FakeBranchesService extends GitBranchesService {
  _FakeBranchesService() : super(dio: Dio());

  GitBranchesResult result = const GitBranchesOk(<String>['main', 'dev']);
  int calls = 0;

  @override
  Future<GitBranchesResult> search({
    required String baseUrl,
    String repository = '',
    String? provider,
    String query = '',
    CancelToken? cancelToken,
  }) async {
    calls++;
    return result;
  }
}

Future<void> _pump(
  WidgetTester tester, {
  required _FakeNotifyService notify,
  required _FakeBranchesService branches,
  ChatBranchChip? chip,
}) async {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  // The chip deep-links to Notify settings via go_router's
  // `context.pushNamed('notifySettings')`, so the harness must provide a real
  // GoRouter (a classic Navigator routes table can't satisfy a named go_router
  // push and throws "No GoRouter found in context").
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => Scaffold(
          appBar: AppBar(
            actions: [
              chip ?? const ChatBranchChip(conversationId: 'c1'),
            ],
          ),
        ),
      ),
      GoRoute(
        path: '/settings/notify',
        name: 'notifySettings',
        builder: (context, state) =>
            const Scaffold(body: Text('NOTIFY SETTINGS PAGE')),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        notifySettingsServiceProvider.overrideWithValue(notify),
        gitBranchesServiceProvider.overrideWithValue(branches),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('ON state renders the resolved branch label', (tester) async {
    final notify = _FakeNotifyService()
      ..getResult = _settings(enabled: true, branch: 'dev');
    await _pump(
      tester,
      notify: notify,
      branches: _FakeBranchesService(),
    );

    expect(find.byKey(const ValueKey('chat-branch-chip')), findsOneWidget);
    expect(find.text('dev'), findsOneWidget);
    // ON → not muted → no off-state tooltip wrapper.
    expect(find.byKey(const ValueKey('chat-branch-chip-off-tooltip')),
        findsNothing);
  });

  testWidgets('no branch override resolves to the F2 fallback label "dev"',
      (tester) async {
    // F2: with no shared default and no server-resolved branch, the chip falls
    // back to the literal "dev" label (chat_branch_chip.dart `_label`).
    final notify = _FakeNotifyService()
      ..getResult = _settings(enabled: true, branch: null);
    await _pump(tester, notify: notify, branches: _FakeBranchesService());

    expect(find.text('dev'), findsOneWidget);
  });

  testWidgets(
      'OFF state is muted but STILL opens the branch picker (Issue 9) '
      'with an auto-push-off banner', (tester) async {
    final notify = _FakeNotifyService()
      ..getResult = _settings(enabled: false, branch: 'main');
    final branches = _FakeBranchesService()
      ..result = const GitBranchesOk(<String>['main', 'dev']);
    await _pump(tester, notify: notify, branches: branches);

    expect(find.byKey(const ValueKey('chat-branch-chip-off-tooltip')),
        findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('chat-branch-chip')));
    await tester.pumpAndSettle();

    // Issue 9: the picker opens (it does NOT dump the user into Notify
    // Settings). The auto-push-off explainer banner is shown so the OFF state
    // is still clear, and a "Notify settings" shortcut is available inside.
    expect(find.byKey(const ValueKey('chat-branch-search-field')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('chat-branch-autopush-banner')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('chat-branch-open-notify-settings')),
        findsOneWidget);
    // Did not navigate away.
    expect(find.text('NOTIFY SETTINGS PAGE'), findsNothing);
  });

  testWidgets(
      'the in-sheet "Notify settings" shortcut deep-links to Notify settings',
      (tester) async {
    final notify = _FakeNotifyService()
      ..getResult = _settings(enabled: false, branch: 'main');
    await _pump(tester, notify: notify, branches: _FakeBranchesService());

    await tester.tap(find.byKey(const ValueKey('chat-branch-chip')));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('chat-branch-open-notify-settings')));
    await tester.pumpAndSettle();

    expect(find.text('NOTIFY SETTINGS PAGE'), findsOneWidget);
  });

  testWidgets('ON tap opens the picker listing searched branches',
      (tester) async {
    final notify = _FakeNotifyService()
      ..getResult = _settings(enabled: true, branch: 'main');
    final branches = _FakeBranchesService()
      ..result = const GitBranchesOk(<String>['main', 'dev', 'release']);
    // F2: the branch service now REQUIRES a non-empty repository+provider, so a
    // repo-less chip degrades to free-text. Supply a repo so the list renders.
    await _pump(
      tester,
      notify: notify,
      branches: branches,
      chip: const ChatBranchChip(
        conversationId: 'c1',
        repoFullName: 'octo/app',
        gitProvider: 'github',
      ),
    );

    await tester.tap(find.byKey(const ValueKey('chat-branch-chip')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat-branch-search-field')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('chat-branch-option-dev')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-branch-option-release')),
        findsOneWidget);
    expect(branches.calls, greaterThan(0));
  });

  testWidgets('selecting a branch PUTs the per-repo override and updates chip',
      (tester) async {
    final notify = _FakeNotifyService()
      ..getResult = _settings(enabled: true, branch: 'main')
      ..putResult = ProjectOverrideWriteOk(
        const NotifyProjectOverride(
          repoKey: 'rk1',
          repoLabel: 'octo/app',
          overrides: <String, dynamic>{
            'auto_push': <String, dynamic>{'default_branch': 'release'},
          },
        ),
      );
    final branches = _FakeBranchesService()
      ..result = const GitBranchesOk(<String>['main', 'release']);
    await _pump(
      tester,
      notify: notify,
      branches: branches,
      chip: const ChatBranchChip(
        conversationId: 'c1',
        repoKey: 'rk1',
        repoLabel: 'octo/app',
        repoFullName: 'octo/app',
      ),
    );

    await tester.tap(find.byKey(const ValueKey('chat-branch-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-branch-option-release')));
    await tester.pumpAndSettle();

    expect(notify.repoPuts.single.repoKey, 'rk1');
    expect(notify.repoPuts.single.overrides, <String, dynamic>{
      'auto_push': <String, dynamic>{'default_branch': 'release'},
    });
    expect(notify.globalPuts, isEmpty);
    expect(find.text('release'), findsOneWidget);
  });

  testWidgets('no repo_key → branch change writes the GLOBAL default',
      (tester) async {
    final notify = _FakeNotifyService()
      ..getResult = _settings(enabled: true, branch: 'main')
      ..updateResult = _settings(enabled: true, branch: 'dev');
    final branches = _FakeBranchesService()
      ..result = const GitBranchesOk(<String>['main', 'dev']);
    await _pump(tester, notify: notify, branches: branches);

    await tester.tap(find.byKey(const ValueKey('chat-branch-chip')));
    await tester.pumpAndSettle();
    // F2: a repo-less chip can't list server branches (the service requires
    // repository+provider), so the user types the branch and uses the
    // free-text save row. This still drives the no-repo GLOBAL-default write.
    await tester.enterText(
        find.byKey(const ValueKey('chat-branch-search-field')), 'dev');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-branch-freetext-save')));
    await tester.pumpAndSettle();

    expect(notify.globalPuts.single, <String, dynamic>{
      'auto_push': <String, dynamic>{'default_branch': 'dev'},
    });
    expect(notify.repoPuts, isEmpty);
    expect(find.text('dev'), findsOneWidget);
  });

  testWidgets(
      'reloads to the per-repo override when repo identity resolves '
      '(repoKey null → set)', (tester) async {
    // Global default is branch "dev"; the per-repo override (picked up once
    // repoKey is supplied) is branch "release". The chip mounts with repoKey
    // null (global) then rebuilds with repoKey="rk1" — didUpdateWidget reloads.
    final notify = _FakeNotifyService()
      ..getResult = _settings(enabled: true, branch: 'dev')
      ..repoGetResult = _settings(enabled: true, branch: 'release');
    final branches = _FakeBranchesService();

    final keyNotifier = ValueNotifier<String?>(null);
    addTearDown(keyNotifier.dispose);

    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          notifySettingsServiceProvider.overrideWithValue(notify),
          gitBranchesServiceProvider.overrideWithValue(branches),
        ],
        child: MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              actions: [
                ValueListenableBuilder<String?>(
                  valueListenable: keyNotifier,
                  builder: (context, repoKey, child) => ChatBranchChip(
                    conversationId: 'c1',
                    repoKey: repoKey,
                    repoLabel: repoKey == null ? null : 'octo/app',
                    repoFullName: repoKey == null ? null : 'octo/app',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Initially global → "dev".
    expect(find.text('dev'), findsOneWidget);

    // Identity resolves → repoKey set → chip reloads the per-repo override.
    keyNotifier.value = 'rk1';
    await tester.pumpAndSettle();
    expect(find.text('release'), findsOneWidget);
    expect(find.text('dev'), findsNothing);
  });

  testWidgets('use current branch clears the override (default_branch null)',
      (tester) async {
    final notify = _FakeNotifyService()
      ..getResult = _settings(enabled: true, branch: 'dev')
      ..updateResult = _settings(enabled: true, branch: null);
    await _pump(tester, notify: notify, branches: _FakeBranchesService());

    await tester.tap(find.byKey(const ValueKey('chat-branch-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-branch-use-current')));
    await tester.pumpAndSettle();

    expect(notify.globalPuts.single, <String, dynamic>{
      'auto_push': <String, dynamic>{'default_branch': null},
    });
    // F2: clearing the override falls back to the "dev" label (no shared
    // default + no server-resolved branch ⇒ literal "dev").
    expect(find.text('dev'), findsOneWidget);
  });

  testWidgets('branch search error shows free-text fallback; typed branch saves',
      (tester) async {
    final notify = _FakeNotifyService()
      ..getResult = _settings(enabled: true, branch: 'main')
      ..updateResult = _settings(enabled: true, branch: 'feature/x');
    final branches = _FakeBranchesService()
      ..result = const GitBranchesError('Branches endpoint unavailable.');
    await _pump(tester, notify: notify, branches: branches);

    await tester.tap(find.byKey(const ValueKey('chat-branch-chip')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat-branch-error')), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('chat-branch-search-field')),
      'feature/x',
    );
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('chat-branch-freetext-save')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('chat-branch-freetext-save')));
    await tester.pumpAndSettle();

    expect(notify.globalPuts.single, <String, dynamic>{
      'auto_push': <String, dynamic>{'default_branch': 'feature/x'},
    });
    expect(find.text('feature/x'), findsOneWidget);
  });
}
