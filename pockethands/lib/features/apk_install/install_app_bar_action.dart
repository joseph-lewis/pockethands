// InstallAppBarAction — the Replit-style "Install / Open" app-bar action on
// `ProjectDetailScreen`. Originally APK-only (GoCode Build & Install APK Sub-PRD
// §3.2 / §3.5, T-IA6); generalized in T-W7 (Web App Build→Host→Install Sub-PRD
// §3.6) to surface BOTH an Android target AND a Web target.
//
// It is the SOLID gate's UI: it watches the cached detect results (APK + web)
// and renders NOTHING unless the server says the repo is installable as at least
// one target. Behavior by available targets:
//   - Android only → the existing APK Install/Open path, untouched (incl. the
//     monorepo candidate picker + the runtime-crash "fix?" chip).
//   - Web only → a Web Install button → live deploy sheet → flips to Open
//     (opens `https://<slug>...` + offers Add to Home Screen).
//   - Both → a single Install button that opens an "Install as… [Android] [Web]"
//     target picker, then the chosen target's flow. Once a target is installed
//     it shows its Open affordance; if both are installed, both Opens show.
// After a successful install it invalidates the relevant providers so the button
// flips Install→Open without a manual refresh.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart' show BackgroundJob;
import '../../core/cache/cache_scope.dart' show activeAccountIdProvider;
import '../web_install/background_jobs_provider.dart';
import '../web_install/web_build_service.dart';
import '../web_install/web_build_sheet.dart';
import '../web_install/web_detect_service.dart';
import '../web_install/web_error_dialog.dart';
import '../web_install/web_sites_service.dart';
import '../web_install/web_opener.dart';
import '../web_install/auto_deploy_sheet.dart';
import '../web_install/git_connection_service.dart';
import 'apk_build_service.dart';
import 'apk_build_sheet.dart';
import 'apk_crash.dart';
import 'apk_crash_dialog.dart';
import 'apk_crash_watcher.dart';
import 'apk_detect_service.dart';
import 'apk_error_dialog.dart';
import 'apk_installer.dart';

/// Which target the user chose in the multi-target "Install as…" picker.
enum InstallTarget { android, web }

class InstallAppBarAction extends ConsumerWidget {
  const InstallAppBarAction({
    super.key,
    required this.fullName,
    this.gitProvider = 'github',
    this.gitRef,
  });

  /// `owner/repo` — the repo to detect + build.
  final String fullName;

  /// Provider hosting [fullName] (`github` / `gitlab`).
  final String gitProvider;

  /// Optional ref (branch/tag/sha). `null` → the server uses the default
  /// branch.
  final String? gitRef;

  ApkDetectQuery get _query =>
      ApkDetectQuery(repo: fullName, gitProvider: gitProvider, ref: gitRef);

  WebDetectQuery get _webQuery =>
      WebDetectQuery(repo: fullName, gitProvider: gitProvider, ref: gitRef);

  ApkCrashKey _crashKey(String packageId) => ApkCrashKey(
        repo: fullName,
        packageId: packageId,
        gitProvider: gitProvider,
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // BUGA-3 — an UNMISSABLE in-progress affordance when a deploy for this repo
    // is running in the BACKGROUND (i.e. the sheet was dismissed). Driven by the
    // persistent `runningBackgroundJobsForRepoProvider` (not the in-session
    // `webInstallBuildingProvider`, which resets when the sheet is dismissed), so
    // the app-bar shows the running deploy from anywhere in the project. Tapping
    // it INSTANTLY re-opens the sheet with the job's `resumeDeployId`.
    final accountId = ref.watch(activeAccountIdProvider);
    if (accountId != null) {
      final runningJobs = ref
          .watch(runningBackgroundJobsForRepoProvider(
            (accountId: accountId, repoFullName: fullName),
          ))
          .maybeWhen(data: (jobs) => jobs, orElse: () => const <BackgroundJob>[]);
      final webJob = runningJobs.where((j) => j.kind == 'web_deploy').isNotEmpty
          ? runningJobs.firstWhere((j) => j.kind == 'web_deploy')
          : null;
      if (webJob != null) {
        return _BackgroundDeployIndicator(action: this, job: webJob);
      }
    }

    final apk = ref.watch(apkDetectProvider(_query)).maybeWhen(
          data: (d) => d,
          orElse: () => null,
        );
    final web = ref.watch(webDetectProvider(_webQuery)).maybeWhen(
          data: (d) => d,
          orElse: () => null,
        );
    final androidInstallable = apk?.installable ?? false;
    final webInstallable = web?.installable ?? false;

    // Err toward hiding (PRD §3.2): show nothing unless at least one target is
    // installable.
    if (!androidInstallable && !webInstallable) return const SizedBox.shrink();

    // Single-target Android: the original APK path, byte-for-byte unchanged.
    if (androidInstallable && !webInstallable) {
      return _buildAndroid(context, ref, apk!);
    }
    // Single-target Web.
    if (webInstallable && !androidInstallable) {
      return _buildWebOnly(context, ref, web!);
    }
    // Both targets available → the multi-target row.
    return _buildMultiTarget(context, ref, apk!, web!);
  }

