// Hybrid Local-EDIT PRD §4.2/§G2 — LocalEditAgent: a bounded read+write
// tool-calling loop driving ANY LocalInferenceEngine over an EditToolRegistry.
//
// Covers DoD #2: the agent reads AND writes within one repo, driven by a model;
// it is model-agnostic (a "cloud" engine and a "local" engine both drive the
// same registry); writes are STAGED (disk untouched until review); path escapes
// surface as tool errors not crashes; and the iteration/time caps stop cleanly.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pockethands/features/local_edit/edit_tools.dart';
import 'package:pockethands/features/local_edit/local_edit_agent.dart';
import 'package:pockethands/features/local_models/local_inference_engine.dart';
import 'package:pockethands/features/local_models/model_catalog.dart'
    show ModelToolSupport;

/// A scripted [LocalInferenceEngine] — stands in for BOTH the local GGUF engine
/// and a cloud-backed engine (the agent depends only on this interface, so the
/// SAME test proves model-agnostic drive). Pops a queued reply per call; falls
/// back to an endless read loop to drive the iteration-cap test.
class _ScriptedEngine implements LocalInferenceEngine {
  _ScriptedEngine(this._replies);

  final List<EngineReply> _replies;
  int _i = 0;
  List<ToolSpec> seenTools = const [];
  int callCount = 0;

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
    callCount++;
    if (callCount == 1) seenTools = tools;
    if (_i < _replies.length) return _replies[_i++];
    return const EngineReply.tools([
      AskToolCall(id: 'loop', name: 'list_dir', arguments: {'path': '.'}),
    ]);
  }
}

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('edit_agent_fixture');
    File(p.join(root.path, 'README.md')).writeAsStringSync('hello\n');
    Directory(p.join(root.path, 'lib')).createSync();
    File(p.join(root.path, 'lib', 'main.dart'))
        .writeAsStringSync('void main() {\n  greet();\n}\n');
  });

  tearDown(() => root.deleteSync(recursive: true));

  EditToolRegistry reg() => EditToolRegistry(root.path);

  test('advertises exactly the read + write tools to the engine', () async {
    final engine = _ScriptedEngine([const EngineReply.answer('done')]);
    await LocalEditAgent(engine: engine, tools: reg()).run('demo', 'hi');
    expect(engine.seenTools.map((t) => t.name).toSet(),
        EditToolRegistry.toolNames);
  });

  test('reads then stages an edit; disk untouched, change exposed for review',
      () async {
    final engine = _ScriptedEngine([
      const EngineReply.tools([
        AskToolCall(
            id: 'r', name: 'read_file', arguments: {'path': 'lib/main.dart'}),
      ]),
      const EngineReply.tools([
        AskToolCall(id: 'w', name: 'edit_file', arguments: {
          'path': 'lib/main.dart',
          'oldString': 'greet()',
          'newString': 'hello()',
        }),
      ]),
      const EngineReply.answer('Renamed greet() to hello().'),
    ]);
    final tools = reg();
    final result = await LocalEditAgent(engine: engine, tools: tools)
        .run('demo', 'rename greet to hello');

    expect(result.stopReason, EditStopReason.answered);
    expect(result.toolsUsed, ['read_file', 'edit_file']);
    expect(result.toolTrace.every((t) => t.ok), isTrue);
    // The mutating call is flagged + the change is staged for review.
    expect(result.toolTrace.firstWhere((t) => t.name == 'edit_file').mutating,
        isTrue);
    expect(result.hasStagedChanges, isTrue);
    expect(result.stagedChanges.single.kind, StagedChangeKind.modify);
    expect(result.stagedChanges.single.after, contains('hello()'));
    // Disk is NOT modified — staged only (safety model §4.4).
    expect(File(p.join(root.path, 'lib', 'main.dart')).readAsStringSync(),
        contains('greet()'));
    // The registry the agent staged into reflects the same pending change.
    expect(tools.stagedChanges, hasLength(1));
  });

  test('is model-agnostic: a "cloud" engine drives the same write path',
      () async {
    // Identical script, a different engine instance standing in for an online
    // cloud/BYO model — same agent, same registry, same staged result.
    final cloud = _ScriptedEngine([
      const EngineReply.tools([
        AskToolCall(id: 'w', name: 'write_file', arguments: {
          'path': 'NOTES.md',
          'content': 'drafted by a cloud model\n',
        }),
      ]),
      const EngineReply.answer('Added NOTES.md.'),
    ]);
    final result =
        await LocalEditAgent(engine: cloud, tools: reg()).run('demo', 'add notes');
    expect(result.stagedChanges.single.path, 'NOTES.md');
    expect(result.stagedChanges.single.kind, StagedChangeKind.create);
    expect(File(p.join(root.path, 'NOTES.md')).existsSync(), isFalse);
  });

  test('path-escape on a write becomes a tool error, not a crash', () async {
    final engine = _ScriptedEngine([
      const EngineReply.tools([
        AskToolCall(id: 'esc', name: 'write_file', arguments: {
          'path': '../../../tmp/evil',
          'content': 'pwn',
        }),
      ]),
      const EngineReply.answer('That path is outside the repo.'),
    ]);
    final tools = reg();
    final result =
        await LocalEditAgent(engine: engine, tools: tools).run('demo', 'escape');

    final esc = result.toolTrace.single;
    expect(esc.name, 'write_file');
    expect(esc.ok, isFalse);
    expect(esc.error, isNotNull);
    // Nothing staged from the rejected write.
    expect(tools.stagedChanges, isEmpty);
    expect(result.stopReason, EditStopReason.answered);
  });

  test('unknown tool is refused, never executed', () async {
    final engine = _ScriptedEngine([
      const EngineReply.tools([
        AskToolCall(id: 'x', name: 'run_command', arguments: {'cmd': 'rm -rf'}),
      ]),
      const EngineReply.answer('No such tool.'),
    ]);
    final result =
        await LocalEditAgent(engine: engine, tools: reg()).run('demo', 'run');
    final refused = result.toolTrace.single;
    expect(refused.name, 'run_command');
    expect(refused.ok, isFalse);
    expect(refused.error, contains('unknown tool'));
  });

  test('stops at the iteration cap when the engine never finalizes', () async {
    final engine = _ScriptedEngine([]); // always wants another tool
    final result = await LocalEditAgent(
      engine: engine,
      tools: reg(),
      maxIterations: 4,
    ).run('demo', 'loop');
    expect(result.stopReason, EditStopReason.iterationCapReached);
    expect(result.iterations, 4);
    expect(engine.callCount, 4);
  });

  test('stops when the wall-clock budget is exceeded', () async {
    var t = DateTime(2026, 1, 1);
    final result = await LocalEditAgent(
      engine: _ScriptedEngine([]),
      tools: reg(),
      maxIterations: 100,
      maxElapsed: const Duration(seconds: 15),
      now: () {
        final v = t;
        t = t.add(const Duration(seconds: 10));
        return v;
      },
    ).run('demo', 'slow');
    expect(result.stopReason, EditStopReason.timeBudgetExceeded);
    expect(result.iterations, lessThan(100));
  });

  test('systemPrompt names the project, the write tools, and the staged-review '
      'guarantee', () {
    final agent = LocalEditAgent(engine: _ScriptedEngine([]), tools: reg());
    final prompt = agent.systemPrompt('myproj');
    expect(prompt, contains('myproj'));
    expect(prompt, contains('STAGED'));
    for (final t in ['write_file', 'edit_file', 'delete_file', 'move_file']) {
      expect(prompt, contains(t));
    }
  });
}
