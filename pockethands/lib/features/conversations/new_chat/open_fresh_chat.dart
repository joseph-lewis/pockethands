// openFreshChat — start a brand-new GoCode conversation and jump STRAIGHT to the
// live ChatScreen, with the sandbox warming in the background. NO intermediate
// "Start new chat" launcher page.
//
// WHY THIS EXISTS (UX ask 2026-06-17): tapping a project (or "Continue in
// GoCode") used to land on `NewChatScreen` — a transient launcher with a branch
// chip + first-message box + "Open chat" button. The user wanted that middle-man
// page gone: tapping a project should drop you directly into the real chat where
// the full composer (voice, photos, docs, send) already lives. The launcher's
// only real job was (a) resolve the default branch and (b) start the optimistic
// warmup before navigating — both of which we do here without a visible page.
//
// HOW IT KEEPS PARITY WITH THE LAUNCHER:
//   - Pre-mints the conversation id client-side (server honours a supplied id).
//   - Kicks the SAME [SandboxWarmupController] the launcher used, so the chat's
//     warming pill + first-send-hold + retry all work unchanged.
//   - Branch: passes [branch] (null => the repo DEFAULT branch, i.e. "main" for
//     GoCode). We deliberately DON'T block on resolving a branch list — the
//     server clones the default when none is given, which is exactly the ask.
//   - Optional [seedComposerText]: pre-fills the new chat's composer (EDITABLE,
//     not auto-sent) by writing it to the composer draft store under the new
//     id's key BEFORE navigating. ChatScreen's existing post-frame draft-load
//     then shows it in the composer, so the user can edit / add voice+photos
//     before sending. Used by "Continue in GoCode" to carry the imported IDE
//     transcript as the first message.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/cache/app_database.dart';
import '../../ide_chats/resume_seed.dart';
import '../../local_models/local_model_enabled_provider.dart';
import '../chat_screen.dart';
import '../composer_draft_store.dart';
import '../last_used_model_store.dart';
import 'new_chat_screen.dart' show NewChatHandoff;
import 'sandbox_warmup_controller.dart';

