import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'model_manager_service.dart' show offlineAskAvailableProvider;

/// True when ALL conditions hold:
///   1. The platform supports local models (iOS/Android, not web/desktop/test).
///   2. At least one GGUF model has been downloaded and verified on-device.
///
/// On host / Flutter test / desktop this always returns false so that tests
/// and the native engine remain host-safe.
///
/// REACTIVITY (bug fix 2026-06-18): this composes the REACTIVE
/// [offlineAskAvailableProvider] (a drift `watchAll()` stream) instead of doing
/// a one-shot count. Previously it was a one-shot `FutureProvider` that cached
/// `false` forever if it was first read before any model existed — so a NEW
/// chat with a freshly-picked local model still routed to the SERVER
/// (`resolveChatLane` saw the gate as `false`), surfacing the "Connection timed
/// out / Check Tailscale" server error instead of running on-device. Watching
/// the stream means the gate flips to `true` the instant a download completes
/// (and back to `false` if every model is deleted).
final localModelEnabledProvider = FutureProvider<bool>((ref) async {
  // Fast-path: platform gate rejects host/web/desktop/test immediately.
  if (kIsWeb) return false;
  if (!(Platform.isIOS || Platform.isAndroid)) return false;

  // Reactive: ≥1 downloaded model ⇒ enabled. `.future` resolves the stream's
  // latest emission and re-runs this provider whenever the row count changes.
  return ref.watch(offlineAskAvailableProvider.future);
});

/// An override for unit tests — inject a fixed value without needing
/// file-system access or a real device.
///
/// Usage in tests:
///   final container = ProviderContainer(overrides: [
///     localModelEnabledOverride(true),
///   ]);
Override localModelEnabledOverride(bool value) {
  return localModelEnabledProvider.overrideWith((_) async => value);
}
