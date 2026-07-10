// Widget tests for [GitBarHost] — the chat-screen git-bar wiring + auto-publish
// on loop finish (PRD §11.6, §11.8 "Wire chat_screen.dart").
//
// These pin down the acceptance criteria for the wiring task:
//   - the bar mounts above the composer (Pull/Push live when a repo is attached);
//   - auto-publish OFF → a finished loop only surfaces the explicit Review &
//     Merge affordance (nothing lands without a tap, §11.6);
//   - auto-publish ON → a finished loop auto-merges & pushes and notifies (§11.6);
//   - a failed auto-publish surfaces an error notification AND keeps the explicit
//     Review & Merge affordance (never silently lose work, §11.6).
//
// A fake [GitOpsApi] (subclassed; its `Dio` is never used) records the calls and
// returns canned results, and a controllable loop-active stream drives the
// active → finished transition the host listens for.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/autopilot_loop_active.dart';
import 'package:pockethands/features/conversations/git_bar.dart';
import 'package:pockethands/features/conversations/git_bar_host.dart';
import 'package:pockethands/features/conversations/push_provider_drawer.dart';
import 'package:pockethands/features/conversations/push_repo_name_dialog.dart';
import 'package:pockethands/features/conversations/repo_identity.dart';
import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_controller.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_model.dart';
import 'package:pockethands/services/git_ops_api.dart';

const String _cid = 'conv-1';

/// A [LinkedProvidersController] whose `build` returns a canned list — the host
/// watches the linked providers (via `homeLinkedProviderKinds`) for the
/// push-name provider resolution (PRD §2.6), so the test must override it to
/// avoid a real network fetch (a pending-timer leak).
class _FakeLinkedProvidersController extends LinkedProvidersController {
  _FakeLinkedProvidersController(this.kinds);

  final List<String> kinds;

  @override
  Future<List<LinkedProvider>> build() async {
    return <LinkedProvider>[
      for (final k in kinds) LinkedProvider(kind: k, username: '$k-user'),
    ];
  }
}

const ChatRepoIdentity _repo = ChatRepoIdentity(
  repoKey: 'k0',
  repoLabel: 'owner/repo',
  repoFullName: 'owner/repo',
  gitProvider: 'github',
);

/// Records calls + returns canned results. Optionally throws to exercise the
/// failure path. The `Dio` is required by the superclass but never used (every
/// method is overridden without calling `super`).
class _FakeGitOpsApi extends GitOpsApi {
  _FakeGitOpsApi({this.failMerge = false, this.failCreateRemote = false})
      : super(dio: Dio());

  final bool failMerge;
  final bool failCreateRemote;
  int mergeCalls = 0;
  int prCalls = 0;
  int createRemoteCalls = 0;
  int pushCalls = 0;
  String? mergedTarget;
  String? createdName;
  String? createdProvider;

  @override
  Future<GitPushResult> push({
    required String baseUrl,
    required String conversationId,
    String? branch,
  }) async {
    pushCalls++;
    return const GitPushResult(branch: 'main', remote: 'origin');
  }

  @override
  Future<GitCreateRemoteResult> createRemote({
    required String baseUrl,
    required String conversationId,
    required String name,
    required String provider,
  }) async {
    createRemoteCalls++;
    createdName = name;
    createdProvider = provider;
    if (failCreateRemote) {
      throw const GitOpException(409,
          'cannot create a remote for an empty project',
          reason: 'empty_project');
    }
    return GitCreateRemoteResult(
      provider: provider,
      repoFullName: 'owner/$name',
      cloneUrl: 'https://example.com/owner/$name.git',
      branch: 'main',
    );
  }

  @override
  Future<List<String>> branchesSearch({
    required String baseUrl,
    required String conversationId,
    String? query,
  }) async {
    return <String>['main', 'ralph/20260603-090000', 'ralph/20260603-112327'];
  }

