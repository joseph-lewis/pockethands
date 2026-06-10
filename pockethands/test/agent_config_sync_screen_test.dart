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

  @override
  Future<SyncAgentConfigResult> sync({
    required String baseUrl,
    required String repoPath,
    bool dryRun = false,
    CancelToken? cancelToken,
  }) async {
    syncCalls++;
    lastRepoPath = repoPath;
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

      await tester.tap(find.byKey(const ValueKey('agent-config-sync-run')));
      await tester.pumpAndSettle();

      // Neutral info glyph present; no error glyph (the red banner /
      // the errors-collapsible both use Icons.error_outline).
      expect(find.byIcon(Icons.info_outline), findsWidgets);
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

      // Tapping Sync on the blank field surfaces the same clarification via
      // the neutral info banner (Icons.info_outline) — never the red error
      // banner (Icons.error_outline) — and never hits the wire.
      await tester.tap(find.byKey(const ValueKey('agent-config-sync-run')));
      await tester.pumpAndSettle();

      expect(find.textContaining('GitHub or GitLab'), findsWidgets);
      expect(find.byIcon(Icons.info_outline), findsWidgets);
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
    'the Errors collapsible expands to reveal the actual error text (T16)',
    (tester) async {
      // The "Errors: N" tile is collapsed by default — its detail rows are
      // offstage. Tapping it must reveal the verbatim server error string
      // (not just the count), which is the whole point of T16(a).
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

      // Collapsed: the detail row is offstage, so the default (skipOffstage)
      // finder must NOT see the error text yet.
      expect(find.text(errorText), findsNothing);

      // Expand the collapsible.
      await tester.tap(find.text('Errors: 1'));
      await tester.pumpAndSettle();

      // Now the actual server message is visible.
      expect(
        find.text(errorText),
        findsOneWidget,
        reason: 'expanding the Errors tile must show the real error detail',
      );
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