  // -------------------------------------------------------------------------
  // Android (APK) — the original gate, preserved exactly.
  // -------------------------------------------------------------------------

  Widget _buildAndroid(
    BuildContext context,
    WidgetRef ref,
    ApkDetectResult detect,
  ) {
    final pkg = detect.packageId ?? '';
    if (pkg.isEmpty) {
      // Installed-state unknown (no resolvable packageId pre-build) → default to
      // Install; the build result resolves the id afterward.
      return _InstallButton(action: this, detect: detect, packageId: null);
    }
    final installed = ref.watch(apkInstalledProvider(pkg)).maybeWhen(
          data: (v) => v,
          orElse: () => false,
        );
    if (!installed) {
      return _InstallButton(action: this, detect: detect, packageId: pkg);
    }
    // Installed → "Open", plus a "crashed — fix?" chip when a runtime crash was
    // recorded for this repo's package (PRD §3.4).
    final crash = ref.watch(apkLastCrashProvider(_crashKey(pkg)));
    final showChip =
        crash != null && crash.availability != ApkCrashAvailability.none;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showChip) _CrashChip(action: this, packageId: pkg, crash: crash),
        _OpenButton(action: this, packageId: pkg),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Web — single target.
  // -------------------------------------------------------------------------

  Widget _buildWebOnly(
    BuildContext context,
    WidgetRef ref,
    WebDetectResult detect,
  ) {
    // PRD §3.2 — render by the derived button state (Install / Open / Building /
    // Expired) instead of the bare URL, so an in-flight deploy shows Building and
    // an expired record shows Install + a re-deploy hint (T-D4).
    final state = ref.watch(webInstallStateProvider(fullName));
    switch (state) {
      case WebInstallButtonState.open:
        return _WebOpenButton(action: this, detect: detect);
      case WebInstallButtonState.building:
        return const _WebBuildingButton();
      case WebInstallButtonState.expired:
        return _WebInstallButton(action: this, detect: detect, expired: true);
      case WebInstallButtonState.install:
        return _WebInstallButton(action: this, detect: detect);
    }
  }

  // -------------------------------------------------------------------------
  // Both targets — Open(s) for what's installed + a single Install for the rest.
  // -------------------------------------------------------------------------