/// Open a fresh chat against [fullName] on [gitProvider] and navigate straight
/// to [ChatScreen] (no launcher page). Returns the pre-minted conversation id.
///
/// [ref] must be a Riverpod ref with access to the providers (a ConsumerState's
/// `ref` works). [router] is captured by the caller BEFORE any await so we never
/// touch a stale BuildContext across an async gap.
///
/// [branch] null/empty => the repo default branch (server picks it). [autoSend]
/// true makes ChatScreen flush [seedComposerText] as the first message once the
/// sandbox is READY (used for the "type a first message then tap a project"
/// path); false (default) seeds the composer EDITABLE so the user can add
/// voice/photos/docs and review before sending (used by Continue-in-GoCode).
Future<String> openFreshChat({
  required WidgetRef ref,
  required GoRouter router,
  required String fullName,
  required String gitProvider,
  String? branch,
  String? seedComposerText,
  ResumeSeed? resumeSeed,
  bool autoSend = false,
}) async {
  final conversationId = generateConversationUuidV4();
  final normalizedBranch =
      (branch?.trim().isEmpty ?? true) ? null : branch!.trim();
  final seed =
      (seedComposerText?.trim().isEmpty ?? true) ? null : seedComposerText!.trim();

  // Continue-in-GoCode resume (2026-06-18): stage the imported transcript as a
  // RESUME SEED keyed by this new conversation id. ChatScreen renders it as
  // read-only history bubbles (scroll back/forth like a normal chat) with an
  // EMPTY composer, and folds the transcript into the model's context on the
  // user's FIRST send (full when it fits, else a summary of the earlier part +
  // recent slice). This replaces the old behaviour of dumping the whole
  // transcript into the composer prompt field.
  if (resumeSeed != null && !resumeSeed.isEmpty) {
    ref.read(resumeSeedProvider(conversationId).notifier).state = resumeSeed;
  }

  // Pre-seed the composer draft for the new chat so ChatScreen shows it in the
  // (editable) composer on open — unless we're auto-sending it as the first
  // message via the handoff. Best-effort: a draft-store failure must never block
  // opening the chat. NOTE: the resume flow above does NOT use this — it stages
  // a ResumeSeed instead, leaving the composer empty.
  if (seed != null && !autoSend) {
    try {
      await ref
          .read(composerDraftStoreProvider)
          .save(composerDraftKeyForConversation(conversationId), seed)
          // Never let a wedged/slow store (e.g. a stuck platform channel) block
          // opening the chat — the seed pre-fill is best-effort.
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      // Non-fatal — the chat still opens; the seed just won't pre-fill.
    }
  }

  // Local-lane pre-check (2026-06-20): when on-device models are enabled AND the
  // user's last-used model was a LOCAL one, this new chat will default to the
  // on-device lane (the model badge rebinds it on mount). Booting a server
  // sandbox for it is pointless and shows a spurious "Warming up your sandbox…"
  // pill on a chat that never POSTs to the server. Skip the warmup in that case.
  // Best-effort: any failure resolving the gate falls through to warming (the
  // safe default — a server chat must always warm).
  final defaultsLocal = await _newChatDefaultsLocal(ref);

  // Kick the optimistic background warmup BEFORE navigating, exactly like the
  // launcher's `_maybeStartWarmup` did. `warmUp` is guarded internally
  // (idempotent per id). We deliberately DON'T pass `initialMessage` here — the
  // first message (when auto-sent) is flushed by ChatScreen from the handoff on
  // READY, matching the launcher; passing it to warmup too would double-send.
  if (!defaultsLocal) {
    ref.read(sandboxWarmupControllerProvider(conversationId).notifier).warmUp(
          conversationId: conversationId,
          selectedRepository: fullName,
          gitProvider: gitProvider,
          selectedBranch: normalizedBranch,
        );
  }

  // pushNamed (NOT pushReplacement) so the chat's Back button returns to wherever
  // the user came from (project detail / picker / synced-chat viewer).
  router.pushNamed(
    ChatScreen.routeName,
    pathParameters: {'id': conversationId},
    extra: NewChatHandoff(
      repository: fullName,
      gitProvider: gitProvider,
      selectedBranch: normalizedBranch,
      // Only carry the seed as the auto-flush first message when autoSend.
      // Otherwise it lives in the composer draft (editable) instead.
      initialMessage: autoSend ? seed : null,
    ),
  );

  return conversationId;
}

/// True when a brand-new chat will default to the on-device (local) lane —
/// i.e. local models are enabled on this platform AND the user has a remembered
/// last-used LOCAL model id THAT IS STILL DOWNLOADED. Used to SKIP the server
/// sandbox warmup for a chat that will run entirely on-device.
///
/// CRITICAL (Sentinel qixdf, 2026-06-20): this MUST use the SAME validation the
/// model badge's rebind uses ([ModelBadgeController._maybeRebindLastLocalModel]
/// checks `localModelsDao.all()`). If we skipped warmup on a merely-non-empty id
/// but the rebind then failed (stale / deleted model) and the chat fell back to
/// the server lane, the first server send would hit a COLD sandbox — exactly the
/// timeout this fix removes. By requiring the model to be actually downloaded
/// here, a skip implies a successful rebind. Best-effort: any failure returns
/// false (warm — the safe default for a server chat).
Future<bool> _newChatDefaultsLocal(WidgetRef ref) async {
  try {
    final enabled = await ref.read(localModelEnabledProvider.future);
    if (!enabled) return false;
    final localId =
        await ref.read(lastUsedModelStoreProvider).readLocalModelId();
    if (localId == null || localId.isEmpty) return false;
    // Validate the remembered model is STILL downloaded — mirrors the badge's
    // rebind guard so "skip warmup" can only happen when the local rebind will
    // actually succeed.
    final downloaded = await ref.read(appDatabaseProvider).localModelsDao.all();
    return downloaded.any((r) => r.id == localId);
  } catch (_) {
    return false;
  }
}
