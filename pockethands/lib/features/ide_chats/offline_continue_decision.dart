// Pure decision logic for OFFLINE "Continue in GoCode" (D4.1).
//
// When the device is offline, "Continue in GoCode" can't warm a server sandbox,
// so it must either (a) open an on-device LOCAL chat seeded with the cached
// transcript and routed to a downloaded model, or (b) tell the user to download
// a model / reconnect when there's no on-device model to fall back to.
//
// That branch is extracted here as a pure function so it can be unit-tested
// without pumping the heavy [ExternalIdeChatScreen] provider graph (cached
// repo-search, connectivity, drift). [ExternalIdeChatScreen._continueOffline]
// reads the inputs from providers, calls [decideOfflineContinue], then performs
// the resulting side effect (navigate vs SnackBar).

import 'package:flutter/foundation.dart';

/// What the offline-continue flow should do, computed purely from its inputs.
enum OfflineContinueAction {
  /// No signed-in account scope — can't create an account-fenced local chat.
  /// The caller should prompt the user to sign in.
  signInRequired,

  /// At least one on-device model is downloaded → open a LOCAL chat routed to
  /// [OfflineContinueDecision.modelId], seeded with the cached transcript.
  openLocalChat,

  /// No on-device model → can't continue offline. The caller should surface the
  /// "download a model / reconnect" prompt (with a route to the Model Manager).
  getModel,
}

/// The resolved offline-continue decision: the [action] plus the [modelId] the
/// caller should bind the new local conversation to (non-null iff [action] is
/// [OfflineContinueAction.openLocalChat]).
@immutable
class OfflineContinueDecision {
  const OfflineContinueDecision(this.action, {this.modelId});

  final OfflineContinueAction action;
  final String? modelId;

  @override
  bool operator ==(Object other) =>
      other is OfflineContinueDecision &&
      other.action == action &&
      other.modelId == modelId;

  @override
  int get hashCode => Object.hash(action, modelId);

  @override
  String toString() =>
      'OfflineContinueDecision($action, modelId: $modelId)';
}

/// Decide what offline "Continue in GoCode" should do.
///
///   - [accountId] is the active cache scope (`null`/empty ⇒ not signed in).
///   - [downloadedModelIds] is the list of on-device model ids, most-preferred
///     FIRST (the caller passes them in its own resolution order; today that's
///     "first downloaded model"). The first id wins.
///
/// Pure + side-effect free so it's trivially unit-testable.
OfflineContinueDecision decideOfflineContinue({
  required String? accountId,
  required List<String> downloadedModelIds,
}) {
  if (accountId == null || accountId.isEmpty) {
    return const OfflineContinueDecision(OfflineContinueAction.signInRequired);
  }
  // Skip blank ids defensively (a corrupt/empty model row must not "win").
  final usable = downloadedModelIds
      .where((id) => id.trim().isNotEmpty)
      .toList(growable: false);
  if (usable.isEmpty) {
    return const OfflineContinueDecision(OfflineContinueAction.getModel);
  }
  return OfflineContinueDecision(
    OfflineContinueAction.openLocalChat,
    modelId: usable.first,
  );
}
