// Agent Config Sync screen — tracker line T-AP-D2, PRD §7 Phase D of
// POCKETHANDS_AGENT_PROVISIONING_PLAN.md.
//
// One-screen settings tile that lets the signed-in user import the
// portable subset of an OpenHands-cloned repo (`.cursor/`, `.claude/`,
// `pockethands/.openhands/microagents/`) into their per-user namespace
// on the server. The actual file walking lives behind
// `AgentConfigSyncService` (T-AP-D1); this screen is just the UI shell:
//
//   - "Last synced: …" subtitle (read from
//     `GET /api/v1/admin/agent-config/last-sync-status` on first build)
//   - Three stat cards (rules / skills / MCP servers synced)
//   - Skipped / errors / notes (portability warnings) collapsibles
//   - Repo-path text field (defaults blank; the server treats blank as
//     "use the active conversation's cloned-repo root")
//   - "Dry run" toggle — preview without writing
//   - "Sync now" FilledButton → POSTs and re-fetches the status row
//
// Mounted standalone at `/settings/agent-config-sync`; T-AP-D3 wires
// the route + a sibling ListTile into the Settings drawer.
//
// Per-user isolation is handled by the auth interceptor (PRD §3.6).
// Every list / sync call runs against the active GitHub user's
// namespace; two signed-in accounts never see each other's results.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import '../../conversations/at_autocomplete_controller.dart'
    show kDefaultSandboxRoot;
import '../../projects/app_conversations_service.dart';
import 'agent_config_sync_service.dart';

// ─── Screen state + controller ────────────────────────────────────

@immutable
class AgentConfigSyncScreenState {
  const AgentConfigSyncScreenState({
    this.isLoadingStatus = false,
    this.isSyncing = false,
    this.hasNeverSynced = false,
    this.lastResult,
    this.unauthorized = false,
    this.lastError,
    this.localInfo,
  });

  /// True while the initial `GET .../last-sync-status` is in flight.
  final bool isLoadingStatus;

  /// True while a `POST .../sync` is in flight (drives the button
  /// spinner and disables the form).
  final bool isSyncing;

  /// Server reported 404 from `last-sync-status` — the active user
  /// has not yet run a sync. Empty-state copy renders instead of
  /// zero-count stat cards.
  final bool hasNeverSynced;

  /// Most recent successful sync OR last-sync-status payload. Cleared
  /// on a fresh load failure.
  final AgentConfigSyncResult? lastResult;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Most recent error message (null after a successful refresh).
  /// Drives the RED [_ErrorBanner] — reserved for genuine failures
  /// (real 4xx/5xx from the sync endpoint, status-load errors).
  final String? lastError;

  /// Non-error, informational message for client-side preconditions
  /// (e.g. "nothing to sync yet — start a chat from a project"). Drives
  /// the neutral [_InfoBanner], NOT the red error banner, so a normal
  /// empty state never reads as broken.
  final String? localInfo;

  AgentConfigSyncScreenState copyWith({
    bool? isLoadingStatus,
    bool? isSyncing,
    bool? hasNeverSynced,
    AgentConfigSyncResult? lastResult,
    bool clearLastResult = false,
    bool? unauthorized,
    String? lastError,
    bool clearLastError = false,
    String? localInfo,
    bool clearLocalInfo = false,
  }) {
    return AgentConfigSyncScreenState(
      isLoadingStatus: isLoadingStatus ?? this.isLoadingStatus,
      isSyncing: isSyncing ?? this.isSyncing,
      hasNeverSynced: hasNeverSynced ?? this.hasNeverSynced,
      lastResult: clearLastResult ? null : (lastResult ?? this.lastResult),
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      localInfo: clearLocalInfo ? null : (localInfo ?? this.localInfo),
    );
  }
}

