// T-L5c1 — LocalAskAgent bounded read-only tool-calling loop (PRD §4.5 / T-L4).
//
// Drives the agent with a SCRIPTED fake engine (no native binding, T-L5b) over
// a real on-disk fixture project, asserting: the agent issues grep/read tool
// calls and returns a grounded answer; it NEVER executes a mutating tool (none
// exist — a forbidden call is refused structurally); path-escape attempts are
// surfaced as tool errors not crashes; and the iteration + time caps stop the
// loop deterministically.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pockethands/features/local_models/local_ask_agent.dart';
import 'package:pockethands/features/local_models/local_inference_engine.dart';
import 'package:pockethands/features/local_models/model_catalog.dart';
import 'package:pockethands/features/local_models/read_only_tools.dart';

/// A scripted [LocalInferenceEngine] for tests. Pops a queued [EngineReply]
/// per [generateReply] call and records the messages + tool specs it saw so
/// tests can assert what the agent advertised to the engine.
class _ScriptedEngine implements LocalInferenceEngine {
  _ScriptedEngine(this._replies);

  final List<EngineReply> _replies;
  int _i = 0;

  /// Tool specs the agent advertised on the FIRST call.
  List<ToolSpec> seenTools = const [];

  /// Snapshot of the conversation on the LAST call.
  List<AskMessage> lastMessages = const [];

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
    lastMessages = List.of(messages);
    if (_i < _replies.length) return _replies[_i++];
    // Fallback: keep asking for a tool (drives the iteration-cap test).
    return const EngineReply.tools([
      AskToolCall(id: 'loop', name: 'list_dir', arguments: {'path': '.'}),
    ]);
  }
}

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('ask_agent_fixture');
    File(p.join(root.path, 'main.dart')).writeAsStringSync(
      'void main() {\n'
      "  // entrypoint\n"
      '  greet();\n'
      '}\n',
    );
    Directory(p.join(root.path, 'lib')).createSync();
    File(p.join(root.path, 'lib', 'auth.dart')).writeAsStringSync(
      'String greet() => "hi";\n'
      'bool checkToken(String t) => t.isNotEmpty; // auth lives here\n',
    );
  });

  tearDown(() => root.deleteSync(recursive: true));

  ReadOnlyToolRegistry registry() => ReadOnlyToolRegistry(root.path);

  test('runs grep → read → answer and returns a grounded answer', () async {
    final engine = _ScriptedEngine([
      const EngineReply.tools([
        AskToolCall(id: 'c1', name: 'grep', arguments: {'pattern': 'auth'}),
      ]),
      const EngineReply.tools([
        AskToolCall(
          id: 'c2',
          name: 'read_file',
          arguments: {'path': 'lib/auth.dart'},
        ),
      ]),
      const EngineReply.answer('Auth is handled in lib/auth.dart::checkToken.'),
    ]);
    final agent = LocalAskAgent(engine: engine, tools: registry());

    final result = await agent.ask('demo', 'where is auth handled?');

    expect(result.stopReason, AskStopReason.answered);
    expect(result.answer, isNotEmpty);
    expect(result.toolsUsed, ['grep', 'read_file']);
    expect(result.iterations, 3);
    // Both tool calls actually succeeded against the fixture tree.
    expect(result.toolTrace.every((t) => t.ok), isTrue);
    // The read_file result is the real file content fed back to the engine.
    final readTrace = result.toolTrace.firstWhere((t) => t.name == 'read_file');
    expect(readTrace.result, contains('checkToken'));
  });

  test('advertises EXACTLY the four read tools and zero mutating tools',
      () async {
    final engine = _ScriptedEngine([const EngineReply.answer('done')]);
    await LocalAskAgent(engine: engine, tools: registry()).ask('demo', 'hi');

    final names = engine.seenTools.map((t) => t.name).toSet();
    expect(names, {'read_file', 'grep', 'list_dir', 'glob'});
    for (final n in names) {
      expect(ReadOnlyToolRegistry.isForbiddenTool(n), isFalse);
    }
  });

  test('refuses a forbidden (mutating) tool — never executed — then recovers',
      () async {
    final engine = _ScriptedEngine([
      const EngineReply.tools([
        AskToolCall(
          id: 'bad',
          name: 'write_file',
          arguments: {'path': 'lib/auth.dart', 'content': 'pwned'},
        ),
      ]),
      const EngineReply.answer('I cannot modify files; here is what I found.'),
    ]);
    final agent = LocalAskAgent(engine: engine, tools: registry());

    final result = await agent.ask('demo', 'delete the auth file');

    expect(result.stopReason, AskStopReason.answered);
    final refused = result.toolTrace.single;
    expect(refused.name, 'write_file');
    expect(refused.ok, isFalse);
    expect(refused.error, contains('read-only'));
    // The file on disk is untouched — the mutating call was never executed.
    expect(
      File(p.join(root.path, 'lib', 'auth.dart')).readAsStringSync(),
      contains('checkToken'),
    );
  });

  test('path-escape attempt becomes a tool error, not a crash', () async {
    final engine = _ScriptedEngine([
      const EngineReply.tools([
        AskToolCall(
          id: 'esc',
          name: 'read_file',
          arguments: {'path': '../../../etc/passwd'},
        ),
      ]),
      const EngineReply.answer('That path is outside the project.'),
    ]);
    final agent = LocalAskAgent(engine: engine, tools: registry());

    final result = await agent.ask('demo', 'read /etc/passwd');

    final esc = result.toolTrace.single;
    expect(esc.name, 'read_file');
    expect(esc.ok, isFalse);
    expect(esc.error, isNotNull);
    expect(result.stopReason, AskStopReason.answered);
  });

  test('stops at the iteration cap when the engine never finalizes', () async {
    // Empty script → fake always returns a list_dir tool call.
    final engine = _ScriptedEngine([]);
    final agent =
        LocalAskAgent(engine: engine, tools: registry(), maxIterations: 4);

    final result = await agent.ask('demo', 'loop forever');

    expect(result.stopReason, AskStopReason.iterationCapReached);
    expect(result.iterations, 4);
    expect(result.answer, isEmpty);
    expect(engine.callCount, 4);
  });

  test('stops when the wall-clock time budget is exceeded', () async {
    // Clock jumps 10s per read so the 15s budget trips before any answer.
    var t = DateTime(2026, 1, 1, 0, 0, 0);
    final engine = _ScriptedEngine([]); // always wants another tool
    final agent = LocalAskAgent(
      engine: engine,
      tools: registry(),
      maxIterations: 100,
      maxElapsed: const Duration(seconds: 15),
      now: () {
        final v = t;
        t = t.add(const Duration(seconds: 10));
        return v;
      },
    );

    final result = await agent.ask('demo', 'slow');

    expect(result.stopReason, AskStopReason.timeBudgetExceeded);
    expect(result.iterations, lessThan(100));
  });

  test('systemPrompt states the read-only guarantee and names the tools', () {
    final agent = LocalAskAgent(
      engine: _ScriptedEngine([]),
      tools: registry(),
    );
    final prompt = agent.systemPrompt('myproj');
    expect(prompt, contains('myproj'));
    expect(prompt, contains('read-only'));
    expect(prompt, contains('CANNOT'));
    for (final t in ['read_file', 'grep', 'list_dir', 'glob']) {
      expect(prompt, contains(t));
    }
  });

  group('compactLocalSystemPrompt (D1.3)', () {
    test('full/basic models get standard tool listing and read-only constraint',
        () {
      final promptFull = compactLocalSystemPrompt(
        projectName: 'MyProject',
        modelToolSupport: ModelToolSupport.full,
      );
      final promptBasic = compactLocalSystemPrompt(
        projectName: 'MyProject',
        modelToolSupport: ModelToolSupport.basic,
      );

      // Both full and basic use the same standard prompt.
      expect(promptFull, equals(promptBasic));

      // Must include project name.
      expect(promptFull, contains('MyProject'));

      // Must state read-only constraint.
      expect(promptFull, contains('read-only'));
      expect(promptFull, contains('cannot'));

      // Must name the 4 read tools.
      for (final tool in ['read_file', 'grep', 'list_dir', 'glob']) {
        expect(promptFull, contains(tool));
      }

      // Must be SHORT (< 300 chars for weak models).
      expect(promptFull.length, lessThan(300));
    });

    test('weak models get an even simpler variant with no tool details', () {
      final promptWeak = compactLocalSystemPrompt(
        projectName: 'TestProj',
        modelToolSupport: ModelToolSupport.weak,
      );

      // Must include project name.
      expect(promptWeak, contains('TestProj'));

      // Must state read-only constraint (simplified).
      expect(promptWeak, contains('read'));
      expect(promptWeak, contains('not change'));

      // Does NOT list individual tool names (too verbose for tiny models).
      expect(promptWeak, isNot(contains('read_file')));
      expect(promptWeak, isNot(contains('grep')));
      expect(promptWeak, isNot(contains('list_dir')));
      expect(promptWeak, isNot(contains('glob')));

      // Must be VERY short (< 150 chars for 270M models).
      expect(promptWeak.length, lessThan(150));
    });

    test('prompts are different for full vs weak', () {
      final promptFull = compactLocalSystemPrompt(
        projectName: 'Proj',
        modelToolSupport: ModelToolSupport.full,
      );
      final promptWeak = compactLocalSystemPrompt(
        projectName: 'Proj',
        modelToolSupport: ModelToolSupport.weak,
      );

      // They must differ (weak is simpler).
      expect(promptFull, isNot(equals(promptWeak)));

      // Full is longer than weak.
      expect(promptFull.length, greaterThan(promptWeak.length));
    });
  });
}
