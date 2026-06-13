// Hybrid Local-EDIT PRD DoD #6 — the three cross-cutting safety guarantees this
// edit lane must NOT have broken, asserted together as a red-on-regression gate:
//
//   1. OFFLINE ASK STAYS READ-ONLY. Adding the write-capable EditToolRegistry
//      must not have leaked any mutating capability into the Ask lane. The Ask
//      registry exposes zero mutating/exec/network tools, none of the Edit
//      registry's write tools, and the LocalAskAgent advertises only read tools
//      and REFUSES (never executes) a mutating tool call an engine might emit.
//   2. SERVER DOCKER LANE UNCHANGED. The hybrid routing leaves every server-bound
//      chat on the existing path: feature-off → server (even for a local profile),
//      null profile → server, server profile → server; only an explicit local
//      profile WITH the feature enabled routes local, and a server selection never
//      disposes/triggers the local lane (PRD §6.3 "byte-for-byte unchanged").
//   3. PER-USER ISOLATION. Offline-EDIT working-copy roots and the Ask read roots
//      are namespaced per (account, project): distinct accounts/projects never
//      collide, `..` ids cannot escape, the two lanes' roots never overlap, and
//      the offline_edit_repos DAO is account-fenced (RED-on-leak across accounts).
//
// Pure Dart + an in-memory drift DB + scripted fakes — no native engine, no
// network, no git toolchain. Each underlying primitive also has focused tests;
// this file is the DoD-level guarantee that they hold TOGETHER.

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/local_edit/edit_repo_service.dart';
import 'package:pockethands/features/local_edit/edit_tools.dart';
import 'package:pockethands/features/local_models/chat_routing.dart';
import 'package:pockethands/features/local_models/local_ask_agent.dart';
import 'package:pockethands/features/local_models/local_inference_engine.dart';
import 'package:pockethands/features/local_models/model_catalog.dart'
    show ModelToolSupport;
import 'package:pockethands/features/local_models/offline_files_policy.dart';
import 'package:pockethands/features/local_models/read_only_tools.dart';

/// A scripted [LocalInferenceEngine] that plays a fixed list of replies and
/// records the tool specs the agent advertised on its first call.
class _ScriptedEngine implements LocalInferenceEngine {
  _ScriptedEngine(this._replies);

  final List<EngineReply> _replies;
  int _i = 0;
  List<ToolSpec> seenTools = const [];

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<String> loadAndSampleOne(String modelPath) async => 'x';

  @override
  ModelToolSupport get modelToolSupport => ModelToolSupport.weak;

  @override
  Future<EngineReply> generateReply(
    List<AskMessage> messages, {
    required List<ToolSpec> tools,
  }) async {
    if (_i == 0) seenTools = tools;
    if (_i < _replies.length) return _replies[_i++];
    return const EngineReply.answer('done');
  }
}

/// Records every conversation id a server session was disposed for, so a test
/// can assert the server lane is NEVER torn down by a server-bound selection.
class _RecordingDisposer implements ServerSessionDisposer {
  final List<String> disposed = [];

  @override
  Future<void> disposeServerSession(String conversationId) async {
    disposed.add(conversationId);
  }
}

