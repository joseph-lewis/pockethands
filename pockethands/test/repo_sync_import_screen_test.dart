// Widget tests for RepoSyncImportScreen — PRD §7.3 (tracker T21).
//
// Headline acceptance (tracker T21): the "Sync from repo" button triggers a
// sync against `POST /api/v1/admin/agent-config/sync` for the picked
// connected repo, and the result renders through the shared T9
// `ImportResultSummary`.
//
// Also covers:
//   - connected repos are listed + the first is auto-selected;
//   - the sync sends the server-derived `[kDefaultSandboxRoot]/<repo>` path;
//   - a sync error surfaces in the error banner (no summary rendered).
//
// Service fakes are injected via Riverpod overrides — no network.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/repository.dart';
import 'package:pockethands/features/settings/agent_config_sync/agent_config_sync_service.dart';
import 'package:pockethands/features/settings/import/import_result_summary.dart';
import 'package:pockethands/features/settings/import/repo_sync_import_screen.dart';

// ─── Fakes ────────────────────────────────────────────────────────

class _FakeGitRepositoriesService implements GitRepositoriesService {
  _FakeGitRepositoriesService(this._result);
  final GitRepositoriesResult _result;
  int searchCalls = 0;

  @override
  Future<GitRepositoriesResult> search({
    required String baseUrl,
    String query = '',
    String? provider,
    int limit = 100,
    String? pageId,
    CancelToken? cancelToken,
  }) async {
    searchCalls++;
    return _result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAgentConfigSyncService implements AgentConfigSyncService {
  _FakeAgentConfigSyncService(this._result);
  final RepoImportResult _result;
  int syncImportCalls = 0;
  String? lastRepoPath;

  @override
  Future<RepoImportResult> syncImport({
    required String baseUrl,
    required String repoPath,
    String? conversationId,
    bool dryRun = false,
    CancelToken? cancelToken,
  }) async {
    syncImportCalls++;
    lastRepoPath = repoPath;
    return _result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pump(
  WidgetTester tester, {
  required GitRepositoriesService repos,
  required AgentConfigSyncService sync,
}) async {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        gitRepositoriesServiceProvider.overrideWithValue(repos),
        agentConfigSyncServiceProvider.overrideWithValue(sync),
      ],
      child: const MaterialApp(home: RepoSyncImportScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

const _repos = GitRepositoriesOk([
  Repository(fullName: 'octocat/Hello-World'),
  Repository(fullName: 'octocat/Spoon-Knife'),
]);

void main() {
  testWidgets('Sync from repo triggers sync + renders the T9 summary',
      (tester) async {
    final repos = _FakeGitRepositoriesService(_repos);
    final sync = _FakeAgentConfigSyncService(
      const RepoImportOk(
        ImportResult(
          syncedRules: 7,
          syncedMcpServers: 3,
          skippedDuplicate: 2,
          skippedNonPortable: 1,
        ),
      ),
    );
    await _pump(tester, repos: repos, sync: sync);

    // Repos loaded and the picker is present.
    expect(repos.searchCalls, 1);
    expect(
      find.byKey(const ValueKey('repo-sync-import-repo-picker')),
      findsOneWidget,
    );

    // No summary before a sync runs.
    expect(
      find.byKey(const ValueKey('repo-sync-import-summary')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('repo-sync-import-run')));
    await tester.pumpAndSettle();

    // The sync fired exactly once, against the first repo's derived path.
    expect(sync.syncImportCalls, 1);
    expect(sync.lastRepoPath, '/workspace/project/Hello-World');

    // The shared T9 summary renders the counts.
    expect(
      find.byKey(const ValueKey('repo-sync-import-summary')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('import-summary-synced')),
      findsOneWidget,
    );
    expect(find.text('Imported 7 rules, 3 MCP servers.'), findsOneWidget);
    // Non-portable callout (the §7.4 "local tools can't run" line) renders.
    expect(
      find.byKey(const ValueKey('import-summary-non-portable')),
      findsOneWidget,
    );
  });

  testWidgets('a sync error surfaces in the banner and renders no summary',
      (tester) async {
    final repos = _FakeGitRepositoriesService(_repos);
    final sync = _FakeAgentConfigSyncService(
      const RepoImportError('repo_path must be under one of [...]'),
    );
    await _pump(tester, repos: repos, sync: sync);

    await tester.tap(find.byKey(const ValueKey('repo-sync-import-run')));
    await tester.pumpAndSettle();

    expect(sync.syncImportCalls, 1);
    expect(
      find.byKey(const ValueKey('repo-sync-import-sync-error')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('repo-sync-import-summary')),
      findsNothing,
    );
  });

  testWidgets('no connected repos renders the empty-state banner',
      (tester) async {
    final repos = _FakeGitRepositoriesService(const GitRepositoriesOk([]));
    final sync = _FakeAgentConfigSyncService(
      const RepoImportOk(ImportResult()),
    );
    await _pump(tester, repos: repos, sync: sync);

    expect(
      find.byKey(const ValueKey('repo-sync-import-no-repos')),
      findsOneWidget,
    );
    // No picker, no run button when there's nothing to sync from.
    expect(
      find.byKey(const ValueKey('repo-sync-import-run')),
      findsNothing,
    );
  });
}
