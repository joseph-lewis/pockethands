// InstallAppBarAction — the Replit-style "Install / Open" app-bar action on
// `ProjectDetailScreen` (GoCode Build & Install APK Sub-PRD §3.2 / §3.5, T-IA6).
//
// It is the SOLID gate's UI: it watches the cached detect result and renders
// NOTHING unless the server says the repo is installable. When installable it
// shows:
//   - "Open"  if the resolved applicationId is already installed (§3.5), or
//   - "Install" otherwise → on tap, a multi-app picker (only for a real
//     monorepo with >1 candidate) then the live build sheet.
// After a successful install it invalidates the installed-state provider so the
// button flips Install→Open without a manual refresh.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'apk_build_service.dart';
import 'apk_build_sheet.dart';
import 'apk_crash.dart';
import 'apk_crash_dialog.dart';
import 'apk_crash_watcher.dart';
import 'apk_detect_service.dart';
import 'apk_error_dialog.dart';
import 'apk_installer.dart';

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

  ApkCrashKey _crashKey(String packageId) => ApkCrashKey(
        repo: fullName,
        packageId: packageId,
        gitProvider: gitProvider,
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detectAsync = ref.watch(apkDetectProvider(_query));
    return detectAsync.maybeWhen(
      data: (detect) {
        if (!detect.installable) return const SizedBox.shrink();
        final pkg = detect.packageId ?? '';
        if (pkg.isEmpty) {
          // Installed-state unknown (no resolvable packageId pre-build) →
          // default to Install; the build result resolves the id afterward.
          return _InstallButton(action: this, detect: detect, packageId: null);
        }
        final installed = ref.watch(apkInstalledProvider(pkg)).maybeWhen(
              data: (v) => v,
              orElse: () => false,
            );
        if (!installed) {
          return _InstallButton(action: this, detect: detect, packageId: pkg);
        }
        // Installed → "Open", plus a "crashed — fix?" chip when a runtime crash
        // was recorded for this repo's package (PRD §3.4). The chip lets the
        // user re-open the fix flow without re-launching.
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
      },
      // While probing — or on any probe failure — show nothing (err toward
      // hiding, PRD §3.2).
      orElse: () => const SizedBox.shrink(),
    );
  }

  /// Resolve the module to build (picker for a real monorepo), then drive the
  /// build sheet and flip the button on success.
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

  /// Show the runtime-crash dialog for an already-recorded [crash] and, if the
  /// user taps "Send to AI", seed a GoCode chat with the crash signature
  /// (PRD §3.4/§3.5). Used by both the "crashed — fix?" chip and the
  /// auto-surface on Open.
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
