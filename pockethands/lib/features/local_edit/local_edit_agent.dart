// Hybrid Local-EDIT PRD §4.2/§G2 — the LocalEditAgent: a bounded tool-calling
// loop that wires a [LocalInferenceEngine] to the write-capable
// [EditToolRegistry] (edit_tools.dart) bound to ONE downloaded repo root.
//
// This is the agent core behind DoD #2 — "a local EDIT chat can read AND write
// within that one repo, driven by the local GGUF model offline OR a user-chosen
// cloud model online." It is MODEL-AGNOSTIC by construction: it depends only on
// the [LocalInferenceEngine] interface (Offline Ask T-L1). The SAME agent drives
// the local GGUF engine offline and a cloud/BYO-backed engine online — only the
// engine instance differs; the working copy, tool registry, and review/undo path
// are identical (PRD §4.2).
//
// SAFETY (PRD §4.4): the write tools STAGE diffs into the registry's overlay —
// the agent never writes to disk. After the loop, [EditResult.stagedChanges]
// feeds the per-hunk diff-review + undo UI (T-H3) which is what applies accepted
// hunks and commits (T-H4). Mirrors LocalAskAgent's bounded loop (iteration +
// wall-clock caps for mobile efficiency); the only difference is the tool set
// (read + write) and the edit-mode system prompt.
//
// Pure-Dart agent core: routes through the engine INTERFACE so it is fully
// unit/integration-testable with a scripted fake engine — no native binding.

import 'dart:convert';

import '../local_models/local_inference_engine.dart';
import '../local_models/read_only_tools.dart' show PathEscape;
import 'edit_tools.dart';

/// Why the edit agent loop stopped.
enum EditStopReason {
  /// The engine produced a final answer (no further tool calls).
  answered,

  /// The iteration cap was reached before a final answer.
  iterationCapReached,

  /// The wall-clock time budget was exhausted before a final answer.
  timeBudgetExceeded,
}

/// A record of one tool the edit agent executed — for the transcript/tool-trace
/// UI and for tests asserting which tools (read vs write) were used.
class ExecutedEditTool {
  const ExecutedEditTool({
    required this.name,
    required this.arguments,
    required this.ok,
    required this.mutating,
    this.result,
    this.error,
  });

  final String name;
  final Map<String, dynamic> arguments;

  /// False when the tool was refused (unknown) or threw (e.g. [PathEscape]).
  final bool ok;

  /// True when the tool is a mutating (staging) tool.
  final bool mutating;

  final Object? result;
  final String? error;
}

/// The outcome of a [LocalEditAgent.run].
class EditResult {
  const EditResult({
    required this.answer,
    required this.toolTrace,
    required this.stagedChanges,
    required this.iterations,
    required this.stopReason,
  });

  /// The model's final message (empty when a cap stopped the loop first).
  final String answer;

  /// Every tool the agent executed, in order.
  final List<ExecutedEditTool> toolTrace;

  /// The staged (not-yet-applied) mutations the run produced — the input to the
  /// diff-review + undo UI (T-H3).
  final List<StagedChange> stagedChanges;

  /// Engine round-trips performed.
  final int iterations;

  final EditStopReason stopReason;

  /// Tool names executed, in order (handy for assertions).
  List<String> get toolsUsed =>
      toolTrace.map((t) => t.name).toList(growable: false);

  /// True if the run staged at least one mutation.
  bool get hasStagedChanges => stagedChanges.isNotEmpty;
}

/// A bounded read+write EDIT agent over ONE downloaded repo's working copy.
/// Drives any [LocalInferenceEngine] — local GGUF (offline) or a cloud-backed
/// engine (online) — over the same [EditToolRegistry].
class LocalEditAgent {
  LocalEditAgent({
    required this.engine,
    required this.tools,
    this.maxIterations = 12,
    this.maxElapsed = const Duration(seconds: 60),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final LocalInferenceEngine engine;
  final EditToolRegistry tools;

  /// Hard cap on engine round-trips (mobile efficiency — PRD §7 battery/thermals).
  final int maxIterations;

  /// Hard wall-clock cap on a single run (mobile efficiency — PRD §7).
  final Duration maxElapsed;

  final DateTime Function() _now;

  /// The edit-mode system prompt for [projectName] (PRD §4.4 wording: the model
  /// CAN edit, but every change is staged for review — it must explain its plan
  /// and rely on the review/undo flow; it never assumes a write took effect on
  /// disk).
  String systemPrompt(String projectName) =>
      'You are a coding assistant editing the project "$projectName" entirely '
      'on this device. You can read it with read_file/grep/list_dir/glob and '
      'change it with write_file/edit_file/delete_file/move_file. Every change '
      'you make is STAGED as a reviewable diff — it is NOT written to disk until '
      'the user accepts it, and the user can undo any turn. Stay within this one '
      'repository. Read before you edit, make minimal focused changes, and '
      'briefly explain what you changed.';

  /// The tool specs advertised to the engine — exactly the registry's tools.
  List<ToolSpec> get _toolSpecs => tools.tools.values
      .map((t) => ToolSpec(name: t.name, description: t.description))
      .toList(growable: false);

  /// Run the bounded EDIT loop for [instruction] over project [projectName].
  Future<EditResult> run(String projectName, String instruction) async {
    final messages = <AskMessage>[
      AskMessage.system(systemPrompt(projectName)),
      AskMessage.user(instruction),
    ];
    final trace = <ExecutedEditTool>[];
    final start = _now();

    for (var iter = 1; iter <= maxIterations; iter++) {
      if (_now().difference(start) >= maxElapsed) {
        return _result(trace, iter - 1, EditStopReason.timeBudgetExceeded);
      }

      final reply = await engine.generateReply(messages, tools: _toolSpecs);

      if (!reply.wantsTools) {
        return EditResult(
          answer: reply.content,
          toolTrace: trace,
          stagedChanges: tools.stagedChanges,
          iterations: iter,
          stopReason: EditStopReason.answered,
        );
      }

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

    return _result(trace, maxIterations, EditStopReason.iterationCapReached);
  }

  EditResult _result(
    List<ExecutedEditTool> trace,
    int iterations,
    EditStopReason reason,
  ) =>
      EditResult(
        answer: '',
        toolTrace: trace,
        stagedChanges: tools.stagedChanges,
        iterations: iterations,
        stopReason: reason,
      );

  /// Dispatch a single tool call through the registry. A call to any tool the
  /// registry does not expose is REFUSED here (never executed). Tool exceptions
  /// (e.g. [PathEscape] on a path-escape attempt, or an ambiguous edit) become
  /// error results so the loop is robust and the engine can recover next round.
  ExecutedEditTool _runTool(AskToolCall call) {
    final tool = tools.tools[call.name];
    if (tool == null) {
      return ExecutedEditTool(
        name: call.name,
        arguments: call.arguments,
        ok: false,
        mutating: false,
        error: 'unknown tool "${call.name}"',
      );
    }
    try {
      final result = tool.invoke(call.arguments);
      return ExecutedEditTool(
        name: call.name,
        arguments: call.arguments,
        ok: true,
        mutating: tool.mutating,
        result: result,
      );
    } on PathEscape catch (e) {
      return ExecutedEditTool(
        name: call.name,
        arguments: call.arguments,
        ok: false,
        mutating: tool.mutating,
        error: e.message,
      );
    } catch (e) {
      return ExecutedEditTool(
        name: call.name,
        arguments: call.arguments,
        ok: false,
        mutating: tool.mutating,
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