  Widget _buildMultiTarget(
    BuildContext context,
    WidgetRef ref,
    ApkDetectResult apk,
    WebDetectResult web,
  ) {
    final pkg = apk.packageId ?? '';
    final androidInstalled = pkg.isNotEmpty &&
        ref.watch(apkInstalledProvider(pkg)).maybeWhen(
              data: (v) => v,
              orElse: () => false,
            );
    final webUrl = ref.watch(webInstalledUrlProvider(fullName));
    final webInstalled = webUrl != null && webUrl.isNotEmpty;

    final remaining = <InstallTarget>[
      if (!androidInstalled) InstallTarget.android,
      if (!webInstalled) InstallTarget.web,
    ];

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (androidInstalled) _OpenButton(action: this, packageId: pkg),
        if (webInstalled) _WebOpenButton(action: this, detect: web),
        if (remaining.isNotEmpty)
          _MultiInstallButton(
            action: this,
            apk: apk,
            web: web,
            remaining: remaining,
          ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Flows.
  // -------------------------------------------------------------------------

  /// The "Install as…" target picker (only shown when >1 target is offered).
  /// Resolves to the chosen target, or `null` if dismissed.
  Future<InstallTarget?> pickTarget(
    BuildContext context, {
    required bool android,
    required bool web,
  }) {
    return showDialog<InstallTarget>(
      context: context,
      builder: (ctx) => SimpleDialog(
        key: const ValueKey('install-target-picker'),
        title: const Text('Install as…'),
        children: [
          if (android)
            SimpleDialogOption(
              key: const ValueKey('install-target-android'),
              onPressed: () => Navigator.of(ctx).pop(InstallTarget.android),
              child: const ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.android),
                title: Text('Android app'),
                subtitle: Text('Build + install the APK on this device'),
              ),
            ),
          if (web)
            SimpleDialogOption(
              key: const ValueKey('install-target-web'),
              onPressed: () => Navigator.of(ctx).pop(InstallTarget.web),
              child: const ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.public),
                title: Text('Web app'),
                subtitle: Text('Build + host it live, add to home screen'),
              ),
            ),
        ],
      ),
    );
  }

  /// Resolve the module to build (picker for a real monorepo), then drive the
  /// APK build sheet and flip the button on success. (Unchanged from T-IA6.)
  Future<void> onInstall(
    BuildContext context,
    WidgetRef ref,
    ApkDetectResult detect,
    String? packageId,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    String? moduleDir = detect.moduleDir;

    if (detect.hasMultipleCandidates) {
      final chosen = await _pickCandidate(context, detect.candidates);
      if (chosen == null) return; // user dismissed the picker
      moduleDir = chosen.moduleDir;
    }
    if (!context.mounted) return;

    final outcome = await ApkBuildSheet.show(
      context,
      repo: fullName,
      gitProvider: gitProvider,
      ref: gitRef,
      moduleDir: moduleDir,
    );
    if (outcome == null) return;

    if (outcome.success) {
      // Flip Install→Open: re-check the (possibly newly-resolved) packageId.
      final resolvedPkg = outcome.result?.packageId ?? packageId;
      if (resolvedPkg != null && resolvedPkg.isNotEmpty) {
        ref.invalidate(apkInstalledProvider(resolvedPkg));
        // A fresh install/rebuild clears any stale "crashed — fix?" affordance
        // (PRD §3.4 — the chip is cleared on a new install).
        ref.read(apkLastCrashProvider(_crashKey(resolvedPkg)).notifier).clear();
      }
      ref.invalidate(apkDetectProvider(_query));
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Installed in ${(outcome.elapsed.inMilliseconds / 1000).toStringAsFixed(1)}s.',
          ),
        ),
      );
      return;
    }

    // Build failed. A classified repo/setup error gets the "Send to AI"
    // self-heal dialog (§3.6); an infra/operator hiccup or an unclassified
    // drop just gets a plain message.
    final result = outcome.result;
    if (isApkErrorAiFixable(result) && context.mounted) {
      final send = await showApkErrorDialog(
        context,
        result: result!,
        message: outcome.message,
      );
      if (send == true && context.mounted) {
        sendApkErrorToAi(
          context,
          ref,
          repo: fullName,
          gitProvider: gitProvider,
          gitRef: gitRef,
          moduleDir: moduleDir,
          result: result,
        );
      }
    } else if (outcome.message != null) {
      messenger.showSnackBar(SnackBar(content: Text(outcome.message!)));
    }
  }

  /// The web mirror of [onInstall]: resolve the module (monorepo picker), drive
  /// the live deploy sheet, and on success record the URL (flips Web→Open) +
  /// offer Add-to-Home-Screen. A classified failure gets the web "Send to AI"
  /// dialog (§3.6).
  Future<void> onWebInstall(
    BuildContext context,
    WidgetRef ref,
    WebDetectResult detect, {
    String? slugOverride,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    // The triggering button can unmount mid-deploy — the web target swaps to the
    // disabled "Building…" affordance (T-D4), which disposes the caller's
    // [WidgetRef]. Bind the in-flight flag + post-deploy provider writes to the
    // stable [ProviderContainer] (captured now, while [context] is mounted) so
    // the building-flag reset, the optimistic Install→Open flip, and the durable
    // cache refresh all survive that unmount instead of throwing "ref after
    // dispose". UI that needs a live element ([messenger] / the A2HS coach) keeps
    // using the captured messenger + a `context.mounted` guard.
    final container = ProviderScope.containerOf(context);
    String? moduleDir = detect.moduleDir;

    if (detect.hasMultipleCandidates) {
      final chosen = await _pickWebCandidate(context, detect.candidates);
      if (chosen == null) return; // user dismissed the picker
      moduleDir = chosen.moduleDir;
    }
    if (!context.mounted) return;

    // Flag the in-flight deploy so the button shows "Building…" (PRD §3.2 / T-D4);
    // always clear it, even on dismissal/failure, so it never sticks.
    final buildingFlag =
        container.read(webInstallBuildingProvider(fullName).notifier);
    buildingFlag.state = true;
    final WebDeployOutcome? outcome;
    try {
      outcome = await WebBuildSheet.show(
        context,
        repo: fullName,
        gitProvider: gitProvider,
        ref: gitRef,
        moduleDir: moduleDir,
        // Update/Redeploy pins the EXISTING slug ([slugOverride]) so the server
        // reuses the same site (PRD §1/§3.2); a fresh Install passes the detect
        // suggestion (the server allocates/collides as needed).
        slug: slugOverride ?? detect.slugSuggestion,
      );
    } finally {
      buildingFlag.state = false;
    }
    if (outcome == null) return;

    if (outcome.success) {
      final url = outcome.result?.url;
      if (url != null && url.isNotEmpty) {
        // Optimistic in-session flip (instant Install→Open), then refresh the
        // durable server list so the dedup survives a restart (T-D3 / §3.1).
        container
            .read(webInstalledUrlOptimisticProvider(fullName).notifier)
            .state = url;
        container.invalidate(webSitesProvider);
      }
      container.invalidate(webDetectProvider(_webQuery));
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Deployed in ${(outcome.elapsed.inMilliseconds / 1000).toStringAsFixed(1)}s.',
          ),
        ),
      );
      // Open + offer Add to Home Screen (§3.6 / §3.6.1).
      if (url != null && url.isNotEmpty && context.mounted) {
        await showAddToHomeScreenCoach(context, ref, url: url, appName: fullName);
      }
      return;
    }

    final result = outcome.result;
    if (isWebErrorAiFixable(result) && context.mounted) {
      final send = await showWebErrorDialog(
        context,
        result: result!,
        message: outcome.message,
      );
      if (send == true && context.mounted) {
        sendWebErrorToAi(
          context,
          ref,
          repo: fullName,
          gitProvider: gitProvider,
          gitRef: gitRef,
          moduleDir: moduleDir,
          result: result,
        );
      }
    } else if (outcome.message != null) {
      messenger.showSnackBar(SnackBar(content: Text(outcome.message!)));
    }
  }

  /// "Update / Redeploy" the already-deployed web app (PRD §3.2). Reuses the
  /// SAME deploy path ([onWebInstall]) — the server reuses the existing slug and
  /// resets the 90-day TTL (PRD §1), so NO parallel update endpoint is needed.
  /// We pin the slug to the deployed site's recorded slug ([webSitesProvider] →
  /// `deployedSiteForRepo`) so the redeploy is unambiguous even if the live
  /// detection's `slugSuggestion` has since drifted. On success `onWebInstall`
  /// already invalidates [webSitesProvider], refreshing the shown deployed-at +
  /// 90-day expiry.
  Future<void> onWebUpdate(
    BuildContext context,
    WidgetRef ref,
    WebDetectResult detect,
  ) async {
    final site = ref.read(webSitesProvider).maybeWhen(
          data: (list) => list.deployedSiteForRepo(fullName),
          orElse: () => null,
        );
    final slug = site?.slug;
    await onWebInstall(
      context,
      ref,
      detect,
      slugOverride: (slug != null && slug.isNotEmpty) ? slug : null,
    );
  }

  /// Open the live web app + offer Add-to-Home-Screen (§3.6). The coach sheet
  /// both opens the URL and shows the per-platform A2HS steps.
  Future<void> onWebOpen(BuildContext context, WidgetRef ref) async {
    final url = ref.read(webInstalledUrlProvider(fullName));
    if (url == null || url.isEmpty) return;
    await showAddToHomeScreenCoach(context, ref, url: url, appName: fullName);
  }

  /// Show the runtime-crash dialog for an already-recorded [crash] and, if the
  /// user taps "Send to AI", seed a GoCode chat with the crash signature
  /// (PRD §3.4/§3.5). (Unchanged from T-IA6.)
  Future<void> onCrashFix(
    BuildContext context,
    WidgetRef ref,
    String packageId,
    ApkCrashReport crash,
  ) async {
    final send = await showApkCrashDialog(context, crash: crash);
    if (send == true && context.mounted) {
      sendApkCrashToAi(
        context,
        ref,
        repo: fullName,
        gitProvider: gitProvider,
        gitRef: gitRef,
        crash: crash,
      );
    }
  }

  Future<ApkCandidate?> _pickCandidate(
    BuildContext context,
    List<ApkCandidate> candidates,
  ) {
    return showDialog<ApkCandidate>(
      context: context,
      builder: (ctx) => SimpleDialog(
        key: const ValueKey('apk-candidate-picker'),
        title: const Text('Which app to install?'),
        children: [
          for (final c in candidates)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(c),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.android),
                title: Text(c.label),
                subtitle: Text(c.kind),
              ),
            ),
        ],
      ),
    );
  }

  Future<WebCandidate?> _pickWebCandidate(
    BuildContext context,
    List<WebCandidate> candidates,
  ) {
    return showDialog<WebCandidate>(
      context: context,
      builder: (ctx) => SimpleDialog(
        key: const ValueKey('web-candidate-picker'),
        title: const Text('Which web app to install?'),
        children: [
          for (final c in candidates)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(c),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.public),
                title: Text(c.label),
                subtitle: Text(c.kind),
              ),
            ),
        ],
      ),
    );
  }
}

