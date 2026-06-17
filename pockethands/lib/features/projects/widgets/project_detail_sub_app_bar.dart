import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/cache_scope.dart';
import '../../apk_install/apk_detect_service.dart';
import '../../apk_install/apk_installed_provider.dart';
import '../../web_install/background_jobs_provider.dart';
import '../../web_install/web_detect_service.dart';

/// Slim secondary toolbar for ProjectDetailScreen (PRD §7.F8).
///
/// Displays the full project name unclipped, with Install/Open buttons
/// (F8b), a settings icon button and background-job indicator (F8c).
///
/// Mounted as the `bottom:` slot of the AppBar in project_detail_screen.dart (F8d).
class ProjectDetailSubAppBar extends ConsumerWidget
    implements PreferredSizeWidget {
  const ProjectDetailSubAppBar({
    super.key,
    required this.fullName,
    this.gitProvider = 'github',
    this.gitRef,
  });

  /// The `owner/repo` full name of the project.
  final String fullName;

  /// Git provider (`github` / `gitlab`).
  final String gitProvider;

  /// Optional branch/tag/sha. `null` → server uses default branch.
  final String? gitRef;

  @override
  Size get preferredSize => const Size.fromHeight(44);

  ApkDetectQuery get _apkQuery =>
      ApkDetectQuery(repo: fullName, gitProvider: gitProvider, ref: gitRef);

  WebDetectQuery get _webQuery =>
      WebDetectQuery(repo: fullName, gitProvider: gitProvider, ref: gitRef);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;

    // Watch detect providers — read-only, no new logic.
    final apkAsync = ref.watch(apkDetectProvider(_apkQuery));
    final webAsync = ref.watch(webDetectProvider(_webQuery));

    final apk = apkAsync.maybeWhen(data: (d) => d, orElse: () => null);
    final web = webAsync.maybeWhen(data: (d) => d, orElse: () => null);

    final androidInstallable = apk?.installable ?? false;
    final webInstallable = web?.installable ?? false;

    // Loading state: either provider is still loading.
    final isLoading = apkAsync.isLoading || webAsync.isLoading;

    // Background-job indicator (F8c): watch running jobs for this repo.
    final accountId = ref.watch(activeAccountIdProvider);
    final jobsAsync = ref.watch(
      runningBackgroundJobsForRepoProvider(
        (accountId: accountId, repoFullName: fullName),
      ),
    );
    final hasRunningJob = (jobsAsync.valueOrNull ?? const []).isNotEmpty;

    return Material(
      color: scheme.surface,
      elevation: 1,
      child: SafeArea(
        top: false,
        bottom: false,
        child: SizedBox(
          height: preferredSize.height,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    fullName,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                  ),
                ),
                const SizedBox(width: 8),
                _InstallOpenButtons(
                  isLoading: isLoading,
                  androidInstallable: androidInstallable,
                  webInstallable: webInstallable,
                  apk: apk,
                ),
                // Background-job indicator (F8c).
                if (hasRunningJob)
                  const Padding(
                    key: ValueKey('sub-appbar-job-indicator'),
                    padding: EdgeInsets.symmetric(horizontal: 4),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                // Settings icon button (F8c).
                IconButton(
                  key: const ValueKey('sub-appbar-settings'),
                  icon: const Icon(Icons.settings_outlined),
                  iconSize: 20,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  tooltip: 'Project settings',
                  onPressed: null, // action wired in F8d
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Read-only Install/Open button(s) for the sub-app-bar.
///
/// Shows nothing when neither target is installable.
/// Shows a loading indicator while detect is in-flight.
/// Shows Install or Open buttons based on detect state.
/// Tapping is a no-op in F8b — action wiring comes in F8d.
class _InstallOpenButtons extends ConsumerWidget {
  const _InstallOpenButtons({
    required this.isLoading,
    required this.androidInstallable,
    required this.webInstallable,
    required this.apk,
  });

  final bool isLoading;
  final bool androidInstallable;
  final bool webInstallable;
  final ApkDetectResult? apk;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (isLoading) {
      return const SizedBox(
        key: ValueKey('sub-appbar-loading'),
        width: 16,
        height: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }

    if (!androidInstallable && !webInstallable) {
      return const SizedBox.shrink(key: ValueKey('sub-appbar-hidden'));
    }

    final buttons = <Widget>[];

    // Android button
    if (androidInstallable) {
      final pkg = apk?.packageId ?? '';
      final installedAsync =
          pkg.isNotEmpty ? ref.watch(apkInstalledProvider(pkg)) : null;
      final androidInstalled = installedAsync?.maybeWhen(
            data: (v) => v,
            orElse: () => false,
          ) ??
          false;
      buttons.add(
        _SubAppBarButton(
          key: ValueKey('sub-appbar-android-${androidInstalled ? 'open' : 'install'}'),
          label: androidInstalled ? 'Open' : 'Install',
          onTap: null, // action wired in F8d
        ),
      );
    }

    // Web button
    if (webInstallable) {
      buttons.add(
        const _SubAppBarButton(
          key: ValueKey('sub-appbar-web-open'),
          label: 'Open',
          onTap: null, // action wired in F8d
        ),
      );
    }

    if (buttons.isEmpty) return const SizedBox.shrink();

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < buttons.length; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          buttons[i],
        ],
      ],
    );
  }
}

/// Compact outlined button used in the sub-app-bar.
class _SubAppBarButton extends StatelessWidget {
  const _SubAppBarButton({
    super.key,
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          border: Border.all(color: scheme.primary, width: 1),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w600,
              ),
        ),
      ),
    );
  }
}
