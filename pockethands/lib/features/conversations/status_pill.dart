// Status pill — renders the current agent state above the message
// list (PRD §7.4 "Status strip", tracker line "Status pills wired to
// `agent_state_change` events").
//
// What this iter ships:
//   - An `AgentStatus` enum mapping the raw `agent_state_change`
//     event strings (PRD §4.3) onto the five UI states named in
//     PRD §7.4: Idle / Running / Awaiting input / Error / Paused.
//   - [agentStatusFromRaw] — defensive mapping that lower-cases the
//     incoming string and routes unknown values to
//     `AgentStatus.idle` rather than throwing, so a new server-side
//     state never crashes the chat.
//   - [StatusPill] widget — a slim, themed pill suitable for placing
//     directly under the app bar. Distinct colour per state matches
//     the PRD's "thin animated" status strip intent.
//
// What this iter deliberately does NOT do (out of scope per tracker
// order — only "wire pills to agent_state_change events"):
//   - Animated dots for the running state (PRD §7.4 mentions
//     "Running (animated dots)"). The widget is a plain pill — a
//     follow-up tracker line can swap in an animated spinner /
//     pulse without changing the public API.
//   - Optimistic UI (user bubble appears instantly): next tracker
//     line.
//   - Sandbox-pause UX: M5 ("Pause/Resume sandbox actions").

import 'package:flutter/material.dart';

import 'event.dart';

/// Coarse-grained agent status as shown in the chat UI.
///
/// Maps from raw `agent_state_change` event values (PRD §4.3 lists
/// `running`, `awaiting_user_input`, `finished`, `error`; the
/// sandbox `pause` action surfaces as `paused`). The PRD §7.4
/// "status strip" enumerates the five UI buckets below; we collapse
/// the server's vocabulary onto them and route anything unknown to
/// [AgentStatus.idle] (the safe default).
enum AgentStatus {
  /// No agent state seen yet, or the agent has finished and is
  /// awaiting the next user turn (`finished` / `stopped`).
  idle,

  /// Agent is actively working (`running` / `loop_running` / similar).
  running,

  /// Agent paused mid-task waiting for the user
  /// (`awaiting_user_input`).
  awaitingInput,

  /// Agent stopped due to an error (`error` / `failed`).
  error,

  /// Sandbox is paused — different from "agent finished".
  /// `paused`.
  paused,
}

/// Map a raw server state string onto an [AgentStatus]. Lower-cases
/// the input and silently maps unknown values to [AgentStatus.idle].
AgentStatus agentStatusFromRaw(String? raw) {
  if (raw == null) return AgentStatus.idle;
  switch (raw.toLowerCase().trim()) {
    case 'running':
    case 'loop_running':
    case 'in_progress':
    case 'thinking':
      return AgentStatus.running;
    case 'awaiting_user_input':
    case 'awaitinguserinput':
    case 'user_confirmation':
    case 'awaiting_input':
      return AgentStatus.awaitingInput;
    case 'error':
    case 'failed':
    case 'errored':
      return AgentStatus.error;
    case 'paused':
      return AgentStatus.paused;
    case 'finished':
    case 'stopped':
    case 'idle':
    case 'init':
    case '':
      return AgentStatus.idle;
    default:
      return AgentStatus.idle;
  }
}

/// Walk the event log in chronological order and pick the agent
/// status implied by the LAST `agent_state_change` event. Returns
/// [AgentStatus.idle] when no such event has been observed yet.
///
/// The events list is expected in chronological order (the events
/// poll requests `sort_order=TIMESTAMP`). We scan back-to-front so
/// the first hit wins and short-circuits the loop.
AgentStatus latestAgentStatus(List<ConversationEvent> events) {
  for (var i = events.length - 1; i >= 0; i--) {
    final e = events[i];
    if (e.kind == ConversationEventKind.agentStateChange) {
      return agentStatusFromRaw(e.agentState);
    }
  }
  return AgentStatus.idle;
}

/// The pill itself. Place directly under the app bar.
///
/// Renders nothing (a zero-height box) when the agent is idle and
/// nothing's been seen yet — a quiet chat shouldn't carry a "Idle"
/// banner. The status appears the moment we see a real state
/// transition (so `running` / `awaiting_input` / `error` / `paused`
/// always show), and an explicit `finished` event re-renders idle
/// (see [showWhenIdle]).
class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.status,
    this.showWhenIdle = false,
  });

  final AgentStatus status;

  /// When false (default), the widget collapses to a zero-height
  /// SizedBox for [AgentStatus.idle]. Tests that want to assert the
  /// idle visual can flip this to true.
  final bool showWhenIdle;

  @override
  Widget build(BuildContext context) {
    if (status == AgentStatus.idle && !showWhenIdle) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final spec = _spec(scheme, status);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      color: spec.background,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: spec.dotColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            spec.label,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: spec.foreground,
                  fontWeight: FontWeight.w600,
                ),
          ),
        ],
      ),
    );
  }

  static _PillSpec _spec(ColorScheme scheme, AgentStatus status) {
    switch (status) {
      case AgentStatus.running:
        return _PillSpec(
          label: 'Running',
          background: scheme.primaryContainer,
          foreground: scheme.onPrimaryContainer,
          dotColor: scheme.primary,
        );
      case AgentStatus.awaitingInput:
        // Amber — matches PRD §7.4 "Awaiting input (amber)".
        return _PillSpec(
          label: 'Awaiting input',
          background: scheme.tertiaryContainer,
          foreground: scheme.onTertiaryContainer,
          dotColor: scheme.tertiary,
        );
      case AgentStatus.error:
        return _PillSpec(
          label: 'Error',
          background: scheme.errorContainer,
          foreground: scheme.onErrorContainer,
          dotColor: scheme.error,
        );
      case AgentStatus.paused:
        return _PillSpec(
          label: 'Paused',
          background: scheme.surfaceContainerHighest,
          foreground: scheme.onSurfaceVariant,
          dotColor: scheme.onSurfaceVariant,
        );
      case AgentStatus.idle:
        return _PillSpec(
          label: 'Idle',
          background: scheme.surfaceContainerHighest,
          foreground: scheme.onSurfaceVariant,
          dotColor: scheme.onSurfaceVariant,
        );
    }
  }
}

class _PillSpec {
  const _PillSpec({
    required this.label,
    required this.background,
    required this.foreground,
    required this.dotColor,
  });

  final String label;
  final Color background;
  final Color foreground;
  final Color dotColor;
}
