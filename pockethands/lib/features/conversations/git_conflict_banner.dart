// The in-chat git-conflict banner + actions (PRD §6).
//
// When the auto-push pull-before-push flow (§3) hits a REAL conflict it aborts
// cleanly (nothing lost), persists a `conversation_conflict` record server-side
// (§4), and sends a deep-link phone push (§4) that routes here. This widget is
// the in-app surface of that record: a banner pinned just above the git bar /
// composer in the chat screen that surfaces the conflict and offers the two
// recovery actions (§6):
//
//   - **Acknowledge** → `POST /api/v1/git/conflict/acknowledge` — "I'll resolve
//     it by hand"; the record goes `acknowledged` and the banner clears.
//   - **AI-Solve** → `POST /api/v1/git/ai-resolve-conflict` — the conversation's
//     AI re-creates the merge and resolves every hunk with no code loss, asking
//     a question when it isn't confident (§5). The banner shows a `resolving…`
//     state (AI-Solve disabled) while that runs; on a confident push it goes
//     `resolved` and clears.
//
// States (PRD §6): `open` (both buttons), `resolving` (spinner + "AI is
// resolving…", AI-Solve disabled), `resolved` (clears), `acknowledged` (clears).
//
// Split mirrors `git_bar.dart` / `git_bar_host.dart`: [GitConflictBanner] is
// purely presentational (owns no state, makes no network calls, routes every
// action through a callback) so the widget tests drive it in isolation;
// [GitConflictBannerHost] is the stateful glue the chat screen mounts — it
// fetches the live record via [GitOpsApi], mounts the banner only when an
// `open`/`resolving` conflict exists, and wires the two actions back to the API.
//
// The container key `git-conflict-banner` and the per-action keys are part of
// the widget contract: the chat-screen wiring and the widget tests depend on
// them.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import '../../services/git_ops_api.dart';

/// Stable key for the banner container (PRD §6). Asserted by widget tests and
/// used by the chat screen to mount the banner.
const Key kGitConflictBannerKey = ValueKey('git-conflict-banner');

/// Stable key for the **Acknowledge** action (manual-resolve opt-out).
const Key kGitConflictAcknowledgeKey = ValueKey('git-conflict-acknowledge');

/// Stable key for the **AI-Solve** action (the reasoned no-loss resolver).
const Key kGitConflictAiSolveKey = ValueKey('git-conflict-ai-solve');

/// Stable key for the conflicting-files expansion tile.
const Key kGitConflictFilesKey = ValueKey('git-conflict-files');

/// The conflict banner (PRD §6). Purely presentational — the host supplies the
/// [status], the conflict's [branch] + [conflictingFiles], the in-flight [busy]
/// flag, and the two action callbacks.
///
/// Renders content only for the actionable states (`open`, `resolving`). For
/// `resolved` / `acknowledged` / `unknown` it collapses to nothing — the banner
/// "clears" once the conflict is gone (PRD §6).
class GitConflictBanner extends StatelessWidget {
  const GitConflictBanner({
    super.key = kGitConflictBannerKey,
    required this.status,
    this.branch,
    this.conflictingFiles = const <String>[],
    this.busy = false,
    this.onAcknowledge,
    this.onAiSolve,
  });

  /// The conflict record's lifecycle state (PRD §6) — drives which controls show.
  final GitConflictStatus status;

  /// The branch whose remote moved — shown in the headline. Falls back to a
  /// generic phrase when unknown.
  final String? branch;

  /// The files git reported as conflicting — listed in the expansion tile.
  final List<String> conflictingFiles;

  /// A conflict action is already in flight — disables the buttons so the user
  /// can't fire two at once.
  final bool busy;

  /// Tapped **Acknowledge** — `POST /conflict/acknowledge` (§6). Null disables it.
  final VoidCallback? onAcknowledge;

  /// Tapped **AI-Solve** — `POST /ai-resolve-conflict` (§6). Null disables it.
  /// Always disabled while [status] is `resolving` (the AI is already running).
  final VoidCallback? onAiSolve;

  bool get _resolving => status == GitConflictStatus.resolving;

