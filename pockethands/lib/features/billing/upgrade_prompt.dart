// App-wide upgrade / gating prompts (Commercial PRD §4 T-C5 / G4:
// "graceful gating prompts ('You're on Free — upgrade to run 3 loops')",
// "Gating prompts reused app-wide").
//
// One reusable surface so every enforcement gate (loop cap, storage cap, …)
// shows a consistent "you've hit a limit on your tier — here's how to upgrade"
// affordance instead of a hard error. The prompt NEVER hard-stops core use
// (PRD §5 rule 6): it informs + offers the Plans screen, and the caller decides
// what to do when it's dismissed.

import 'package:flutter/material.dart';

import 'plans_screen.dart';

/// Open the Plans screen from anywhere (the canonical upgrade destination).
void openPlansScreen(BuildContext context) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => const PlansScreen()),
  );
}

/// A compact inline gating banner — drop it above a gated affordance (e.g. a
/// disabled "start loop" button) to explain the limit + offer an upgrade.
class UpgradePromptBanner extends StatelessWidget {
  const UpgradePromptBanner({
    super.key,
    required this.message,
    this.ctaLabel = 'See plans',
    this.onUpgrade,
  });

  /// The gate-specific reason, e.g. "You're on Free — upgrade to run 3 loops".
  final String message;

  /// CTA text; defaults to "See plans".
  final String ctaLabel;

  /// Override the CTA action (defaults to opening the Plans screen).
  final VoidCallback? onUpgrade;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.secondaryContainer,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          children: <Widget>[
            Icon(Icons.workspace_premium_outlined,
                size: 20, color: scheme.onSecondaryContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: TextStyle(color: scheme.onSecondaryContainer),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              key: const ValueKey('upgrade_prompt_cta'),
              onPressed: onUpgrade ?? () => openPlansScreen(context),
              child: Text(ctaLabel),
            ),
          ],
        ),
      ),
    );
  }
}

/// Show a modal gating prompt (the app-wide "you hit a limit" surface). Resolves
/// to `true` if the user tapped the upgrade CTA (and the Plans screen was
/// opened), `false` if they dismissed it — so the caller can react.
Future<bool> showUpgradePrompt(
  BuildContext context, {
  required String message,
  String title = 'Upgrade your plan',
  String ctaLabel = 'See plans',
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(Icons.workspace_premium_outlined,
                      color: Theme.of(sheetContext).colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      style: Theme.of(sheetContext).textTheme.titleLarge,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(message, style: Theme.of(sheetContext).textTheme.bodyMedium),
              const SizedBox(height: 20),
              FilledButton(
                key: const ValueKey('upgrade_prompt_sheet_cta'),
                onPressed: () => Navigator.of(sheetContext).pop(true),
                child: Text(ctaLabel),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Navigator.of(sheetContext).pop(false),
                child: const Text('Not now'),
              ),
            ],
          ),
        ),
      );
    },
  );
  if (result == true && context.mounted) {
    openPlansScreen(context);
    return true;
  }
  return false;
}
