// ApkBuildSheet — the live "Install" build sheet (GoCode Build & Install APK
// Sub-PRD §2 / §3.5, T-IA6). Opened from the Install action on
// `ProjectDetailScreen`, it drives the full happy path end-to-end and times it
// (the operator's explicit ask):
//
//   start build → SSE stages (clone → detect → build → sign → finalize)
//                → download the signed APK (sha256-verified)
//                → hand it to the native installer
//                → show the total elapsed time; the caller flips Install→Open.
//
// Everything is driven through the injectable [apkBuildServiceProvider] /
// [apkInstallerProvider] so widget tests can run the whole flow with a scripted
// stream and a fake installer — no live server or device. A failed build lands
// on the failure card with the classified reason; the richer "Send to AI"
// self-heal action is wired in T-IA7 (this sheet returns the failure result so
// that task can pick it up).

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/cache_scope.dart';
import '../../core/server/server_config.dart';
import '../web_install/background_jobs_provider.dart';
import 'apk_build_service.dart';
import 'apk_installer.dart';

/// What the sheet returns to its caller (the Install action) on close.
@immutable
class ApkInstallOutcome {
  const ApkInstallOutcome({
    required this.success,
    this.result,
    this.message,
    this.elapsed = Duration.zero,
  });

  final bool success;

  /// The terminal build result — present on success and on a classified
  /// failure (so T-IA7 can seed its "Send to AI" chat).
  final ApkBuildResult? result;

  /// A human error message on failure.
  final String? message;

  /// Wall-clock time for the whole install (the headline timing).
  final Duration elapsed;
}

/// The sheet's coarse phase — selects which card body renders.
enum _Phase { preparing, building, transferring, installing, success, failure }

class ApkBuildSheet extends ConsumerStatefulWidget {
  const ApkBuildSheet({
    super.key,
    required this.repo,
    required this.gitProvider,
    this.ref,
    this.moduleDir,
    this.resumeBuildId,
  });

  final String repo;
  final String gitProvider;
  final String? ref;

  /// The chosen module dir (from the multi-app picker, or the detect default).
  final String? moduleDir;

  /// Existing server build id when re-opening a background job from the app bar.
  final String? resumeBuildId;

  /// Open the sheet and resolve with the [ApkInstallOutcome] (or `null` if the
  /// platform popped it without a result).
  static Future<ApkInstallOutcome?> show(
    BuildContext context, {
    required String repo,
    required String gitProvider,
    String? ref,
    String? moduleDir,
    String? resumeBuildId,
  }) {
    return showModalBottomSheet<ApkInstallOutcome>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      builder: (_) => ApkBuildSheet(
        repo: repo,
        gitProvider: gitProvider,
        ref: ref,
        moduleDir: moduleDir,
        resumeBuildId: resumeBuildId,
      ),
    );
  }

  @override
  ConsumerState<ApkBuildSheet> createState() => _ApkBuildSheetState();
}

class _ApkBuildSheetState extends ConsumerState<ApkBuildSheet> {
  _Phase _phase = _Phase.preparing;
  String? _buildId;
  String? _currentStage;
  final Set<String> _completedStages = <String>{};
  int _transferReceived = 0;
  int _transferTotal = 0;
  String? _errorMessage;
  ApkBuildResult? _result;

  final Stopwatch _stopwatch = Stopwatch();
  Timer? _ticker;
  Duration _elapsed = Duration.zero;

