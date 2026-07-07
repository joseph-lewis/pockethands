// Tests for resume_summarizer.dart — the offline-capable condensation of a long
// imported transcript. Drives a scripted [LocalInferenceEngine] so the summary
// path, the unavailable-engine degrade, the timeout degrade, and the
// empty-input degrade are all deterministic (no native binding).

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/ide_chats/ide_chats_service.dart'
    show IdeChatMessage;
import 'package:pockethands/features/ide_chats/resume_summarizer.dart';
import 'package:pockethands/features/local_models/local_inference_engine.dart';
import 'package:pockethands/features/local_models/model_catalog.dart';

IdeChatMessage _m(String role, String content) =>
    IdeChatMessage(role: role, content: content);

/// Scripted engine: configurable availability + one reply (or a hang).
class _SummEngine implements LocalInferenceEngine {
  _SummEngine({this.available = true, this.reply, this.hang = false});

  final bool available;
  final EngineReply? reply;
  final bool hang;

  List<AskMessage>? lastMessages;
  List<ToolSpec>? lastTools;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<String> loadAndSampleOne(String modelPath) async => 'x';

  @override
  ModelToolSupport get modelToolSupport => ModelToolSupport.full;

  @override
  Future<EngineReply> generateReply(
    List<AskMessage> messages, {
    required List<ToolSpec> tools,
  }) async {
    lastMessages = messages;
    lastTools = tools;
    if (hang) {
      await Future<void>.delayed(const Duration(seconds: 10));
    }
    return reply ?? const EngineReply.answer('summary');
  }
}

void main() {
  final earlier = [
    for (var i = 0; i < 8; i++) _m('user', 'message $i'),
  ];

  test('returns the engine summary and advertises NO tools', () async {
    final engine = _SummEngine(
      reply: const EngineReply.answer('Refactored auth; fixed null deref.'),
    );
    final summary = await summarizeEarlierTranscript(
      engine: engine,
      earlier: earlier,
    );
    expect(summary, 'Refactored auth; fixed null deref.');
    // A summarize turn must not enable tools (it's a plain completion).
    expect(engine.lastTools, isEmpty);
    // The transcript is fed as the user turn.
    expect(engine.lastMessages!.last.content, contains('message 0'));
  });

  test('null when the engine is unavailable (graceful degrade)', () async {
    final engine = _SummEngine(available: false);
    expect(
      await summarizeEarlierTranscript(engine: engine, earlier: earlier),
      isNull,
    );
  });

  test('null for empty input', () async {
    final engine = _SummEngine();
    expect(
      await summarizeEarlierTranscript(engine: engine, earlier: const []),
      isNull,
    );
  });

  test('null when the engine returns an empty summary', () async {
    final engine = _SummEngine(reply: const EngineReply.answer('   '));
    expect(
      await summarizeEarlierTranscript(engine: engine, earlier: earlier),
      isNull,
    );
  });

  test('null on timeout (does not hang the caller)', () async {
    final engine = _SummEngine(hang: true);
    final summary = await summarizeEarlierTranscript(
      engine: engine,
      earlier: earlier,
      timeout: const Duration(milliseconds: 50),
    );
    expect(summary, isNull);
  });

  test('caps an over-long summary to ~2x the target', () async {
    final engine = _SummEngine(
      reply: EngineReply.answer('z' * 10000),
    );
    final summary = await summarizeEarlierTranscript(
      engine: engine,
      earlier: earlier,
      targetChars: 100,
    );
    expect(summary, isNotNull);
    expect(summary!.length, lessThanOrEqualTo(200));
  });
}
