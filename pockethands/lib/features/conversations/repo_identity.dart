// Conversation → stable `repo_key` identity for the chat branch chip
// (GOCODE_NOTIFY_ENHANCEMENT PRD §2.5 / §5.3 / T-A7 follow-up).
//
// The chat app-bar [ChatBranchChip] reads/writes the PER-REPO
// `auto_push.default_branch` override keyed by a stable `repo_key`. That key
// MUST match the one the dev-machine CLI derives so both surfaces edit the same
// override row. The CLI computes it (TypeScript `tools/gocode-notify/src/repo_key.ts`)
// as:
//
//   repo_key = sha256( normalize(git remote get-url origin) )[:16]
//
// This module is the Dart mirror of that derivation. The app only knows a
// conversation's `selected_repository` (`owner/repo`) — not its full clone URL —
// so we reconstruct the canonical `host/owner/repo` form the CLI's `normalize()`
// produces (the SSH and HTTPS clone styles of one repo both normalise to it) and
// hash that. For the common case (a GitHub repo cloned via either URL style)
// this yields an IDENTICAL key to the CLI.
//
// Host mapping: the conversation row does not carry a git provider today
// (`AppConversation` only parses `selected_repository`), and the app's repo
// surfaces default to GitHub (`Repository.gitProvider` defaults to `'github'`).
// We therefore default to `github.com` and map the other well-known hosted
// providers; a self-hosted/enterprise host would derive a different key than its
// CLI (a follow-up could thread the real host through) — the chip degrades
// gracefully (it writes a per-repo override under its derived key) and never
// crashes.

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import '../projects/app_conversation.dart';
import '../projects/app_conversations_service.dart';
import 'new_chat/local_chat_title.dart';

/// A derived per-repo identity for a conversation, passed to [ChatBranchChip].
@immutable
class ChatRepoIdentity {
  const ChatRepoIdentity({
    required this.repoKey,
    required this.repoLabel,
    required this.repoFullName,
    required this.gitProvider,
  });

  /// 16-hex-char stable key (sha256 prefix of the normalised remote, §2.5).
  final String repoKey;

  /// Friendly `owner/repo` shown in per-repo lists.
  final String repoLabel;

  /// `owner/repo` used to scope `/git/branches/search`.
  final String repoFullName;

  /// Git provider name (e.g. `github`). Defaults to `github`.
  final String gitProvider;

  @override
  bool operator ==(Object other) =>
      other is ChatRepoIdentity &&
      other.repoKey == repoKey &&
      other.repoLabel == repoLabel &&
      other.repoFullName == repoFullName &&
      other.gitProvider == gitProvider;

  @override
  int get hashCode =>
      Object.hash(repoKey, repoLabel, repoFullName, gitProvider);

  @override
  String toString() => 'ChatRepoIdentity($repoLabel, $repoKey)';
}

/// Hosted-provider → canonical host. Unknown/blank providers fall back to
/// `github.com` (the app's default provider). Mirrors the host the CLI's
/// `git remote get-url origin` would report for the standard clone URL.
String hostForProvider(String? provider) {
  switch ((provider ?? '').trim().toLowerCase()) {
    case 'gitlab':
      return 'gitlab.com';
    case 'bitbucket':
      return 'bitbucket.org';
    case 'github':
    default:
      return 'github.com';
  }
}

/// Canonicalise a git remote URL to a scheme-/auth-/`.git`-free
/// `host/owner/repo` string so the SSH and HTTPS clone forms of one repo
/// normalise IDENTICALLY (PRD §2.5). Dart mirror of the CLI's
/// `normalizeRemoteUrl`. Returns `""` for empty input.
String normalizeRemoteUrl(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return '';

  // Strip any `scheme://` prefix (https, http, ssh, git, …).
  s = s.replaceFirst(RegExp(r'^[a-z][a-z0-9+.-]*://', caseSensitive: false), '');
  // Strip `user@` / `user:pass@` userinfo (the leading authority chunk).
  s = s.replaceFirst(RegExp(r'^[^@/]+@'), '');

  // If a ':' precedes any '/', it separates host from either an SCP path
  // (`host:owner/repo`) or a port (`host:22/owner/repo`). Canonicalise both to
  // `host/owner/repo`.
  final colon = s.indexOf(':');
  final slash = s.indexOf('/');
  if (colon != -1 && (slash == -1 || colon < slash)) {
    final host = s.substring(0, colon);
    var rest = s.substring(colon + 1);
    final port = RegExp(r'^(\d+)(/.*)?$').firstMatch(rest); // `22/owner/repo`
    if (port != null) rest = port.group(2) ?? '';
    rest = rest.replaceFirst(RegExp(r'^/+'), '');
    s = rest.isNotEmpty ? '$host/$rest' : host;
  }

  // Collapse duplicate slashes, drop trailing slash + `.git`, lowercase.
  s = s.replaceAll(RegExp(r'/{2,}'), '/').replaceAll(RegExp(r'/+$'), '');
  s = s.replaceFirst(RegExp(r'\.git$', caseSensitive: false), '');
  return s.toLowerCase();
}

