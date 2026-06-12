// Offline-Ask PRD §4.5 / T-L4 — the LocalAskAgent: a bounded, read-only
// tool-calling loop wiring a [LocalInferenceEngine] (the contract from
// T-L1/T-L5a) to the read-only [ReadOnlyToolRegistry] (T-L3).
//
// The agent runs entirely on-device in the local lane: it gives the engine a
// read-only system prompt + the 4 read tools, then loops — execute requested
// tool calls, feed results back, repeat — until the engine produces a final
// answer or a cap (iterations / wall-clock time) is hit. By CONSTRUCTION the
// only tools it can dispatch are the registry's read tools; a call to
// anything else (write_file, run_command, …) is refused with a tool-error
// result and is NEVER executed — the structural READ-ONLY guarantee
// (PRD §2 hard constraints, §4.5, N1/N6).
//
// This is the pure-Dart agent CORE (self-chunked T-L5c1). It does NOT touch
// chat_screen or the unified model picker (the T-L5c remainder) and it routes
// through the engine INTERFACE, so it is fully unit/integration-testable with
// a scripted fake engine — no native binding (T-L5b) required.

import 'dart:convert';

import 'local_inference_engine.dart';
import 'model_catalog.dart';
import 'read_only_tools.dart';

/// D1.3 (Local-LLM Chat Wiring PRD §4): compact local system prompt builder.
/// Produces a SHORT read-only assistant prompt scaled for weak/tiny models.
///
/// - Full/basic models get the standard 4-tool listing (read_file, grep,
///   list_dir, glob).
/// - Weak models (e.g. 270M) get an even simpler variant with no tool details,
///   just the read-only constraint.
///
/// Max length ~300 chars for full, ~150 for weak (fits small context windows).
String compactLocalSystemPrompt({
  required String projectName,
  required ModelToolSupport modelToolSupport,
}) {
  switch (modelToolSupport) {
    case ModelToolSupport.full:
    case ModelToolSupport.basic:
      return 'You are a read-only assistant for "$projectName". '
          'Use read_file, grep, list_dir, glob to inspect project files. '
          'You cannot modify, create, delete, run, or fetch anything. '
          "Answer using only what you read.";

    case ModelToolSupport.weak:
      return 'You assist with "$projectName". '
          'You can only read files, not change them. '
          "Answer the user's question.";
  }
}

/// Why the agent loop stopped.
enum AskStopReason {
  /// The engine produced a final answer (no further tool calls).
  answered,

  /// The iteration cap was reached before a final answer.
  iterationCapReached,

  /// The wall-clock time budget was exhausted before a final answer.
  timeBudgetExceeded,
}

/// A record of one tool the agent executed — for the on-device transcript /
/// tool-trace UI and for tests asserting which tools were used.
class ExecutedTool {
  const ExecutedTool({
    required this.name,
    required this.arguments,
    required this.ok,
    this.result,
    this.error,
  });

  final String name;
  final Map<String, dynamic> arguments;

  /// False when the tool was refused (unknown/forbidden) or threw.
  final bool ok;

  /// JSON-able result on success.
  final Object? result;

  /// Human-readable error when [ok] is false.
  final String? error;
}

/// The outcome of a [LocalAskAgent.ask] run.
class AskResult {
  const AskResult({
    required this.answer,
    required this.toolTrace,
    required this.iterations,
    required this.stopReason,
  });

  /// The final grounded answer (empty when a cap stopped the loop first).
  final String answer;

  /// Every tool the agent executed, in order.
  final List<ExecutedTool> toolTrace;

  /// Engine round-trips performed.
  final int iterations;

  final AskStopReason stopReason;

  /// Tool names the agent actually executed, in order (handy for assertions).
  List<String> get toolsUsed =>
      toolTrace.map((t) => t.name).toList(growable: false);
}

