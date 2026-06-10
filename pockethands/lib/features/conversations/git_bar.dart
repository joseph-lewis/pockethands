// The collapsible chat git bar (PRD §11.1).
//
// A slim bar that sits on the chat screen between the message list and the
// composer. It is the user's one-tap door to git on the conversation's sandbox
// branch — the thing the app lacked until §11:
//
//   - **Pull** and **Push** are always shown when a repo is attached to the
//     conversation (they operate on the current sandbox branch).
//   - **Review & Merge** appears ONLY when the conversation has a mergeable
//     Autopilot loop branch (`ralph/<timestamp>`) — i.e. a finished/finishable
//     loop whose commits can land on the target. Hidden otherwise so a normal
//     chat isn't cluttered.
//   - The bar **collapses to a single git glyph while the user is typing**
//     (composer focused / non-empty) so it is never in the way, and **expands
//     when the composer is idle/empty**. That collapse-on-typing logic lives
//     here (PRD §11.8): the chat screen feeds it a `composerActive` listenable
//     built from the composer's focus node + text controller.
//   - When there is no repo (or a git op is already in flight) the actions are
//     **muted/disabled with a tooltip**, never blocking the composer.
//
// Like the sibling composer widgets (`autopilot_suggestion_chip.dart`,
// `manual_autopilot_action.dart`) this is purely presentational: it owns no
// state beyond reacting to [composerActive], makes no network calls, and routes
// every action through a callback the chat screen wires to [GitOpsApi]. That
// keeps the bar trivially testable in isolation — the widget tests drive the
// `composerActive` notifier and the three flags and assert layout + callbacks.
//
// The container key `chat-git-bar` and the per-action keys are part of the
// widget contract: the chat-screen wiring (the Phase-9 "Wire chat_screen.dart"
// task) and the widget tests both depend on them.

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

/// Stable key for the git-bar container (PRD §11.8). Asserted by widget tests
/// and used by the chat screen to mount the bar.
const Key kChatGitBarKey = ValueKey('chat-git-bar');

/// Stable key for the collapsed-state git glyph (shown while the user types).
const Key kGitBarCollapsedKey = ValueKey('chat-git-bar-collapsed');

/// Stable key for the always-on **Pull** action.
const Key kGitBarPullKey = ValueKey('chat-git-bar-pull');

/// Stable key for the always-on **Push** action.
const Key kGitBarPushKey = ValueKey('chat-git-bar-push');

/// Stable key for the conditional **Review & Merge** action.
const Key kGitBarReviewMergeKey = ValueKey('chat-git-bar-review-merge');

/// The collapsible chat git bar (PRD §11.1). Purely presentational — the chat
/// screen supplies the [composerActive] signal, the [hasRepo] / [canReviewMerge]
/// gating, the in-flight [busy] flag, and the three action callbacks.
class GitBar extends StatelessWidget {
  const GitBar({
    super.key = kChatGitBarKey,
    required this.composerActive,
    required this.hasRepo,
    this.canReviewMerge = false,
    this.showPull = true,
    this.showPush = true,
    this.localFirst = false,
    this.busy = false,
    this.onPull,
    this.onPush,
    this.onReviewMerge,
  });

  /// `true` while the composer is focused or holds text — the bar collapses to a
  /// single git glyph. `false` (idle/empty) expands it to the full action row.
  /// Driven by the chat screen so the collapse-on-typing behaviour is testable.
  final ValueListenable<bool> composerActive;

  /// Whether a git repository is attached to the conversation. When `false` the
  /// expanded bar is muted/disabled with an explanatory tooltip (§11.1).
  final bool hasRepo;

  /// Whether the conversation has a mergeable `ralph/*` Autopilot branch. Gates
  /// the **Review & Merge** action's visibility (§11.1) — hidden when `false`.
  final bool canReviewMerge;

  /// Whether to render the **Pull** action at all. The local-first new-project
  /// flow hides Pull until the project has a remote (PRD §2.6 — Pull is hidden
  /// until a real remote exists); a normal repo keeps it visible. Defaults to
  /// `true` so existing call-sites are unaffected.
  final bool showPull;