class _InstallButton extends ConsumerWidget {
  const _InstallButton({
    required this.action,
    required this.detect,
    required this.packageId,
  });

  final InstallAppBarAction action;
  final ApkDetectResult detect;
  final String? packageId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return TextButton.icon(
      key: const ValueKey('apk-install-button'),
      onPressed: () => action.onInstall(context, ref, detect, packageId),
      icon: const Icon(Icons.download_for_offline_outlined),
      label: const Text('Install'),
    );
  }
}

/// The single Web Install button (web-only repo, not yet deployed). When
/// [expired] is set the prior deploy is past its TTL (PRD §3.2 row 4): the button
/// still deploys, but a subtle "expired" hint precedes it so the user knows the
/// old site is gone and this re-creates it.
class _WebInstallButton extends ConsumerWidget {
  const _WebInstallButton({
    required this.action,
    required this.detect,
    this.expired = false,
  });

  final InstallAppBarAction action;
  final WebDetectResult detect;
  final bool expired;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final button = TextButton.icon(
      key: const ValueKey('web-install-button'),
      onPressed: () => action.onWebInstall(context, ref, detect),
      icon: const Icon(Icons.download_for_offline_outlined),
      label: const Text('Install'),
    );
    if (!expired) return button;
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 2),
          child: Tooltip(
            message: 'Previous deploy expired — Install to redeploy',
            child: Icon(
              Icons.history,
              key: const ValueKey('web-expired-hint'),
              size: 18,
              color: scheme.outline,
            ),
          ),
        ),
        button,
      ],
    );
  }
}

