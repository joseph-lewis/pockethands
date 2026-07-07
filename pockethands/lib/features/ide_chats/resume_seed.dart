// resume_seed.dart — the data + budgeting core for "Continue in GoCode".
//
// WHY THIS REPLACES THE OLD "dump-the-transcript-into-the-composer" FLOW
// (user ask 2026-06-18): tapping "Continue in GoCode" used to open a fresh chat
// with the ENTIRE imported transcript pre-filled into the composer prompt field.
// The user (rightly) said that's wrong — a resumed chat should look like a
// normal existing chat: the prior transcript shown as scrollable history
// bubbles, and an EMPTY composer for whatever they want to ask next. The model
// still needs the transcript as context, but the user shouldn't have to see (or
// send) it as their "first message".
//
// THE TWO HALVES OF A SEED:
//   1. [displayMessages] — the transcript rendered as read-only history bubbles
//      at the top of the chat (so the user can scroll back/forth exactly like an
//      existing conversation). Display-only; never re-sent as bubbles.
//   2. [contextText] — what we actually hand the model as hidden context on the
//      user's FIRST send. Built by [buildResumeContext]: the FULL transcript
//      when it fits a char budget, else the most-recent exchanges (+ optionally
//      a one-line summary the caller injects) so we don't blow the context
//      window — the same "keep the last N turns" pattern Cursor / Claude Code
//      use. This works identically online (server lane) and offline (local-LLM
//      lane), because it's pure string assembly with no network dependency.
//
// THE SEED IS STAGED PER NEW-CONVERSATION-ID (see [resumeSeedProvider]) so it is
// impossible to leak a seed into the wrong chat — the key is the freshly minted
// conversation uuid, not a shared one-shot.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ide_chats_service.dart' show IdeChatMessage;

/// Soft char budget for the transcript we INLINE as hidden context on the first
/// send. Under this, the whole transcript goes verbatim; over it, we keep the
/// most-recent slice (the resume point) and let the caller prepend a summary.
/// 12k chars ≈ the old [kIdeSeedMaxChars] so behaviour is familiar; it's a
/// conservative fraction of a small-model context window.
const int kResumeContextMaxChars = 12000;

/// How many of the most-recent transcript messages to keep verbatim when the
/// transcript is over [kResumeContextMaxChars] and we fall back to a recent
/// slice + summary. Mirrors the "last N turns" heuristic of desktop IDE agents.
const int kResumeRecentMessages = 10;

/// Zero-width-space framed sentinels wrapping the hidden resume context inside
/// the FIRST user message sent to the model. The model reads the context, but
/// the chat UI strips everything between these markers (and the user's typed
/// question that follows) so the echoed first message renders as JUST what the
/// user typed — never the giant transcript again (the transcript is already
/// shown as read-only history above). Zero-width so they're invisible even if a
/// stray render ever leaked them.
const String kResumeContextOpen = '\u200b[resume-context]\u200b';
const String kResumeContextClose = '\u200b[/resume-context]\u200b';

/// Wrap [context] in the resume-context sentinels and prepend it to [userText],
/// producing the text actually SENT to the model on the first resumed turn.
/// Returns [userText] unchanged when there's no context.
String wrapResumeContextForSend(String context, String userText) {
  final ctx = context.trim();
  if (ctx.isEmpty) return userText;
  return '$kResumeContextOpen\n$ctx\n$kResumeContextClose\n\n$userText';
}

/// Strip a resume-context block (if present) from a message body so the chat UI
/// shows only the user's actual text. No-op for any message without the
/// sentinels (every ordinary message), so it's safe to run on every user
/// bubble. Tolerant of leading whitespace before the open marker.
String stripResumeContext(String text) {
  final open = text.indexOf(kResumeContextOpen);
  if (open == -1) return text;
  final closeStart = text.indexOf(kResumeContextClose, open);
  if (closeStart == -1) return text;
  final afterClose = closeStart + kResumeContextClose.length;
  final before = text.substring(0, open);
  final after = text.substring(afterClose);
  return '$before$after'.trim();
}

/// A staged "resume" seed for a brand-new chat promoted from a read-only IDE
/// transcript. Carries BOTH the display history (read-only bubbles) and the raw
/// messages used to build the hidden first-send context.
@immutable
class ResumeSeed {
  const ResumeSeed({
    required this.sourceLabel,
    required this.messages,
    this.title,
  });

  /// Friendly origin IDE ("Cursor" / "Claude" / "OpenCode" / "your IDE").
  final String sourceLabel;

  /// The imported transcript, oldest-first. Used for BOTH the display bubbles
  /// and the hidden context.
  final List<IdeChatMessage> messages;

  /// Original IDE chat title, when known (shown on the resume divider).
  final String? title;

  /// True when there's nothing to resume (defensive — callers should not stage
  /// an empty seed, but the consumer treats empty as "no seed").
  bool get isEmpty =>
      messages.every((m) => m.content.trim().isEmpty);
}