/// The 16-hex-char repo key for a normalised remote URL (PRD §2.5).
String repoKeyFromNormalized(String normalized) {
  return sha256.convert(utf8.encode(normalized)).toString().substring(0, 16);
}

/// Derive the [ChatRepoIdentity] for a conversation from its
/// `selected_repository` (`owner/repo`) + optional git provider. Returns `null`
/// when there is no repository (the chip then falls back to the GLOBAL settings,
/// exactly as before this follow-up).
ChatRepoIdentity? deriveRepoIdentityFromSelected({
  required String? selectedRepository,
  String? gitProvider,
}) {
  final fullName = selectedRepository?.trim();
  if (fullName == null || fullName.isEmpty) return null;
  final provider =
      (gitProvider == null || gitProvider.trim().isEmpty) ? 'github' : gitProvider.trim();
  final host = hostForProvider(provider);
  final normalized = normalizeRemoteUrl('https://$host/$fullName');
  if (normalized.isEmpty) return null;
  return ChatRepoIdentity(
    repoKey: repoKeyFromNormalized(normalized),
    repoLabel: fullName,
    repoFullName: fullName,
    gitProvider: provider.toLowerCase(),
  );
}

/// Resolves a conversation's [ChatRepoIdentity] for the chat branch chip.
///
/// The OpenHands API has no "fetch one conversation by id" surface, so we
/// reuse the existing `/app-conversations/search` list (JWT-scoped to the
/// current user) and match the row by id, then derive the identity. Any
/// failure / no-match resolves to `null` so the chip falls back to global
/// settings rather than throwing. `autoDispose` + per-id family caches the
/// result for the life of the open chat.
final conversationRepoIdentityProvider =
    FutureProvider.autoDispose.family<ChatRepoIdentity?, String>(
  (ref, conversationId) async {
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(appConversationsServiceProvider);
    final cancelToken = CancelToken();
    ref.onDispose(cancelToken.cancel);
    final result = await service.search(
      baseUrl: baseUrl,
      cancelToken: cancelToken,
    );
    if (result is! AppConversationsOk) return null;
    AppConversation? match;
    for (final c in result.items) {
      if (c.id == conversationId) {
        match = c;
        break;
      }
    }
    if (match == null) return null;
    return deriveRepoIdentityFromSelected(
      selectedRepository: match.selectedRepository,
    );
  },
);

/// A short, human-friendly fallback label for a conversation whose real
/// server-side title we don't (yet) know — e.g. `"Conversation d2321"`. Mirrors
/// the home-recents formatting so the chat AppBar reads the same as the list
/// row the user tapped. Takes the first 5 id chars (UUIDs are opaque, so a
/// prefix is the most recognisable handle).
String fallbackConversationLabel(String conversationId) {
  final id = conversationId.trim();
  if (id.isEmpty) return 'Chat';
  final prefix = id.length <= 5 ? id : id.substring(0, 5);
  return 'Conversation $prefix';
}

/// Resolves the best display title for a conversation shown in the chat
/// AppBar.
///
/// Resolution order (best → worst):
///   1. The matched row's real server `title` — the authoritative title,
///      including the hidden server-side AI-generated one once it lands.
///   2. The instant client-side hint from [localChatTitleProvider] — a `<=5`-word
///      summary of the first message, shown immediately for a brand-new chat
///      so the AppBar isn't a generic `Conversation <hex5>` for the few seconds
///      before the server's AI title callback fires. Display-only; the server
///      title in (1) supersedes it automatically once present.
///   3. [fallbackConversationLabel] — generic `Conversation <hex5>`.
///
/// Reuses the same `/app-conversations/search` list as
/// [conversationRepoIdentityProvider] (no per-id fetch surface exists). Any
/// failure / no-match drops to (2) then (3) so the AppBar always shows
/// something recognisable and never the raw `"Chat <full-uuid>"`.
final conversationTitleProvider =
    FutureProvider.autoDispose.family<String, String>(
  (ref, conversationId) async {
    // The instant local hint (if any) — used whenever we don't have a real
    // server title yet. Watched so a hint set just after open re-resolves this.
    final localHint =
        ref.watch(localChatTitleProvider.select((m) => m[conversationId.trim()]));
    final fallback = localHint?.trim().isNotEmpty == true
        ? localHint!.trim()
        : fallbackConversationLabel(conversationId);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(appConversationsServiceProvider);
    final cancelToken = CancelToken();
    ref.onDispose(cancelToken.cancel);
    final result = await service.search(
      baseUrl: baseUrl,
      cancelToken: cancelToken,
    );
    if (result is! AppConversationsOk) return fallback;
    for (final c in result.items) {
      if (c.id == conversationId) {
        final t = c.title.trim();
        // Generic server placeholder → prefer the instant local hint (or the
        // generic fallback) until the real AI title lands.
        if (t.isEmpty || t == 'Untitled chat') return fallback;
        return t;
      }
    }
    return fallback;
  },
);