/// The disabled "Building…" affordance shown while an in-flight web deploy is
/// running for this repo (PRD §3.2, T-D4). Driven by [webInstallBuildingProvider].
class _WebBuildingButton extends StatelessWidget {
  const _WebBuildingButton();

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      key: const ValueKey('web-building-button'),
      onPressed: null,
      icon: const SizedBox(
        width: 16,
        height: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      label: const Text('Building…'),
    );
  }
}

/// BUGA-3 — the UNMISSABLE in-progress affordance shown in the app bar whenever a
/// web deploy for this repo is running in the BACKGROUND (the sheet was dismissed
/// via BUGA-1's dismiss-to-background). Unlike [_WebBuildingButton] (in-session
/// only), this is driven by the persistent `runningBackgroundJobsForRepoProvider`
/// so it stays visible from anywhere in the project until the job completes.
/// Tapping it INSTANTLY re-opens the deploy sheet with the job's `resumeDeployId`
/// so the user watches the SAME running deploy — no new deploy is kicked off.
class _BackgroundDeployIndicator extends ConsumerWidget {
  const _BackgroundDeployIndicator({required this.action, required this.job});

  final InstallAppBarAction action;
  final BackgroundJob job;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return TextButton.icon(
      key: const ValueKey('web-background-deploy-indicator'),
      onPressed: () => _reopen(context, ref),
      // A badged, animated spinner — deliberately loud so the running deploy is
      // impossible to miss from the app bar.
      icon: SizedBox(
        width: 18,
        height: 18,
        child: Stack(
          alignment: Alignment.center,
          children: [
            CircularProgressIndicator(
              strokeWidth: 2,
              color: scheme.primary,
            ),
            Container(
              key: const ValueKey('web-background-deploy-badge'),
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: scheme.primary,
                shape: BoxShape.circle,
              ),
            ),
          ],
        ),
      ),
      label: const Text('Deploying…'),
    );
  }

  Future<void> _reopen(BuildContext context, WidgetRef ref) async {
    // Re-show the SAME running deploy by threading the job id as resumeDeployId
    // (already wired in web_build_sheet.dart / BackgroundJobIndicator).
    await WebBuildSheet.show(
      context,
      repo: job.repoFullName,
      gitProvider: job.gitProvider,
      ref: job.ref,
      moduleDir: job.moduleDir,
      resumeDeployId: job.jobId,
    );
  }
}

