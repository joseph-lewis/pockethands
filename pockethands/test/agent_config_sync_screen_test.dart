// Widget tests for AgentConfigSyncScreen — focused on the
// "blank repo_path → HTTP 400 from the server" bug fix.
//
// What we cover:
//   1. The screen auto-fills the repo-path field from the user's
//      most-recently-updated active conversation
//      (`/workspace/project/<repo-name>` per server `get_project_dir()`).
//   2. When the user has zero active conversations, the field stays
//      blank and the helper text explains why.
//   3. Clicking "Sync now" with a blank field shows an actionable
//      client-side error (NOT "Server replied HTTP 400") and never hits
//      the wire — saves a guaranteed-400 round-trip.
//   4. When the server returns 400 with a FastAPI `detail` field, the
//      banner shows that message verbatim instead of a bare HTTP code.
//
// Service fakes are injected via Riverpod provider overrides — no
// network, no Dio adapter plumbing beyond what's strictly needed.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';
import 'package:pockethands/core/server/server_config.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/settings/agent_config_sync/agent_config_sync_screen.dart';
import 'package:pockethands/features/settings/agent_config_sync/agent_config_sync_service.dart';

// ─── Fakes ────────────────────────────────────────────────────────

class _FakeAppConversationsService implements AppConversationsService {
  _FakeAppConversationsService(this._result);
  final AppConversationsResult _result;
  int searchCalls = 0;
  List<String>? lastStatusIn;

