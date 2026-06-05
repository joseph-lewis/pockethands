// Offline-Ask T-L1 — interface-level guards for the on-device engine.
// The native llama.cpp binding is a separate device-build task; until then
// the default engine is unavailable and the local lane is never offered.
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/local_models/local_inference_engine.dart';

void main() {
  group('UnavailableLocalInferenceEngine', () {
    const engine = UnavailableLocalInferenceEngine();

    test('reports unavailable so the gate keeps the server flow', () async {
      expect(await engine.isAvailable(), isFalse);
    });

    test('loadAndSampleOne throws LocalEngineUnavailable', () async {
      expect(
        () => engine.loadAndSampleOne('/models/x.gguf'),
        throwsA(isA<LocalEngineUnavailable>()),
      );
    });
  });

  test('InferenceToken carries text + isLast', () {
    const t = InferenceToken('hi', isLast: true);
    expect(t.text, 'hi');
    expect(t.isLast, isTrue);
    expect(const InferenceToken('x').isLast, isFalse);
  });
}