/// A bounded read-only ASK agent over one project's offline files.
class LocalAskAgent {
  LocalAskAgent({
    required this.engine,
    required this.tools,
    this.maxIterations = 8,
    this.maxElapsed = const Duration(seconds: 30),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final LocalInferenceEngine engine;
  final ReadOnlyToolRegistry tools;

  /// Hard cap on engine round-trips (mobile efficiency — PRD §4.4/G7).
  final int maxIterations;

  /// Hard wall-clock cap on a single ask (mobile efficiency — PRD §4.4/G7).
  final Duration maxElapsed;

  final DateTime Function() _now;

  /// The read-only system prompt for [projectName] (PRD §4.5 wording:
  /// "read-only assistant … you may grep/read/list … you cannot modify
  /// anything").
  @Deprecated('Use compactLocalSystemPrompt instead (D1.3)')
  String systemPrompt(String projectName) =>
      'You are a read-only assistant for the project "$projectName". '
      'You may inspect the project with the read-only tools '
      '(read_file, grep, list_dir, glob) to ground your answer in its files. '
      'You CANNOT modify, create, delete, run, or fetch anything — no such '
      "tool exists. Answer the user's question using only what you read.";

  /// The tool specs advertised to the engine — exactly the registry's tools.
  List<ToolSpec> get _toolSpecs => tools.tools.values
      .map((t) => ToolSpec(name: t.name, description: t.description))
      .toList(growable: false);

  /// Run the bounded ASK loop for [question] over project [projectName].
  Future<AskResult> ask(
    String projectName,
    String question, {
    List<AskMessage> history = const [],
  }) async {
    final messages = <AskMessage>[
      AskMessage.system(compactLocalSystemPrompt(
          projectName: projectName,
          modelToolSupport: engine.modelToolSupport)),
      ...history,
      AskMessage.user(question),
    ];
    final trace = <ExecutedTool>[];
    final start = _now();

    for (var iter = 1; iter <= maxIterations; iter++) {
      if (_now().difference(start) >= maxElapsed) {
        return AskResult(
          answer: '',
          toolTrace: trace,
          iterations: iter - 1,
          stopReason: AskStopReason.timeBudgetExceeded,
        );
      }

      final reply = await engine.generateReply(messages, tools: _toolSpecs);

      if (!reply.wantsTools) {
        return AskResult(
          answer: reply.content,
          toolTrace: trace,
          iterations: iter,
          stopReason: AskStopReason.answered,
        );
      }

      // Record the assistant's tool-call turn, then execute each call and
      // feed a tool-result message back for the next round.
      messages.add(AskMessage(
        role: AskRole.assistant,
        content: reply.content,
        toolCalls: reply.toolCalls,
      ));
      for (final call in reply.toolCalls) {
        final executed = _runTool(call);
        trace.add(executed);
        messages.add(AskMessage(
          role: AskRole.tool,
          toolName: call.name,
          toolCallId: call.id,
          content: executed.ok
              ? _encodeResult(executed.result)
              : 'ERROR: ${executed.error}',
        ));
      }
    }

    return AskResult(
      answer: '',
      toolTrace: trace,
      iterations: maxIterations,
      stopReason: AskStopReason.iterationCapReached,
    );
  }

  /// Dispatch a single tool call through the registry. A call to any tool the
  /// registry does not expose (every mutating/exec/network tool) is REFUSED
  /// here — never executed — preserving the structural read-only guarantee.
  /// Tool exceptions (e.g. [PathEscape]) become error results so the loop is
  /// robust and the engine can recover on the next round.
  ExecutedTool _runTool(AskToolCall call) {
    final tool = tools.tools[call.name];
    if (tool == null) {
      return ExecutedTool(
        name: call.name,
        arguments: call.arguments,
        ok: false,
        error: ReadOnlyToolRegistry.isForbiddenTool(call.name)
            ? 'tool "${call.name}" is not available: the local lane is '
                'read-only and exposes no mutating/exec/network tools'
            : 'unknown tool "${call.name}"',
      );
    }
    try {
      final result = tool.invoke(call.arguments);
      return ExecutedTool(
        name: call.name,
        arguments: call.arguments,
        ok: true,
        result: result,
      );
    } on PathEscape catch (e) {
      return ExecutedTool(
        name: call.name,
        arguments: call.arguments,
        ok: false,
        error: e.message,
      );
    } catch (e) {
      return ExecutedTool(
        name: call.name,
        arguments: call.arguments,
        ok: false,
        error: e.toString(),
      );
    }
  }

  String _encodeResult(Object? result) {
    if (result == null) return 'null';
    if (result is String) return result;
    return jsonEncode(result);
  }
}