  @override
  Widget build(BuildContext context) {
    // Banner only exists while the conflict is actionable. Anything else
    // (resolved / acknowledged / unknown) collapses to nothing — "banner clears".
    if (status != GitConflictStatus.open && !_resolving) {
      return const SizedBox.shrink();
    }

    final scheme = Theme.of(context).colorScheme;
    final files = conflictingFiles;
    final n = files.length;
    final branchLabel = (branch != null && branch!.isNotEmpty) ? branch! : 'the branch';

    return Material(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.warning_amber_rounded,
                    size: 20, color: scheme.onErrorContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _resolving
                        ? 'AI is resolving the conflict…'
                        : 'Push blocked — remote $branchLabel changed. '
                            'Conflicts in $n ${n == 1 ? "file" : "files"}.',
                    style: TextStyle(
                      color: scheme.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            if (files.isNotEmpty) ...<Widget>[
              const SizedBox(height: 4),
              Theme(
                // Strip the divider lines so the tile reads as part of the card.
                data: Theme.of(context)
                    .copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  key: kGitConflictFilesKey,
                  tilePadding: EdgeInsets.zero,
                  childrenPadding:
                      const EdgeInsets.only(left: 28, bottom: 4),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  iconColor: scheme.onErrorContainer,
                  collapsedIconColor: scheme.onErrorContainer,
                  title: Text(
                    n == 1 ? '1 conflicting file' : '$n conflicting files',
                    style: TextStyle(
                      color: scheme.onErrorContainer,
                      fontSize: 13,
                    ),
                  ),
                  children: <Widget>[
                    for (final f in files)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          f,
                          style: TextStyle(
                            color: scheme.onErrorContainer,
                            fontFamily: 'monospace',
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                if (_resolving)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: scheme.onErrorContainer,
                      ),
                    ),
                  ),
                TextButton(
                  key: kGitConflictAcknowledgeKey,
                  onPressed: busy ? null : onAcknowledge,
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.onErrorContainer,
                  ),
                  child: const Text('Acknowledge'),
                ),
                const SizedBox(width: 4),
                FilledButton.tonalIcon(
                  key: kGitConflictAiSolveKey,
                  // Disabled while resolving (the AI is already running) or busy.
                  onPressed: (_resolving || busy) ? null : onAiSolve,
                  icon: const Icon(Icons.auto_fix_high, size: 18),
                  label: const Text('AI-Solve'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The live conflict record for a conversation (PRD §7 `GET /conflict`).
///
/// Returns the `open`/`resolving`/`resolved` record (or `null` when there is
/// none, or on any read failure — the banner just stays hidden rather than
/// surfacing a transport error). Family-keyed + autoDispose so it resets per
/// open chat. The host refreshes it after each action so the banner reflects the
/// new status.
final conversationConflictProvider =
    FutureProvider.autoDispose.family<GitConflictRecord?, String>(
        (ref, conversationId) async {
  final baseUrl = ref.read(serverConfigProvider).baseUrl;
  final api = ref.read(gitOpsApiProvider);
  try {
    return await api.getConflict(
      baseUrl: baseUrl,
      conversationId: conversationId,
    );
  } on GitOpException {
    return null;
  }
});

/// Stateful host that fetches the live conflict record and mounts the
/// [GitConflictBanner] above the git bar when an `open`/`resolving` conflict
/// exists (PRD §6). Wires **Acknowledge** / **AI-Solve** back to [GitOpsApi].
class GitConflictBannerHost extends ConsumerStatefulWidget {
  const GitConflictBannerHost({
    super.key,
    required this.conversationId,
  });

  final String conversationId;

  @override
  ConsumerState<GitConflictBannerHost> createState() =>
      _GitConflictBannerHostState();
}

class _GitConflictBannerHostState
    extends ConsumerState<GitConflictBannerHost> {
  /// A conflict action is in flight — disables the buttons.
  bool _busy = false;

  /// Optimistic `resolving` latch: flipped the instant AI-Solve is tapped so the
  /// banner shows the resolving state immediately (before the server round-trip
  /// re-fetch confirms it). Cleared once the action settles.
  bool _resolving = false;

  String get _id => widget.conversationId;

  String _baseUrl() => ref.read(serverConfigProvider).baseUrl;

  GitOpsApi _api() => ref.read(gitOpsApiProvider);

  void _notify(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _acknowledge() async {
    setState(() => _busy = true);
    try {
      await _api().acknowledgeConflict(baseUrl: _baseUrl(), conversationId: _id);
      // Record is now `acknowledged` → the re-fetch returns null → banner clears.
      ref.invalidate(conversationConflictProvider(_id));
    } on GitOpException catch (e) {
      _notify(e.userMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _aiSolve(GitConflictRecord record) async {
    final branch = record.branch;
    if (branch == null || branch.isEmpty) {
      _notify('Cannot resolve — the conflict has no branch recorded.');
      return;
    }
    setState(() {
      _busy = true;
      _resolving = true;
    });
    try {
      final res = await _api().aiResolveConflict(
        baseUrl: _baseUrl(),
        conversationId: _id,
        branch: branch,
        remote: record.remote,
      );
      switch (res.outcome) {
        case 'resolved':
          _notify('AI resolved the conflict and pushed to ${res.branch}.');
        case 'resolving':
          _notify('AI is resolving — answer its question in the chat to continue.');
        default:
          _notify('AI could not resolve safely — needs a manual merge.');
      }
    } on GitOpException catch (e) {
      _notify(e.userMessage);
    } finally {
      // Re-fetch so the banner reflects the server's new status (resolved →
      // clears; open → both buttons again; resolving → stays). The optimistic
      // latch drops now that the authoritative status is being re-read.
      ref.invalidate(conversationConflictProvider(_id));
      if (mounted) {
        setState(() {
          _busy = false;
          _resolving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final record = ref.watch(conversationConflictProvider(_id)).valueOrNull;
    if (record == null) return const SizedBox.shrink();

    // Optimistic resolving latch overrides the (possibly stale) fetched status
    // so the banner shows "AI is resolving…" the instant AI-Solve is tapped.
    final status =
        _resolving ? GitConflictStatus.resolving : record.status;
    if (status != GitConflictStatus.open &&
        status != GitConflictStatus.resolving) {
      return const SizedBox.shrink();
    }

    return GitConflictBanner(
      status: status,
      branch: record.branch,
      conflictingFiles: record.conflictingFiles,
      busy: _busy,
      onAcknowledge: () => unawaited(_acknowledge()),
      onAiSolve: () => unawaited(_aiSolve(record)),
    );
  }
}
