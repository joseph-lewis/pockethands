// Explicit Lane B — the manual "Run as Dynamic Workflow" composer action
// (Dynamic Workflows PRD §3.2 Lane B, T-DW4).
//
// Dynamic Workflows is the *wide* axis (many shallow steps, N cheap workers,
// concurrently, in one shot) that complements Autopilot's *deep* axis. Lane A
// is LLM-aware auto-selection (the bundled microagent rule, T-DW3); this file is
// Lane B — the predictable, user-forced path. It mirrors `manual_autopilot_action.dart`:
//
//   1. A "Run as Dynamic Workflow" entry in the composer overflow (the `+`/attach
//      sheet) — [DynamicWorkflowOverflowMenuItem].
//   2. A cost-guardrail confirm sheet — [showDynamicWorkflowConfirmSheet] — that
//      surfaces the auto-suggested `maxAgents` cap (§3.4) before launching so a
//      runaway fan-out can never start silently.
//   [Note: the `/workflow` and `/fanout` slash commands are the third path,
//    handled by `slash_command_handler.dart`, not here.]
//
// The widgets here are purely presentational — they own no state and make no
// network calls. The chat screen wires the overflow item's `onTap` to open the
// confirm sheet, then frames the message into a `run_workflow` call via
// [buildRunWorkflowMessage] and sends it as a normal agent turn (the agent then
// calls the `run_workflow` MCP tool, T-DW1). The pure helpers ([suggestMaxAgents],
// [buildRunWorkflowMessage]) live here so the slash-command path and the composer
// path share one contract and are trivially unit-testable.

import 'package:flutter/material.dart';

// ─── Cost-guardrail constants (PRD §3.4) ────────────────────────────

/// The smallest fan-out that still makes sense (a workflow of one worker is
/// just a normal turn).
const int kDynamicWorkflowMinAgents = 1;

/// The default per-user `maxAgents` cap when nothing is configured (PRD §3.4 —
/// "per-user setting, default 50"). T-DW6 will let the user override this; until
/// then it is the conservative fan-out the confirm sheet suggests for wide but
/// unquantified asks.
const int kDynamicWorkflowDefaultMaxAgents = 50;

/// The hard ceiling on concurrent workers — matches the verified live ceiling
/// of the bridge engine (PRD §3.4 / §0; "verified live at 110 concurrent
/// agents"). The suggestion is always clamped to this regardless of what the
/// task text implies; T-DW6 clamps server-side too.
const int kDynamicWorkflowMaxAgentsCeiling = 110;

// ─── Pure helpers ───────────────────────────────────────────────────

/// Auto-suggests a `maxAgents` cap for [task] (PRD §3.2 "maxAgents auto-suggested
/// from task size"; §3.4 default 50, hard ceiling 110).
///
/// The estimate of how many independent subtasks the ask decomposes into is
/// deliberately simple and deterministic (the real decompose happens on the
/// bridge; this is only the launch-time suggestion / cost cap):
///   1. If the ask names an explicit count ("audit 200 files", "generate 100
///      controls"), use the largest such number.
///   2. Else, if it reads as a wide sweep ("every / all / each / across …"),
///      fall back to the conservative default cap.
///   3. Else (a narrow ask) suggest a small handful of workers.
///
/// The result is clamped to `[kDynamicWorkflowMinAgents, ceiling]`, where
/// [ceiling] defaults to [kDynamicWorkflowMaxAgentsCeiling] but can be lowered to
/// the user's per-user ceiling (T-DW6) so the suggestion never exceeds it.
int suggestMaxAgents(
  String task, {
  int ceiling = kDynamicWorkflowMaxAgentsCeiling,
}) {
  final clampCeiling =
      ceiling.clamp(kDynamicWorkflowMinAgents, kDynamicWorkflowMaxAgentsCeiling);
  final lower = task.toLowerCase();

  // 1. Explicit count in the ask → take the largest number that reads as a
  //    count (≥ 2; a lone "1" or a year-like token isn't a fan-out width).
  int? explicit;
  for (final m in RegExp(r'\d+').allMatches(lower)) {
    final n = int.tryParse(m.group(0)!);
    if (n != null && n >= 2) {
      explicit = (explicit == null || n > explicit) ? n : explicit;
    }
  }

  final int estimate;
  if (explicit != null) {
    estimate = explicit;
  } else if (RegExp(r'\b(every|all|each|across)\b').hasMatch(lower)) {
    // Wide but unquantified — use the safe default fan-out.
    estimate = kDynamicWorkflowDefaultMaxAgents;
  } else {
    // Narrow ask — only a few workers are warranted.
    estimate = 8;
  }

  return estimate.clamp(kDynamicWorkflowMinAgents, clampCeiling);
}

