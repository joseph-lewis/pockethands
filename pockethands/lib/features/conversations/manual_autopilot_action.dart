// The always-on manual "Run on Autopilot" override (PRD §3.5, G4).
//
// The hybrid auto-router (§3) decides most sends for the user, but the PRD
// guarantees a loop is ALWAYS reachable by hand — "loops must never be
// impossible to trigger when the user wants one" (G4). §3.5 specifies two
// always-on manual paths that BYPASS the classifier and go straight to the
// synthesize/start path (`_startAutopilot` in chat_screen.dart):
//
//   1. A long-press on the composer send button.
//   2. A "Run on Autopilot" entry in the composer overflow (the `+`/attach
//      sheet). [Note: the `/autopilot` and `/auto` slash commands are the third
//      path, handled by the slash-command parser, not here.]
//
// Both affordances live here so they share stable keys and one wiring contract:
// each takes an `onRunAutopilot` callback that the chat screen points at
// `_startAutopilot()`. The widgets are purely presentational — they own no state
// and make no network calls — so the manual override is trivially testable in
// isolation (the widget test long-presses / taps and asserts the callback
// fires).
//
// Two DIFFERENT disabling mechanisms exist (don't conflate them):
//   - [SendButtonAutopilotLongPress] takes a NULLABLE callback; a null
//     `onRunAutopilot` makes the long-press inert (e.g. an empty composer /
//     in-flight send, mirroring the send button's own disabled state).
//   - [AutopilotOverflowMenuItem] takes a REQUIRED non-null callback and is
//     instead made inert via its `loopActive` flag (UX fix #12): when a loop is
//     already running the row renders disabled as "Autopilot is running" rather
//     than offering to start a second plan.

import 'package:flutter/material.dart';

/// Stable key for the send-button long-press gesture wrapper (PRD §3.5 path 1).
/// Widget tests long-press this to assert the manual override fires.
const Key kSendButtonAutopilotLongPressKey =
    ValueKey('composer-autopilot-long-press');

/// Stable key for the "Run on Autopilot" entry in the composer overflow /
/// attach sheet (PRD §3.5 path 2).
const Key kAutopilotOverflowItemKey =
    ValueKey('composer-autopilot-overflow-item');

/// The composer send button: a normal TAP sends ([onSend], the classifier-routed
/// send), a LONG-PRESS fires the always-on manual Autopilot override (PRD §3.5,
/// [onRunAutopilot], which bypasses the classifier and starts the loop directly).
///
/// IMPORTANT — why this widget renders the button itself instead of wrapping an
/// [IconButton] in an outer [GestureDetector]: an [IconButton]'s internal
/// [InkResponse] registers its OWN tap recognizer, which WINS the gesture arena
/// over an ancestor detector. In practice that meant a long-press over the icon
/// was swallowed by the button's ink recognizer and [onLongPress] never fired on
/// device (the D4 hold-to-Autopilot bug). By owning BOTH `onTap` and
/// `onLongPress` on a SINGLE [InkResponse], the two gestures share one arena
/// member and resolve deterministically — a quick tap sends, a hold starts the
/// loop — with the material ink ripple preserved.
///
/// When [onSend] is null the button is disabled (empty composer / send already
/// in flight). When [onRunAutopilot] is null the long-press is inert, matching
/// the send button's own disabled state.
class SendButtonAutopilotLongPress extends StatelessWidget {
  const SendButtonAutopilotLongPress({
    super.key = kSendButtonAutopilotLongPressKey,
    required this.onSend,
    required this.onRunAutopilot,
  });

  /// Normal tap — the classifier-routed send. Null disables the button.
  final VoidCallback? onSend;

  /// Long-pressed the send button — start the autonomous loop directly,
  /// bypassing the classifier. Null disables the long-press.
  final VoidCallback? onRunAutopilot;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onSend != null;
    return Tooltip(
      message: 'Send (hold to run on Autopilot)',
      child: InkResponse(
        // Same key the send button always carried so widget/E2E tooling that
        // targets `composer-send-button` keeps working.
        key: const ValueKey('composer-send-button'),
        radius: 24,
        onTap: onSend,
        // onTap AND onLongPress on the SAME InkResponse share one arena member,
        // so the long-press is never stolen by a separate tap recognizer.
        onLongPress: onRunAutopilot,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(
            Icons.send,
            color:
                enabled ? scheme.primary : scheme.onSurface.withValues(alpha: 0.38),
          ),
        ),
      ),
    );
  }
}

/// The "Run on Autopilot" entry for the composer overflow / attach sheet
/// (PRD §3.5 path 2). A plain [ListTile] so it slots into the existing sheet
/// Column; tapping it runs [onRunAutopilot] (which, in chat_screen, first closes
/// the sheet and then calls `_startAutopilot()`).
class AutopilotOverflowMenuItem extends StatelessWidget {
  const AutopilotOverflowMenuItem({
    super.key = kAutopilotOverflowItemKey,
    required this.onRunAutopilot,
    this.loopActive = false,
  });

  /// Tapped "Run on Autopilot" — start the autonomous loop directly, bypassing
  /// the classifier. Inert (the row is shown disabled) when [loopActive].
  final VoidCallback onRunAutopilot;

  /// True when an Autopilot loop is already running for this conversation. The
  /// row then reflects that state ("Autopilot is running") and is disabled so
  /// the user can't accidentally kick off a second plan — the chat is already
  /// orange-themed and the inline status strip shows progress (UX fix #12).
  final bool loopActive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (loopActive) {
      return ListTile(
        enabled: false,
        leading: Icon(Icons.bolt, color: scheme.onSurfaceVariant),
        title: const Text('Autopilot is running'),
        subtitle: const Text(
          'A plan is already running for this chat — use the status strip '
          'above to view or stop it',
        ),
      );
    }
    return ListTile(
      leading: Icon(Icons.bolt, color: scheme.primary),
      title: const Text('Run on Autopilot'),
      subtitle: const Text(
        'Turn this request into a plan and run it until it\'s done',
      ),
      onTap: onRunAutopilot,
    );
  }
}