  @override
  Future<AppConversationsResult> search({
    required String baseUrl,
    String? selectedRepository,
    String? sandboxId,
    String? titleContains,
    List<String>? statusIn,
    int? limit,
    CancelToken? cancelToken,
  }) async {
    searchCalls++;
    lastStatusIn = statusIn;
    return _result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAgentConfigSyncService implements AgentConfigSyncService {
  _FakeAgentConfigSyncService({
    this.syncResult,
    this.lastSyncResult = const LastSyncStatusNever(),
  });
  SyncAgentConfigResult? syncResult;
  // Result returned by getLastSyncStatus. Defaults to the 404-equivalent
  // "no prior sync" state so the screen renders empty; override to a
  // LastSyncStatusOk(...) carrying errors to exercise the historical-error
  // "Dismiss" path (T-5).
  LastSyncStatusResult lastSyncResult;
  int syncCalls = 0;
  int clearCalls = 0;
  String? lastRepoPath;

  /// `conversation_id` forwarded on the most recent sync() call — null
  /// both before any call and when the screen deliberately omitted it
  /// (manual path override). Pair with [syncCalls] to disambiguate.
  String? lastConversationId;

  @override
  Future<SyncAgentConfigResult> sync({
    required String baseUrl,
    required String repoPath,
    String? conversationId,
    bool dryRun = false,
    CancelToken? cancelToken,
  }) async {
    syncCalls++;
    lastRepoPath = repoPath;
    lastConversationId = conversationId;
    return syncResult ??
        const SyncAgentConfigError('test default — set syncResult');
  }

  @override
  Future<LastSyncStatusResult> getLastSyncStatus({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    return lastSyncResult;
  }

  /// Override to customise the result returned by clearLastSyncStatus.
  /// Defaults to [LastSyncStatusNever] (a successful clear).
  LastSyncStatusResult? clearResult;

  @override
  Future<LastSyncStatusResult> clearLastSyncStatus({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    clearCalls++;
    // A successful clear maps to the never-synced empty state by default.
    return clearResult ?? const LastSyncStatusNever();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// ─── Test helpers ─────────────────────────────────────────────────

AppConversation _conv({
  required String id,
  required String title,
  String? selectedRepository,
  DateTime? updatedAt,
}) {
  return AppConversation(
    id: id,
    title: title,
    selectedRepository: selectedRepository,
    lastUpdatedAt: updatedAt,
  );
}

Widget _wrap({
  required AppConversationsService convsService,
  required AgentConfigSyncService syncService,
}) {
  return ProviderScope(
    overrides: [
      appConversationsServiceProvider.overrideWithValue(convsService),
      agentConfigSyncServiceProvider.overrideWithValue(syncService),
      serverConfigProvider.overrideWith(ServerConfigController.new),
    ],
    child: const MaterialApp(home: AgentConfigSyncScreen()),
  );
}

void main() {
  testWidgets(
    'auto-fills repo path from most-recently-updated active conversation',
    (tester) async {
      // Two active conversations against different repos — we expect the
      // screen to pick the most-recently-updated one and compute
      // /workspace/project/<repo-name>.
      final conversations = _FakeAppConversationsService(
        AppConversationsOk(<AppConversation>[
          _conv(
            id: 'older',
            title: 'Older chat',
            selectedRepository: 'some-org/older-repo',
            updatedAt: DateTime.utc(2026, 5, 20, 10),
          ),
          _conv(
            id: 'newer',
            title: 'My active chat',
            selectedRepository: 'pockethands/OpenHandApp',
            updatedAt: DateTime.utc(2026, 5, 27, 17),
          ),
        ]),
      );
      final syncSvc = _FakeAgentConfigSyncService();

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      // Let the async resolution complete + setState fire.
      await tester.pumpAndSettle();

      // The text field is identified by the existing ValueKey.
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('agent-config-sync-repo-path')),
      );
      expect(
        field.controller!.text,
        '/workspace/project/OpenHandApp',
        reason:
            'Should pick the most-recently-updated conversation (newer) and '
            'derive /workspace/project/<repo-last-segment>.',
      );

      // Helper text should mention the conversation title.
      expect(
        find.textContaining('My active chat'),
        findsOneWidget,
        reason: 'Helper text should explain where the value came from.',
      );

      // We asked for active statuses, not all conversations.
      expect(conversations.lastStatusIn, contains('running'));
    },
  );

  testWidgets(
    'no active conversations → field stays blank with explanatory helper',
    (tester) async {
      final conversations =
          _FakeAppConversationsService(const AppConversationsOk(<AppConversation>[]));
      final syncSvc = _FakeAgentConfigSyncService();

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('agent-config-sync-repo-path')),
      );
      expect(field.controller!.text, isEmpty);

      // Helper text should tell the user what to do (T-4 copy).
      expect(
        find.textContaining('No active chat to sync from'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'pressing Sync now with blank field shows local error — never hits the wire',
    (tester) async {
      final conversations =
          _FakeAppConversationsService(const AppConversationsOk(<AppConversation>[]));
      final syncSvc = _FakeAgentConfigSyncService();

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      // Make sure the run button is on-screen — long screen, RefreshIndicator
      // sometimes hides the lower half on the default test viewport.
      await tester.ensureVisible(
        find.byKey(const ValueKey('agent-config-sync-run')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('agent-config-sync-run')));
      await tester.pumpAndSettle();

      // Never reached the sync service.
      expect(syncSvc.syncCalls, 0);

      // The error banner shows the actionable message OR the snack-bar
      // does — both originate from the same pre-flight check.
      final hasBanner =
          find.textContaining('Enter a repo path').evaluate().isNotEmpty;
      final hasSnack =
          find.text('Please enter a repo path.').evaluate().isNotEmpty;
      expect(
        hasBanner || hasSnack,
        isTrue,
        reason:
            'Clicking sync with blank repo path must surface an actionable '
            'error — either via banner or snack-bar.',
      );
    },
  );

  testWidgets(
    'active conversation without selected_repository leaves the '
    'field blank and shows a "freeform sandbox" helper banner',
    (tester) async {
      // Regression guard for the 2026-05-27 fix.
      //
      // Previously, we auto-filled `/workspace/project` whenever
      // active conversations existed but none had a selected repo.
      // The server then rejected the sync with
      // "repo_path /workspace/project does not exist" because a
      // freeform sandbox never clones anything into that path.
      //
      // Right behaviour: leave the field blank and tell the user
      // *why* in the helper text so they know to start a chat with
      // a real repo (or type a path manually).
      final conversations = _FakeAppConversationsService(
        AppConversationsOk(<AppConversation>[
          _conv(
            id: 'freeform',
            title: 'Freeform sandbox',
            selectedRepository: null,
            updatedAt: DateTime.utc(2026, 5, 27, 18),
          ),
        ]),
      );
      final syncSvc = _FakeAgentConfigSyncService();

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('agent-config-sync-repo-path')),
      );
      expect(
        field.controller!.text,
        isEmpty,
        reason: 'must NOT auto-fill /workspace/project for a '
            'freeform-only sandbox set — server will reject it',
      );
      // Helper text explains the freeform-no-repo case (T-4 copy: the
      // "Nothing to sync yet…" branch is freeform-specific).
      expect(
        find.textContaining('Nothing to sync yet'),
        findsOneWidget,
        reason: 'helper text must explain WHY the field is blank',
      );
    },
  );

  testWidgets(
    'tapping Sync while the field is blank because all active '
    'conversations are freeform shows the freeform-specific error',
    (tester) async {
      final conversations = _FakeAppConversationsService(
        AppConversationsOk(<AppConversation>[
          _conv(
            id: 'freeform',
            title: 'Freeform sandbox',
            selectedRepository: null,
            updatedAt: DateTime.utc(2026, 5, 27, 18),
          ),
        ]),
      );
      final syncSvc = _FakeAgentConfigSyncService();

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      // User taps Sync without typing anything.
      await tester.tap(find.byKey(const ValueKey('agent-config-sync-run')));
      await tester.pumpAndSettle();

      // Pre-flight info mentions the freeform case (the "Nothing to sync
      // yet…" branch), distinct from the no-active-chat-at-all copy
      // ("No active chat to sync from…").
      expect(
        find.textContaining('Nothing to sync yet'),
        findsWidgets,
        reason: 'pre-flight error must distinguish freeform-no-repo '
            'from no-active-conversation-at-all',
      );
      // And we never hit the server.
      expect(syncSvc.syncCalls, 0);
    },
  );

  testWidgets(
    'nothing-to-sync precondition renders as a neutral info banner, '
    'NOT the red error banner (T-4)',
    (tester) async {
      // A freeform-only active conversation set => blank field =>
      // tapping Sync is a normal "nothing to sync yet" precondition,
      // not a failure. It must surface via the info banner
      // (Icons.info_outline) and must NOT trip the red error banner
      // (Icons.error_outline).
      final conversations = _FakeAppConversationsService(
        AppConversationsOk(<AppConversation>[
          _conv(
            id: 'freeform',
            title: 'Freeform sandbox',
            selectedRepository: null,
            updatedAt: DateTime.utc(2026, 5, 27, 18),
          ),
        ]),
      );
      final syncSvc = _FakeAgentConfigSyncService();

      // Tall viewport so the banner (bottom of the lazy ListView) lays
      // out and is findable.
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      // Button is disabled when path is blank — no tap needed.
      // The empty-state key is visible and no red error banner appears.
      expect(
        find.byKey(const ValueKey('agent-config-sync-empty-state')),
        findsOneWidget,
        reason: 'empty-state explainer must appear when path is blank',
      );
      expect(
        find.byIcon(Icons.error_outline),
        findsNothing,
        reason: 'a normal "nothing to sync" state must not render as a '
            'red error',
      );
      expect(syncSvc.syncCalls, 0);
    },
  );

  testWidgets(
    'manual edit suppresses the auto-fill even if resolution lands late',
    (tester) async {
      // Use an unresolved future so we can race the user against the
      // background lookup. We'll complete it AFTER the user types.
      final resolverCompleter = Completer<AppConversationsResult>();
      final conversations = _LatentAppConversationsService(resolverCompleter.future);
      final syncSvc = _FakeAgentConfigSyncService();

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pump(); // Let initState run.

      // User types BEFORE resolution arrives.
      await tester.enterText(
        find.byKey(const ValueKey('agent-config-sync-repo-path')),
        '/tmp/sandbox/my-custom-path',
      );
      await tester.pump();

      // Now resolution lands with a different default.
      resolverCompleter.complete(
        AppConversationsOk(<AppConversation>[
          _conv(
            id: 'x',
            title: 'Should not override',
            selectedRepository: 'org/other-repo',
            updatedAt: DateTime.utc(2026, 5, 27, 19),
          ),
        ]),
      );
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('agent-config-sync-repo-path')),
      );
      expect(
        field.controller!.text,
        '/tmp/sandbox/my-custom-path',
        reason: "Server's late-arriving default must NOT clobber user input.",
      );
    },
  );

  testWidgets(
    'server 400 with FastAPI detail is shown verbatim, not a bare HTTP code',
    (tester) async {
      // Belt-and-suspenders: even if the auto-fill picks a bogus path,
      // the server's actual message must reach the user.
      final conversations = _FakeAppConversationsService(
        AppConversationsOk(<AppConversation>[
          _conv(
            id: 'a',
            title: 'My chat',
            selectedRepository: 'org/repo',
            updatedAt: DateTime.utc(2026, 5, 27, 17),
          ),
        ]),
      );
      final syncSvc = _FakeAgentConfigSyncService(
        syncResult: const SyncAgentConfigError(
          "repo_path must be under one of [PosixPath('/workspace'), PosixPath('/tmp/sandbox')]",
        ),
      );

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('agent-config-sync-run')));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('repo_path must be under'),
        findsWidgets,
        reason: 'Server detail must reach the user — not a bare HTTP code.',
      );
    },
  );

  // ─── T-5: historical-error Dismiss + empty-state copy ────────────

  testWidgets(
    'a LastSyncStatusOk with non-empty errors renders the "Errors: N" '
    'section AND a Dismiss affordance (T-5)',
    (tester) async {
      // Simulates the 2026-05-27 stale persisted failure replayed by
      // GET /last-sync-status: a successful fetch whose body carries an
      // errors list. It must surface as the red "Errors: 1" collapsible
      // with a trailing "Dismiss" button (key
      // agent-config-sync-dismiss-errors) the user can tap to clear it.
      final conversations =
          _FakeAppConversationsService(const AppConversationsOk(<AppConversation>[]));
      final syncSvc = _FakeAgentConfigSyncService(
        lastSyncResult: const LastSyncStatusOk(
          AgentConfigSyncResult(
            syncedRules: 0,
            syncedSkills: 0,
            syncedMcpServers: 0,
            skippedDuplicates: 0,
            skippedNonPortable: 0,
            errors: ['repo_path /workspace/project does not exist'],
            timestampIso: '2026-05-27T17:00:00Z',
          ),
        ),
      );

      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      expect(find.text('Errors: 1'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('agent-config-sync-dismiss-errors')),
        findsOneWidget,
        reason: 'historical errors must offer a Dismiss affordance',
      );
    },
  );

  testWidgets(
    'tapping Dismiss calls the clear endpoint and the errors section '
    'disappears (T-5)',
    (tester) async {
      final conversations =
          _FakeAppConversationsService(const AppConversationsOk(<AppConversation>[]));
      final syncSvc = _FakeAgentConfigSyncService(
        lastSyncResult: const LastSyncStatusOk(
          AgentConfigSyncResult(
            syncedRules: 0,
            syncedSkills: 0,
            syncedMcpServers: 0,
            skippedDuplicates: 0,
            skippedNonPortable: 0,
            errors: ['repo_path /workspace/project does not exist'],
            timestampIso: '2026-05-27T17:00:00Z',
          ),
        ),
      );

      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      expect(find.text('Errors: 1'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('agent-config-sync-dismiss-errors')),
      );
      await tester.tap(
        find.byKey(const ValueKey('agent-config-sync-dismiss-errors')),
      );
      await tester.pumpAndSettle();

      // The service DELETE was issued exactly once, and the screen dropped
      // to its never-synced empty state — the historical-error section is
      // gone for good.
      expect(syncSvc.clearCalls, 1);
      expect(find.text('Errors: 1'), findsNothing);
      expect(
        find.byKey(const ValueKey('agent-config-sync-dismiss-errors')),
        findsNothing,
      );
      expect(find.text('Cleared previous sync status.'), findsOneWidget);
    },
  );

  testWidgets(
    'empty-state surfaces the GitHub/GitLab clarification as a neutral '
    'info banner, not a red error (T-5)',
    (tester) async {
      // No active conversations → blank field. The clarifying copy
      // (having GitHub/GitLab repos is NOT enough — a chat must be
      // attached) must read as neutral helper/info, never as a red error.
      final conversations =
          _FakeAppConversationsService(const AppConversationsOk(<AppConversation>[]));
      final syncSvc = _FakeAgentConfigSyncService();

      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      // The helper copy already closes the GitHub/GitLab mental loop.
      expect(find.textContaining('GitHub or GitLab'), findsWidgets);

      // With blank field, the Sync-now button is DISABLED (T3.3).
      // The empty-state explainer renders below the button — no tap needed.
      // The empty state must not render as a red error banner.
      expect(
        find.byKey(const ValueKey('agent-config-sync-empty-state')),
        findsOneWidget,
        reason: 'T3.3: empty-state explainer must appear when path is blank',
      );
      expect(
        find.byIcon(Icons.error_outline),
        findsNothing,
        reason: 'the empty-state clarification must not render as a red error',
      );
      expect(syncSvc.syncCalls, 0);
    },
  );

  testWidgets(
    'when DELETE returns 405 (old server), Dismiss clears state locally '
    'and shows "Cleared (will fully clear after server update)" — T3.1',
    (tester) async {
      // Simulate the live server (patches-v69) which lacks the DELETE
      // endpoint and returns HTTP 405. The client must NOT show the raw
      // "Server replied HTTP 405." error; instead it must:
      //   1. Clear local UI state (errors section disappears).
      //   2. Show a SnackBar explaining the partial clear.
      final conversations =
          _FakeAppConversationsService(const AppConversationsOk(<AppConversation>[]));
      final syncSvc = _FakeAgentConfigSyncService(
        lastSyncResult: const LastSyncStatusOk(
          AgentConfigSyncResult(
            syncedRules: 0,
            syncedSkills: 0,
            syncedMcpServers: 0,
            skippedDuplicates: 0,
            skippedNonPortable: 0,
            errors: ['repo_path /workspace/project does not exist'],
            timestampIso: '2026-05-27T17:00:00Z',
          ),
        ),
      )..clearResult = const LastSyncStatus405LocalClear();

      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      expect(find.text('Errors: 1'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('agent-config-sync-dismiss-errors')),
      );
      await tester.tap(
        find.byKey(const ValueKey('agent-config-sync-dismiss-errors')),
      );
      await tester.pumpAndSettle();

      // The 405 path clears state locally just like a successful DELETE.
      expect(syncSvc.clearCalls, 1);
      expect(find.text('Errors: 1'), findsNothing,
          reason: 'errors section must disappear even on 405');
      expect(
        find.byKey(const ValueKey('agent-config-sync-dismiss-errors')),
        findsNothing,
      );
      // Must NOT show the raw "Server replied HTTP 405." error.
      expect(
        find.textContaining('Server replied HTTP 405'),
        findsNothing,
        reason: '405 must NOT surface as an error to the user',
      );
      // Must show the graceful "will fully clear after server update" copy.
      expect(
        find.textContaining('will fully clear after server update'),
        findsOneWidget,
      );
    },
  );

  // ─── T16: clarified copy + error-row-expands-to-detail ───────────

  testWidgets(
    'header copy clarifies the import is from the ONE attached repo, '
    'not a cross-repo scan of all remote repos (T16)',
    (tester) async {
      // The always-visible header blurb must spell out that this imports
      // from the single repo cloned into the active chat — NOT a scan of
      // every GitHub/GitLab repo the user has — so "0 rules synced" reads
      // as "this repo has no rules", not "the scan is broken".
      final conversations =
          _FakeAppConversationsService(const AppConversationsOk(<AppConversation>[]));
      final syncSvc = _FakeAgentConfigSyncService();

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('not a scan of all your'),
        findsOneWidget,
        reason: 'header must clarify single-repo import, not a cross-repo scan',
      );
      expect(find.textContaining('ONE repo'), findsOneWidget);
    },
  );

  testWidgets(
    'the Errors section shows the actual error text WITHOUT any tap — '
    'initiallyExpanded (T16, updated for the visibility fix)',
    (tester) async {
      // BEHAVIOUR CHANGE (2026-06-11): the "Errors: N" tile used to be
      // collapsed by default, which hid the only copy of the message —
      // users read "Sync complete — 0 items imported" and never tapped.
      // The tile is now initiallyExpanded whenever errors exist, so the
      // verbatim server error must be findable with NO interaction.
      final conversations =
          _FakeAppConversationsService(const AppConversationsOk(<AppConversation>[]));
      const errorText = 'repo_path /workspace/project does not exist';
      final syncSvc = _FakeAgentConfigSyncService(
        lastSyncResult: const LastSyncStatusOk(
          AgentConfigSyncResult(
            syncedRules: 0,
            syncedSkills: 0,
            syncedMcpServers: 0,
            skippedDuplicates: 0,
            skippedNonPortable: 0,
            errors: [errorText],
            timestampIso: '2026-05-27T17:00:00Z',
          ),
        ),
      );

      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      // Visible immediately — zero taps.
      expect(
        find.text(errorText),
        findsOneWidget,
        reason: 'the error detail must be visible without expanding anything',
      );

      // The tile is still a collapsible: tapping the header hides the
      // detail rows again (and the Dismiss button with them).
      await tester.tap(find.text('Errors: 1'));
      await tester.pumpAndSettle();
      expect(find.text(errorText), findsNothing,
          reason: 'collapsing the tile must still work');
    },
  );

  // ─── conversation_id transport + error-visibility (2026-06-11) ────

  testWidgets(
    'sync POST carries conversation_id while the auto-filled path is '
    'untouched',
    (tester) async {
      // The screen resolves the newest active conversation, auto-fills
      // /workspace/project/<repo> AND remembers the conversation id. As
      // long as the field still equals that auto-resolved path, the sync
      // must ride the new sandbox-staging transport (conversation_id in
      // the body) — repo_path stays for old-server back-compat.
      final conversations = _FakeAppConversationsService(
        AppConversationsOk(<AppConversation>[
          _conv(
            id: 'conv-older',
            title: 'Older chat',
            selectedRepository: 'some-org/older-repo',
            updatedAt: DateTime.utc(2026, 5, 20, 10),
          ),
          _conv(
            id: 'conv-newer',
            title: 'My active chat',
            selectedRepository: 'pockethands/OpenHandApp',
            updatedAt: DateTime.utc(2026, 6, 10, 17),
          ),
        ]),
      );
      final syncSvc = _FakeAgentConfigSyncService(
        syncResult: const SyncAgentConfigOk(
          AgentConfigSyncResult(
            syncedRules: 1,
            syncedSkills: 0,
            syncedMcpServers: 0,
            skippedDuplicates: 0,
            skippedNonPortable: 0,
            errors: [],
            timestampIso: '2026-06-11T01:00:00Z',
          ),
        ),
      );

      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('agent-config-sync-run')),
      );
      await tester.tap(find.byKey(const ValueKey('agent-config-sync-run')));
      await tester.pumpAndSettle();

      expect(syncSvc.syncCalls, 1);
      expect(syncSvc.lastRepoPath, '/workspace/project/OpenHandApp');
      expect(
        syncSvc.lastConversationId,
        'conv-newer',
        reason: 'untouched auto-fill must send the id of the conversation '
            'the path was derived from (the most-recently-updated one)',
      );
    },
  );

  testWidgets(
    'manually editing the path field omits conversation_id — explicit '
    'override falls back to the legacy repo_path transport',
    (tester) async {
      final conversations = _FakeAppConversationsService(
        AppConversationsOk(<AppConversation>[
          _conv(
            id: 'conv-auto',
            title: 'My active chat',
            selectedRepository: 'pockethands/OpenHandApp',
            updatedAt: DateTime.utc(2026, 6, 10, 17),
          ),
        ]),
      );
      final syncSvc = _FakeAgentConfigSyncService(
        syncResult: const SyncAgentConfigOk(
          AgentConfigSyncResult(
            syncedRules: 0,
            syncedSkills: 0,
            syncedMcpServers: 0,
            skippedDuplicates: 0,
            skippedNonPortable: 0,
            errors: [],
            timestampIso: '2026-06-11T01:00:00Z',
          ),
        ),
      );

      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      // The user replaces the auto-filled path with their own.
      await tester.enterText(
        find.byKey(const ValueKey('agent-config-sync-repo-path')),
        '/tmp/sandbox/hand-typed-path',
      );
      await tester.pump();

      await tester.ensureVisible(
        find.byKey(const ValueKey('agent-config-sync-run')),
      );
      await tester.tap(find.byKey(const ValueKey('agent-config-sync-run')));
      await tester.pumpAndSettle();

      expect(syncSvc.syncCalls, 1);
      expect(syncSvc.lastRepoPath, '/tmp/sandbox/hand-typed-path');
      expect(
        syncSvc.lastConversationId,
        isNull,
        reason: 'a manual path edit is an explicit override — the body must '
            'omit conversation_id so the server uses the typed repo_path',
      );
    },
  );

  testWidgets(
    'a 200 sync whose errors[] is non-empty renders the first error '
    'visibly with NO tap — and never claims "Sync complete"',
    (tester) async {
      // THE bug this change exists for: the server returns HTTP 200 with
      // errors[] filled (e.g. the coroutine-await regression), the old UI
      // toasted "Sync complete — 0 items imported" and buried the error
      // in a collapsed tile. Now: red banner with the first error
      // verbatim, expanded tile, and an honest snackbar.
      const serverError =
          'This chat has no repository attached — start a chat from a repo, '
          'then sync.';
      final conversations = _FakeAppConversationsService(
        AppConversationsOk(<AppConversation>[
          _conv(
            id: 'conv-x',
            title: 'My active chat',
            selectedRepository: 'pockethands/OpenHandApp',
            updatedAt: DateTime.utc(2026, 6, 10, 17),
          ),
        ]),
      );
      final syncSvc = _FakeAgentConfigSyncService(
        syncResult: const SyncAgentConfigOk(
          AgentConfigSyncResult(
            syncedRules: 0,
            syncedSkills: 0,
            syncedMcpServers: 0,
            skippedDuplicates: 0,
            skippedNonPortable: 0,
            errors: [serverError],
            timestampIso: '2026-06-11T02:00:00Z',
          ),
        ),
      );

      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('agent-config-sync-run')),
      );
      await tester.tap(find.byKey(const ValueKey('agent-config-sync-run')));
      await tester.pumpAndSettle();

      // The first error string is visible verbatim WITHOUT any tap —
      // in the red banner and in the initiallyExpanded errors tile.
      expect(
        find.text(serverError),
        findsWidgets,
        reason: 'the first error must be readable with zero interaction',
      );

      // No success toast — anywhere.
      expect(
        find.textContaining('Sync complete'),
        findsNothing,
        reason: 'a result with errors must never read as a success',
      );
    },
  );

  // ─── Portability warnings → "Notes" section (2026-06-11) ──────────

  testWidgets(
    'a result carrying portability_warnings renders a "Notes: N" section '
    'with the skills warning visible WITHOUT any tap — and no red error '
    'styling',
    (tester) async {
      // The UX-coherence finding: the server warns
      // "skills detected (N): … not yet supported here; they still
      // auto-load inside chats started from this repo." while
      // synced.skills stays 0. If that note is invisible, "Skills: 0"
      // under a header claiming skills are imported reads as a bug. The
      // Notes tile must be initiallyExpanded (zero taps) and must NOT
      // wear the red error treatment — nothing failed.
      const skillsWarning =
          'skills detected (1): hub2-deploy — not yet supported here; '
          'they still auto-load inside chats started from this repo.';
      final conversations =
          _FakeAppConversationsService(const AppConversationsOk(<AppConversation>[]));
      final syncSvc = _FakeAgentConfigSyncService(
        lastSyncResult: const LastSyncStatusOk(
          AgentConfigSyncResult(
            syncedRules: 2,
            syncedSkills: 0,
            syncedMcpServers: 0,
            skippedDuplicates: 0,
            skippedNonPortable: 0,
            errors: [],
            portabilityWarnings: [skillsWarning],
            timestampIso: '2026-06-11T05:00:00Z',
          ),
        ),
      );

      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      // Header + verbatim warning, both visible with zero interaction.
      expect(find.text('Notes: 1'), findsOneWidget);
      expect(
        find.text(skillsWarning),
        findsOneWidget,
        reason: 'the skills explanation must be readable without expanding '
            'anything — otherwise "Skills: 0" looks like a broken import',
      );

      // Informational, not a failure: no red error affordances anywhere.
      expect(find.byIcon(Icons.error_outline), findsNothing,
          reason: 'warnings must not render with error styling');
      expect(find.textContaining('Errors:'), findsNothing);
    },
  );

  testWidgets(
    'no portability_warnings → no "Notes" section renders',
    (tester) async {
      final conversations =
          _FakeAppConversationsService(const AppConversationsOk(<AppConversation>[]));
      final syncSvc = _FakeAgentConfigSyncService(
        lastSyncResult: const LastSyncStatusOk(
          AgentConfigSyncResult(
            syncedRules: 1,
            syncedSkills: 0,
            syncedMcpServers: 0,
            skippedDuplicates: 0,
            skippedNonPortable: 0,
            errors: [],
            timestampIso: '2026-06-11T05:30:00Z',
          ),
        ),
      );

      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Notes:'),
        findsNothing,
        reason: 'a clean result must not render an empty Notes section',
      );
    },
  );

  testWidgets(
    'warnings and errors can coexist — both sections render, warning '
    'text and error text each visible without taps',
    (tester) async {
      const skillsWarning =
          'skills detected (2): a, b — not yet supported here; they still '
          'auto-load inside chats started from this repo.';
      const serverError = 'repo_path /workspace/project does not exist';
      final conversations =
          _FakeAppConversationsService(const AppConversationsOk(<AppConversation>[]));
      final syncSvc = _FakeAgentConfigSyncService(
        lastSyncResult: const LastSyncStatusOk(
          AgentConfigSyncResult(
            syncedRules: 0,
            syncedSkills: 0,
            syncedMcpServers: 0,
            skippedDuplicates: 0,
            skippedNonPortable: 0,
            errors: [serverError],
            portabilityWarnings: [skillsWarning],
            timestampIso: '2026-06-11T06:00:00Z',
          ),
        ),
      );

      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      expect(find.text('Errors: 1'), findsOneWidget);
      expect(find.text('Notes: 1'), findsOneWidget);
      expect(find.text(serverError), findsWidgets);
      expect(find.text(skillsWarning), findsOneWidget);
    },
  );

  testWidgets(
    'the snackbar for an errors-bearing result says "Sync finished with '
    'N error(s)" — not "Sync complete"',
    (tester) async {
      const serverError =
          "The chat's sandbox is not running — open the chat in the app so "
          'it wakes up, then press Sync now again.';
      final conversations = _FakeAppConversationsService(
        AppConversationsOk(<AppConversation>[
          _conv(
            id: 'conv-y',
            title: 'My active chat',
            selectedRepository: 'pockethands/OpenHandApp',
            updatedAt: DateTime.utc(2026, 6, 10, 17),
          ),
        ]),
      );
      final syncSvc = _FakeAgentConfigSyncService(
        syncResult: const SyncAgentConfigOk(
          AgentConfigSyncResult(
            syncedRules: 0,
            syncedSkills: 0,
            syncedMcpServers: 0,
            skippedDuplicates: 0,
            skippedNonPortable: 0,
            errors: [serverError],
            timestampIso: '2026-06-11T03:00:00Z',
          ),
        ),
      );

      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(
        convsService: conversations,
        syncService: syncSvc,
      ));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('agent-config-sync-run')),
      );
      await tester.tap(find.byKey(const ValueKey('agent-config-sync-run')));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Sync finished with 1 error'),
        findsOneWidget,
        reason: 'the snackbar must direct the user to the details below',
      );
      expect(find.textContaining('Sync complete'), findsNothing);
    },
  );
}

// ── A second fake that lets us delay resolution to test race conditions.

class _LatentAppConversationsService implements AppConversationsService {
  _LatentAppConversationsService(this._future);
  final Future<AppConversationsResult> _future;

  @override
  Future<AppConversationsResult> search({
    required String baseUrl,
    String? selectedRepository,
    String? sandboxId,
    String? titleContains,
    List<String>? statusIn,
    int? limit,
    CancelToken? cancelToken,
  }) => _future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
