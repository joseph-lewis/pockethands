import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'model_manager_service.dart';

/// True when ALL conditions hold:
///   1. The platform supports local models (iOS/Android, not web/desktop/test).
///   2. At least one GGUF model has been downloaded and verified on-device.
///
/// On host / Flutter test / desktop this always returns false so that tests
/// and the native engine remain host-safe.
final localModelEnabledProvider = FutureProvider<bool>((ref) async {
  // Fast-path: platform gate rejects host/web/desktop/test immediately.
  if (kIsWeb) return false;
  if (!(Platform.isIOS || Platform.isAndroid)) return false;

  // Check whether at least one model has been downloaded + verified.
  final svc = await ref.watch(modelManagerServiceProvider.future);
  return svc.offlineAskAvailable();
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
