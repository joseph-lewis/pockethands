// GitBarHost — the chat-screen wiring for the collapsible git bar (PRD §11.6,
// §11.8 "Wire chat_screen.dart").
//
// The [GitBar] widget itself is purely presentational (see `git_bar.dart`); this
// host is the stateful glue that the chat screen mounts above the composer. It:
//
//   - resolves whether the conversation has a repo ([conversationRepoIdentityProvider])
//     so the bar's Pull/Push are live vs muted (PRD §11.1),
//   - latches **Review & Merge** visible once an Autopilot loop has finished for
//     this conversation (PRD §11.1 — a mergeable `ralph/*` branch exists), and
//     opens the review/merge sheet wired to [GitOpsApi] (PRD §11.4/§11.5),
//   - reads the `git_publish` defaults — `mode`, default branch, and
//     `auto_on_finish` — from the per-repo effective settings (PRD C), falling
//     back to the §11 defaults (target = `main`, mode = merge & push,
//     auto-publish = OFF) when Project Settings hasn't shipped, and
//   - implements **auto-publish-on-finish** (PRD §11.6): when a loop transitions
//     active → finished AND `auto_on_finish` is ON, it auto-fires Merge & push
//     (or Create PR per `git_publish.mode`), respecting the server-enforced
//     protected-branch guard + never-force pull-before-push safety, and surfaces
//     a success/failure notification. With `auto_on_finish` OFF nothing lands
//     without a tap — only the explicit **Review & Merge** affordance appears.
//
// Notifications: the durable phone push for "Autopilot finished — merged …" is
// emitted server-side by the Stop hook (the app's [PushNotificationService] is
// receive-only — see its header). The in-app surface of that event is the
// SnackBar shown here; on failure it is an error SnackBar PLUS the persistent
// Review & Merge affordance so work is never silently lost (PRD §11.6).
//
// All git calls route through [GitOpsApi] (overridable in tests), and the
// loop-finished signal is [autopilotLoopActiveProvider] (the same signal that
// drives the orange chrome), so the host is testable with a fake api + a
// controllable loop-active stream.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import '../../services/git_ops_api.dart';
import '../home/home_body.dart';
import '../settings/project_settings/project_settings_model.dart';
import '../settings/project_settings/project_settings_service.dart';
import 'autopilot_loop_active.dart';
import 'git_bar.dart';
import 'push_provider_drawer.dart';
import 'push_repo_name_dialog.dart';
import 'repo_identity.dart';
import 'review_merge_sheet.dart';

/// Whether the composer for a conversation is "active" — focused OR holding
/// text — driving the git bar's collapse-on-typing (PRD §11.1). The composer
/// writes it on focus/text changes; [GitBarHost] (mounted above the composer at
/// the chat-screen level) reads it. Family-keyed + autoDispose so it resets per
/// open chat. Lives here so the composer and the host share one source.
final composerActiveProvider =
    StateProvider.autoDispose.family<bool, String>((ref, _) => false);

/// The local-first working-tree status for a conversation (PRD §2.6).
///
/// Drives the GitBar's local-first visibility: **Push** stays HIDDEN until the
/// project has files, **Pull** until a remote exists. Best-effort — any failure
/// (the 404 before the server overlay is rebuilt, a no-repo/still-warming
/// sandbox, a transport error) resolves to `null` so the bar degrades to "no
/// files / no remote yet" rather than throwing. `autoDispose` + per-id family so
/// it refreshes per open chat; [GitBarHost] invalidates it on agent activity so
/// Push appears once the agent writes a file.
final chatLocalGitStatusProvider =
    FutureProvider.autoDispose.family<GitLocalStatus?, String>(
        (ref, conversationId) async {
  final baseUrl = ref.read(serverConfigProvider).baseUrl;
  try {
    return await ref.read(gitOpsApiProvider).localStatus(
          baseUrl: baseUrl,
          conversationId: conversationId,
        );
  } on GitOpException {
    return null;
  }
});

