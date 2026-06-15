import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/apk_install/installed_targets_providers.dart';

class DetectResult {
  final bool installable;
  final String? url;
  final String? error;

  const DetectResult._({required this.installable, this.url, this.error});

  factory DetectResult.installable({String? url}) =>
      DetectResult._(installable: true, url: url);

  factory DetectResult.notInstallable({String? error}) =>
      DetectResult._(installable: false, error: error);
}

class DetectDeployTargetService {
  final Ref _ref;
  const DetectDeployTargetService(this._ref);

  Future<DetectResult> detect({
    required String repoId,
    required String accountId,
    Future<DetectResult> Function()? networkDetect,
  }) async {
    final cached = await _ref.read(
      installedTargetsForRepoProvider(repoId).future,
    );
    if (cached != null) {
      return DetectResult.installable(url: cached.url);
    }

    if (networkDetect != null) {
      return networkDetect();
    }

    return DetectResult.notInstallable(error: 'Unknown target');
  }
}