class AgentConfigSyncController
    extends StateNotifier<AgentConfigSyncScreenState> {
  AgentConfigSyncController({required Ref ref})
      : _ref = ref,
        super(const AgentConfigSyncScreenState());

  final Ref _ref;

  /// Fetch the "last sync status" row to render the header. 404 from
  /// the server means the active user has never synced — surface as
  /// [AgentConfigSyncScreenState.hasNeverSynced] so the UI shows
  /// empty-state copy instead of zero-filled stat cards.
  Future<void> refreshStatus() async {
    state = state.copyWith(
      isLoadingStatus: true,
      clearLastError: true,
      clearLocalInfo: true,
    );
    final service = _ref.read(agentConfigSyncServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.getLastSyncStatus(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case LastSyncStatusOk(:final result):
        state = state.copyWith(
          isLoadingStatus: false,
          unauthorized: false,
          hasNeverSynced: false,
          lastResult: result,
        );
      case LastSyncStatusNever():
        state = state.copyWith(
          isLoadingStatus: false,
          unauthorized: false,
          hasNeverSynced: true,
          clearLastResult: true,
        );
      case LastSyncStatusUnauthorized():
        state = state.copyWith(
          isLoadingStatus: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case LastSyncStatusError(:final message):
        state = state.copyWith(
          isLoadingStatus: false,
          lastError: message,
        );
      // 405LocalClear is a response to DELETE, never to GET — but the
      // sealed type requires exhaustive matching.
      case LastSyncStatus405LocalClear():
        state = state.copyWith(
          isLoadingStatus: false,
          hasNeverSynced: true,
          clearLastResult: true,
        );
    }
  }

  /// Surface a non-error, informational message (a client-side
  /// precondition such as "nothing to sync yet") via the dedicated
  /// `localInfo` channel so the screen renders it in the neutral
  /// [_InfoBanner] rather than the red [_ErrorBanner]. Called by the
  /// screen's pre-flight check when the `repo_path` field is blank —
  /// saves a guaranteed-400 round-trip AND avoids making a normal
  /// empty state look like a failure. Clears any stale error.
  void setLocalInfo(String message) {
    state = state.copyWith(localInfo: message, clearLastError: true);
  }

  /// POST a sync. On success, replaces [state.lastResult] with the
  /// fresh response (no need for a follow-up GET — the POST returns
  /// the same shape).
  ///
  /// [conversationId] (optional) rides along to the service so a new
  /// server can stage files straight out of that conversation's sandbox.
  /// Null = legacy repo_path-only body.
  ///
  /// An HTTP-200 body whose `errors` list is non-empty is a *failed*
  /// import wearing a success status code (the server fills
  /// `ImportResult.errors` instead of raising). Surface the FIRST error
  /// verbatim via [AgentConfigSyncScreenState.lastError] so the red
  /// [_ErrorBanner] renders it without the user having to expand
  /// anything — this is the "Sync complete — 0 items imported" bug fix.
  Future<SyncAgentConfigResult> sync({
    required String repoPath,
    required bool dryRun,
    String? conversationId,
  }) async {
    state = state.copyWith(
      isSyncing: true,
      clearLastError: true,
      clearLocalInfo: true,
    );
    final service = _ref.read(agentConfigSyncServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.sync(
      baseUrl: baseUrl,
      repoPath: repoPath,
      conversationId: conversationId,
      dryRun: dryRun,
    );
    if (!mounted) return r;
    switch (r) {
      case SyncAgentConfigOk(:final result):
        state = state.copyWith(
          isSyncing: false,
          unauthorized: false,
          hasNeverSynced: false,
          lastResult: result,
          // A 200 with errors is still a failure for the user — promote
          // the first error into the red banner. (lastError was cleared
          // at the top of this method, so passing null keeps it clear on
          // the genuinely-clean path.)
          lastError: result.hasErrors ? result.errors.first : null,
        );
      case SyncAgentConfigUnauthorized():
        state = state.copyWith(
          isSyncing: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case SyncAgentConfigError(:final message):
        state = state.copyWith(isSyncing: false, lastError: message);
    }
    return r;
  }

  /// Clear the persisted "last sync status" for the active user via
  /// `DELETE .../last-sync-status`. On success the screen drops to its
  /// never-synced empty state — the stale red "Errors" section, surfaced
  /// from a *past* failed sync by [refreshStatus]/`/last-sync-status`,
  /// disappears for good. This is distinct from [refreshStatus] (which
  /// only re-reads server state) and from the transient `lastError`
  /// [_ErrorBanner] (a live failed attempt that already self-clears on
  /// the next action). Returns the sealed result so the caller can show
  /// a confirmation SnackBar and surface auth/network failures.
  Future<LastSyncStatusResult> clearStatus() async {
    state = state.copyWith(
      isLoadingStatus: true,
      clearLastError: true,
      clearLocalInfo: true,
    );
    final service = _ref.read(agentConfigSyncServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.clearLastSyncStatus(baseUrl: baseUrl);
    if (!mounted) return r;
    switch (r) {
      case LastSyncStatusOk():
      case LastSyncStatusNever():
      // 405 = old server without DELETE endpoint — clear locally anyway.
      case LastSyncStatus405LocalClear():
        state = state.copyWith(
          isLoadingStatus: false,
          unauthorized: false,
          hasNeverSynced: true,
          clearLastResult: true,
          clearLastError: true,
        );
      case LastSyncStatusUnauthorized():
        state = state.copyWith(
          isLoadingStatus: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case LastSyncStatusError(:final message):
        state = state.copyWith(isLoadingStatus: false, lastError: message);
    }
    return r;
  }
}

final agentConfigSyncControllerProvider = StateNotifierProvider.autoDispose<
    AgentConfigSyncController, AgentConfigSyncScreenState>((ref) {
  final c = AgentConfigSyncController(ref: ref);
  // ignore: discarded_futures
  c.refreshStatus();
  return c;
});

// ─── Screen ───────────────────────────────────────────────────────

class AgentConfigSyncScreen extends ConsumerStatefulWidget {
  const AgentConfigSyncScreen({super.key});

  /// Route path — registered by T-AP-D3 in `app.dart`. Stable so deep
  /// links survive a future parent Settings tab refactor.
  static const String routePath = '/settings/agent-config-sync';
  static const String routeName = 'agent-config-sync';

  @override
  ConsumerState<AgentConfigSyncScreen> createState() =>
      _AgentConfigSyncScreenState();
}

class _AgentConfigSyncScreenState extends ConsumerState<AgentConfigSyncScreen> {
  late final TextEditingController _repoPath;
  bool _dryRun = false;

  /// True once the user manually edits the repo-path field — after that
  /// we stop auto-filling, even if the active-conversation lookup
  /// finishes late.
  bool _userTouchedRepoPath = false;

  /// True while the background "look up active conversation and derive a
  /// default repo_path" task is in flight. Drives the placeholder text
  /// in the input field so the user knows we're trying to help.
  bool _resolvingDefault = true;

  /// Set once [_resolveDefaultRepoPath] returns. Used by the helper text
  /// to switch between "Detecting…" and "Auto-filled from `conv-title`"
  /// vs "No active conversation found — enter a path." Doubles as the
  /// auto-resolved path: [_onSync] compares the live field text against
  /// it to decide whether the auto-fill is still untouched.
  String? _resolvedRepoPath;
  String? _resolvedFromConversationTitle;

  /// Conversation id (server UUID) of the active conversation the
  /// auto-resolved path came from. Sent as `conversation_id` in the sync
  /// POST ONLY while the path field still equals [_resolvedRepoPath] —
  /// a manual edit is an explicit override, so we omit it and the server
  /// falls back to the legacy repo_path transport.
  String? _resolvedConversationId;
  bool _resolveFinished = false;
  // True when the search returned active conversations but none of
  // them have a `selected_repository` (e.g. only freeform sandboxes
  // are running). The auto-fill DELIBERATELY leaves the field blank
  // in this case — see _resolveDefaultRepoPath for the why — and
  // _helperText surfaces a tailored message so the user understands
  // what to do next instead of staring at an unexplained empty field.
  bool _activeConversationsHaveNoRepo = false;

  @override
  void initState() {
    super.initState();
    _repoPath = TextEditingController();
    _repoPath.addListener(_onRepoPathChanged);
    // Kick off the active-conversation lookup. We deliberately do not
    // block the build — the screen renders immediately with an empty
    // field and a "Detecting…" helper, and fills the field in when (if)
    // the lookup succeeds.
    // ignore: discarded_futures
    _resolveDefaultRepoPath();
  }

  @override
  void dispose() {
    _repoPath.removeListener(_onRepoPathChanged);
    _repoPath.dispose();
    super.dispose();
  }

  void _onRepoPathChanged() {
    // Any text in the field that doesn't equal our resolved suggestion
    // means the user has typed — stop auto-filling forever.
    if (_repoPath.text != (_resolvedRepoPath ?? '')) {
      if (!_userTouchedRepoPath) {
        setState(() => _userTouchedRepoPath = true);
      }
    }
  }

  /// Derive a sensible default `repo_path` from the user's most-recent
  /// active conversation. The OpenHands server (see
  /// `agent_config_import/router.py`) requires `repo_path` to be under
  /// `/workspace/` or `/tmp/sandbox/`; leaving it blank produced a
  /// "HTTP 400" with a jargony message. We compute the path the same
  /// way the server's `get_project_dir()` does:
  ///
  /// `[kDefaultSandboxRoot]/[selected_repository-last-segment]`
  ///
  /// If no active conversation exists, or it lacks `selected_repository`,
  /// we leave the field blank and update the helper text to explain why.
  Future<void> _resolveDefaultRepoPath() async {
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(appConversationsServiceProvider);
    final result = await service.search(
      baseUrl: baseUrl,
      // Server vocabulary — see ActiveRunsScreen / app_conversations_service.dart.
      // We include both running flavours so we still find a path even
      // when the conversation is paused waiting on the user.
      statusIn: const ['running', 'awaiting_input', 'awaiting_user_input'],
      limit: 10,
    );
    if (!mounted) return;
    String? resolvedPath;
    String? resolvedTitle;
    String? resolvedConversationId;
    if (result is AppConversationsOk) {
      // Pick the most-recently-updated one. `lastUpdatedAt` may be null
      // when the server omits all timestamp fields — those rows go last.
      final items = [...result.items]..sort((a, b) {
        final ad = a.lastUpdatedAt;
        final bd = b.lastUpdatedAt;
        if (ad == null && bd == null) return 0;
        if (ad == null) return 1;
        if (bd == null) return -1;
        return bd.compareTo(ad); // DESC
      });
      for (final conv in items) {
        final repo = conv.selectedRepository;
        if (repo != null && repo.trim().isNotEmpty) {
          final repoName = repo.split('/').last.trim();
          if (repoName.isNotEmpty) {
            resolvedPath = '$kDefaultSandboxRoot/$repoName';
            resolvedTitle = conv.title;
            resolvedConversationId = conv.id;
            break;
          }
        }
      }
      // BUG FIX 2026-05-27: previously we fell back to
      // `kDefaultSandboxRoot` (`/workspace/project`) when active
      // conversations existed but none had a `selected_repository`.
      // That path is NEVER cloned on the server for a freeform
      // sandbox, so the sync immediately failed with
      // `repo_path /workspace/project does not exist`.
      //
      // Right behaviour: leave the field blank and tell the user
      // *why* in the helper text. The user can then either (a) start
      // a chat with a real repo and re-open this screen, or
      // (b) type a custom path manually pointing at a repo they
      // know is cloned somewhere under /workspace or /tmp/sandbox.
      final hadActiveConversations = items.isNotEmpty;
      final hadActiveButNoRepo =
          hadActiveConversations && resolvedPath == null;
      if (!mounted) return;
      setState(() {
        _resolvingDefault = false;
        _resolveFinished = true;
        _resolvedRepoPath = resolvedPath;
        _resolvedFromConversationTitle = resolvedTitle;
        _resolvedConversationId = resolvedConversationId;
        _activeConversationsHaveNoRepo = hadActiveButNoRepo;
      });
    } else {
      if (!mounted) return;
      setState(() {
        _resolvingDefault = false;
        _resolveFinished = true;
        _resolvedRepoPath = resolvedPath;
        _resolvedFromConversationTitle = resolvedTitle;
        _resolvedConversationId = resolvedConversationId;
        _activeConversationsHaveNoRepo = false;
      });
    }
    // Only auto-fill when the user hasn't typed anything yet.
    if (resolvedPath != null &&
        !_userTouchedRepoPath &&
        _repoPath.text.isEmpty) {
      _repoPath.text = resolvedPath;
      // Reset the touched flag — our own edit fired the listener.
      _userTouchedRepoPath = false;
    }
  }

  String _helperText() {
    if (_resolvingDefault) {
      return 'Detecting your active conversation…';
    }
    if (_resolvedRepoPath != null) {
      final title = _resolvedFromConversationTitle;
      if (title != null && title.isNotEmpty) {
        return 'Auto-filled from "$title". Edit if you want a different path.';
      }
      return 'Auto-filled from your most recent active conversation.';
    }
    if (_resolveFinished) {
      if (_activeConversationsHaveNoRepo) {
        // We found active conversations but they're all freeform
        // sandboxes — there's no repo cloned to sync from. Spell out
        // that having repos in GitHub/GitLab is NOT enough: this
        // screen reads from a repo cloned INTO an open chat, not from
        // the provider account directly. Give the actionable next step
        // instead of pre-filling a path the server will reject.
        return 'Nothing to sync yet. This screen imports config from a '
            'repo that\'s cloned into an open chat — not from your '
            'GitHub or GitLab account directly. Open a chat on one of '
            'your projects (Projects screen → pick a repo → start a '
            'chat), then come back. Or enter a server path manually '
            '(e.g. /workspace/project/my-repo).';
      }
      return 'No active chat to sync from. This screen imports config '
          'from a repo that\'s cloned into an open chat — not from your '
          'GitHub or GitLab account directly. Open a chat on one of your '
          'projects, then come back. Or enter a path under /workspace or '
          '/tmp/sandbox (e.g. /workspace/project/my-repo).';
    }
    return 'Path under /workspace or /tmp/sandbox on the server.';
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(agentConfigSyncControllerProvider);
    final ctrl = ref.read(agentConfigSyncControllerProvider.notifier);

    Widget body;
    if (state.isLoadingStatus && state.lastResult == null) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 120),
          Center(child: CircularProgressIndicator()),
          SizedBox(height: 16),
          Center(child: Text('Loading sync status…')),
        ],
      );
    } else if (state.unauthorized) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 96), _Unauthorized()],
      );
    } else {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          const _HeaderBlurb(),
          const SizedBox(height: 16),
          _LastSyncedRow(
            result: state.lastResult,
            hasNeverSynced: state.hasNeverSynced,
          ),
          const SizedBox(height: 16),
          _StatRow(result: state.lastResult),
          const SizedBox(height: 16),
          if (state.lastResult != null)
            _SkippedAndErrors(
              result: state.lastResult!,
              onDismissErrors: () => _onDismissErrors(ctrl, context),
            ),
          const Divider(height: 32),
          _SyncForm(
            repoPath: _repoPath,
            dryRun: _dryRun,
            onDryRunChanged: (v) => setState(() => _dryRun = v),
            isSyncing: state.isSyncing,
            helperText: _helperText(),
            isPathBlank: _repoPath.text.trim().isEmpty && !_resolvingDefault,
            onSyncPressed: () => _onSync(ctrl, context),
          ),
          if (state.localInfo != null && !state.unauthorized) ...[
            const SizedBox(height: 16),
            _InfoBanner(message: state.localInfo!),
          ],
          if (state.lastError != null && !state.unauthorized) ...[
            const SizedBox(height: 16),
            _ErrorBanner(message: state.lastError!),
          ],
          const SizedBox(height: 24),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Agent Config Sync'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: state.isLoadingStatus ? null : ctrl.refreshStatus,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: ctrl.refreshStatus,
        child: body,
      ),
    );
  }

  Future<void> _onSync(
    AgentConfigSyncController ctrl,
    BuildContext context,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final entered = _repoPath.text.trim();
    if (entered.isEmpty) {
      // Pre-flight: a blank repo_path is guaranteed to fail server-side
      // (FastAPI rejects with HTTP 400 because Path('').resolve() isn't
      // under the allowed sandbox roots). Skip the round-trip and tell
      // the user what to do instead.
      ctrl.setLocalInfo(_resolveFinished
          ? (_activeConversationsHaveNoRepo
              ? 'Nothing to sync yet. This screen imports config from a '
                  'repo that\'s cloned into an open chat — not from your '
                  'GitHub or GitLab account directly. Open a chat on one '
                  'of your projects (Projects screen → pick a repo → '
                  'start a chat), then come back. Or enter a server path '
                  'manually (e.g. /workspace/project/openhandapp).'
              : 'No active chat to sync from. This screen imports config '
                  'from a repo that\'s cloned into an open chat — not '
                  'from your GitHub or GitLab account directly. Open a '
                  'chat on one of your projects, then come back. Or enter '
                  'a path under /workspace or /tmp/sandbox '
                  '(e.g. /workspace/project/openhandapp).')
          : 'Still detecting your active conversation — try again in a moment, '
              'or enter a path under /workspace or /tmp/sandbox.');
      messenger?.showSnackBar(
        const SnackBar(content: Text('Please enter a repo path.')),
      );
      return;
    }
    // Send conversation_id ONLY while the field still holds the exact
    // auto-resolved path. A manual edit (even to another valid path) is
    // an explicit override — omit conversation_id so the server uses the
    // legacy repo_path transport the user asked for.
    final autoPath = _resolvedRepoPath;
    final conversationId = (autoPath != null && entered == autoPath)
        ? _resolvedConversationId
        : null;
    final r = await ctrl.sync(
      repoPath: entered,
      dryRun: _dryRun,
      conversationId: conversationId,
    );
    if (!context.mounted) return;
    switch (r) {
      case SyncAgentConfigOk(:final result):
        if (result.hasErrors) {
          // HTTP 200 + non-empty errors[] is a failed import, NOT a
          // success — never show "Sync complete — 0 items imported."
          // The controller already promoted errors.first into the red
          // banner; point the user at it.
          final n = result.errors.length;
          messenger?.showSnackBar(
            SnackBar(
              content: Text(
                'Sync finished with $n error${n == 1 ? '' : 's'} — '
                'see details below.',
              ),
            ),
          );
          return;
        }
        final label = _dryRun ? 'Dry run complete' : 'Sync complete';
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              '$label — ${result.totalSynced} item'
              '${result.totalSynced == 1 ? '' : 's'}'
              '${_dryRun ? ' would be imported' : ' imported'}.',
            ),
          ),
        );
      case SyncAgentConfigUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case SyncAgentConfigError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// Handle the "Dismiss" affordance on the historical-errors section:
  /// clear the persisted status server-side, then confirm. On success
  /// the red "Errors: N" section disappears (the controller flips to the
  /// never-synced empty state). Surfaces auth/network failures via a
  /// SnackBar instead of silently swallowing them.
  Future<void> _onDismissErrors(
    AgentConfigSyncController ctrl,
    BuildContext context,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await ctrl.clearStatus();
    if (!context.mounted) return;
    switch (r) {
      case LastSyncStatusOk():
      case LastSyncStatusNever():
        messenger?.showSnackBar(
          const SnackBar(content: Text('Cleared previous sync status.')),
        );
      // 🚩 HUMAN-NEEDED: the live server (patches-v69) does not yet have the
      // DELETE /last-sync-status endpoint — it returns HTTP 405. The client
      // clears state locally so the user isn't stuck. A full server-side
      // clear will take effect after Joseph redeploys WSL with patches-v70
      // (T3.5 in the tracker). See docs/test-reports/2026-06-09-five-bug-fix-e2e-report.md.
      case LastSyncStatus405LocalClear():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text(
              'Cleared (will fully clear after server update)',
            ),
            duration: Duration(seconds: 5),
          ),
        );
      case LastSyncStatusUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case LastSyncStatusError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

