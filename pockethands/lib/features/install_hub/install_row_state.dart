// InstallRowState — the per-row state machine for the Install Hub (PRD §4 / C2,
// T5). Each Install Hub row (one per website, one per app-flavour) computes ONE
// of four states by JOINing the manifest row against two existing drift tables:
//
//   * `installed_targets` (via [liveInstalledTargetProvider]) — was this
//     target already deployed/installed for this account+repo?
//   * `background_jobs`   (via [runningBackgroundJobsForRepoProvider]) — is a
//     build/deploy job for this row currently running?
//
// State precedence (highest first):
//   1. installing        — a background job is running for this (repo, module).
//   2. updateAvailable   — installed, but the installed ref differs from the
//                          manifest ref (a newer build exists).
//   3. installed         — an installed_targets row exists and is live.
//   4. installable       — the default: nothing installed, nothing running.
//
// This is a PURE computation surface (no widgets) so it is trivially unit- and
// widget-testable: [computeInstallRowState] takes the joined inputs and returns
// the enum; [installRowStateProvider] wires the two drift streams for the row.
//
// Row TAP wiring (open the dismissible build sheet / launch Open) lands in
// T7/C4 — this task only computes + exposes the state each row renders.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';
import '../../core/cache/cache_scope.dart';
import '../apk_install/installed_targets_providers.dart';
import '../web_install/background_jobs_provider.dart';
import 'install_manifest_service.dart';

/// The four trailing-button states a Hub row can render (§4 "trailing button
/// `Install` / `Open` / progress ring with %").
enum InstallRowState {
  /// Nothing installed and nothing running — show the `Install` button.
  installable,

  /// A background build/deploy job is running for this row — show a progress
  /// ring (percent lives on the job/SSE surface, wired in C4).
  installing,

  /// Installed & live, and the installed ref matches the manifest ref — show
  /// the `Open` button.
  installed,

  /// Installed & live, but a newer build exists (installed ref != manifest ref)
  /// — show an `Update` button.
  updateAvailable,
}

/// Identity of ONE Hub row: a (repo, target-kind, flavour) triple. Used as the
/// family arg for [installRowStateProvider] and to derive the drift `target`
/// key (`'web'` | `'apk'`) that joins against `installed_targets`.
@immutable
class InstallRowKey {
  const InstallRowKey({
    required this.repoFullName,
    required this.kind,
    this.flavourKey,
    this.moduleDir = '',
    this.manifestRef,
  });

  final String repoFullName;
  final InstallTargetKind kind;

  /// The flavour key for app rows (null / `'main'` for the single-flavour case);
  /// unused for web rows.
  final String? flavourKey;

  /// Posix module dir of the target (matches the manifest entry).
  final String moduleDir;

  /// The manifest ref/build id this row would install. When the installed row's
  /// ref differs, the state becomes [InstallRowState.updateAvailable].
  final String? manifestRef;

  /// The drift `installed_targets.target` key this row joins against.
  String get driftTarget =>
      kind == InstallTargetKind.apk ? 'apk' : 'web';

  @override
  bool operator ==(Object other) =>
      other is InstallRowKey &&
      other.repoFullName == repoFullName &&
      other.kind == kind &&
      other.flavourKey == flavourKey &&
      other.moduleDir == moduleDir &&
      other.manifestRef == manifestRef;

  @override
  int get hashCode =>
      Object.hash(repoFullName, kind, flavourKey, moduleDir, manifestRef);
}

/// PURE state-machine core (§4 / C2). Given the joined drift inputs for a row,
/// returns the [InstallRowState] to render. Extracted so both the provider and
/// widget tests can exercise every branch without a live database.
///
/// Precedence (highest first): installing → updateAvailable → installed →
/// installable. See file header.
InstallRowState computeInstallRowState({
  /// A running background job for THIS row's (repo, module), or null.
  required bool hasRunningJob,

  /// The live installed_targets row for this (repo, target), or null.
  required InstalledTarget? installed,

  /// The manifest ref this row would install (for the update check). When null,
  /// no update comparison is made (installed ⇒ [InstallRowState.installed]).
  String? manifestRef,
}) {
  // 1. A running job always wins — the ring is the highest-priority affordance.
  if (hasRunningJob) return InstallRowState.installing;

  // 2/3/4. Not installed ⇒ installable; installed ⇒ open, unless a newer ref
  // exists ⇒ update.
  if (installed == null) return InstallRowState.installable;

  if (manifestRef != null &&
      manifestRef.trim().isNotEmpty &&
      installed.slug != null &&
      installed.slug!.trim().isNotEmpty &&
      installed.slug!.trim() != manifestRef.trim()) {
    // `slug` doubles as the installed build/ref marker on the web path; when it
    // diverges from the manifest ref a newer build is available.
    return InstallRowState.updateAvailable;
  }

  return InstallRowState.installed;
}

/// Reactive per-row state for the Install Hub (§4 / C2). JOINs the two existing
/// drift streams — installed state + running jobs — and folds them through
/// [computeInstallRowState]. Resolves to [InstallRowState.installable] while
/// either stream is still loading (safe default: never render a false `Open`).
final installRowStateProvider =
    Provider.family<InstallRowState, InstallRowKey>((ref, key) {
  final accountId = ref.watch(cacheScopeProvider);

  final installedAsync = ref.watch(liveInstalledTargetProvider(key.repoFullName));
  final jobsAsync = ref.watch(
    runningBackgroundJobsForRepoProvider(
      (accountId: accountId, repoFullName: key.repoFullName),
    ),
  );

  final hasRunningJob = jobsAsync.maybeWhen(
    data: (jobs) => jobs.any((j) {
      // Match the job to this row by module dir when the job records one; a
      // null moduleDir job matches any row of the repo (repo-wide job).
      final jm = j.moduleDir;
      if (jm == null || jm.isEmpty) return true;
      return jm == key.moduleDir;
    }),
    orElse: () => false,
  );

  final installed = installedAsync.maybeWhen(
    data: (row) => row,
    orElse: () => null,
  );

  return computeInstallRowState(
    hasRunningJob: hasRunningJob,
    installed: installed,
    manifestRef: key.manifestRef,
  );
});