  @override
  void initState() {
    super.initState();
    _stopwatch.start();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _elapsed = _stopwatch.elapsed);
    });
    // Kick the flow after the first frame so `ref` is fully ready.
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_run()));
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _stopwatch.stop();
    super.dispose();
  }

  void _stopTimer() {
    _ticker?.cancel();
    _ticker = null;
    _stopwatch.stop();
    _elapsed = _stopwatch.elapsed;
  }

  Future<void> _run() async {
    final buildService = ref.read(apkBuildServiceProvider);
    final installer = ref.read(apkInstallerProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;

    // 1. start the build, or resume an existing background build -----------
    final String buildId;
    if (widget.resumeBuildId != null) {
      buildId = widget.resumeBuildId!;
    } else {
      try {
        buildId = await buildService.startBuild(
          baseUrl: baseUrl,
          repo: widget.repo,
          gitProvider: widget.gitProvider,
          ref: widget.ref,
          moduleDir: widget.moduleDir,
        );
      } on ApkBuildException catch (e) {
        return _fail(
          e.isInFlight
              ? 'You already have a build running. Wait for it to finish.'
              : e.message,
        );
      }
    }
    if (!mounted) return;
    setState(() {
      _buildId = buildId;
      _phase = _Phase.building;
      _currentStage = ApkBuildStage.cloning;
    });

    // 2. tail the SSE stages ------------------------------------------------
    ApkBuildResult? terminal;
    try {
      await for (final ev in buildService.streamBuild(
        baseUrl: baseUrl,
        buildId: buildId,
      )) {
        if (ev.isHeartbeat) continue;
        if (ev.isTerminal) {
          terminal = ApkBuildResult.fromJson(ev.data);
          break;
        }
        _onStage(ev.stage);
      }
    } catch (e) {
      // The stream dropped — fall back to the /result endpoint before failing.
      terminal = await _safeResult(buildService, baseUrl, buildId);
      if (terminal == null) return _fail('Lost the build connection.');
    }
    terminal ??= await _safeResult(buildService, baseUrl, buildId);
    if (terminal == null) return _fail('The build ended unexpectedly.');
    if (terminal.isError) return _failResult(terminal);

    // 3. download the signed APK (sha256-verified) --------------------------
    if (!mounted) return;
    setState(() {
      _phase = _Phase.transferring;
      _completedStages.addAll(ApkBuildStage.ordered);
      _currentStage = null;
    });
    final File apk;
    try {
      apk = await buildService.downloadApk(
        baseUrl: baseUrl,
        buildId: buildId,
        apkUrl: terminal.apkUrl ?? '/api/v1/apk/build/$buildId/apk',
        expectedSha256: terminal.sha256,
        expectedSize: terminal.size,
        onProgress: _onTransfer,
      );
    } on ApkBuildException catch (e) {
      return _fail(e.message);
    }

    // 4. native install -----------------------------------------------------
    if (!mounted) return;
    setState(() => _phase = _Phase.installing);
    try {
      final granted = await installer.canInstall();
      if (!granted) {
        await installer.requestInstallPermission();
      }
      await installer.installApk(apk.path);
    } on ApkInstallException catch (e) {
      return _fail(e.message);
    }

    // 5. done ---------------------------------------------------------------
    if (!mounted) return;
    setState(() {
      _stopTimer();
      _phase = _Phase.success;
      _result = terminal;
    });
    debugPrint(
      '[apk-install] ok repo=${widget.repo} pkg=${terminal.packageId} '
      'wall=${_elapsed.inMilliseconds}ms serverStages=${terminal.timingsMs}',
    );
  }

  Future<ApkBuildResult?> _safeResult(
    ApkBuildService service,
    String baseUrl,
    String buildId,
  ) async {
    try {
      return await service.getResult(baseUrl: baseUrl, buildId: buildId);
    } catch (_) {
      return null;
    }
  }

  void _onStage(String stage) {
    if (!mounted) return;
    final idx = ApkBuildStage.ordered.indexOf(stage);
    setState(() {
      _currentStage = stage;
      if (idx > 0) {
        _completedStages.addAll(ApkBuildStage.ordered.sublist(0, idx));
      }
    });
  }

  void _onTransfer(int received, int total) {
    if (!mounted) return;
    setState(() {
      _transferReceived = received;
      _transferTotal = total;
    });
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _stopTimer();
      _phase = _Phase.failure;
      _errorMessage = message;
    });
    debugPrint('[apk-install] fail repo=${widget.repo} reason=$message');
  }

  void _failResult(ApkBuildResult result) {
    if (!mounted) return;
    setState(() {
      _stopTimer();
      _phase = _Phase.failure;
      _result = result;
      _errorMessage = result.classified?['hint'] ??
          result.errorReason ??
          'The build failed.';
    });
    debugPrint(
      '[apk-install] fail repo=${widget.repo} stage=${result.errorStage} '
      'reason=${result.errorReason}',
    );
  }

  void _close(ApkInstallOutcome outcome) =>
      Navigator.of(context).pop(outcome);

  String get _elapsedLabel {
    final s = _elapsed.inMilliseconds / 1000.0;
    return '${s.toStringAsFixed(1)}s';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _title,
                    style: text.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                // Live timer — visible throughout (the "time it" requirement).
                Text(
                  _elapsedLabel,
                  key: const ValueKey('apk-build-timer'),
                  style: text.titleMedium?.copyWith(
                    color: scheme.primary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              widget.repo,
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 16),
            _body(scheme, text),
          ],
        ),
      ),
    );
  }

  String get _title {
    switch (_phase) {
      case _Phase.preparing:
        return 'Starting build…';
      case _Phase.building:
        return 'Building app';
      case _Phase.transferring:
        return 'Downloading APK';
      case _Phase.installing:
        return 'Installing';
      case _Phase.success:
        return 'Installed';
      case _Phase.failure:
        return 'Build failed';
    }
  }

  Widget _body(ColorScheme scheme, TextTheme text) {
    switch (_phase) {
      case _Phase.preparing:
      case _Phase.building:
        return _stagesChecklist(scheme, text);
      case _Phase.transferring:
        return _transferBody(scheme, text);
      case _Phase.installing:
        return Row(
          children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Android will ask you to confirm the install.',
                style: text.bodyMedium,
              ),
            ),
          ],
        );
      case _Phase.success:
        return _successBody(scheme, text);
      case _Phase.failure:
        return _failureBody(scheme, text);
    }
  }

  Widget _stagesChecklist(ColorScheme scheme, TextTheme text) {
    return Column(
      key: const ValueKey('apk-build-stages'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final stage in ApkBuildStage.ordered)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                _stageIcon(stage, scheme),
                const SizedBox(width: 12),
                Text(
                  ApkBuildStage.label(stage),
                  style: text.bodyMedium?.copyWith(
                    color: _completedStages.contains(stage) ||
                            _currentStage == stage
                        ? scheme.onSurface
                        : scheme.onSurfaceVariant,
                    fontWeight: _currentStage == stage
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
        if (_buildId != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: const ValueKey('apk-run-in-background-button'),
                icon: const Icon(Icons.cloud_sync_outlined, size: 18),
                label: const Text('Run in background'),
                onPressed: _runInBackground,
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _runInBackground() async {
    final buildId = _buildId;
    if (buildId == null) return;
    final accountId = ref.read(activeAccountIdProvider);
    if (accountId != null) {
      await registerBackgroundJob(
        ref,
        accountId,
        buildId,
        'apk_build',
        widget.repo,
        widget.gitProvider,
        gitRef: widget.ref,
        moduleDir: widget.moduleDir,
      );
    }
    if (!mounted) return;
    _close(const ApkInstallOutcome(
      success: false,
      message: 'Running in background',
    ));
  }

  Widget _stageIcon(String stage, ColorScheme scheme) {
    if (_completedStages.contains(stage)) {
      return Icon(Icons.check_circle, size: 20, color: scheme.primary);
    }
    if (_currentStage == stage) {
      return const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return Icon(Icons.circle_outlined, size: 20, color: scheme.outlineVariant);
  }

  Widget _transferBody(ColorScheme scheme, TextTheme text) {
    final value =
        _transferTotal > 0 ? _transferReceived / _transferTotal : null;
    return Column(
      key: const ValueKey('apk-build-transfer'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LinearProgressIndicator(value: value),
        const SizedBox(height: 8),
        Text(
          _transferTotal > 0
              ? '${_mb(_transferReceived)} / ${_mb(_transferTotal)} MB'
              : '${_mb(_transferReceived)} MB',
          style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _successBody(ColorScheme scheme, TextTheme text) {
    final result = _result;
    return Column(
      key: const ValueKey('apk-build-success'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.check_circle, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Done in $_elapsedLabel',
                style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (result?.versionName != null)
          Text(
            'Version ${result!.versionName}'
            '${result.versionCode != null ? ' (${result.versionCode})' : ''}',
            style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            key: const ValueKey('apk-build-done-button'),
            onPressed: () => _close(ApkInstallOutcome(
              success: true,
              result: result,
              elapsed: _elapsed,
            )),
            child: const Text('Done'),
          ),
        ),
      ],
    );
  }

  Widget _failureBody(ColorScheme scheme, TextTheme text) {
    return Column(
      key: const ValueKey('apk-build-failure'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.error_outline, color: scheme.error),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _errorMessage ?? 'The build failed.',
                style: text.bodyMedium,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: const ValueKey('apk-build-close-button'),
            onPressed: () => _close(ApkInstallOutcome(
              success: false,
              result: _result,
              message: _errorMessage,
              elapsed: _elapsed,
            )),
            child: const Text('Close'),
          ),
        ),
      ],
    );
  }

  static String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);
}
