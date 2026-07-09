// WebBuildSheet — the live "Install (Web)" build sheet (GoCode Web App
// Build→Host→Install Sub-PRD §2.2 / §3.6, T-W7). The web sibling of
// `ApkBuildSheet`. Opened from the multi-target Install action, it drives the
// full happy path end-to-end and times it (the operator's explicit ask):
//
//   start deploy → SSE stages (clone → detect → build → publish)
//                → ready: the site is LIVE at `https://<slug>...`
//
// Unlike the APK sheet there is NO device download/install step — the site is
// published server-side. Everything is driven through the injectable
// [webBuildServiceProvider] so widget tests can run the whole flow with a
// scripted stream — no live server. A failed build lands on the failure card
// with the classified reason; the caller picks up the result for the "Send to
// AI" self-heal (web_error_dialog.dart).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/cache_scope.dart';
import '../../core/server/server_config.dart';
import '../../core/widgets/timing_breakdown.dart';
import 'background_jobs_provider.dart';
import 'web_build_service.dart';

/// What the sheet returns to its caller (the Install action) on close.
@immutable
class WebDeployOutcome {
  const WebDeployOutcome({
    required this.success,
    this.result,
    this.message,
    this.elapsed = Duration.zero,
  });

  final bool success;

  /// The terminal deploy result — present on success and on a classified
  /// failure (so the caller can seed its "Send to AI" chat).
  final WebDeployResult? result;

  /// A human error message on failure.
  final String? message;

  /// Wall-clock time for the whole deploy (the headline timing).
  final Duration elapsed;
}

/// The sheet's coarse phase — selects which card body renders.
enum _Phase { preparing, building, success, failure }

class WebBuildSheet extends ConsumerStatefulWidget {
  const WebBuildSheet({
    super.key,
    required this.repo,
    required this.gitProvider,
    this.ref,
    this.moduleDir,
    this.slug,
    this.resumeDeployId,
  });

  final String repo;
  final String gitProvider;
  final String? ref;

  /// The chosen module dir (from the multi-app picker, or the detect default).
  final String? moduleDir;

  /// The suggested slug to request (the server allocates/collides as needed).
  final String? slug;

  /// Existing server deploy id when re-opening a background job from the app bar.
  final String? resumeDeployId;

  /// Open the sheet and resolve with the [WebDeployOutcome] (or `null` if the
  /// platform popped it without a result).
  static Future<WebDeployOutcome?> show(
    BuildContext context, {
    required String repo,
    required String gitProvider,
    String? ref,
    String? moduleDir,
    String? slug,
    String? resumeDeployId,
  }) {
    return showModalBottomSheet<WebDeployOutcome>(
      context: context,
      isScrollControlled: true,
      isDismissible: true,
      enableDrag: true,
      builder: (_) => WebBuildSheet(
        repo: repo,
        gitProvider: gitProvider,
        ref: ref,
        moduleDir: moduleDir,
        slug: slug,
        resumeDeployId: resumeDeployId,
      ),
    );
  }

  @override
  ConsumerState<WebBuildSheet> createState() => _WebBuildSheetState();
}

class _WebBuildSheetState extends ConsumerState<WebBuildSheet> {
  _Phase _phase = _Phase.preparing;
  String? _deployId;
  String? _currentStage;
  final Set<String> _completedStages = <String>{};
  String? _errorMessage;
  WebDeployResult? _result;
  late final TextEditingController _slugController;
  Timer? _slugDebounce;
  // ignore: unused_field
  WebSlugCheck? _slugCheck;
  // ignore: unused_field
  bool _slugChecking = false;

  final Stopwatch _stopwatch = Stopwatch();
  Timer? _ticker;
  Duration _elapsed = Duration.zero;

  /// BUGA-2 — if the SSE stream produces zero events (stage change OR
  /// heartbeat) for this long, the deploy is treated as dead server-side.
  /// The operator-reported "7800s" hang had zero server progress and no way
  /// out; this timer + the Cancel button below fix that.
  static const Duration _stallWindow = Duration(seconds: 120);
  Timer? _stallTimer;
  StreamSubscription<WebDeployEvent>? _streamSub;