/// One-shot, per-conversation holder for the [ResumeSeed]. Keyed by the NEW
/// conversation's uuid so a seed staged for chat A can never surface in chat B.
/// ChatScreen reads it on open and keeps it for the lifetime of the screen
/// (display history persists across re-polls); it's cleared from the provider
/// once consumed so navigating away + back doesn't re-stage stale history.
final resumeSeedProvider =
    StateProvider.family<ResumeSeed?, String>((ref, conversationId) => null);

/// Build the hidden first-send CONTEXT string for a resumed chat.
///
/// Strategy (kept deliberately simple + offline-safe — pure string work):
///   - If the full role-tagged transcript fits [maxChars], send it verbatim.
///   - Otherwise keep the most-recent [recentMessages] messages verbatim and,
///     when [summary] is provided (an LLM condensation of the earlier part),
///     prepend it so the model still has the gist of what was elided. When no
///     summary is available we just note the elision (graceful degrade).
///
/// The output is framed as imported context (never a literal "resume") and is
/// what the model receives — NOT what the user sees (the user already sees the
/// transcript as history bubbles). Returns an empty string for an empty seed.
String buildResumeContext({
  required String sourceLabel,
  required List<IdeChatMessage> messages,
  String? title,
  String? summary,
  int maxChars = kResumeContextMaxChars,
  int recentMessages = kResumeRecentMessages,
}) {
  final nonEmpty =
      messages.where((m) => m.content.trim().isNotEmpty).toList(growable: false);
  if (nonEmpty.isEmpty) return '';

  final header = StringBuffer()
    ..writeln(
      'For context: I started this conversation in $sourceLabel on my computer. '
      'The prior transcript is shown above as history. Use it as background — '
      'I will tell you what I want next.',
    );
  if (title != null && title.trim().isNotEmpty) {
    header.writeln('\nOriginal title: ${title.trim()}');
  }

  // Render the FULL transcript first; if it fits, that's the context.
  final full = _renderTranscript(nonEmpty);
  final fullOut = '${header.toString()}\n'
      '--- Imported transcript ($sourceLabel) ---\n'
      '$full\n'
      '--- End of imported transcript ---';
  if (fullOut.length <= maxChars) return fullOut.trim();

  // Too big — keep the most-recent slice (the resume point) + optional summary.
  final recent = nonEmpty.length > recentMessages
      ? nonEmpty.sublist(nonEmpty.length - recentMessages)
      : nonEmpty;
  final recentRendered = _renderTranscript(recent);

  final out = StringBuffer(header.toString())..writeln();
  if (summary != null && summary.trim().isNotEmpty) {
    out
      ..writeln('--- Summary of earlier conversation ($sourceLabel) ---')
      ..writeln(summary.trim())
      ..writeln('--- End summary ---');
  } else {
    out.writeln('_[Earlier messages omitted for length.]_');
  }
  out
    ..writeln('\n--- Most recent messages ($sourceLabel) ---')
    ..writeln(recentRendered)
    ..writeln('--- End of imported transcript ---');

  var result = out.toString().trim();
  // Final hard cap (a single huge recent message could still overflow): keep
  // the TAIL, since that's the resume point.
  if (result.length > maxChars) {
    result = result.substring(result.length - maxChars);
  }
  return result;
}

/// True when the transcript is too large to inline verbatim and therefore wants
/// a summary of the earlier part. Lets the caller decide whether to spend an LLM
/// call (server or local) on summarization before building the final context.
bool resumeNeedsSummary({
  required String sourceLabel,
  required List<IdeChatMessage> messages,
  String? title,
  int maxChars = kResumeContextMaxChars,
}) {
  final probe = buildResumeContext(
    sourceLabel: sourceLabel,
    messages: messages,
    title: title,
    maxChars: maxChars,
  );
  // buildResumeContext returns the verbatim transcript ONLY when it fit; when
  // it didn't fit it returns the "[Earlier messages omitted…]" form. Detect the
  // latter by re-checking the verbatim length directly so the signal is exact.
  if (probe.isEmpty) return false;
  final nonEmpty =
      messages.where((m) => m.content.trim().isNotEmpty).toList(growable: false);
  if (nonEmpty.length <= kResumeRecentMessages) return false;
  final full = _renderTranscript(nonEmpty);
  return full.length > maxChars;
}

/// The messages whose earlier portion should be summarized (everything BEFORE
/// the most-recent [recentMessages] kept verbatim). Empty when nothing needs
/// summarizing. The caller feeds these to an LLM to produce the [summary] arg.
List<IdeChatMessage> resumeEarlierMessages({
  required List<IdeChatMessage> messages,
  int recentMessages = kResumeRecentMessages,
}) {
  final nonEmpty =
      messages.where((m) => m.content.trim().isNotEmpty).toList(growable: false);
  if (nonEmpty.length <= recentMessages) return const <IdeChatMessage>[];
  return nonEmpty.sublist(0, nonEmpty.length - recentMessages);
}

String _renderTranscript(List<IdeChatMessage> messages) {
  final body = StringBuffer();
  for (final m in messages) {
    final content = m.content.trim();
    if (content.isEmpty) continue;
    body
      ..writeln('\n**${_roleTag(m.role)}:**')
      ..writeln(content);
  }
  return body.toString().trim();
}

String _roleTag(String role) {
  switch (role) {
    case 'user':
      return 'Me';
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
