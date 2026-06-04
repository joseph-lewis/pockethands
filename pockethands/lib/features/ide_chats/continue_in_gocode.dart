// Continue-in-GoCode — promote an imported (read-only) IDE chat into a REAL,
// live GoCode conversation seeded with the transcript as context.
//
// WHY THIS IS A "NEW SEEDED CHAT", NOT A "RESUME" (read this — it's a
// deliberate architecture decision documented in FUTURE_PRD_IDE_CHAT_LINK.md):
// a synced IDE chat is JUST transcript text on the server — there is no live
// Cursor/Claude/OpenCode sandbox to "wake up", and even if there were, a
// server-side OpenHands agent has none of the original IDE's local state (open
// files, the IDE's own model + tool state). So the honest, feasible thing is to
// start a FRESH GoCode conversation (its own live sandbox: full composer, voice,
// image, typing-while-warming) whose FIRST message carries the prior IDE
// transcript as context, so the new agent can "pick up where you left off".
//
// IMPLEMENTATION: zero new server endpoints. We reuse the existing, already-
// deployed new-chat flow (repo pick -> background warmup -> seeded first
// message). The transcript seed is handed to NewChatScreen via
// [pendingIdeSeedProvider] (a transient one-shot) rather than a query param,
// because a transcript can be large.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ide_chats_service.dart';

/// A staged transcript seed for the "Continue in GoCode" flow, TIED to the repo
/// the user picked. NewChatScreen only consumes the seed when its own
/// `fullName` matches [repoFullName] — so a seed staged for `octocat/a` can
/// never prefill a NewChatScreen for `octocat/b` (Sentinel x834gdg0/hac7wwbx:
/// "could be consumed by the wrong NewChatScreen"). The match makes the
/// one-shot self-targeting instead of "whoever opens next wins".
@immutable
class PendingIdeSeed {
  const PendingIdeSeed({required this.repoFullName, required this.seed});

  /// `owner/repo` the seed was staged for — must equal the consuming
  /// NewChatScreen's `fullName` for the seed to apply.
  final String repoFullName;

  /// The transcript seed message to prefill.
  final String seed;
}

/// One-shot holder for the transcript seed the "Continue in GoCode" flow stages
/// for the NEXT [NewChatScreen] open. NewChatScreen consumes it in `initState`
/// (only when the repo matches) and immediately clears it. Kept tiny +
/// transient on purpose — NOT persisted; survives only the hop from the
/// IDE-chat screen to the new-chat screen.
final pendingIdeSeedProvider = StateProvider<PendingIdeSeed?>((ref) => null);

/// Soft cap on how much transcript we inline into the seed message. A very long
/// IDE session would otherwise blow the first-message size and the sandbox
/// context window; we keep the most RECENT exchange (the tail is where "where I
/// left off" lives) and prefix a clear note when we truncate.
const int kIdeSeedMaxChars = 12000;

/// Build the seed first-message for a promoted IDE chat. Frames it explicitly as
/// imported context (never as a literal resume) and renders the transcript as a
/// readable role-tagged block. Truncates from the FRONT (keeps the latest
/// messages) when over [kIdeSeedMaxChars], noting the elision.
///
/// [sourceLabel] is the friendly IDE name ("Cursor" / "Claude" / "OpenCode").
String buildIdeSeedMessage({
  required String sourceLabel,
  required List<IdeChatMessage> messages,
  String? title,
}) {
  final header = StringBuffer()
    ..writeln(
      'I want to continue a coding conversation I started in $sourceLabel on '
      'my computer. Here is the prior transcript for context — please pick up '
      'where it left off.',
    );
  if (title != null && title.trim().isNotEmpty) {
    header.writeln('\nOriginal title: ${title.trim()}');
  }
  header.writeln('\n--- Imported transcript ($sourceLabel) ---');

  final body = StringBuffer();
  for (final m in messages) {
    final who = _roleTag(m.role);
    final content = m.content.trim();
    if (content.isEmpty) continue;
    body.writeln('\n**$who:**');
    body.writeln(content);
  }

  var bodyText = body.toString();
  var truncated = false;
  if (bodyText.length > kIdeSeedMaxChars) {
    // Keep the TAIL (latest exchange) — that's the resume point.
    bodyText = bodyText.substring(bodyText.length - kIdeSeedMaxChars);
    truncated = true;
  }

  final out = StringBuffer(header.toString());
  if (truncated) {
    out.writeln('\n_[earlier messages omitted for length]_');
  }
  out.write(bodyText);
  out.writeln('\n--- End of imported transcript ---');
  return out.toString().trim();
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
