// Agent ⇄ Ralph composer mode toggle (PRD §3.1, tracker T02).
//
// A compact segmented control that lets the user flip a single conversation
// between [ComposerMode.agent] (normal turn-by-turn chat, the default) and
// [ComposerMode.ralph] (synthesize-a-PRD + autonomous loop). It is a thin view
// over [composerModeControllerProvider] — the state + persistence already live
// in `composer_mode.dart` (T01); this widget only renders + dispatches.
//
// Placement: sits in the composer, immediately LEFT of the model badge.
// Accessibility: each segment is a labelled, tooltipped button and the whole
// control is wrapped in a [Semantics] container describing the active mode.
// The control carries a stable `ValueKey('composer-mode-toggle')` so widget
// tests (and the mid-conversation switch test, T03) can find it reliably.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'composer_mode.dart';

/// Human-facing label for each [ComposerMode] segment.
String composerModeLabel(ComposerMode mode) {
  switch (mode) {
    case ComposerMode.agent:
      return 'Agent';
    case ComposerMode.ralph:
      return 'Ralph';
  }
}

/// Longer description used for tooltips + screen-reader hints.
String composerModeDescription(ComposerMode mode) {
  switch (mode) {
    case ComposerMode.agent:
      return 'Agent mode: normal turn-by-turn chat';
    case ComposerMode.ralph:
      return 'Ralph mode: turn a request into a plan and run it autonomously';
  }
}

IconData _composerModeIcon(ComposerMode mode) {
  switch (mode) {
    case ComposerMode.agent:
      return Icons.chat_bubble_outline;
    case ComposerMode.ralph:
      return Icons.autorenew;
  }
}

/// Stable key for the toggle, shared with tests and the composer layout.
const Key kComposerModeToggleKey = ValueKey('composer-mode-toggle');

/// Segmented Agent⇄Ralph toggle for one conversation's composer.
class ComposerModeToggle extends ConsumerWidget {
  const ComposerModeToggle({
    super.key,
    required this.conversationId,
    this.enabled = true,
  });

  /// Conversation whose composer mode this toggle controls.
  final String conversationId;

  /// When false the control is shown but not interactive (e.g. while a send
  /// is in flight). Defaults to interactive.
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(composerModeControllerProvider(conversationId));

    final control = SegmentedButton<ComposerMode>(
      key: kComposerModeToggleKey,
      showSelectedIcon: false,
      style: const ButtonStyle(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      segments: [
        for (final m in ComposerMode.values)
          ButtonSegment<ComposerMode>(
            value: m,
            label: Text(composerModeLabel(m)),
            icon: Icon(_composerModeIcon(m)),
            tooltip: composerModeDescription(m),
          ),
      ],
      selected: {mode},
      onSelectionChanged: enabled
          ? (selection) {
              final next = selection.first;
              if (next != mode) {
                ref
                    .read(
                      composerModeControllerProvider(conversationId).notifier,
                    )
                    .setMode(next);
              }
            }
          : null,
    );

    return Semantics(
      container: true,
      label: 'Composer mode',
      value: composerModeLabel(mode),
      hint: composerModeDescription(mode),
      child: control,
    );
  }
}
