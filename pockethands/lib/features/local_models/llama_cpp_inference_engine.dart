// Offline-Ask PRD §4.1 / T-L1 — the concrete on-device inference engine.
//
// `LlamaCppInferenceEngine` is the real [LocalInferenceEngine]: a thin Dart
// adapter over the native llama.cpp (GGUF) FFI binding (`fcllama`). It loads a
// GGUF model on-device and runs read-only ASK generation. This is T-L5b1 — the
// HOST-SIDE Dart contract + binding adoption. The dual-OS (arm64 iOS+Android)
// debug+release build verify and the on-device fixture-GGUF single-token smoke
// are the separate device sub-step (T-L5b2, run on real hardware per PRD §6.9).
//
// HOST-SAFETY (the whole point of chunking T-L5b):
//   - Every native call is gated behind [isAvailable]. On the host test VM —
//     and on any non-mobile build, or when the `localModelEnabled` capability
//     gate is OFF (the default) — [isAvailable] returns FALSE, so no method
//     ever reaches `fcllama` and the native library is never dlopen'd.
//   - `fcllama` ships as a CLASSIC Flutter plugin, so `flutter test` /
//     `flutter analyze` compile the Dart graph WITHOUT building native code.
//   - Constructing/obtaining the binding (`FCllama.instance()`) does NOT touch
//     the platform channel — native is hit only when load/completion run, which
//     happens solely under the gate on a real device.
//
// The engine sits behind the [LocalInferenceEngine] interface (T-L5a), so the
// binding stays swappable (PRD: "versions move fast — keep the catalog
// swappable") without touching the routing/agent layers.

import 'dart:io' show Platform;

import 'package:fcllama/fllama.dart';
import 'package:fcllama/fllama_type.dart';

import 'local_inference_engine.dart';
import 'model_catalog.dart' show ModelToolSupport;

/// Concrete [LocalInferenceEngine] backed by native llama.cpp (`fcllama`).
class LlamaCppInferenceEngine implements LocalInferenceEngine {
  LlamaCppInferenceEngine({
    this.modelPath,
    bool localModelEnabled = false,
    int contextTokens = 2048,
    int maxOutputTokens = _defaultMaxOutputTokens,
    ModelToolSupport modelToolSupport = ModelToolSupport.weak,
    bool Function()? isSupportedPlatform,
    FCllama? Function()? bindingFactory,
  })  : _localModelEnabled = localModelEnabled,
        _contextTokens = contextTokens,
        _maxOutputTokens = maxOutputTokens,
        _modelToolSupport = modelToolSupport,
        _isSupportedPlatform = isSupportedPlatform ?? _defaultPlatformSupported,
        _bindingFactory = bindingFactory ?? FCllama.instance;

  /// Default hard cap on tokens generated per turn. Passing `nPredict: -1`
  /// (unlimited) to llama.cpp lets a chatty/looping small model generate until
  /// it exhausts the context — on a multi-GB 4B model that reads as a hang on
  /// phone hardware. A bounded budget keeps a single answer responsive; the
  /// model can still be asked a follow-up for more. 512 tokens ≈ a few solid
  /// paragraphs, which is plenty for the read-only ASK lane.
  static const int _defaultMaxOutputTokens = 512;

  /// The on-device GGUF this engine generates with. `null` until a local model
  /// is selected; [generateReply] requires it to be set (an engine bound to a
  /// chat is constructed with the selected model's path).
  final String? modelPath;

  final bool _localModelEnabled;
  final int _contextTokens;
  final int _maxOutputTokens;
  final ModelToolSupport _modelToolSupport;
  final bool Function() _isSupportedPlatform;
  final FCllama? Function() _bindingFactory;

  // D1.3: the loaded model's tool-calling tier, used by [LocalAskAgent.ask] to
  // scale the compact system prompt. Defaults to the conservative `weak` tier
  // (set via the constructor); a caller that knows the selected model's catalog
  // entry can pass its real [ModelToolSupport.tools] so the prompt matches.
  @override
  ModelToolSupport get modelToolSupport => _modelToolSupport;

  /// Cached llama.cpp context id from [initContext]; `> 0` once a model is
  /// loaded. Reused across [generateReply] turns; released by [dispose].
  double? _contextId;

  /// arm64 iOS/Android only (PRD T-L1). Any host (macOS/Linux/Windows) → false
  /// so `flutter test` and analyzer runs never reach the native binding. The
  /// native layer enforces the arm64 ABI; mobile-platform is the Dart-side gate.
  static bool _defaultPlatformSupported() => Platform.isAndroid || Platform.isIOS;

  @override
  Future<bool> isAvailable() async {
    if (!_localModelEnabled) return false;
    if (!_isSupportedPlatform()) return false;
    // `FCllama.instance()` is a pure singleton accessor — no native call — so
    // this check stays host-safe even though it never returns true off-device.
    return _bindingFactory() != null;
  }