  @override
  Future<GitDiffSummary> diff({
    required String baseUrl,
    required String conversationId,
    String? sourceBranch,
    String? targetBranch,
  }) async {
    return GitDiffSummary(
      sourceBranch: sourceBranch,
      targetBranch: targetBranch,
      commitCount: 3,
      insertions: 10,
      deletions: 2,
      files: const <GitFileDelta>[GitFileDelta(path: 'a.dart', added: 10)],
    );
  }

  @override
  Future<GitMergeResult> merge({
    required String baseUrl,
    required String conversationId,
    required String sourceBranch,
    required String targetBranch,
  }) async {
    mergeCalls++;
    mergedTarget = targetBranch;
    if (failMerge) {
      throw const GitOpException(409, 'Remote moved — Pull first.',
          reason: 'non_fast_forward');
    }
    return GitMergeResult(
      sourceBranch: sourceBranch,
      targetBranch: targetBranch,
      sha: 'abc123',
      remote: 'origin',
    );
  }

  @override
  Future<GitPullRequestResult> pullRequest({
    required String baseUrl,
    required String conversationId,
    required String sourceBranch,
    required String targetBranch,
    String? title,
    String? body,
  }) async {
    prCalls++;
    return GitPullRequestResult(
      url: 'https://example.com/pr/1',
      sourceBranch: sourceBranch,
      targetBranch: targetBranch,
      provider: 'github',
    );
  }
}

Widget _host({String? pushRequestId}) => MaterialApp(
      home: Scaffold(
        body: GitBarHost(conversationId: _cid, pushRequestId: pushRequestId),
      ),
    );

ProviderScope _scope({
  required _FakeGitOpsApi api,
  required Stream<bool> loopActive,
  required GitPublishSettings settings,
  ChatRepoIdentity? repo = _repo,
  GitLocalStatus? localStatus,
  List<String> linkedKinds = const <String>['github'],
  String? pushRequestId,
}) {
  return ProviderScope(
    overrides: <Override>[
      gitOpsApiProvider.overrideWithValue(api),
      conversationRepoIdentityProvider
          .overrideWith((ref, id) async => repo),
      chatGitPublishSettingsProvider.overrideWith((ref, id) async => settings),
      autopilotLoopActiveProvider.overrideWith((ref, id) => loopActive),
      chatLocalGitStatusProvider.overrideWith((ref, id) async => localStatus),
      conversationTitleProvider
          .overrideWith((ref, id) async => 'My Test Project'),
      linkedProvidersControllerProvider
          .overrideWith(() => _FakeLinkedProvidersController(linkedKinds)),
    ],
    child: _host(pushRequestId: pushRequestId),
  );
}