  @override
  void initState() {
    super.initState();
    _slugController = TextEditingController(text: widget.slug ?? '');
    _slugController.addListener(_onSlugChanged);
    if ((widget.slug ?? '').isNotEmpty) {
      _slugDebounce = Timer(const Duration(milliseconds: 10), _checkSlug);
    }
    _stopwatch.start();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _elapsed = _stopwatch.elapsed);
    });
    // Kick the deploy on the first frame — for a fresh sheet this calls
    // `startDeploy`, and when reopening a background job it resumes the
    // existing `resumeDeployId`. Either way `_run()` arms the SSE stream +
    // stall timer (BUGA-2) so the sheet is never stuck in `preparing`.
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_run()));
  }

  @override
  void dispose() {
    _slugDebounce?.cancel();
    _slugController.removeListener(_onSlugChanged);
    _slugController.dispose();
    _ticker?.cancel();
    _stopwatch.stop();
    _stallTimer?.cancel();
    unawaited(_streamSub?.cancel());
    super.dispose();
  }

  void _stopTimer() {
    _ticker?.cancel();
    _ticker = null;
    _stopwatch.stop();
    _elapsed = _stopwatch.elapsed;
  }

  /// (Re)arms the stall timer — called once when streaming starts and again
  /// on every SSE event (stage change or heartbeat) received in [_run]'s
  /// listen loop. If [_stallWindow] elapses with no event, the deploy is
  /// treated as dead and the sheet flips to the failure card.
  void _resetStallTimer() {
    _stallTimer?.cancel();
    _stallTimer = Timer(_stallWindow, _onStall);
  }

  void _onStall() {
    if (!mounted) return;
    unawaited(_streamSub?.cancel());
    _streamSub = null;
    _fail(
      'The deploy stopped responding — it may have failed on the server.',
    );
  }

  void _onSlugChanged() {
    _slugDebounce?.cancel();
    final slug = _slugController.text.trim();
    setState(() {
      _slugCheck = null;
      _slugChecking = slug.isNotEmpty;
    });
    if (slug.isEmpty) return;
    _slugDebounce = Timer(const Duration(milliseconds: 300), _checkSlug);
  }

  Future<void> _checkSlug() async {
    final slug = _slugController.text.trim();
    if (slug.isEmpty) return;
    final buildService = ref.read(webBuildServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      final check = await buildService.checkSlug(baseUrl: baseUrl, slug: slug);
      if (!mounted || _slugController.text.trim() != slug) return;
      setState(() {
        _slugCheck = check;
        _slugChecking = false;
      });
    } catch (_) {
      if (!mounted || _slugController.text.trim() != slug) return;
      setState(() {
        _slugCheck = const WebSlugCheck(available: false, reason: 'unreachable');
        _slugChecking = false;
      });
    }
  }

  Future<void> _run() async {
    final buildService = ref.read(webBuildServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;

    // 1. start the deploy, or resume an existing background deploy ----------
    final String deployId;
    if (widget.resumeDeployId != null) {
      deployId = widget.resumeDeployId!;
    } else {
      try {
        final handle = await buildService.startDeploy(
          baseUrl: baseUrl,
          repo: widget.repo,
          gitProvider: widget.gitProvider,
          ref: widget.ref,
          moduleDir: widget.moduleDir,
          slug: widget.slug,
        );
        deployId = handle.deployId;
      } on WebBuildException catch (e) {
        return _fail(
          e.isInFlight
              ? 'You already have a deploy running. Wait for it to finish.'
              : e.message,
        );
      }
    }
    if (!mounted) return;
    setState(() {
      _deployId = deployId;
      _phase = _Phase.building;
      _currentStage = WebDeployStage.cloning;
    });

    // 2. tail the SSE stages ------------------------------------------------
    WebDeployResult? terminal;
    var stalled = false;
    _resetStallTimer();
    final completer = Completer<void>();
    _streamSub = buildService
        .streamDeploy(baseUrl: baseUrl, deployId: deployId)
        .listen(
      (ev) {
        _resetStallTimer();
        if (ev.isHeartbeat) return;
        if (ev.isTerminal) {
          terminal = WebDeployResult.fromJson(ev.data);
          if (!completer.isCompleted) completer.complete();
          return;
        }
        _onStage(ev.stage);
      },
      onError: (_) {
        if (!completer.isCompleted) completer.complete();
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete();
      },
    );
    await completer.future;
    _stallTimer?.cancel();
    unawaited(_streamSub?.cancel());
    _streamSub = null;
    // _onStall() already flipped the phase to failure — don't stomp it.
    stalled = _phase == _Phase.failure;
    if (stalled) return;

    // `terminal` is captured by the stream closure above, so Dart can't
    // type-promote it after a null check — copy into a fresh local first.
    final result = terminal ?? await _safeResult(buildService, baseUrl, deployId);
    if (result == null) return _fail('The deploy ended unexpectedly.');
    if (result.isError) return _failResult(result);

    // 3. done — the site is live -------------------------------------------
    if (!mounted) return;
    setState(() {
      _stopTimer();
      _completedStages.addAll(WebDeployStage.ordered);
      _currentStage = null;
      _phase = _Phase.success;
      _result = result;
    });
    debugPrint(
      '[web-install] ready repo=${widget.repo} slug=${result.slug} '
      'url=${result.url} wall=${_elapsed.inMilliseconds}ms '
      'serverStages=${result.timingsMs}',
    );
  }

  Future<WebDeployResult?> _safeResult(
    WebBuildService service,
    String baseUrl,
    String deployId,
  ) async {
    try {
      return await service.getResult(baseUrl: baseUrl, deployId: deployId);
    } catch (_) {
      return null;
    }
  }

  void _onStage(String stage) {
    if (!mounted) return;
    final idx = WebDeployStage.ordered.indexOf(stage);
    setState(() {
      _currentStage = stage;
      if (idx > 0) {
        _completedStages.addAll(WebDeployStage.ordered.sublist(0, idx));
      }
    });
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _stopTimer();
      _phase = _Phase.failure;
      _errorMessage = message;
    });
    debugPrint('[web-install] fail repo=${widget.repo} reason=$message');
  }

  void _failResult(WebDeployResult result) {
    if (!mounted) return;
    setState(() {
      _stopTimer();
      _phase = _Phase.failure;
      _result = result;
      _errorMessage = result.classified?['hint'] ??
          result.errorReason ??
          'The web build failed.';
    });
    debugPrint(
      '[web-install] fail repo=${widget.repo} stage=${result.errorStage} '
      'reason=${result.errorReason}',
    );
  }

  void _close(WebDeployOutcome outcome) =>
      Navigator.of(context).pop(outcome);

  String get _elapsedLabel {
    final s = _elapsed.inMilliseconds / 1000.0;
    return '${s.toStringAsFixed(1)}s';
  }

  /// While a deploy is in flight ([_deployId] is set and we're still
  /// preparing/building) a pop attempt (drag-dismiss or barrier-tap, since
  /// the sheet is now dismissible per BUGA-1) must NOT just discard the job
  /// server-side — it should behave exactly like "Run in background".
  bool get _inFlight =>
      _deployId != null &&
      (_phase == _Phase.preparing || _phase == _Phase.building);

  /// The route allows the pop unconditionally (matches `isDismissible: true,
  /// enableDrag: true` above); by the time [onPopInvokedWithResult] fires the
  /// pop has already happened, so we just register the background job (if a
  /// deploy was in flight) without attempting a second `Navigator.pop`.
  Future<void> _handlePopInvoked(bool didPop, WebDeployOutcome? result) async {
    if (!didPop || !_inFlight) return;
    await _registerBackgroundJobOnly();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return PopScope<WebDeployOutcome>(
      canPop: true,
      onPopInvokedWithResult: _handlePopInvoked,
      child: SafeArea(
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
                  Text(
                    _elapsedLabel,
                    key: const ValueKey('web-build-timer'),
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
                style:
                    text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 16),
              _body(scheme, text),
            ],
          ),
        ),
      ),
    );
  }

  String get _title {
    switch (_phase) {
      case _Phase.preparing:
        return 'Starting deploy…';
      case _Phase.building:
        return 'Building site';
      case _Phase.success:
        return 'Live';
      case _Phase.failure:
        return 'Build failed';
    }
  }

  Widget _body(ColorScheme scheme, TextTheme text) {
    switch (_phase) {
      case _Phase.preparing:
      case _Phase.building:
        return _stagesChecklist(scheme, text);
      case _Phase.success:
        return _successBody(scheme, text);
      case _Phase.failure:
        return _failureBody(scheme, text);
    }
  }

  Widget _stagesChecklist(ColorScheme scheme, TextTheme text) {
    return Column(
      key: const ValueKey('web-build-stages'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final stage in WebDeployStage.ordered)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                _stageIcon(stage, scheme),
                const SizedBox(width: 12),
                Text(
                  WebDeployStage.label(stage),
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
        if (_deployId != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  key: const ValueKey('web-cancel-button'),
                  onPressed: _cancel,
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                TextButton.icon(
                  key: const ValueKey('web-run-in-background-button'),
                  icon: const Icon(Icons.cloud_sync_outlined, size: 18),
                  label: const Text('Run in background'),
                  onPressed: _runInBackground,
                ),
              ],
            ),
          ),
      ],
    );
  }

  /// BUGA-2 — stop listening and close immediately with a cancelled outcome.
  /// The server job may keep running; that's acceptable — we do NOT block the
  /// close on a server ack (the whole point is to give the user a way out of
  /// a wedged sheet).
  void _cancel() {
    _stallTimer?.cancel();
    unawaited(_streamSub?.cancel());
    _streamSub = null;
    _stopTimer();
    if (!mounted) return;
    _close(WebDeployOutcome(
      success: false,
      message: 'Cancelled',
      elapsed: _elapsed,
    ));
  }

  Future<void> _runInBackground() async {
    await _registerBackgroundJobOnly();
    if (!mounted) return;
    _close(const WebDeployOutcome(
      success: false,
      message: 'Running in background',
    ));
  }

  /// Persists the background-job row for the in-flight deploy without
  /// touching navigation. Used both by the explicit "Run in background"
  /// button (which then also closes the sheet itself) and by the
  /// drag/barrier-dismiss [PopScope] handler (where the pop has already
  /// happened by the time we get called).
  Future<void> _registerBackgroundJobOnly() async {
    final deployId = _deployId;
    if (deployId == null) return;
    final accountId = ref.read(activeAccountIdProvider);
    if (accountId == null) return;
    await registerBackgroundJob(
      ref,
      accountId,
      deployId,
      'web_deploy',
      widget.repo,
      widget.gitProvider,
      gitRef: widget.ref,
      moduleDir: widget.moduleDir,
    );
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

  Widget _successBody(ColorScheme scheme, TextTheme text) {
    final result = _result;
    final url = result?.url;
    return Column(
      key: const ValueKey('web-build-success'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.check_circle, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Live in $_elapsedLabel',
                style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (url != null && url.isNotEmpty)
          Text(
            url,
            style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            overflow: TextOverflow.ellipsis,
          ),
        if (result?.timingsMs != null && result!.timingsMs.isNotEmpty) ...[
          const SizedBox(height: 12),
          TimingBreakdown(timingsMs: result.timingsMs),
        ],
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            key: const ValueKey('web-build-done-button'),
            onPressed: () => _close(WebDeployOutcome(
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
      key: const ValueKey('web-build-failure'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.error_outline, color: scheme.error),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _errorMessage ?? 'The web build failed.',
                style: text.bodyMedium,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: const ValueKey('web-build-close-button'),
            onPressed: () => _close(WebDeployOutcome(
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
}