// ─── Sub-widgets ──────────────────────────────────────────────────

class _HeaderBlurb extends StatelessWidget {
  const _HeaderBlurb();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      'Imports portable rules/skills/MCP from the configs '
      '(.cursor/, .claude/, .openhands/microagents/) of the ONE repo '
      'cloned into your active chat — not a scan of all your '
      'GitHub/GitLab repos. Dedup by filename — never overwrites.',
      style: theme.textTheme.bodyMedium
          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
  }
}

class _LastSyncedRow extends StatelessWidget {
  const _LastSyncedRow({required this.result, required this.hasNeverSynced});
  final AgentConfigSyncResult? result;
  final bool hasNeverSynced;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    String text;
    if (hasNeverSynced || result == null) {
      text = 'Last synced: never';
    } else {
      final iso = result!.timestampIso;
      final rel = iso == null ? 'unknown' : _formatRelative(iso);
      text = 'Last synced: $rel';
    }
    return Row(
      children: [
        Icon(Icons.history, color: scheme.onSurfaceVariant, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }

  /// Best-effort relative formatter. We deliberately avoid pulling
  /// in `package:intl` for one usage — the server returns ISO-8601
  /// UTC and `DateTime.parse` handles that.
  static String _formatRelative(String iso) {
    final parsed = DateTime.tryParse(iso);
    if (parsed == null) return iso;
    final delta = DateTime.now().toUtc().difference(parsed.toUtc());
    if (delta.inSeconds < 60) return 'just now';
    if (delta.inMinutes < 60) {
      final m = delta.inMinutes;
      return '$m minute${m == 1 ? '' : 's'} ago';
    }
    if (delta.inHours < 24) {
      final h = delta.inHours;
      return '$h hour${h == 1 ? '' : 's'} ago';
    }
    final d = delta.inDays;
    return '$d day${d == 1 ? '' : 's'} ago';
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({required this.result});
  final AgentConfigSyncResult? result;

  @override
  Widget build(BuildContext context) {
    final r = result;
    return Row(
      children: [
        Expanded(
          child: _StatCard(
            label: 'Rules',
            value: r?.syncedRules ?? 0,
            icon: Icons.rule,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _StatCard(
            label: 'Skills',
            value: r?.syncedSkills ?? 0,
            icon: Icons.auto_awesome,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _StatCard(
            label: 'MCP servers',
            value: r?.syncedMcpServers ?? 0,
            icon: Icons.extension_outlined,
          ),
        ),
      ],
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
  });
  final String label;
  final int value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: scheme.primary, size: 20),
            const SizedBox(height: 6),
            Text(
              '$value',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              label,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _SkippedAndErrors extends StatelessWidget {
  const _SkippedAndErrors({required this.result, this.onDismissErrors});
  final AgentConfigSyncResult result;

  /// Tapped by the "Dismiss" button rendered BELOW the expanded error
  /// list (deliberately not in the tile's title row, where it competed
  /// with the expand gesture).
  /// Clears the *historical* persisted errors (from `/last-sync-status`),
  /// NOT the transient live-attempt [_ErrorBanner]. Null in contexts
  /// where dismissal isn't wired (none today, but keeps the widget
  /// reusable / test-friendly).
  final VoidCallback? onDismissErrors;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skippedTotal =
        result.skippedDuplicates + result.skippedNonPortable;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (skippedTotal > 0)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              'Skipped: $skippedTotal',
              style: theme.textTheme.bodyMedium,
            ),
            children: [
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Duplicates: ${result.skippedDuplicates}',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Non-portable: ${result.skippedNonPortable}',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
        if (result.hasErrors)
          ExpansionTile(
            // Key on the result identity so a NEW errors payload resets the
            // tile's internal expand/collapse state back to expanded even if
            // the user collapsed the previous one (ExpansionTile keeps its
            // State otherwise).
            key: ValueKey(
              'agent-config-sync-errors-tile-'
              '${result.timestampIso}-${result.errors.length}',
            ),
            tilePadding: EdgeInsets.zero,
            // Errors must be readable WITHOUT a tap — a collapsed
            // "Errors: 1" header hid the actual message and users walked
            // away thinking the sync succeeded.
            initiallyExpanded: true,
            title: Text(
              'Errors: ${result.errors.length}',
              style:
                  theme.textTheme.bodyMedium?.copyWith(color: scheme.error),
            ),
            children: [
              for (final e in result.errors)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.error_outline,
                    color: scheme.error,
                    size: 18,
                  ),
                  title: Text(
                    e,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              // Dismiss lives BELOW the error list (not in the title row)
              // so expanding/collapsing the tile never competes with the
              // button for the same tap target.
              if (onDismissErrors != null)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    key: const ValueKey('agent-config-sync-dismiss-errors'),
                    onPressed: onDismissErrors,
                    child: const Text('Dismiss'),
                  ),
                ),
            ],
          ),
        // Portability warnings ("Notes") — informational, NOT errors.
        // Newer servers explain skipped-but-expected content here, e.g.
        // "skills detected (N): … not yet supported here; they still
        // auto-load inside chats started from this repo." Without this
        // section the user sees "Skills: 0" under a header that claims
        // skills are imported, with the explanation invisible — so the
        // notes must be readable WITHOUT a tap (initiallyExpanded), but
        // never wear the red error styling: nothing failed.
        if (result.hasWarnings)
          ExpansionTile(
            // Same reset-on-new-payload trick as the errors tile above.
            key: ValueKey(
              'agent-config-sync-warnings-tile-'
              '${result.timestampIso}-${result.portabilityWarnings.length}',
            ),
            tilePadding: EdgeInsets.zero,
            initiallyExpanded: true,
            title: Text(
              'Notes: ${result.portabilityWarnings.length}',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.tertiary),
            ),
            children: [
              for (final w in result.portabilityWarnings)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.info_outline,
                    color: scheme.tertiary,
                    size: 18,
                  ),
                  title: Text(
                    w,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

class _SyncForm extends StatelessWidget {
  const _SyncForm({
    required this.repoPath,
    required this.dryRun,
    required this.onDryRunChanged,
    required this.isSyncing,
    required this.helperText,
    required this.onSyncPressed,
    this.isPathBlank = false,
  });

  final TextEditingController repoPath;
  final bool dryRun;
  final ValueChanged<bool> onDryRunChanged;
  final bool isSyncing;
  final String helperText;
  final VoidCallback onSyncPressed;

  /// True when the repo-path field is empty AND auto-detection has
  /// finished. Disables the "Sync now" button with a helper subtitle so
  /// the empty state is unmistakably non-functional (not a silent no-op).
  final bool isPathBlank;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final buttonDisabled = isSyncing || isPathBlank;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('agent-config-sync-repo-path'),
          controller: repoPath,
          enabled: !isSyncing,
          decoration: InputDecoration(
            labelText: 'Repo path on the server',
            hintText: '/workspace/project/openhandapp',
            helperText: helperText,
            // Allow the helper to wrap without truncating — the
            // empty-state copy (GitHub/GitLab clarification) runs several
            // lines longer than a plain auto-fill message.
            helperMaxLines: 6,
            border: const OutlineInputBorder(),
          ),
          style: const TextStyle(
            fontFamily: 'monospace',
            fontFamilyFallback: <String>['Menlo', 'Consolas', 'Courier'],
          ),
        ),
        const SizedBox(height: 12),
        SwitchListTile(
          key: const ValueKey('agent-config-sync-dry-run'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Dry run'),
          subtitle: Text(
            'Preview the import without writing anything.',
            style: theme.textTheme.bodySmall,
          ),
          value: dryRun,
          onChanged: isSyncing ? null : onDryRunChanged,
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const ValueKey('agent-config-sync-run'),
          onPressed: buttonDisabled ? null : onSyncPressed,
          icon: isSyncing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.sync),
          label: Text(isSyncing ? 'Syncing…' : 'Sync now'),
        ),
        if (isPathBlank) ...[
          const SizedBox(height: 8),
          // Empty-state explainer: key for E2E assertions (T3.3).
          Text(
            key: const ValueKey('agent-config-sync-empty-state'),
            'Enter a repo path above to enable sync. '
            'This imports rules/skills/MCP from the repo cloned into your '
            'active chat — open a chat with a repo first, then come back.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }
}

class _Unauthorized extends StatelessWidget {
  const _Unauthorized();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lock_person_outlined,
              size: 64,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text('Sign-in required', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              "Your session expired. We'll send you back to sign in.",
              style:
                  text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

/// Neutral, non-alarming banner for client-side preconditions
/// ("nothing to sync yet"). Uses the secondary container scheme + an
/// info glyph so a normal empty state never reads like a failure —
/// distinct from the red [_ErrorBanner], which is reserved for genuine
/// sync failures.
class _InfoBanner extends StatelessWidget {
  const _InfoBanner({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.secondaryContainer,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(Icons.info_outline, color: scheme.onSecondaryContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                message,
                style: TextStyle(color: scheme.onSecondaryContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: scheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                message,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