void main() {
  // ---- Guarantee 1: Offline Ask stays read-only ------------------------
  group('DoD #6.1 — Offline Ask stays read-only', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('dod6_ask_');
      File(p.join(root.path, 'a.dart')).writeAsStringSync('final x = 1;\n');
    });
    tearDown(() => root.deleteSync(recursive: true));

    test('Ask registry exposes zero mutating/exec/network tools', () {
      final ask = ReadOnlyToolRegistry(root.path);
      expect(ask.tools.keys.toSet(), ReadOnlyToolRegistry.toolNames);
      for (final name in ask.tools.keys) {
        expect(ReadOnlyToolRegistry.isForbiddenTool(name), isFalse,
            reason: '$name must not be a mutating tool');
      }
    });

    test('Ask registry exposes NONE of the Edit registry write tools', () {
      final ask = ReadOnlyToolRegistry(root.path);
      final leaked = ask.tools.keys
          .toSet()
          .intersection(EditToolRegistry.writeToolNames);
      expect(leaked, isEmpty,
          reason: 'the write lane must never bleed into the Ask lane');
      for (final w in EditToolRegistry.writeToolNames) {
        expect(ask.tools.containsKey(w), isFalse,
            reason: 'Ask registry must never expose the write tool $w');
      }
    });

    test('LocalAskAgent advertises only the four read tools to the engine',
        () async {
      final engine = _ScriptedEngine([const EngineReply.answer('ok')]);
      final agent =
          LocalAskAgent(engine: engine, tools: ReadOnlyToolRegistry(root.path));
      await agent.ask('proj', 'hi');
      expect(engine.seenTools.map((t) => t.name).toSet(),
          ReadOnlyToolRegistry.toolNames);
    });

    test('a mutating tool call is REFUSED — never executed, disk untouched',
        () async {
      final engine = _ScriptedEngine([
        // The model asks to write+delete; the agent must refuse both.
        const EngineReply.tools([
          AskToolCall(
              id: 'w', name: 'write_file', arguments: {'path': 'a.dart'}),
          AskToolCall(
              id: 'd', name: 'delete_file', arguments: {'path': 'a.dart'}),
        ]),
        const EngineReply.answer('refused, here is the answer'),
      ]);
      final agent =
          LocalAskAgent(engine: engine, tools: ReadOnlyToolRegistry(root.path));
      final result = await agent.ask('proj', 'please edit a.dart');

      // Both mutating calls were recorded as REFUSED (ok == false), and the
      // on-disk file is byte-for-byte unchanged (the write was never run).
      final mutating =
          result.toolTrace.where((t) => t.name == 'write_file' || t.name == 'delete_file');
      expect(mutating, hasLength(2));
      expect(mutating.every((t) => !t.ok), isTrue,
          reason: 'mutating tools must be refused, not executed');
      expect(File(p.join(root.path, 'a.dart')).readAsStringSync(),
          'final x = 1;\n');
      expect(result.stopReason, AskStopReason.answered);
    });
  });

  // ---- Guarantee 2: Server Docker lane unchanged -----------------------
  group('DoD #6.2 — server Docker lane unchanged', () {
    const serverProfile = LlmProfile(name: 'opus', kind: ProfileKind.server);
    const localProfile = LlmProfile(
        name: 'on-device', kind: ProfileKind.local, localModelId: 'qwen');

    test('feature OFF always routes server (even for a local profile)', () {
      expect(resolveChatLane(localProfile, localModelEnabled: false),
          ChatLane.server);
      expect(resolveChatLane(serverProfile, localModelEnabled: false),
          ChatLane.server);
      expect(resolveChatLane(null, localModelEnabled: false), ChatLane.server);
    });

    test('null/server profile routes server even with the feature enabled', () {
      expect(resolveChatLane(null, localModelEnabled: true), ChatLane.server);
      expect(resolveChatLane(serverProfile, localModelEnabled: true),
          ChatLane.server);
    });

    test('only an explicit local profile WITH the feature on routes local', () {
      expect(resolveChatLane(localProfile, localModelEnabled: true),
          ChatLane.local);
    });

    test('a server selection never disposes/triggers the local lane', () async {
      final disposer = _RecordingDisposer();
      final lane = await applyProfileSelection(
        conversationId: 'c1',
        profile: serverProfile,
        localModelEnabled: true,
        disposer: disposer,
      );
      expect(lane, ChatLane.server);
      expect(disposer.disposed, isEmpty,
          reason: 'server-bound chats must be left on the existing path');
    });
  });

  // ---- Guarantee 3: per-user isolation ---------------------------------
  group('DoD #6.3 — per-user isolation', () {
    const support = '/var/app/support';
    const accountA = 'github:111';
    const accountB = 'github:222';
    const repoKey = 'github:owner/repo';
    const otherRepo = 'github:owner/other';

    String editRoot(String account, String repo) =>
        EditRepoService.editRepoRootPath(
            appSupportPath: support, accountId: account, repoKey: repo);

    test('edit roots are distinct per account and per project', () {
      expect(editRoot(accountA, repoKey), isNot(editRoot(accountB, repoKey)),
          reason: 'two accounts must never share an edit working copy');
      expect(editRoot(accountA, repoKey), isNot(editRoot(accountA, otherRepo)),
          reason: 'two projects must never share an edit working copy');
    });

    test('`..` / `/` ids cannot escape the offline-repos namespace', () {
      expect(() => editRoot('..', repoKey), throwsArgumentError);
      // A crafted id with separators collapses to a single safe segment and
      // stays under offline-repos/<account>/ — it cannot climb out.
      final crafted = editRoot('github:../../etc', repoKey);
      expect(p.isWithin(p.join(support, EditRepoService.rootDirName), crafted),
          isTrue);
      // The separators collapse to a single safe segment — no path COMPONENT
      // is a `..` traversal, so it cannot climb out of offline-repos/.
      expect(p.split(crafted), isNot(contains('..')));
    });

    test('the Ask read root and the Edit root never overlap', () {
      final ask = OfflineFilesPolicy.offlineRootPath(
          appSupportPath: support, accountId: accountA, repoKey: repoKey);
      final edit = editRoot(accountA, repoKey);
      expect(ask, isNot(edit));
      expect(p.isWithin(ask, edit), isFalse);
      expect(p.isWithin(edit, ask), isFalse);
      // Ask roots are also per-account distinct.
      expect(
          OfflineFilesPolicy.offlineRootPath(
              appSupportPath: support, accountId: accountB, repoKey: repoKey),
          isNot(ask));
    });

    test('offline_edit_repos DAO is account-fenced (RED on cross-account leak)',
        () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dao = db.offlineEditReposDao;

      await dao.upsert(OfflineEditReposCompanion.insert(
        accountId: accountA,
        repoKey: repoKey,
        rootPath: editRoot(accountA, repoKey),
      ));

      // Account B sees nothing account A downloaded.
      expect(await dao.getForAccount(accountB), isEmpty);
      expect(await dao.getByKey(accountB, repoKey), isNull);
      expect(await dao.getForAccount(accountA), hasLength(1));

      // Removing under the wrong account is a no-op; A's row survives.
      expect(await dao.remove(accountB, repoKey), 0);
      expect(await dao.getByKey(accountA, repoKey), isNotNull);
    });
  });
}
