// Offline-Ask PRD §4.3 — hybrid routing, decided per-chat by the selected
// profile's kind. This is the pure-Dart routing CORE of T-L5:
//
//   - [resolveChatLane] decides server-vs-local from the chat's selected
//     profile + the global `localModelEnabled` capability gate. It is a
//     total, side-effect-free function so it can be unit-tested exhaustively.
//   - [applyProfileSelection] is the side-effecting wrapper: when a chat's
//     selected model is LOCAL, it disposes any server session/sandbox boot
//     that began for that chat (PRD §4.3 "dispose any server session that
//     began booting for THIS chat") via an injected [ServerSessionDisposer].
//
// SAFETY / SCOPE: this file does NOT touch the server flow. A chat that
// resolves to [ChatLane.server] is left entirely to the existing code path
// (byte-for-byte unchanged, PRD §6.3). The disposer is an interface so the
// concrete sandbox-warmup teardown lives behind the existing controller and
// is mocked in tests.
//
// The actual on-device inference engine (the native llama.cpp binding, T-L1)
// and the ASK agent loop (T-L4) are wired into [ChatLane.local] in later,
// device-build tasks. This task delivers only the routing decision + the
// server-session disposal hook.

import '../conversations/profiles_service.dart';

/// Which execution lane a chat runs in.
enum ChatLane {
  /// Existing flow — server Docker sandbox + streaming. Unchanged.
  server,

  /// On-device read-only ASK lane (Offline-Ask). Bypasses the server sandbox.
  local,
}

/// Decide a chat's lane from its selected [profile].
///
/// Rules (PRD §4.3, §6.3):
/// 1. When the feature is off (`localModelEnabled == false`) the answer is
///    ALWAYS [ChatLane.server] — the app is byte-for-byte the current build.
/// 2. A `null` profile (none selected yet / still loading) is server.
/// 3. Otherwise the profile's [ProfileKind] drives it: `local` → local,
///    `server` → server.
ChatLane resolveChatLane(
  LlmProfile? profile, {
  required bool localModelEnabled,
}) {
  if (!localModelEnabled) return ChatLane.server;
  if (profile == null) return ChatLane.server;
  return profile.kind == ProfileKind.local
      ? ChatLane.local
      : ChatLane.server;
}

/// Tears down a server session/sandbox boot that began for a conversation.
///
/// Implemented in the conversations layer over the existing sandbox-warmup
/// controller (its cancel path); abstracted here so the routing decision can
/// be tested without spinning a real sandbox and so this file stays free of
/// any server-flow coupling.
abstract class ServerSessionDisposer {
  /// Cancel/dispose any in-flight server session boot for [conversationId].
  /// Must be idempotent and safe to call when no boot is in flight (no-op).
  Future<void> disposeServerSession(String conversationId);
}

/// Apply a (possibly new) model selection to a chat and return its resolved
/// lane. If the selection routes the chat to [ChatLane.local], dispose any
/// server session boot for that chat first (PRD §4.3) so a Docker sandbox is
/// never leaked when a chat becomes local. Server selections never touch the
/// local lane and never dispose anything.
Future<ChatLane> applyProfileSelection({
  required String conversationId,
  required LlmProfile? profile,
  required bool localModelEnabled,
  required ServerSessionDisposer disposer,
}) async {
  final lane = resolveChatLane(profile, localModelEnabled: localModelEnabled);
  if (lane == ChatLane.local) {
    await disposer.disposeServerSession(conversationId);
  }
  return lane;
}