  FCllama _requireBinding() {
    final binding = _bindingFactory();
    if (binding == null) throw const LocalEngineUnavailable();
    return binding;
  }

  @override
  Future<String> loadAndSampleOne(String modelPath) async {
    if (!await isAvailable()) throw const LocalEngineUnavailable();
    final binding = _requireBinding();
    // Load the GGUF into a fresh, throwaway context and sample one token —
    // the T-L1 "make-or-break" proof that the native engine links + runs.
    final ctx = await binding.initContext(
      modelPath,
      nCtx: _contextTokens,
      nGpuLayers: 0,
    );
    final contextId = _contextIdOf(ctx);
    if (contextId <= 0) {
      throw LocalEngineUnavailable('Failed to load GGUF model: $modelPath');
    }
    try {
      final res = await binding.completion(contextId, prompt: '\n', nPredict: 1);
      return _textOf(res);
    } finally {
      await binding.releaseContext(contextId);
    }
  }

  @override
  Future<EngineReply> generateReply(
    List<AskMessage> messages, {
    required List<ToolSpec> tools,
  }) async {
    if (!await isAvailable()) throw const LocalEngineUnavailable();
    final path = modelPath;
    if (path == null || path.isEmpty) {
      throw const LocalEngineUnavailable(
          'No model is bound to this engine (modelPath is null).');
    }
    final binding = _requireBinding();
    final contextId = await _ensureContext(binding, path);

    // Render the conversation through the model's own chat template so the
    // prompt matches the GGUF's expected format (falls back to a plain join).
    final prompt = await _renderPrompt(binding, contextId, messages);
    final res = await binding.completion(
      contextId,
      prompt: prompt,
      // Bounded generation — NEVER -1 (unlimited). See [_defaultMaxOutputTokens]:
      // an unbounded budget on a small/looping model reads as a hang on-device.
      nPredict: _maxOutputTokens,
    );

    // T-L5b1 delivers the load + plain-text generation plumbing. Mapping the
    // advertised [tools] to a constrained grammar and parsing structured tool
    // calls back out of the completion is the on-device wiring (T-L5b2 / T-L5c)
    // — exercised on real hardware. Here a turn resolves to a final answer; the
    // bounded read-only loop in LocalAskAgent (T-L5c1) treats that correctly.
    return EngineReply.answer(_textOf(res));
  }

  /// Release the cached native context (call when the bound chat closes, or in
  /// the per-turn `finally` in chat_screen). Idempotent and host-safe (no-op
  /// until a context was actually loaded).
  Future<void> dispose() async {
    final contextId = _contextId;
    if (contextId == null) return;
    _contextId = null;
    final binding = _bindingFactory();
    if (binding != null) await binding.releaseContext(contextId);
  }

  Future<double> _ensureContext(FCllama binding, String path) async {
    final existing = _contextId;
    if (existing != null && existing > 0) return existing;
    final ctx = await binding.initContext(
      path,
      nCtx: _contextTokens,
      nGpuLayers: 0,
    );
    final contextId = _contextIdOf(ctx);
    if (contextId <= 0) {
      throw const LocalEngineUnavailable('Failed to load GGUF model.');
    }
    _contextId = contextId;
    return contextId;
  }

  Future<String> _renderPrompt(
    FCllama binding,
    double contextId,
    List<AskMessage> messages,
  ) async {
    try {
      final formatted = await binding.getFormattedChat(
        contextId,
        messages: messages.map(_toRoleContent).toList(),
      );
      if (formatted != null && formatted.isNotEmpty) return formatted;
    } catch (_) {
      // Fall through to the manual join if the template render is unavailable.
    }
    return messages
        .map((m) => '${_roleLabel(m.role)}: ${m.content}')
        .join('\n');
  }

  static RoleContent _toRoleContent(AskMessage m) =>
      RoleContent(role: _roleLabel(m.role), content: m.content);

  static String _roleLabel(AskRole role) {
    switch (role) {
      case AskRole.system:
        return 'system';
      case AskRole.user:
        return 'user';
      case AskRole.assistant:
        return 'assistant';
      case AskRole.tool:
        return 'tool';
    }
  }

  /// `fcllama.initContext` returns a map carrying the new context id under
  /// `"contextId"` (a `> 0` value means success). Tolerates int/double/string.
  static double _contextIdOf(Map<Object?, dynamic>? result) {
    if (result == null) return 0;
    final raw = result['contextId'] ?? result['context_id'];
    if (raw is num) return raw.toDouble();
    if (raw is String) return double.tryParse(raw) ?? 0;
    return 0;
  }

  /// `fcllama.completion` returns a map whose `"text"` key holds the generated
  /// text (with `"token"` carrying the most recent chunk). Empty on miss.
  static String _textOf(Map<Object?, dynamic>? result) {
    if (result == null) return '';
    final text = result['text'] ?? result['token'] ?? result['content'];
    return text?.toString() ?? '';
  }
}
