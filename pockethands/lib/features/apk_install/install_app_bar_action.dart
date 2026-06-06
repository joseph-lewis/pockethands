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

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'apk_build_service.dart';
import 'apk_build_sheet.dart';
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
        return installed
            ? _OpenButton(packageId: pkg)
            : _InstallButton(action: this, detect: detect, packageId: pkg);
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

class _OpenButton extends ConsumerWidget {
  const _OpenButton({required this.packageId});

  final String packageId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return TextButton.icon(
      key: const ValueKey('apk-open-button'),
      onPressed: () async {
        final messenger = ScaffoldMessenger.of(context);
        final installer = ref.read(apkInstallerProvider);
        bool launched = false;
        try {
          launched = await installer.openApp(packageId);
        } on ApkInstallException catch (e) {
          messenger.showSnackBar(SnackBar(content: Text(e.message)));
          return;
        }
        if (!launched) {
          messenger.showSnackBar(
            const SnackBar(content: Text("Couldn't open the app.")),
          );
        }
      },
      icon: const Icon(Icons.open_in_new),
      label: const Text('Open'),
    );
  }
}
