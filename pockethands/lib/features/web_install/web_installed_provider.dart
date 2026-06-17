import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../apk_install/installed_targets_providers.dart';

/// Web-installed URL from drift (A2 — first-frame hydration).
final webInstalledUrlProvider =
    Provider.family<String?, String>((ref, repoFullName) {
  final target = ref.watch(liveInstalledTargetProvider(repoFullName)).value;
  return target?.url;
});
