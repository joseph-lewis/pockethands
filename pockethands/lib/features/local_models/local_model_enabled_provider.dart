import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'device_capability.dart';
import 'model_manager_service.dart';

/// True when ALL three conditions hold:
///   1. The platform supports local models (iOS/Android, not web/desktop/test).
///   2. At least one GGUF model has been downloaded and verified on-device.
///   3. We are running on a real mobile device (not a host/Flutter-test env).
///
/// On host / Flutter test / desktop this always returns false so that tests
/// and the native engine remain host-safe.
final localModelEnabledProvider = FutureProvider<bool>((ref) async {
  // Fast-path: capability gate rejects host/web/desktop/test immediately.
  if (!deviceSupportsLocalModels()) return false;

  // Check whether at least one model file is present.
  final svc = ModelManagerService();
  final downloaded = await svc.downloadedModelIds();
  return downloaded.isNotEmpty;
});

/// A synchronous override for unit tests — inject a fixed value without
/// needing file-system access or a real device.
///
/// Usage in tests:
///   final container = ProviderContainer(overrides: [
///     localModelEnabledOverride(true),
///   ]);
ProviderOverride localModelEnabledOverride(bool value) {
  return localModelEnabledProvider.overrideWith((_) async => value);
}