/// The effective `git_publish` defaults for a conversation's repo (PRD C / §11).
///
/// Resolves the conversation's [ChatRepoIdentity] then reads the per-repo
/// effective project-settings blob, returning its `git_publish` sub-object. When
/// Project Settings (PRD C) hasn't shipped, the repo has no identity, or the read
/// fails for any reason, it degrades to [GitPublishSettings] defaults (§11
/// fallback: target = repo default, mode = merge & push, auto-publish = OFF) so a
/// finished loop never auto-publishes on an unknown posture.
final chatGitPublishSettingsProvider =
    FutureProvider.autoDispose.family<GitPublishSettings, String>(
        (ref, conversationId) async {
  final repo =
      await ref.watch(conversationRepoIdentityProvider(conversationId).future);
  if (repo == null) return const GitPublishSettings();
  final baseUrl = ref.read(serverConfigProvider).baseUrl;
  final service = ref.read(projectSettingsServiceProvider);
  final load = await service.getEffectiveSettings(
    baseUrl: baseUrl,
    repoKey: repo.repoKey,
  );
  if (load is EffectiveSettingsLoadOk) {
    return load.result.settings.gitPublish;
  }
  return const GitPublishSettings();
});

/// Stateful host that mounts the [GitBar] above the composer and owns the git-op
/// + auto-publish wiring (PRD §11.6/§11.8). Mounted by the chat screen between
/// the message list and the composer. Collapse-on-typing is driven by
/// [composerActiveProvider] (written by the composer).
class GitBarHost extends ConsumerStatefulWidget {
  const GitBarHost({
    super.key,
    required this.conversationId,
    this.pushRequestId,
  });

  final String conversationId;

  /// The [PushRequest.requestId] of the most recent agent-originated push
  /// request in the transcript, or null when there is none (PRD §2.6 — "telling
  /// the AI to push"). When this transitions to a new non-null value the host
  /// fires the SAME `_push()` flow the Push button uses — exactly once per id —
  /// so an AI-originated push and a tap-Push are one code path. The chat screen
  /// computes it via [conversationPendingPushRequest].
  final String? pushRequestId;

  @override
  ConsumerState<GitBarHost> createState() => _GitBarHostState();
}

class _GitBarHostState extends ConsumerState<GitBarHost> {
  /// Mirror of [composerActiveProvider] kept as a [ValueListenable] so the
  /// stateless [GitBar]'s `ValueListenableBuilder` has a stable target across
  /// rebuilds.
  final ValueNotifier<bool> _composerActive = ValueNotifier<bool>(false);

  /// The push-request id we have already acted on, so re-polling the same
  /// `pockethands.push_request.v1` event never re-prompts (PRD §2.6). Null until
  /// the first AI-originated push request is handled.
  String? _handledPushRequestId;