/// The Open affordance for an installed (live) web app: the primary one-tap
/// "Open" plus a small overflow menu carrying the secondary "Update / Redeploy"
/// action (PRD §3.2 — a menu next to Open, so the bar isn't crowded with two
/// full buttons). [detect] feeds the redeploy its module/candidate info.
class _WebOpenButton extends ConsumerWidget {
  const _WebOpenButton({required this.action, required this.detect});

  final InstallAppBarAction action;
  final WebDetectResult detect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton.icon(
          key: const ValueKey('web-open-button'),
          onPressed: () => action.onWebOpen(context, ref),
          icon: const Icon(Icons.public),
          label: const Text('Open'),
        ),
        _WebOpenMenu(action: action, detect: detect),
      ],
    );
  }
}

/// The overflow menu on the web Open affordance (PRD §3.2/§3.3). It surfaces the
/// live-site metadata header (URL + "Deployed `<relative>`" + "Expires in N days",
/// T-D6) and two actions: "Update / Redeploy" — re-runs the deploy against the
/// EXISTING slug ([InstallAppBarAction.onWebUpdate]) and resets the 90-day TTL,
/// its subtitle naming the live `<slug>.jeltechsolutions.com` so it's unambiguous
/// the update overwrites the same URL — and "Copy URL", which copies the live URL
/// to the clipboard. Kept as a single overflow menu so the app bar isn't crowded
/// with full buttons (PRD §3.2/§3.3 "keep it lightweight").
class _WebOpenMenu extends ConsumerWidget {
  const _WebOpenMenu({required this.action, required this.detect});

  final InstallAppBarAction action;
  final WebDetectResult detect;

