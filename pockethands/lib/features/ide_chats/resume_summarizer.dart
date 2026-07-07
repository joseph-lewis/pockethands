// resume_summarizer.dart — automatic, offline-capable condensation of a long
// imported transcript for "Continue in GoCode".
//
// When a resumed IDE transcript is too big to inline verbatim as first-send
// context ([resumeNeedsSummary] in resume_seed.dart), we summarize the EARLIER
// portion (everything before the most-recent N messages, which are kept
// verbatim) so the model still has the gist without blowing its context window.
//
// OFFLINE-FIRST: summarization runs through a [LocalInferenceEngine] — the SAME
// on-device GGUF engine the local ASK lane uses — so it works with no network
// (offline / local-LLM mode) AND online (a local model, when present, is used
// regardless of which lane the chat itself runs on). When no on-device engine
// is available (or it fails / times out), the caller falls back to the
// recent-slice-only context (graceful degrade) — never a crash, never a hang.
//
// This is deliberately a thin one-shot wrapper over `engine.generateReply` with
// NO tools (a plain summarize turn), bounded by a hard timeout, so it's fully
// unit-testable with a scripted engine.

import 'dart:async';

import '../local_models/local_inference_engine.dart';
import 'ide_chats_service.dart' show IdeChatMessage;

/// Hard wall-clock cap for one summarize turn. Summaries are best-effort: if the
/// on-device model can't condense the earlier transcript within this window we
/// degrade to the recent-slice-only context rather than make the user wait.
const Duration kResumeSummaryTimeout = Duration(seconds: 60);

/// Target length hint for the summary (chars). Kept small so the summary plus
/// the verbatim recent slice comfortably fits the context budget.
const int kResumeSummaryTargetChars = 1500;

/// Summarize the [earlier] portion of an imported transcript into a short
/// background brief, using an on-device [engine]. Returns the trimmed summary,
/// or null when summarization isn't possible (engine unavailable / empty input /
/// timeout / error) so the caller can fall back to the recent-slice context.
///
/// Pure with respect to the network — it only touches [engine]. Never throws:
/// every failure path returns null.
Future<String?> summarizeEarlierTranscript({
  required LocalInferenceEngine engine,
  required List<IdeChatMessage> earlier,
  Duration timeout = kResumeSummaryTimeout,
  int targetChars = kResumeSummaryTargetChars,
}) async {
  final nonEmpty =
      earlier.where((m) => m.content.trim().isNotEmpty).toList(growable: false);
  if (nonEmpty.isEmpty) return null;

  try {
    if (!await engine.isAvailable()) return null;
  } catch (_) {
    return null;
  }

  final transcript = _render(nonEmpty);
  final messages = <AskMessage>[
    AskMessage.system(
      'You condense a coding-assistant conversation into a brief that another '
      'assistant will read to continue the work. Capture the goal, key '
      'decisions, files/areas touched, and any open threads. Be factual and '
      'terse — no preamble, no questions, ~$targetChars characters max. Output '
      'only the brief.',
    ),
    AskMessage.user(
      'Summarize the earlier part of this conversation:\n\n$transcript',
    ),
  ];

  try {
    final reply = await engine
        .generateReply(messages, tools: const <ToolSpec>[])
        .timeout(timeout);
    final summary = reply.content.trim();
    if (summary.isEmpty) return null;
    // Hard-cap the summary itself in case the model over-ran the hint.
    if (summary.length > targetChars * 2) {
      return summary.substring(0, targetChars * 2).trim();
    }
    return summary;
  } on TimeoutException {
    return null;
  } catch (_) {
    return null;
  }
}

String _render(List<IdeChatMessage> messages) {
  final buf = StringBuffer();
  for (final m in messages) {
    final content = m.content.trim();
    if (content.isEmpty) continue;
    buf
      ..writeln('${_roleTag(m.role)}: $content')
      ..writeln();
  }
  return buf.toString().trim();
}

String _roleTag(String role) {
  switch (role) {
    case 'user':
      return 'User';
    case 'assistant':
      return 'Assistant';
    case 'system':
      return 'System';
    case 'tool':
      return 'Tool';
    default:
      return role;
  }
}
