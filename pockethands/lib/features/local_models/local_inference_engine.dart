// Offline-Ask PRD §4.1 / T-L1 — the on-device inference engine INTERFACE.
//
// This declares the contract the local ASK lane (T-L4/T-L5) routes through.
// The concrete implementation is a native `llama.cpp` (GGUF) binding that
// must link on arm64 iOS + Android — that native packaging + the dual-OS
// build gate is its own device-build task (PRD T-L1 "make-or-break gate").
// Until that lands, [UnavailableLocalInferenceEngine] is wired in: it
// reports `isAvailable() == false` so the `localModelEnabled` gate keeps the
// app byte-for-byte unchanged (no local lane is actually offered yet).
//
// Keeping the interface separate from the native binding lets the routing
// layer (chat_routing.dart) and its tests depend only on this contract.

import 'model_catalog.dart' show ModelToolSupport;

/// One generated token (or chunk) streamed out of the engine.
class InferenceToken {
  const InferenceToken(this.text, {this.isLast = false});
  final String text;
  final bool isLast;
}

/// Role of a message in a local ASK conversation (PRD §4.5 read-only loop).
enum AskRole { system, user, assistant, tool }

/// A structured tool call the engine requests (OpenAI / llama.cpp style).
class AskToolCall {
  const AskToolCall({
    required this.id,
    required this.name,
    this.arguments = const {},
  });

  /// Stable id correlating this call with its tool-result message.
  final String id;

  /// Requested tool name. Must be one the [LocalAskAgent]'s registry exposes;
  /// anything else is refused structurally and never executed.
  final String name;

  /// JSON-able arguments for the tool.
  final Map<String, dynamic> arguments;
}

/// One turn in the local ASK conversation fed to / produced by the engine.
class AskMessage {
  const AskMessage({
    required this.role,
    this.content = '',
    this.toolCalls = const [],
    this.toolName,
    this.toolCallId,
  });

  const AskMessage.system(String content)
      : this(role: AskRole.system, content: content);
  const AskMessage.user(String content)
      : this(role: AskRole.user, content: content);

  final AskRole role;
  final String content;

  /// For an assistant turn that requests tools, the calls it wants run.
  final List<AskToolCall> toolCalls;

  /// For a tool-result turn, the tool that produced [content] + the call id.
  final String? toolName;
  final String? toolCallId;
}

/// A tool advertised to the engine so it can decide which to call.
class ToolSpec {
  const ToolSpec({required this.name, required this.description});
  final String name;
  final String description;
}

/// The engine's next step: a final answer ([content], when [toolCalls] is
/// empty) or a request to run one or more [toolCalls].
class EngineReply {
  const EngineReply({this.content = '', this.toolCalls = const []});
  const EngineReply.answer(String content) : this(content: content);
  const EngineReply.tools(List<AskToolCall> toolCalls)
      : this(toolCalls: toolCalls);

  final String content;
  final List<AskToolCall> toolCalls;

  bool get wantsTools => toolCalls.isNotEmpty;
}

/// The on-device inference contract (PRD §4.1, text-only, read-only ASK).
abstract class LocalInferenceEngine {
  /// True only when the native engine is linked AND a model is loadable on
  /// this device. The `localModelEnabled` capability gate must respect this:
  /// if false, the local lane is never offered and the existing server flow
  /// is the only path.
  Future<bool> isAvailable();

  /// T-L1 smoke method: load [modelPath] (an on-device GGUF) and sample a
  /// single token, proving the native engine links + runs. Returns the token
  /// text. Throws [LocalEngineUnavailable] when the engine isn't available.
  Future<String> loadAndSampleOne(String modelPath);

  /// T-L4 generation step: given the running [messages] and the [tools] the
  /// engine may call, produce the next assistant reply — either a final
  /// answer or a set of tool calls to run. Throws [LocalEngineUnavailable]
  /// when the engine isn't available.
  Future<EngineReply> generateReply(
    List<AskMessage> messages, {
    required List<ToolSpec> tools,
  });

  /// The tool-calling tier of the model this engine currently has loaded
  /// (D1.3). [LocalAskAgent.ask] reads this to scale the compact system prompt
  /// via [compactLocalSystemPrompt] — a `weak` model gets a terser, lower-
  /// expectation prompt than a `full` tool-caller. Implementations that don't
  /// (yet) know their model's tier should return the conservative
  /// [ModelToolSupport.weak] so the prompt never over-promises tool use.
  ModelToolSupport get modelToolSupport;
}

/// Thrown when a method is called on an engine whose native binding is not
/// available on this build/device.
class LocalEngineUnavailable implements Exception {
  const LocalEngineUnavailable([this.message = 'Local inference engine is '
      'not available on this device/build.']);
  final String message;
  @override
  String toString() => 'LocalEngineUnavailable: $message';
}

/// The default engine until the native `llama.cpp` binding (T-L1) lands.
/// Always unavailable — so routing-to-local is never actually offered and
/// the server flow stays the sole path under the `localModelEnabled` gate.
class UnavailableLocalInferenceEngine implements LocalInferenceEngine {
  const UnavailableLocalInferenceEngine();

  @override
  Future<bool> isAvailable() async => false;

  @override
  Future<String> loadAndSampleOne(String modelPath) async =>
      throw const LocalEngineUnavailable();

  @override
  Future<EngineReply> generateReply(
    List<AskMessage> messages, {
    required List<ToolSpec> tools,
  }) async =>
      throw const LocalEngineUnavailable();

  // No model is ever loaded on the unavailable engine; report the conservative
  // tier so any prompt built against it never over-promises tool use.
  @override
  ModelToolSupport get modelToolSupport => ModelToolSupport.weak;
}