  void _copyUrl(BuildContext context, String url) {
    if (url.isEmpty) return;
    Clipboard.setData(ClipboardData(text: url));
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Link copied')));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final site = ref.watch(webSitesProvider).maybeWhen(
          data: (list) => list.deployedSiteForRepo(action.fullName),
          orElse: () => null,
        );
    // The repo's auto-deploy connection (if any) drives the at-a-glance deploy
    // history on this menu (PRD §4 status surface / T-G9). The read path
    // degrades every failure to "no connection", so a broken probe just hides
    // the status line — it never falsely claims a connection.
    final connection = ref.watch(gitConnectionsProvider).maybeWhen(
          data: (list) => list.connectionForRepo(action.fullName),
          orElse: () => null,
        );
    final slug = site?.slug ?? '';
    final url = site?.url ?? '';
    final updateSubtitle = slug.isNotEmpty
        ? 'Redeploy latest code to $slug.jeltechsolutions.com'
        : 'Redeploy the latest code to the live site';
    return PopupMenuButton<String>(
      key: const ValueKey('web-open-menu'),
      tooltip: 'More web actions',
      icon: const Icon(Icons.more_vert),
      onSelected: (value) {
        switch (value) {
          case 'update':
            action.onWebUpdate(context, ref, detect);
          case 'copy':
            _copyUrl(context, url);
          case 'autodeploy':
            showAutoDeploySheet(
              context,
              repoFullName: action.fullName,
              siteSlug: site?.slug,
            );
        }
      },
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        // Live-site metadata header (PRD §3.3) — non-actionable, so the row
        // stays open until the user picks an action.
        if (site != null)
          PopupMenuItem<String>(
            key: const ValueKey('web-site-meta'),
            enabled: false,
            child: _WebSiteMeta(site: site),
          ),
        if (site != null) const PopupMenuDivider(),
        PopupMenuItem<String>(
          key: const ValueKey('web-update-action'),
          value: 'update',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.refresh),
            title: const Text('Update'),
            subtitle: Text(updateSubtitle),
          ),
        ),
        if (url.isNotEmpty)
          const PopupMenuItem<String>(
            key: ValueKey('web-copy-url-action'),
            value: 'copy',
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.copy),
              title: Text('Copy URL'),
            ),
          ),
        // "Auto-deploy on push…" (Git-Push Auto-Deploy PRD §4 / T-G8) — opens the
        // optional connection sheet (connect/branch/status/toggle/disconnect).
        // When the repo IS connected, surface the at-a-glance deploy history
        // (last deployed `<sha7>` + relative time + ON/OFF/building/error) right
        // here so the user sees it without opening the sheet (PRD §4 / T-G9).
        PopupMenuItem<String>(
          key: const ValueKey('web-auto-deploy-action'),
          value: 'autodeploy',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.rocket_launch_outlined),
            title: const Text('Auto-deploy on push…'),
            subtitle: connection == null
                ? null
                : Text(
                    connection.openMenuStatusLabel(DateTime.now()),
                    key: const ValueKey('web-auto-deploy-status'),
                  ),
          ),
        ),
      ],
    );
  }
}

/// The live-site metadata block (PRD §3.3) shown at the top of the web Open menu:
/// the public URL, "Deployed `<relative time>`", and "Expires in N days" — the last
/// giving the user a reason to Update. Relative labels are computed off [site]'s
/// recorded `createdAt`/`expiresAt` against the current wall clock.
class _WebSiteMeta extends StatelessWidget {
  const _WebSiteMeta({required this.site});

  final WebSiteRecord site;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final subtle = theme.textTheme.bodySmall?.copyWith(color: scheme.outline);
    final url = site.url ?? '';
    final deployed = site.deployedAtLabel(now);
    final expires = site.expiresInLabel(now);
    return Column(
      key: const ValueKey('web-site-meta-body'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (url.isNotEmpty)
          Text(
            url,
            key: const ValueKey('web-site-meta-url'),
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary),
          ),
        if (deployed.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              deployed,
              key: const ValueKey('web-site-meta-deployed'),
              style: subtle,
            ),
          ),
        if (expires.isNotEmpty)
          Text(
            expires,
            key: const ValueKey('web-site-meta-expires'),
            style: subtle,
          ),
      ],
    );
  }
}

/// The single Install button shown when BOTH targets are available and at least
/// one is not yet installed. If both remain it opens the "Install as…" target
/// picker; if only one remains it goes straight into that target's flow.
class _MultiInstallButton extends ConsumerWidget {
  const _MultiInstallButton({
    required this.action,
    required this.apk,
    required this.web,
    required this.remaining,
  });

  final InstallAppBarAction action;
  final ApkDetectResult apk;
  final WebDetectResult web;
  final List<InstallTarget> remaining;

