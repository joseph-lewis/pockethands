// The borderline auto-route suggestion chip (PRD §3.4).
//
// When the hybrid auto-router lands on [AutopilotRoute.autopilotSuggest] (a
// medium-confidence "looks like a bigger job" verdict, the 0.60–0.90 band of
// §3.2), the chat composer surfaces this inline chip ABOVE the composer — it is
// deliberately NOT a modal so it never blocks typing. The user resolves it with
// one tap:
//
//   - **Run on Autopilot** → starts the autonomous loop (the synthesize path).
//   - **Just chat**        → sends the message as a normal agent turn; the chat
//     screen also records a per-conversation soft bias so we stop suggesting for
//     the rest of the session (the "stop nagging" guarantee, §3.4).
//
// This widget is purely presentational: it owns no state and makes no network
// calls. The chat screen wires the two callbacks (and the soft-bias bookkeeping
// lives there, not here) so the chip stays trivially testable. The stable key
// `autopilot-suggestion-chip` (and the two button keys) are part of the widget
// contract — widget tests and the §3 routing wiring depend on them.

import 'package:flutter/material.dart';

/// Stable key for the suggestion chip container, asserted by widget tests and
/// used by the composer to mount/dismiss the chip.
const Key kAutopilotSuggestionChipKey = ValueKey('autopilot-suggestion-chip');

/// Stable key for the secondary "Just chat" action.
const Key kAutopilotSuggestionJustChatKey =
    ValueKey('autopilot-suggestion-just-chat');

/// Stable key for the primary "Run on Autopilot" action.
const Key kAutopilotSuggestionRunKey = ValueKey('autopilot-suggestion-run');

/// Inline suggestion chip for the borderline auto-route (PRD §3.4). Shown above
/// the composer when the router resolves to [AutopilotRoute.autopilotSuggest].
class AutopilotSuggestionChip extends StatelessWidget {
  const AutopilotSuggestionChip({
    super.key = kAutopilotSuggestionChipKey,
    required this.reason,
    required this.onRunAutopilot,
    required this.onJustChat,
  });

  /// The classifier's short reason, shown beneath the prompt copy. May be empty,
  /// in which case the reason line is omitted.
  final String reason;

  /// Tapped "Run on Autopilot" — start the autonomous loop.
  final VoidCallback onRunAutopilot;

  /// Tapped "Just chat" — send a normal agent turn (and soft-bias future sends).
  final VoidCallback onJustChat;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.bolt, size: 18, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    "Looks like a bigger job. Run it on Autopilot so it keeps "
                    "working until it's done?",
                    style: TextStyle(color: scheme.onSurface),
                  ),
                ),
              ],
            ),
            if (reason.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4, left: 24),
                child: Text(
                  reason,
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontStyle: FontStyle.italic,
                    fontSize: 12,
                  ),
                ),
              ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                TextButton(
                  key: kAutopilotSuggestionJustChatKey,
                  onPressed: onJustChat,
                  child: const Text('Just chat'),
                ),
                const SizedBox(width: 4),
                FilledButton(
                  key: kAutopilotSuggestionRunKey,
                  onPressed: onRunAutopilot,
                  child: const Text('Run on Autopilot'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
