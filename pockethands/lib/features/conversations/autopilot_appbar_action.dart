// AutopilotAppBarAction — chat AppBar affordance that opens the
// Autopilot (Ralph) dashboard for the current conversation as a
// fullscreen dialog.
//
// UX fix batch 2026-06-04:
//   - Issue 4/6: the only way to reach the loop dashboard used to be a
//     permanently-visible "Autopilot dashboard" row in the chat overflow
//     menu, which pushed a whole route (losing the chat underneath) even
//     when no loop was running. This replaces that with a circular
//     Autopilot pill in the AppBar that is shown ONLY while a loop is
//     live for this conversation, and opens the dashboard as a fullscreen
//     dialog layered over the chat (so dismissing it returns straight to
//     the conversation).
//
// "Is a loop live?" reuses the SAME signal the chat screen already
// watches to switch on the orange Ralph theme — [autopilotLoopActiveProvider]
// — so the pill's visibility and the themed chrome stay in lock-step. No
// extra polling is introduced here.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../screens/ralph_dashboard_screen.dart';
import '../../screens/ralph_progress_screen.dart';
import '../../screens/ralph_queue_screen.dart';
import '../../screens/ralph_stream_screen.dart';
import 'autopilot_loop_active.dart';

/// Opens the Autopilot dashboard for [conversationId] as a fullscreen
/// dialog layered over the current screen (the chat stays mounted
/// underneath). `projectId == conversationId` per the Ralph route
/// convention. Returns when the dialog is dismissed.
///
/// The dashboard is itself a full [Scaffold]; wrapping it in
/// [Dialog.fullscreen] gives it the whole viewport while keeping it on
/// the dialog layer, so the close button pops just the dialog rather
/// than navigating away from the conversation.
Future<void> showAutopilotDashboardDialog(
  BuildContext context, {
  required String conversationId,
}) {
  return showDialog<void>(
    context: context,
    useSafeArea: false,
    barrierDismissible: true,
    builder: (dialogContext) => Dialog.fullscreen(
      child: _AutopilotDashboardDialogBody(conversationId: conversationId),
    ),
  );
}

class _AutopilotDashboardDialogBody extends StatelessWidget {
  const _AutopilotDashboardDialogBody({required this.conversationId});

  final String conversationId;

  /// Pop the fullscreen dialog, then push [routeName]. Dismissing first
  /// is required because the dialog is an opaque route ABOVE go_router's
  /// navigator — pushing without dismissing would render the new screen
  /// behind the dialog (Sentinel `pass` re-review note). Guards on
  /// `context.mounted` between the two navigator calls.
  void _closeThenPush(
    BuildContext context,
    String routeName,
    String conversationId,
  ) {
    Navigator.of(context).pop();
    if (!context.mounted) return;
    context.pushNamed(
      routeName,
      pathParameters: {'projectId': conversationId},
    );
  }

  @override
  Widget build(BuildContext context) {
    // The dashboard's own AppBar carries its title + Stop action. We add
    // a thin "close the dialog" affordance via a Navigator pop wired into
    // the dashboard by passing callbacks; since the dashboard's AppBar
    // has no leading widget, we layer a Material close button in the top
    // corner that pops just this dialog route.
    return Stack(
      children: [
        RalphDashboardScreen(
          projectId: conversationId,
          // Wire the same actions the route-builder entry point uses
          // (app.dart) so the dialog surface is NOT a dead end — without
          // these the dashboard falls back to its "…not wired up yet"
          // snackbar.
          //
          // IMPORTANT (Sentinel finding): the dashboard is shown via
          // `showDialog`, which pushes an opaque fullscreen route on the
          // ROOT navigator. A plain `context.pushNamed(...)` pushes onto
          // go_router's navigator, which sits BELOW that dialog route — so
          // the pushed screen would render hidden behind the dialog. We
          // therefore DISMISS the dialog first, then navigate. Popping
          // back from the stream/report/queue screen returns the user to
          // the chat (one tap on the pill reopens the dashboard).
          onStreamLive: () => _closeThenPush(
            context,
            RalphStreamScreen.routeName,
            conversationId,
          ),
          onViewReport: () => _closeThenPush(
            context,
            RalphProgressScreen.routeName,
            conversationId,
          ),
          onOpenQueue: () => _closeThenPush(
            context,
            RalphQueueScreen.routeName,
            conversationId,
          ),
        ),
        // A close button so the dialog can be dismissed without relying
        // on the back gesture (the dashboard's AppBar shows no back arrow
        // because it isn't a pushed route).
        Positioned(
          top: 0,
          right: 0,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.only(right: 4),
              child: IconButton(
                key: const ValueKey('autopilot-dialog-close'),
                tooltip: 'Close',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// A circular Autopilot pill for the chat AppBar. Renders nothing unless
/// a loop is live for [conversationId]; when live it shows a tappable
/// circular badge that opens [showAutopilotDashboardDialog].
class AutopilotAppBarAction extends ConsumerWidget {
  const AutopilotAppBarAction({super.key, required this.conversationId});

  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final loopActive =
        ref.watch(autopilotLoopActiveProvider(conversationId)).valueOrNull ??
            false;
    if (!loopActive) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Tooltip(
        message: 'Autopilot running — open dashboard',
        child: Material(
          color: scheme.primaryContainer,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: const ValueKey('chat-autopilot-appbar-action'),
            onTap: () => showAutopilotDashboardDialog(
              context,
              conversationId: conversationId,
            ),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Icon(
                Icons.smart_toy_outlined,
                size: 20,
                color: scheme.onPrimaryContainer,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