void main() {
  group('GitBarHost', () {
    testWidgets('mounts the git bar with live Pull/Push when a repo is attached',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(_scope(
        api: _FakeGitOpsApi(),
        loopActive: controller.stream,
        settings: const GitPublishSettings(),
      ));
      await tester.pump(); // resolve repo-identity future

      expect(find.byKey(kChatGitBarKey), findsOneWidget);
      expect(find.byKey(kGitBarPullKey), findsOneWidget);
      expect(find.byKey(kGitBarPushKey), findsOneWidget);
      // No loop has finished yet → Review & Merge hidden.
      expect(find.byKey(kGitBarReviewMergeKey), findsNothing);
    });

    testWidgets(
        'tapping Push on a repo with an existing remote calls the push API '
        'and surfaces the success snackbar (E2a — code-path coverage for '
        '"POST /git/push pushes a commit", PRD §11.3/§11.7)', (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);
      final api = _FakeGitOpsApi();

      await tester.pumpWidget(_scope(
        api: api,
        loopActive: controller.stream,
        settings: const GitPublishSettings(), // _repo => has a remote identity
      ));
      await tester.pump(); // resolve repo-identity future
      await tester.pumpAndSettle(); // let the bar's AnimatedSize expand fully

      expect(find.byKey(kGitBarPushKey), findsOneWidget);
      await tester.tap(find.byKey(kGitBarPushKey));
      await tester.pumpAndSettle();

      // The remote-repo branch of `_push()` runs (no name dialog / create-
      // remote detour) and hits GitOpsApi.push exactly once.
      expect(find.byKey(kPushRepoNameDialogKey), findsNothing);
      expect(api.createRemoteCalls, 0);
      expect(api.pushCalls, 1);
      expect(find.text('Pushed main to origin.'), findsOneWidget);
    });

    testWidgets(
        'local-first with no files/remote yet: both Pull and Push are hidden',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(_scope(
        api: _FakeGitOpsApi(),
        loopActive: controller.stream,
        settings: const GitPublishSettings(),
        repo: null, // local-first: no remote identity
        localStatus: const GitLocalStatus(isRepo: true, hasFiles: false),
      ));
      await tester.pump(); // resolve repo-identity + local-status futures

      expect(find.byKey(kChatGitBarKey), findsOneWidget);
      // Pull hidden until a remote exists; Push hidden until files exist (§2.6).
      expect(find.byKey(kGitBarPullKey), findsNothing);
      expect(find.byKey(kGitBarPushKey), findsNothing);
    });

    testWidgets('local-first once files exist: Push appears (Pull still hidden)',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(_scope(
        api: _FakeGitOpsApi(),
        loopActive: controller.stream,
        settings: const GitPublishSettings(),
        repo: null,
        localStatus: const GitLocalStatus(isRepo: true, hasFiles: true),
      ));
      await tester.pump();

      expect(find.byKey(kGitBarPushKey), findsOneWidget);
      // No remote yet → Pull stays hidden (§2.6 — Pull is hidden until a remote).
      expect(find.byKey(kGitBarPullKey), findsNothing);
    });

    testWidgets('local-first once a remote exists: Pull appears', (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(_scope(
        api: _FakeGitOpsApi(),
        loopActive: controller.stream,
        settings: const GitPublishSettings(),
        repo: null,
        localStatus: const GitLocalStatus(
            isRepo: true, hasFiles: true, hasRemote: true),
      ));
      await tester.pump();

      // A remote now exists → Pull (and Push) are both visible.
      expect(find.byKey(kGitBarPullKey), findsOneWidget);
      expect(find.byKey(kGitBarPushKey), findsOneWidget);
    });

    testWidgets(
        'local-first Push tap prompts for a name (pre-filled from chat title)',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(_scope(
        api: _FakeGitOpsApi(),
        loopActive: controller.stream,
        settings: const GitPublishSettings(),
        repo: null, // local-first: no remote identity
        localStatus: const GitLocalStatus(isRepo: true, hasFiles: true),
      ));
      await tester.pump(); // resolve repo-identity + local-status futures
      await tester.pumpAndSettle(); // let the bar's AnimatedSize expand fully

      // Push is visible (files exist) but there's no remote yet.
      expect(find.byKey(kGitBarPushKey), findsOneWidget);
      await tester.tap(find.byKey(kGitBarPushKey));
      await tester.pumpAndSettle();

      // The sleek name dialog appears, pre-filled with a slug of the chat title.
      expect(find.byKey(kPushRepoNameDialogKey), findsOneWidget);
      expect(find.text('my-test-project'), findsOneWidget);
    });

    testWidgets(
        'local-first Push with only GitHub linked: no drawer, creates + pushes (§2.6)',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);
      final api = _FakeGitOpsApi();

      await tester.pumpWidget(_scope(
        api: api,
        loopActive: controller.stream,
        settings: const GitPublishSettings(),
        repo: null, // local-first: no remote identity
        localStatus: const GitLocalStatus(isRepo: true, hasFiles: true),
        linkedKinds: const <String>['github'], // only github
      ));
      await tester.pump();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(kGitBarPushKey));
      await tester.pumpAndSettle();
      // Confirm the name → Create.
      await tester.tap(find.byKey(kPushRepoNameCreateKey));
      await tester.pumpAndSettle();

      // Only one provider → resolved silently; NO drawer, straight to GitHub.
      expect(find.byKey(kPushProviderDrawerKey), findsNothing);
      // The remote was auto-created under github and the project pushed (§2.6).
      expect(api.createRemoteCalls, 1);
      expect(api.createdProvider, 'github');
      expect(api.createdName, 'my-test-project');
      expect(find.textContaining('GitHub'), findsOneWidget);
    });

    testWidgets(
        'local-first Push with both linked: drawer → GitLab create + push (§2.6)',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);
      final api = _FakeGitOpsApi();

      await tester.pumpWidget(_scope(
        api: api,
        loopActive: controller.stream,
        settings: const GitPublishSettings(),
        repo: null, // local-first: no remote identity
        localStatus: const GitLocalStatus(isRepo: true, hasFiles: true),
        linkedKinds: const <String>['github', 'gitlab'], // BOTH linked
      ));
      await tester.pump();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(kGitBarPushKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(kPushRepoNameCreateKey));
      await tester.pumpAndSettle();

      // Both linked → the bottom-drawer selector is shown with both providers.
      expect(find.byKey(kPushProviderDrawerKey), findsOneWidget);
      expect(find.byKey(kPushProviderGithubTileKey), findsOneWidget);
      expect(find.byKey(kPushProviderGitlabTileKey), findsOneWidget);

      // Picking GitLab resolves the choice (drawer closes) and creates + pushes.
      await tester.tap(find.byKey(kPushProviderGitlabTileKey));
      await tester.pumpAndSettle();
      expect(find.byKey(kPushProviderDrawerKey), findsNothing);
      expect(api.createRemoteCalls, 1);
      expect(api.createdProvider, 'gitlab');
      expect(find.textContaining('GitLab'), findsOneWidget);
    });

    testWidgets(
        'local-first Push create-remote failure surfaces the server message',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);
      final api = _FakeGitOpsApi(failCreateRemote: true);

      await tester.pumpWidget(_scope(
        api: api,
        loopActive: controller.stream,
        settings: const GitPublishSettings(),
        repo: null, // local-first: no remote identity
        localStatus: const GitLocalStatus(isRepo: true, hasFiles: true),
        linkedKinds: const <String>['github'],
      ));
      await tester.pump();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(kGitBarPushKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(kPushRepoNameCreateKey));
      await tester.pumpAndSettle();

      expect(api.createRemoteCalls, 1);
      // The server's empty_project message is surfaced; the project stays local.
      expect(find.textContaining('nothing to push'), findsOneWidget);
    });

    // ── Telling the AI to push (PRD §2.6) ───────────────────────────────
    // An agent-originated push request (a `pockethands.push_request.v1` event,
    // surfaced via `pushRequestId`) must run the SAME `_push()` flow the Push
    // button uses — so AI-push and tap-Push are one code path.

    testWidgets(
        'AI push request on a no-remote project runs the name → create → push flow',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);
      final api = _FakeGitOpsApi();

      await tester.pumpWidget(_scope(
        api: api,
        loopActive: controller.stream,
        settings: const GitPublishSettings(),
        repo: null, // local-first: no remote identity
        localStatus: const GitLocalStatus(isRepo: true, hasFiles: true),
        linkedKinds: const <String>['github'],
        pushRequestId: 'pr_1', // the AI asked to push
      ));
      await tester.pump(); // resolve futures + fire the post-frame trigger
      await tester.pumpAndSettle();

      // The SAME sleek name dialog the Push button opens appears — no tap.
      expect(find.byKey(kPushRepoNameDialogKey), findsOneWidget);
      expect(find.text('my-test-project'), findsOneWidget);

      // Confirm → only one provider (github) → resolved silently → create + push.
      await tester.tap(find.byKey(kPushRepoNameCreateKey));
      await tester.pumpAndSettle();
      expect(find.byKey(kPushProviderDrawerKey), findsNothing);
      expect(api.createRemoteCalls, 1);
      expect(api.createdProvider, 'github');
      expect(api.createdName, 'my-test-project');
    });

    testWidgets(
        'AI push request on a repo with a remote does a plain push (no dialog)',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);
      final api = _FakeGitOpsApi();

      await tester.pumpWidget(_scope(
        api: api,
        loopActive: controller.stream,
        settings: const GitPublishSettings(), // _repo => has a remote identity
        pushRequestId: 'pr_remote',
      ));
      await tester.pump();
      await tester.pumpAndSettle();

      // Remote exists → straight to a plain push, no name dialog / create.
      expect(find.byKey(kPushRepoNameDialogKey), findsNothing);
      expect(api.createRemoteCalls, 0);
      expect(api.pushCalls, 1);
    });

    testWidgets('the same push request id fires the flow exactly once',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);
      final api = _FakeGitOpsApi();

      await tester.pumpWidget(_scope(
        api: api,
        loopActive: controller.stream,
        settings: const GitPublishSettings(),
        pushRequestId: 'pr_dup',
      ));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(api.pushCalls, 1);

      // A re-poll re-renders the host with the SAME id → must NOT push again.
      await tester.pumpWidget(_scope(
        api: api,
        loopActive: controller.stream,
        settings: const GitPublishSettings(),
        pushRequestId: 'pr_dup',
      ));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(api.pushCalls, 1);
    });

    testWidgets('no push request → no push fires on mount', (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);
      final api = _FakeGitOpsApi();

      await tester.pumpWidget(_scope(
        api: api,
        loopActive: controller.stream,
        settings: const GitPublishSettings(),
      ));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(api.pushCalls, 0);
      expect(api.createRemoteCalls, 0);
      expect(find.byKey(kPushRepoNameDialogKey), findsNothing);
    });

    testWidgets(
        'auto-publish OFF: a finished loop shows Review & Merge, does NOT merge',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);
      final api = _FakeGitOpsApi();

      await tester.pumpWidget(_scope(
        api: api,
        loopActive: controller.stream,
        settings: const GitPublishSettings(), // autoOnFinish = false
      ));
      await tester.pump();

      // Loop runs, then finishes.
      controller.add(true);
      await tester.pump();
      controller.add(false);
      await tester.pump();
      await tester.pump();

      // Explicit affordance appears; nothing was published.
      expect(find.byKey(kGitBarReviewMergeKey), findsOneWidget);
      expect(api.mergeCalls, 0);
      expect(api.prCalls, 0);
    });

    testWidgets(
        'auto-publish ON: a finished loop merges & pushes and notifies',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);
      final api = _FakeGitOpsApi();

      await tester.pumpWidget(_scope(
        api: api,
        loopActive: controller.stream,
        settings: const GitPublishSettings(autoOnFinish: true),
      ));
      await tester.pump();

      controller.add(true);
      await tester.pump();
      controller.add(false);
      await tester.pump(); // fire _onLoopFinished → _autoPublish
      await tester.pump(); // resolve branchesSearch + merge futures
      await tester.pump();

      expect(api.mergeCalls, 1);
      expect(api.mergedTarget, 'main'); // default target fallback
      // Auto-merge used the LATEST ralph/* branch as source.
      // Success notification surfaced.
      expect(
        find.textContaining('merged to main'),
        findsOneWidget,
      );
      // The affordance stays available for later self-merge.
      expect(find.byKey(kGitBarReviewMergeKey), findsOneWidget);
    });

    testWidgets(
        'auto-publish ON failure: error notification + Review & Merge stays',
        (tester) async {
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);
      final api = _FakeGitOpsApi(failMerge: true);

      await tester.pumpWidget(_scope(
        api: api,
        loopActive: controller.stream,
        settings: const GitPublishSettings(autoOnFinish: true),
      ));
      await tester.pump();

      controller.add(true);
      await tester.pump();
      controller.add(false);
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(api.mergeCalls, 1);
      expect(find.textContaining('Auto-publish failed'), findsOneWidget);
      // Explicit affordance remains so work is never silently lost.
      expect(find.byKey(kGitBarReviewMergeKey), findsOneWidget);
    });
  });
}
