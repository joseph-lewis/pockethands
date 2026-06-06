// OriginBadge — the "Launched from <IDE>" pill shown on a loop that was
// fired from a desktop IDE (Remote Autopilot Launch §3.3 / §5 #2).
//
// Shared so the Active Runs tile and the Autopilot stream / progress /
// dashboard headers all render an identical badge from the same
// `origin`/`ide` metadata the `GET /ralph/active` discovery projection
// returns.

import 'package:flutter/material.dart';

/// Human-facing label for an IDE id (`cursor` → "Cursor"). Unknown labels
/// are title-cased best-effort so a new IDE never needs a client change.
String ideDisplayLabel(String ide) {
  switch (ide.toLowerCase()) {
    case 'cursor':
      return 'Cursor';
    case 'claude_code':
    case 'claude-code':
    case 'claude':
      return 'Claude Code';
    case 'opencode':
      return 'OpenCode';
    case 'ide':
    case '':
      return 'your IDE';
    default:
      // Best-effort prettify: replace separators, capitalise each word.
      return ide
          .replaceAll(RegExp(r'[_-]+'), ' ')
          .split(' ')
          .where((w) => w.isNotEmpty)
          .map((w) => w[0].toUpperCase() + w.substring(1))
          .join(' ');
  }
}

/// "Launched from `<IDE>`" pill rendered on a row / header for a loop that
/// was fired from a desktop IDE.
class OriginBadge extends StatelessWidget {
  const OriginBadge({super.key, required this.ide, this.compact = false});

  /// The raw IDE label (e.g. `cursor`); humanised via [ideDisplayLabel].
  final String ide;

  /// When true, renders a tighter pill suited to an app-bar header.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.laptop_mac, size: 12, color: scheme.onSecondaryContainer),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              'Launched from ${ideDisplayLabel(ide)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: (compact ? text.labelSmall : text.labelSmall)?.copyWith(
                color: scheme.onSecondaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