/// Frames [task] into the message that drives the `run_workflow` MCP tool
/// (PRD §3.2 Lane B — "one tap turns the current message into a `run_workflow`
/// call"). The agent receives an explicit instruction to fan out at [maxAgents]
/// and synthesize, with the user's original ask appended verbatim. This is the
/// Lane B forcing function: unlike Lane A (where the LLM decides), here the user
/// has explicitly chosen the workflow, so the message names the tool directly.
String buildRunWorkflowMessage(String task, {required int maxAgents}) {
  final trimmed = task.trim();
  return 'Run this as a Dynamic Workflow using the run_workflow tool '
      '(maxAgents: $maxAgents). Decompose it into independent subtasks, fan '
      'them out across cheap workers, and synthesize one answer:\n\n$trimmed';
}

// ─── Composer overflow entry (path 1) ───────────────────────────────

/// Stable key for the "Run as Dynamic Workflow" entry in the composer overflow /
/// attach sheet (PRD §3.2 Lane B). Widget tests tap this to assert the action
/// fires.
const Key kWorkflowOverflowItemKey =
    ValueKey('composer-workflow-overflow-item');

/// The "Run as Dynamic Workflow" entry for the composer overflow / attach sheet
/// (PRD §3.2 Lane B). A plain [ListTile] so it slots into the existing sheet
/// Column; tapping it runs [onRunWorkflow] (which, in chat_screen, first closes
/// the sheet and then opens the cost-guardrail confirm sheet).
class DynamicWorkflowOverflowMenuItem extends StatelessWidget {
  const DynamicWorkflowOverflowMenuItem({
    super.key = kWorkflowOverflowItemKey,
    required this.onRunWorkflow,
  });

  /// Tapped "Run as Dynamic Workflow" — open the confirm sheet, then fan out.
  final VoidCallback onRunWorkflow;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      leading: Icon(Icons.hub, color: scheme.primary),
      title: const Text('Run as Dynamic Workflow'),
      subtitle: const Text(
        'Fan this request out across many cheap workers on your bridge',
      ),
      onTap: onRunWorkflow,
    );
  }
}

// ─── Cost-guardrail confirm sheet (path 2) ──────────────────────────

/// Stable key for the confirm sheet's root (PRD §3.4 cost guardrail).
const Key kWorkflowConfirmSheetKey = ValueKey('dynamic-workflow-confirm-sheet');

/// Stable key for the "Run" / confirm button inside the sheet.
const Key kWorkflowConfirmButtonKey =
    ValueKey('dynamic-workflow-confirm-button');

/// Stable key for the "Cancel" button inside the sheet.
const Key kWorkflowCancelButtonKey =
    ValueKey('dynamic-workflow-cancel-button');

/// Shows the cost-guardrail confirm sheet for [task] (PRD §3.4) and resolves to
/// the `maxAgents` cap the user confirmed, or `null` if they cancelled / dismissed.
///
/// The sheet surfaces the auto-suggested cap from [suggestMaxAgents] (bounded by
/// [ceiling], which defaults to the hard ceiling but can be the user's per-user
/// ceiling, T-DW6) so the user always sees the worker-count cost before a
/// possibly-large fan-out begins. Confirming returns that cap; the caller then
/// frames the message with [buildRunWorkflowMessage] and launches.
Future<int?> showDynamicWorkflowConfirmSheet(
  BuildContext context, {
  required String task,
  int ceiling = kDynamicWorkflowMaxAgentsCeiling,
}) {
  final maxAgents = suggestMaxAgents(task, ceiling: ceiling);
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    builder: (sheetCtx) {
      final scheme = Theme.of(sheetCtx).colorScheme;
      return SafeArea(
        key: kWorkflowConfirmSheetKey,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.hub, color: scheme.primary),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      'Run as Dynamic Workflow',
                      style: TextStyle(
                          fontSize: 18, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Text(
                'This decomposes your request into independent subtasks and '
                'fans them out across cheap workers on your bridge, then '
                'synthesizes one answer.',
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.shield_outlined,
                        size: 20, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Cost guardrail — up to $maxAgents worker'
                        '${maxAgents == 1 ? '' : 's'}',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    key: kWorkflowCancelButtonKey,
                    onPressed: () => Navigator.of(sheetCtx).pop(),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    key: kWorkflowConfirmButtonKey,
                    onPressed: () => Navigator.of(sheetCtx).pop(maxAgents),
                    icon: const Icon(Icons.bolt),
                    label: const Text('Run'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}
