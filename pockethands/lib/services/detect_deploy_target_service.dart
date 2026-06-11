import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/installed_targets_provider.dart';

// ---------------------------------------------------------------------------
// Result type
// ---------------------------------------------------------------------------

class DetectResult {
  final bool installable;
  final String? url;
  final String? error;

  const DetectResult._({{
    required this.installable,
    this.url,
    this.error,
  }});

  factory DetectResult.installable({String? url}) =>
      DetectResult._(installable: true, url: url);

  factory DetectResult.notInstallable({String? error}) =>
      DetectResult._(installable: false, error: error);
}

// ---------------------------------------------------------------------------
// Service
// ---------------------------------------------------------------------------

class DetectDeployTargetService {
  final Ref _ref;
  const DetectDeployTargetService(this._ref);

  /// Returns installable immediately if a non-expired drift row exists for
  /// [repoId]+[accountId]. Otherwise falls through to [networkDetect].
  Future<DetectResult> detect({
    required String repoId,
    required String accountId,
    Future<DetectResult> Function()? networkDetect,
  }) async {
    // A3: drift pre-check — short-circuit before any network call.
    final cached = await _ref.read(
      installedTargetProvider((repoId: repoId, accountId: accountId)).future,
    );
    if (cached != null) {
      return DetectResult.installable(url: cached.installedUrl);
    }

    if (networkDetect != null) {
      return networkDetect();
    }

    return DetectResult.notInstallable(
      error: 'No cached record and no network detect provided',
    );
  }
}

// ---------------------------------------------------------------------------
// Provider
// ---------------------------------------------------------------------------

final detectDeployTargetServiceProvider = Provider<DetectDeployTargetService>(
  (ref) => DetectDeployTargetService(ref),
);