  /// Whether to render the **Push** action at all. The local-first new-project
  /// flow hides Push until the project has files (PRD §2.6 — never push an empty
  /// project); a normal repo keeps it visible. Defaults to `true` so existing
  /// call-sites are unaffected.
  final bool showPush;

  /// Whether this is a **local-first** project that has no remote yet (PRD
  /// §2.6). When `true`, the **Push** action is ENABLED even though [hasRepo]
  /// (a real remote) is `false`, because tapping it starts the
  /// name → create-remote → push flow rather than pushing to an existing
  /// remote. **Pull** still requires a real remote (it stays muted). Defaults
  /// to `false` so a normal repo is unaffected.
  final bool localFirst;

  /// Whether a git op is already in flight — disables the actions (but keeps
  /// them visible) so the user can't fire two at once.
  final bool busy;

  /// Tapped **Pull** — `POST /api/v1/git/pull` (§11.2). Null leaves it disabled.
  final VoidCallback? onPull;

  /// Tapped **Push** — `POST /api/v1/git/push` (§11.3). Null leaves it disabled.
  final VoidCallback? onPush;

  /// Tapped **Review & Merge** — opens the review/merge sheet (§11.4). Null
  /// leaves it disabled. Only rendered when [canReviewMerge] is `true`.
  final VoidCallback? onReviewMerge;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: composerActive,
      builder: (context, active, _) {
        return AnimatedSize(
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOut,
          alignment: Alignment.centerLeft,
          child: active
              ? _buildCollapsed(context)
              : _buildExpanded(context),
        );
      },
    );
  }

  /// The typing state: a single muted git glyph that stays out of the way.
  Widget _buildCollapsed(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      key: kGitBarCollapsedKey,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Icon(
          Icons.fork_right,
          size: 18,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
        ),
      ),
    );
  }

  /// The idle state: Pull + Push (+ optional Review & Merge), muted when there
  /// is no repo or while a git op is in flight.
  Widget _buildExpanded(BuildContext context) {
    // Enable the primary actions only when nothing is in flight and the action
    // is actionable. Pull always needs a real remote ([hasRepo]); Push is also
    // actionable for a local-first project ([localFirst]) where the tap starts
    // the name → create-remote → push flow (PRD §2.6). The muted/no-repo state
    // still renders the buttons (greyed) so the affordance is discoverable,
    // with a tooltip explaining why it's disabled.
    final pullEnabled = hasRepo && !busy;
    final pushEnabled = (hasRepo || localFirst) && !busy;
    final String? mutedTooltip = (!hasRepo && !localFirst)
        ? 'No git repository for this conversation yet.'
        : (busy ? 'A git operation is already running…' : null);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (showPull)
            _action(
              context,
              key: kGitBarPullKey,
              icon: Icons.south,
              label: 'Pull',
              tooltip: mutedTooltip,
              onPressed: pullEnabled ? onPull : null,
            ),
          if (showPush) ...<Widget>[
            if (showPull) const SizedBox(width: 4),
            _action(
              context,
              key: kGitBarPushKey,
              icon: Icons.north,
              label: 'Push',
              tooltip: mutedTooltip,
              onPressed: pushEnabled ? onPush : null,
            ),
          ],
          if (canReviewMerge) ...<Widget>[
            if (showPull || showPush) const SizedBox(width: 4),
            _action(
              context,
              key: kGitBarReviewMergeKey,
              icon: Icons.merge,
              label: 'Review & Merge',
              tooltip: mutedTooltip,
              filled: true,
              onPressed: (hasRepo && !busy) ? onReviewMerge : null,
            ),
          ],
        ],
      ),
    );
  }

  Widget _action(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
    String? tooltip,
    bool filled = false,
  }) {
    final button = filled
        ? FilledButton.tonalIcon(
            key: key,
            onPressed: onPressed,
            icon: Icon(icon, size: 18),
            label: Text(label),
          )
        : TextButton.icon(
            key: key,
            onPressed: onPressed,
            icon: Icon(icon, size: 18),
            label: Text(label),
          );
    if (tooltip == null) return button;
    return Tooltip(message: tooltip, child: button);
  }
}
