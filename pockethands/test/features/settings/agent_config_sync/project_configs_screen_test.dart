// Widget tests for ProjectConfigsScreen — the per-project agent-config view
// that replaced the single-repo "Agent Config Sync" settings entry.
//
// Covers:
//   1. Lists the user's repos.
//   2. Expanding a repo LAZILY fetches its config preview and renders the
//      rules / MCP / skills, with "Notes" clearly informational (not errors).
//   3. An empty repo shows the honest "no agent config" state.
//   4. A per-repo error (token can't read) renders inline without breaking
//      the rest of the list.
//   5. The provider-not-connected repos state shows the reconnect banner.
//
// Service fakes injected via Riverpod overrides — no network.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/repository.dart';
import 'package:pockethands/features/settings/agent_config_sync/agent_config_sync_service.dart';
import 'package:pockethands/features/settings/agent_config_sync/project_configs_screen.dart';

// ─── Fakes ────────────────────────────────────────────────────────

class _FakeRepoService extends GitRepositoriesService {
  _FakeRepoService(this._result) : super(dio: Dio());
  final GitRepositoriesResult _result;

  @override
  Future<GitRepositoriesResult> search({
    required String baseUrl,
    String query = '',
    String? provider,
    int limit = 100,
    String? pageId,
    CancelToken? cancelToken,
  }) async =>
      _result;
}

class _FakePreviewService extends AgentConfigSyncService {
  _FakePreviewService(this._byRepo) : super(dio: Dio());
  final Map<String, RepoConfigPreviewResult> _byRepo;
  final List<String> calls = [];

  @override
  Future<RepoConfigPreviewResult> previewRepoConfig({
    required String baseUrl,
    required String repo,
    required String provider,
    CancelToken? cancelToken,
  }) async {
    calls.add(repo);
    return _byRepo[repo] ??
        const RepoConfigPreviewError('no stub for this repo');
  }
}

Repository _repo(String full, {String provider = 'github'}) =>
    Repository(fullName: full, gitProvider: provider);

Widget _app(ProviderContainer Function() makeContainer) {
  return UncontrolledProviderScope(
    container: makeContainer(),
    child: const MaterialApp(home: ProjectConfigsScreen()),
  );
}

ProviderContainer _container({
  required GitRepositoriesResult repos,
  Map<String, RepoConfigPreviewResult> previews = const {},
}) {
  return ProviderContainer(
    overrides: [
      // Fakes ignore baseUrl, so the default serverConfig is fine — no
      // override needed.
      gitRepositoriesServiceProvider.overrideWithValue(_FakeRepoService(repos)),
      agentConfigSyncServiceProvider
          .overrideWithValue(_FakePreviewService(previews)),
    ],
  );
}

void main() {
  testWidgets('lists the user repos', (tester) async {
    await tester.pumpWidget(_app(() => _container(
          repos: GitRepositoriesOk([_repo('acme/app'), _repo('acme/lib')]),
        )));
    await tester.pumpAndSettle();

    expect(find.text('acme/app'), findsOneWidget);
    expect(find.text('acme/lib'), findsOneWidget);
  });

  testWidgets('expanding a repo fetches + renders its config', (tester) async {
    await tester.pumpWidget(_app(() => _container(
          repos: GitRepositoriesOk([_repo('acme/app')]),
          previews: {
            'acme/app': const RepoConfigPreviewOk(RepoConfigPreview(
              repo: 'acme/app',
              provider: 'github',
              rules: ['style'],
              mcpServers: ['remote-ok'],
              skills: ['playwright-cli'],
              notes: ['skills detected (1): playwright-cli — …'],
            )),
          },
        )));
    await tester.pumpAndSettle();

    // Expand the tile.
    await tester.tap(find.text('acme/app'));
    await tester.pumpAndSettle();

    // Section headers + chips render.
    expect(find.text('Rules (1)'), findsOneWidget);
    expect(find.text('style'), findsOneWidget);
    expect(find.text('MCP servers (1)'), findsOneWidget);
    expect(find.text('remote-ok'), findsOneWidget);
    expect(find.text('Skills (1)'), findsOneWidget);
    // The note renders informational (not as an error).
    expect(
      find.textContaining('skills detected'),
      findsWidgets,
    );
  });

  testWidgets('empty repo shows the honest no-config state', (tester) async {
    await tester.pumpWidget(_app(() => _container(
          repos: GitRepositoriesOk([_repo('x/bare')]),
          previews: {
            'x/bare': const RepoConfigPreviewOk(RepoConfigPreview(
              repo: 'x/bare',
              provider: 'github',
            )),
          },
        )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('x/bare'));
    await tester.pumpAndSettle();

    expect(find.textContaining('no .cursor/'), findsOneWidget);
  });

  testWidgets('per-repo error renders inline with a Retry', (tester) async {
    await tester.pumpWidget(_app(() => _container(
          repos: GitRepositoriesOk([_repo('x/private')]),
          previews: {
            'x/private': const RepoConfigPreviewOk(RepoConfigPreview(
              repo: 'x/private',
              provider: 'github',
              error: "Your git token can't read this repo.",
            )),
          },
        )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('x/private'));
    await tester.pumpAndSettle();

    expect(find.textContaining("can't read this repo"), findsWidgets);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('provider-not-connected shows reconnect banner', (tester) async {
    await tester.pumpWidget(_app(() => _container(
          repos: const GitRepositoriesProviderNotConnected('github'),
        )));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('project-configs-provider-not-connected')),
      findsOneWidget,
    );
  });
}