  @override
  void initState() {
    super.initState();
    // An AI push request can already be present on first mount (the chat opened
    // on a transcript that ends with one). React after first layout so the bar
    // exists and a dialog/drawer has a context to mount in.
    WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_maybeHandlePushRequest()));
  }

  @override
  void didUpdateWidget(covariant GitBarHost old) {
    super.didUpdateWidget(old);
    // A new push request arrived via poll (the id changed) → honour it.
    if (widget.pushRequestId != old.pushRequestId) {
      unawaited(_maybeHandlePushRequest());
    }
  }

  /// PRD §2.6 — telling the AI to push. When a fresh agent push request appears,
  /// run the SAME `_push()` flow the Push button uses (no-remote → name →
  /// provider → create-remote → push; remote → plain push), exactly once per id.
  Future<void> _maybeHandlePushRequest() async {
    if (!mounted) return;
    final id = widget.pushRequestId;
    if (id == null || id == _handledPushRequestId) return;
    // Mark handled up-front so a re-poll of the same event (or a duplicate
    // post-frame) never re-prompts, even while the resolves below are pending.
    _handledPushRequestId = id;
    // The request can arrive before the repo-identity / local-status probes
    // resolve (e.g. the chat opened on a transcript that ends with one). Wait
    // for them so `_push()` reads a settled no-remote-vs-remote posture rather
    // than the loading null. Best-effort — a probe failure just means `_push()`
    // falls back to the local-first (name → create) branch.
    try {
      await ref.read(conversationRepoIdentityProvider(_id).future);
    } catch (_) {}
    try {
      await ref.read(chatLocalGitStatusProvider(_id).future);
    } catch (_) {}
    if (!mounted) return;
    // A newer request superseded this one while we waited → let it drive.
    if (widget.pushRequestId != id) return;
    // Don't stack on top of an in-flight op (e.g. a tap already opened the
    // dialog); it stays handled so it won't re-trigger later.
    if (_busy) return;
    unawaited(_push());
  }

  @override
  void dispose() {
    _composerActive.dispose();
    super.dispose();
  }

  /// A git op is in flight — disables the bar's actions (PRD §11.1).
  bool _busy = false;

  /// Latched once an Autopilot loop has finished for this conversation — a
  /// mergeable `ralph/*` branch now exists, so **Review & Merge** is shown
  /// (PRD §11.1). Stays latched after an auto-publish so the user can still
  /// self-merge a PR-opened branch later (PRD §11.6).
  bool _loopFinished = false;

  /// Guards against firing auto-publish twice for a single loop run.
  bool _autoPublishedThisRun = false;

  /// The user's linked-provider kinds, captured each [build] from
  /// [homeLinkedProviderKinds] (which `ref.watch`es the linked-providers state).
  /// Read by the push-name flow's provider resolution so it never calls
  /// `ref.watch` from an async callback. Defaults to GitHub-only (the
  /// always-present primary) until the list resolves.
  List<String> _linkedKinds = const <String>[kPushProviderGithub];

  String get _id => widget.conversationId;

  String _baseUrl() => ref.read(serverConfigProvider).baseUrl;

  GitOpsApi _api() => ref.read(gitOpsApiProvider);

  void _notify(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  // ── Pull / Push (§11.2 / §11.3) ─────────────────────────────────────

  Future<void> _pull() async {
    setState(() => _busy = true);
    try {
      final res = await _api().pull(baseUrl: _baseUrl(), conversationId: _id);
      _notify(res.detail);
    } on GitOpException catch (e) {
      _notify(e.userMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _push() async {
    // Local-first project with no remote yet → tapping Push runs the
    // name → provider → create-remote → push flow (PRD §2.6 step 3). Once a
    // remote exists (a real repo identity, OR the local-status probe reports a
    // remote after a successful create-remote) it's a normal push.
    final repo = ref.read(conversationRepoIdentityProvider(_id)).valueOrNull;
    final localStatus = ref.read(chatLocalGitStatusProvider(_id)).valueOrNull;
    final hasRemote = repo != null || (localStatus?.hasRemote ?? false);
    // Observability (2026-07-08): make the push decision path visible in logs so
    // a silent divert to the no-remote name dialog is never mistaken for "Push
    // does nothing / server failed". A tap that reaches here but takes the
    // !hasRemote branch previously produced NO snackbar and NO request, which
    // repeatedly misdiagnosed a client-side gate as a server/infra failure.
    debugPrint(
      '[GitBarHost] push tapped conv=$_id hasRemote=$hasRemote '
      'repo=${repo != null} localHasRemote=${localStatus?.hasRemote}',
    );
    if (!hasRemote) {
      await _promptRepoNameForPush();
      return;
    }
    setState(() => _busy = true);
    try {
      debugPrint('[GitBarHost] POST /git/push conv=$_id base=${_baseUrl()}');
      final res = await _api().push(baseUrl: _baseUrl(), conversationId: _id);
      debugPrint(
        '[GitBarHost] push OK conv=$_id branch=${res.branch} remote=${res.remote}',
      );
      _notify('Pushed ${res.branch} to ${res.remote}.');
    } on GitOpException catch (e) {
      debugPrint('[GitBarHost] push FAILED conv=$_id: ${e.userMessage}');
      _notify(e.userMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Prompt for a repository name when pushing a no-remote local-first project,
  /// then create the remote + push (PRD §2.6 step 3). Pre-fills a sanitized slug
  /// derived from the chat title (resolved open question O1) which the user can
  /// edit; validation lives in the dialog. After the name is confirmed it
  /// resolves the target provider (silent when only one is linked, a
  /// bottom-drawer when both are), then calls `create-remote` to auto-create the
  /// repo under that provider and push. On success it refreshes the repo identity
  /// + local-status probe so the chat shows as a normal remote repo (push/pull
  /// work); on failure it surfaces the server's message and leaves the project
  /// local so the tap can be retried.
  Future<void> _promptRepoNameForPush() async {
    String title = '';
    try {
      title = await ref.read(conversationTitleProvider(_id).future);
    } catch (_) {
      // Title lookup failed → start from an empty slug (still fully editable).
    }
    if (!mounted) return;
    final initial = sanitizeRepoName(title);
    final name = await showPushRepoNameDialog(context, initialName: initial);
    if (name == null) return; // cancelled / dismissed
    if (!mounted) return;

    // Provider selection (PRD §2.6 step 3): only-github → github silently,
    // only-gitlab → gitlab silently, BOTH linked → bottom-drawer selector.
    final resolution = resolvePushProvider(_linkedKinds);
    String provider;
    if (resolution.needsSelection) {
      final picked = await showPushProviderDrawer(
        context,
        options: resolution.options,
      );
      if (picked == null) return; // dismissed the drawer without choosing
      provider = picked;
    } else {
      provider = resolution.provider!;
    }

    if (!mounted) return;
    final providerLabel =
        provider == kPushProviderGitlab ? 'GitLab' : 'GitHub';
    // Auto-create the remote repo under the chosen provider and push (PRD §2.6
    // step 3 — "All automatic from here").
    setState(() => _busy = true);
    try {
      final res = await _api().createRemote(
        baseUrl: _baseUrl(),
        conversationId: _id,
        name: name,
        provider: provider,
      );
      _notify('Created ${res.repoFullName.isEmpty ? name : res.repoFullName} '
          'on $providerLabel and pushed.');
      // A remote now exists → refresh the visibility probe (Pull appears, and
      // Push becomes a plain push) and the repo identity so the chat shows as a
      // normal remote repo (PRD §2.6 — "push/pull work").
      ref.invalidate(chatLocalGitStatusProvider(_id));
      ref.invalidate(conversationRepoIdentityProvider(_id));
    } on GitOpException catch (e) {
      _notify(e.userMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── Review & Merge (§11.4 / §11.5) ──────────────────────────────────

  /// The Autopilot loop branch to merge — the latest `ralph/*` branch in the
  /// sandbox (timestamps sort lexicographically). Null when none is found.
  Future<String?> _resolveAutopilotBranch() async {
    try {
      final branches = await _api().branchesSearch(
        baseUrl: _baseUrl(),
        conversationId: _id,
        query: 'ralph/',
      );
      final ralph = branches.where((b) => b.startsWith('ralph/')).toList()
        ..sort();
      return ralph.isEmpty ? null : ralph.last;
    } on GitOpException {
      return null;
    }
  }

  String _targetBranch(GitPublishSettings settings) {
    final b = settings.defaultBranch?.trim();
    return (b != null && b.isNotEmpty) ? b : 'main';
  }

  MergeSheetMode _sheetMode(GitPublishSettings settings) =>
      settings.mode == GitPublishMode.createPr
          ? MergeSheetMode.createPr
          : MergeSheetMode.mergePush;

  Future<void> _openReviewMerge(GitPublishSettings settings) async {
    setState(() => _busy = true);
    final source = await _resolveAutopilotBranch();
    final target = _targetBranch(settings);
    GitDiffSummary diff = const GitDiffSummary();
    List<String> branches = const <String>[];
    try {
      diff = await _api().diff(
        baseUrl: _baseUrl(),
        conversationId: _id,
        sourceBranch: source,
        targetBranch: target,
      );
      branches = await _api().branchesSearch(
        baseUrl: _baseUrl(),
        conversationId: _id,
      );
    } on GitOpException catch (e) {
      _notify(e.userMessage);
      if (mounted) setState(() => _busy = false);
      return;
    }
    if (mounted) setState(() => _busy = false);
    if (!mounted) return;

    await showReviewMergeSheet(
      context,
      sourceBranch: source ?? diff.sourceBranch ?? 'current branch',
      commitCount: diff.commitCount,
      diff: diff,
      branches: branches,
      targetBranch: target,
      mode: _sheetMode(settings),
      onMerge: (t) {
        Navigator.of(context).maybePop();
        unawaited(_merge(source: source, target: t));
      },
      onCreatePr: (t) {
        Navigator.of(context).maybePop();
        unawaited(_createPr(source: source, target: t));
      },
      onTargetBranchChanged: (t) => unawaited(_rememberTargetBranch(t)),
    );
  }

  /// Remember a changed target branch as the new per-repo default (§11.5
  /// "remembers on change"). Best-effort write-through to the Project Settings
  /// per-repo override; a failure just means the default isn't persisted.
  Future<void> _rememberTargetBranch(String branch) async {
    final b = branch.trim();
    if (b.isEmpty) return;
    final repo =
        await ref.read(conversationRepoIdentityProvider(_id).future);
    if (repo == null) return;
    await ref.read(projectSettingsServiceProvider).putProjectOverride(
      baseUrl: _baseUrl(),
      repoKey: repo.repoKey,
      repoLabel: repo.repoLabel,
      overrides: <String, dynamic>{
        'git_publish': <String, dynamic>{'default_branch': b},
      },
    );
    // Re-read so the next merge sheet pre-selects the remembered default.
    ref.invalidate(chatGitPublishSettingsProvider(_id));
  }

  Future<void> _merge({required String? source, required String target}) async {
    if (source == null) {
      _notify('No Autopilot branch found to merge.');
      return;
    }
    setState(() => _busy = true);
    try {
      final res = await _api().merge(
        baseUrl: _baseUrl(),
        conversationId: _id,
        sourceBranch: source,
        targetBranch: target,
      );
      _notify('Merged ${res.sourceBranch} into ${res.targetBranch} and pushed.');
    } on GitOpException catch (e) {
      _notify(e.userMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createPr(
      {required String? source, required String target}) async {
    if (source == null) {
      _notify('No Autopilot branch found to open a PR from.');
      return;
    }
    setState(() => _busy = true);
    try {
      final res = await _api().pullRequest(
        baseUrl: _baseUrl(),
        conversationId: _id,
        sourceBranch: source,
        targetBranch: target,
      );
      _notify('Opened a pull request into ${res.targetBranch}.');
    } on GitOpException catch (e) {
      _notify(e.userMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── Auto-publish on loop finish (§11.6) ─────────────────────────────

  /// Fired when an Autopilot loop transitions active → finished. Always latches
  /// the Review & Merge affordance; THEN, if `auto_on_finish` is ON, auto-fires
  /// Merge & push (or Create PR per `git_publish.mode`) once per run.
  void _onLoopFinished() {
    if (!_loopFinished) setState(() => _loopFinished = true);
    // Read the resolved settings; default (auto-publish OFF) when still loading
    // so an unknown posture never auto-publishes (fail safe, §11.6).
    final settings =
        ref.read(chatGitPublishSettingsProvider(_id)).valueOrNull ??
            const GitPublishSettings();
    if (!settings.autoOnFinish || _autoPublishedThisRun) return;
    _autoPublishedThisRun = true;
    unawaited(_autoPublish(settings));
  }

  /// Auto-publish the finished loop (§11.6). On any failure (conflict / non-FF /
  /// protected branch) it falls back to the explicit Review & Merge affordance
  /// (already latched) plus an error notification — never a silent loss, never a
  /// force-push (the server's push is FF-only).
  Future<void> _autoPublish(GitPublishSettings settings) async {
    final source = await _resolveAutopilotBranch();
    if (source == null) {
      _notify('Autopilot finished — open Review & Merge to publish your work.');
      return;
    }
    final target = _targetBranch(settings);
    setState(() => _busy = true);
    try {
      if (settings.mode == GitPublishMode.createPr) {
        final res = await _api().pullRequest(
          baseUrl: _baseUrl(),
          conversationId: _id,
          sourceBranch: source,
          targetBranch: target,
        );
        _notify('Autopilot finished — opened a pull request into '
            '${res.targetBranch}.');
      } else {
        final res = await _api().merge(
          baseUrl: _baseUrl(),
          conversationId: _id,
          sourceBranch: source,
          targetBranch: target,
        );
        _notify('Autopilot finished — merged to ${res.targetBranch} '
            'and pushed.');
      }
    } on GitOpException catch (e) {
      // Failure → keep the explicit affordance (already latched) + error
      // notification (§11.6 "never silently lose work").
      _notify('Auto-publish failed: ${e.userMessage} — '
          'open Review & Merge to retry.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Detect the loop active → finished transition (PRD §11.6). The same signal
    // drives the orange chrome; here it triggers auto-publish / affordance.
    ref.listen<AsyncValue<bool>>(
      autopilotLoopActiveProvider(_id),
      (prev, next) {
        final was = prev?.valueOrNull ?? false;
        final now = next.valueOrNull ?? false;
        if (was != now) {
          // The agent just started or finished working — it may have created
          // files in a local-first repo, so refresh the Push-visibility probe
          // (PRD §2.6: Push appears once files exist).
          ref.invalidate(chatLocalGitStatusProvider(_id));
        }
        if (was && !now) {
          _onLoopFinished();
        } else if (now) {
          // A new loop is running — re-arm auto-publish for its finish.
          _autoPublishedThisRun = false;
        }
      },
    );

    // Keep the stable [_composerActive] listenable in sync with the provider
    // the composer writes (idempotent — only notifies on a real change).
    _composerActive.value = ref.watch(composerActiveProvider(_id));

    // Snapshot the linked-provider kinds for the push-name provider resolution
    // (PRD §2.6 step 3). Captured here (the build method, where `ref.watch` is
    // valid) so the async push flow reads a field instead of watching.
    _linkedKinds = homeLinkedProviderKinds(ref);

    final repo =
        ref.watch(conversationRepoIdentityProvider(_id)).valueOrNull;
    final settings = ref.watch(chatGitPublishSettingsProvider(_id)).valueOrNull;
    final hasRemoteRepo = repo != null;

    // Push visibility (PRD §2.6 — never push an empty project). A normal repo
    // (a real remote identity) always shows Push. A local-first project (no
    // remote identity) HIDES Push until the sandbox has files; while the probe
    // is loading / unavailable it reads as "no files yet" so an empty new
    // project never flashes a Push it can't honour.
    final localStatus =
        ref.watch(chatLocalGitStatusProvider(_id)).valueOrNull;
    final showPush = hasRemoteRepo || (localStatus?.hasFiles ?? false);

    // Pull visibility (PRD §2.6 — Pull is hidden until a real remote exists). A
    // normal repo (a real remote identity) always shows Pull. A local-first
    // project (no remote identity) HIDES Pull until the sandbox has a remote;
    // while the probe is loading / unavailable it reads as "no remote yet" so a
    // freshly-init'd local project never flashes a Pull it can't honour.
    final showPull = hasRemoteRepo || (localStatus?.hasRemote ?? false);

    return GitBar(
      composerActive: _composerActive,
      hasRepo: hasRemoteRepo,
      canReviewMerge: _loopFinished,
      showPull: showPull,
      showPush: showPush,
      // Local-first project (no remote identity) → keep Push tappable so it can
      // start the name → create-remote → push flow (PRD §2.6 step 3).
      localFirst: !hasRemoteRepo,
      busy: _busy,
      onPull: () => unawaited(_pull()),
      onPush: () => unawaited(_push()),
      onReviewMerge: () =>
          unawaited(_openReviewMerge(settings ?? const GitPublishSettings())),
    );
  }
}
