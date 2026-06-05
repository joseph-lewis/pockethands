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

/// One generated token (or chunk) streamed out of the engine.
class InferenceToken {
  const InferenceToken(this.text, {this.isLast = false});
  final String text;
  final bool isLast;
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
}
