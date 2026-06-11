// APK install state providers that hydrate from drift FIRST (PRD §2.A2).
//
// Mirrors the web path: the Install/Open button hydrates from the shared
// drift-backed `liveInstalledTargetProvider` ((repo, target: 'apk')) on the
// VERY FIRST FRAME, then THIS provider revalidates in the background against
// the on-device Android installer (the user may have manually uninstalled).
//
// The drift table is keyed by (accountId, repoFullName, target) — it has no
// packageId column — so the first-frame drift read is repo-scoped and lives in
// `liveInstalledTargetProvider` (PRD §2.A2 item 5: "same family provider,
// target=apk"). This provider is the device-revalidation half of that mirror.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'apk_installer.dart';

/// Device-revalidated installed-state for one applicationId — drives the
/// Install↔Open decision (§3.5). Invalidate after an install completes so the
/// button flips.
final apkInstalledProvider =
    FutureProvider.family<bool, String>((ref, packageId) async {
  if (packageId.isEmpty) return false;
  final installer = ref.watch(apkInstallerProvider);
  try {
    return await installer.isInstalled(packageId);
  } catch (_) {
    // Device check failed — conservative: show Install rather than a false Open.
    return false;
  }
});