  Future<void> _onPressed(BuildContext context, WidgetRef ref) async {
    InstallTarget? target;
    if (remaining.length == 1) {
      target = remaining.first;
    } else {
      target = await action.pickTarget(
        context,
        android: remaining.contains(InstallTarget.android),
        web: remaining.contains(InstallTarget.web),
      );
    }
    if (target == null || !context.mounted) return;
    switch (target) {
      case InstallTarget.android:
        await action.onInstall(context, ref, apk, apk.packageId);
      case InstallTarget.web:
        await action.onWebInstall(context, ref, web);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return TextButton.icon(
      key: const ValueKey('install-target-button'),
      onPressed: () => _onPressed(context, ref),
      icon: const Icon(Icons.download_for_offline_outlined),
      label: const Text('Install'),
    );
  }
}

/// The "crashed — fix?" affordance shown next to Open when a runtime crash was
/// recorded for the installed package (PRD §3.4). Tapping it re-opens the crash
/// dialog → Send to AI without re-launching the (crashing) app.
class _CrashChip extends ConsumerWidget {
  const _CrashChip({
    required this.action,
    required this.packageId,
    required this.crash,
  });

  final InstallAppBarAction action;
  final String packageId;
  final ApkCrashReport crash;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: ActionChip(
        key: const ValueKey('apk-crash-chip'),
        avatar: Icon(Icons.error_outline, size: 18, color: scheme.error),
        label: const Text('crashed — fix?'),
        onPressed: () => action.onCrashFix(context, ref, packageId, crash),
      ),
    );
  }
}

/// "Open" the installed app, arming the crash watch FIRST (arm-before-launch,
/// PRD §3.2) so a launch-window crash is captured. The watcher records any
/// crash into [apkLastCrashProvider] (drives the chip) and auto-surfaces the
/// crash dialog on resume. Degrades to a plain launch if crash-watch is
/// unavailable (locked-down device / no native plugin) so Open always works.
class _OpenButton extends ConsumerStatefulWidget {
  const _OpenButton({required this.action, required this.packageId});

  final InstallAppBarAction action;
  final String packageId;

  @override
  ConsumerState<_OpenButton> createState() => _OpenButtonState();
}

class _OpenButtonState extends ConsumerState<_OpenButton> {
  ApkCrashWatcher? _watcher;

  ApkCrashKey get _crashKey => widget.action._crashKey(widget.packageId);

  Future<void> _open() async {
    final messenger = ScaffoldMessenger.of(context);
    final installer = ref.read(apkInstallerProvider);
    final channel = ref.read(apkCrashChannelProvider);

    await _teardownWatcher();

    final watcher = ApkCrashWatcher(
      installer: installer,
      channel: channel,
      onReport: _onCrash,
    );
    _watcher = watcher;
    WidgetsBinding.instance.addObserver(watcher);

    bool launched;
    try {
      launched = await watcher.armAndLaunch(widget.packageId);
    } catch (_) {
      // Crash-watch unavailable — fall back to a plain launch (PRD §3.1).
      await _teardownWatcher();
      try {
        launched = await installer.openApp(widget.packageId);
      } on ApkInstallException catch (e) {
        if (mounted) messenger.showSnackBar(SnackBar(content: Text(e.message)));
        return;
      }
    }
    if (!launched && mounted) {
      messenger.showSnackBar(
        const SnackBar(content: Text("Couldn't open the app.")),
      );
    }
  }

  void _onCrash(ApkCrashReport report) {
    if (report.availability == ApkCrashAvailability.none) return;
    ref.read(apkLastCrashProvider(_crashKey).notifier).record(report);
    // Auto-surface the dialog once we're back in GoCode (PRD §3.4).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.action.onCrashFix(context, ref, widget.packageId, report);
    });
  }

  Future<void> _teardownWatcher() async {
    final w = _watcher;
    if (w == null) return;
    _watcher = null;
    WidgetsBinding.instance.removeObserver(w);
    await w.dispose();
  }

  @override
  void dispose() {
    final w = _watcher;
    if (w != null) {
      WidgetsBinding.instance.removeObserver(w);
      unawaited(w.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      key: const ValueKey('apk-open-button'),
      onPressed: _open,
      icon: const Icon(Icons.open_in_new),
      label: const Text('Open'),
    );
  }
}
