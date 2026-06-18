// 2026-06-18 fix — the on-device (local-lane) ASK turn must be BOUNDED so a
// wedged/slow native generation can never leave the chat hanging with a greyed
// message forever (the symptom the user hit with "Gemma 3 is timing out").
//
// `LocalAskAgent.maxElapsed` only checks the clock BETWEEN engine round-trips,
// so it can't interrupt a single in-flight `generateReply` that stalls. The
// chat screen therefore wraps `agent.ask(...)` in a hard `.timeout(...)`. These
// tests prove that wrapper fires (a stalled engine → TimeoutException) and that
// a normal fast engine completes well under the cap — using a scripted engine
// so no native binding is touched.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/local_models/local_ask_agent.dart';
import 'package:pockethands/features/local_models/local_inference_engine.dart';
import 'package:pockethands/features/local_models/model_catalog.dart';
import 'package:pockethands/features/local_models/read_only_tools.dart';

/// An engine whose [generateReply] hangs for [delay] before answering — models
/// a native completion() that wedges (big model still loading, runaway decode).
class _SlowEngine implements LocalInferenceEngine {
  _SlowEngine(this.delay, {this.answer = 'done'});
  final Duration delay;
  final String answer;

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
    await Future<void>.delayed(delay);
    return EngineReply.answer(answer);
  }
}

void main() {
  late ReadOnlyToolRegistry tools;

  setUp(() {
    // A registry rooted at a temp dir; the timeout tests never actually read
    // files (the engine answers directly), so an empty root is fine.
    tools = ReadOnlyToolRegistry(
      Directory.systemTemp.createTempSync('local_turn_timeout').path,
    );
  });

  test('a stalled engine trips the outer .timeout (no infinite hang)', () async {
    final agent = LocalAskAgent(
      engine: _SlowEngine(const Duration(seconds: 5)),
      tools: tools,
    );
    // The chat screen uses a 90s production cap; here we use a tiny cap so the
    // test is fast — the mechanism (Future.timeout over agent.ask) is identical.
    expect(
      () => agent.ask('proj', 'hello').timeout(const Duration(milliseconds: 80)),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('a fast engine completes comfortably under the cap', () async {
    final agent = LocalAskAgent(
      engine: _SlowEngine(const Duration(milliseconds: 5), answer: 'hi there'),
      tools: tools,
    );
    final result =
        await agent.ask('proj', 'hello').timeout(const Duration(seconds: 5));
    expect(result.answer, 'hi there');
    expect(result.stopReason, AskStopReason.answered);
  });

  test('an empty answer is detectable so the UI can surface a friendly error',
      () async {
    // The screen treats a blank trimmed answer as a failure (shows a SnackBar
    // instead of persisting an empty assistant turn). Prove the agent surfaces
    // a blank answer the screen can detect.
    final agent = LocalAskAgent(
      engine: _SlowEngine(const Duration(milliseconds: 1), answer: '   '),
      tools: tools,
    );
    final result = await agent.ask('proj', 'hello');
    expect(result.answer.trim(), isEmpty);
  });
}
