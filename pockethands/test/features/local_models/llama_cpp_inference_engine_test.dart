// Offline-Ask T-L5b1 — host-side contract tests for the concrete
// `LlamaCppInferenceEngine`. These exercise ONLY the Dart gate/guard logic:
// every assertion runs through the `localModelEnabled` + supported-platform +
// binding gate so the native `fcllama` library is never dlopen'd on the host
// test VM. The actual on-device GGUF load + single-token smoke is the device
// sub-step (T-L5b2, real hardware, PRD §6.9) and is NOT exercised here.
import 'package:flutter_test/flutter_test.dart';
import 'package:fcllama/fllama.dart';
import 'package:pockethands/features/local_models/llama_cpp_inference_engine.dart';
import 'package:pockethands/features/local_models/local_inference_engine.dart';

void main() {
  group('LlamaCppInferenceEngine availability gate', () {
    test('default (localModelEnabled OFF) is unavailable — server flow stays',
        () async {
      final engine = LlamaCppInferenceEngine();
      expect(await engine.isAvailable(), isFalse);
    });

    test('enabled but unsupported platform is unavailable', () async {
      final engine = LlamaCppInferenceEngine(
        localModelEnabled: true,
        isSupportedPlatform: () => false,
      );
      expect(await engine.isAvailable(), isFalse);
    });

    test('enabled + supported but no binding is unavailable', () async {
      final engine = LlamaCppInferenceEngine(
        localModelEnabled: true,
        isSupportedPlatform: () => true,
        bindingFactory: () => null,
      );
      expect(await engine.isAvailable(), isFalse);
    });

    test('enabled + supported + binding present resolves available', () async {
      // `FCllama.instance()` is a pure singleton accessor (no native call), so
      // composing the gate to "available" stays host-safe — we assert the
      // boolean only and never invoke a generation method.
      final engine = LlamaCppInferenceEngine(
        localModelEnabled: true,
        isSupportedPlatform: () => true,
        bindingFactory: FCllama.instance,
      );
      expect(await engine.isAvailable(), isTrue);
    });
  });

  group('LlamaCppInferenceEngine guards (no native dlopen)', () {
    test('loadAndSampleOne throws LocalEngineUnavailable when unavailable',
        () async {
      final engine = LlamaCppInferenceEngine();
      expect(
        () => engine.loadAndSampleOne('/models/x.gguf'),
        throwsA(isA<LocalEngineUnavailable>()),
      );
    });

    test('generateReply throws LocalEngineUnavailable when unavailable',
        () async {
      final engine = LlamaCppInferenceEngine();
      expect(
        () => engine.generateReply(
          const [AskMessage.user('hi')],
          tools: const [],
        ),
        throwsA(isA<LocalEngineUnavailable>()),
      );
    });

    test('generateReply refuses when available but no model is bound', () async {
      // Gate composed to available, but modelPath is null — the engine throws
      // BEFORE touching the binding, so still no native call on the host.
      final engine = LlamaCppInferenceEngine(
        localModelEnabled: true,
        isSupportedPlatform: () => true,
        bindingFactory: FCllama.instance,
      );
      expect(
        () => engine.generateReply(
          const [AskMessage.user('hi')],
          tools: const [],
        ),
        throwsA(isA<LocalEngineUnavailable>()),
      );
    });

    test('dispose is a host-safe no-op before any context is loaded', () async {
      final engine = LlamaCppInferenceEngine();
      await expectLater(engine.dispose(), completes);
    });

    test('implements the LocalInferenceEngine contract', () {
      expect(LlamaCppInferenceEngine(), isA<LocalInferenceEngine>());
    });
  });
}
