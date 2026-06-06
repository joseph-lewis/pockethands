// Settings → Global MCPs — per-MCP opt-out confirmation dialog.
// T-AP2-FL4, PRD §6.5.
//
// PRD §6.5 "Opt-out action — grace period + confirm dialog": flipping a
// catalog toggle from ON → OFF must first raise a confirmation dialog
// whose wording depends on the MCP's `cleanup_on_optout.strategy` in
// the catalog YAML:
//
//   - archive_then_delete / sentinel_soft_delete (sentinel, obsidian,
//     mempalace) — the per-user resource is renamed `.archived-DATE/`
//     and kept for a 7-day restore window before hard delete. The
//     dialog promises the "re-enable within 7 days to restore" path.
//   - hard_delete_immediate (dbmcp, playwright, marionette) — the
//     per-user resource is destroyed immediately, no archive. PRD §6.5:
//     "DBMCP cleanup is immediate … but the user is warned in the
//     confirm dialog." The dialog warns there is no restore window.
//
// The [kMcpOptOutCopy] table below is the single source of truth — one
// row per the six catalog entries — and the FL4 widget test asserts the
// rendered dialog against it. [showMcpOptOutConfirmDialog] resolves to
// `true` only when the user taps the destructive confirm button; a
// cancel or a barrier dismiss resolves to `false`.

import 'package:flutter/material.dart';

import 'global_mcps_screen.dart';

// ─── Per-MCP opt-out copy (PRD §6.5) ─────────────────────────────────

/// The wording shown in the opt-out confirmation dialog for one MCP.
@immutable
class McpOptOutCopy {
  const McpOptOutCopy({
    required this.title,
    required this.body,
    required this.confirmLabel,
    required this.isArchive,
  });

  /// Dialog title — e.g. "Turn off Obsidian?".
  final String title;

  /// Dialog body — the per-MCP §6.5 wording.
  final String body;

  /// Label on the destructive confirm button.
  final String confirmLabel;

  /// True for the archive-style MCPs (`archive_then_delete` /
  /// `sentinel_soft_delete` — a 7-day restore window); false for the
  /// `hard_delete_immediate` MCPs (no archive, no restore window).
  final bool isArchive;
}

/// Label on the non-destructive button that keeps the MCP ON.
const String kMcpOptOutCancelLabel = 'Keep on';

/// Per-MCP opt-out copy, keyed by catalog name. The three archive-style
/// entries (sentinel/obsidian/mempalace) promise the 7-day restore
/// window; the three immediate entries (dbmcp/playwright/marionette)
/// warn there is none. Mirrors each catalog YAML's
/// `cleanup_on_optout.strategy`.
const Map<String, McpOptOutCopy> kMcpOptOutCopy = <String, McpOptOutCopy>{
  'sentinel': McpOptOutCopy(
    title: 'Turn off Sentinel?',
    body: 'This will archive your Sentinel review history. You can '
        're-enable Sentinel within 7 days to restore it — after 7 days, '
        'your review history is permanently deleted.',
    confirmLabel: 'Archive & turn off',
    isArchive: true,
  ),
  'obsidian': McpOptOutCopy(
    title: 'Turn off Obsidian?',
    body: 'This will archive your Obsidian notes vault. You can '
        're-enable Obsidian within 7 days to restore it — after 7 days, '
        'your vault is permanently deleted.',
    confirmLabel: 'Archive & turn off',
    isArchive: true,
  ),
  'mempalace': McpOptOutCopy(
    title: 'Turn off MemPalace?',
    body: 'This will archive your MemPalace memory. You can re-enable '
        'MemPalace within 7 days to restore it — after 7 days, your '
        'memory is permanently deleted.',
    confirmLabel: 'Archive & turn off',
    isArchive: true,
  ),
  'dbmcp': McpOptOutCopy(
    title: 'Turn off DBMCP?',
    body: 'This immediately disconnects every database project and '
        'deletes their saved credentials. There is no restore window — '
        'you would need to re-enter connection details to reconnect.',
    confirmLabel: 'Disconnect & turn off',
    isArchive: false,
  ),
  'playwright': McpOptOutCopy(
    title: 'Turn off Playwright?',
    body: 'This immediately tears down your Playwright browser '
        'instance. Nothing is stored, so there is no restore window.',
    confirmLabel: 'Turn off',
    isArchive: false,
  ),
  'marionette': McpOptOutCopy(
    title: 'Turn off Marionette?',
    body: 'This immediately tears down your Marionette emulator '
        'session. Nothing is stored, so there is no restore window.',
    confirmLabel: 'Turn off',
    isArchive: false,
  ),
  // T-DW1 — Dynamic Workflows is a transport-first stdio bridge client,
  // not a per-user container, so opting out just disconnects the tool.
  // Nothing is stored in the app and the user's bridge key is untouched,
  // so there is no archive / restore window.
  'claude-workflows': McpOptOutCopy(
    title: 'Turn off Dynamic Workflows?',
    body: 'This immediately disconnects the fan-out workflow tool from '
        'your bridge. Nothing is stored in the app, so there is no restore '
        'window — your bridge key stays in your local creds, untouched.',
    confirmLabel: 'Turn off',
    isArchive: false,
  ),
};

/// Resolve the opt-out copy for [entry]. Falls back to a safe generic
/// message if a catalog entry is not in [kMcpOptOutCopy] — so a future
/// catalog addition can never crash the opt-out path.
McpOptOutCopy mcpOptOutCopyFor(GlobalMcpCatalogEntry entry) {
  return kMcpOptOutCopy[entry.name] ??
      McpOptOutCopy(
        title: 'Turn off ${entry.displayName}?',
        body: 'This turns off ${entry.displayName} and removes the '
            'per-user resources provisioned for it.',
        confirmLabel: 'Turn off',
        isArchive: false,
      );
}

// ─── Dialog entry point ──────────────────────────────────────────────

/// Show the PRD §6.5 opt-out confirmation dialog for [entry].
///
/// Resolves to `true` when the user confirms the opt-out, and `false`
/// when they cancel or dismiss the dialog (barrier tap / back). The
/// caller should only proceed with the `DELETE` toggle on `true`.
Future<bool> showMcpOptOutConfirmDialog(
  BuildContext context, {
  required GlobalMcpCatalogEntry entry,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => _McpOptOutConfirmDialog(entry: entry),
  );
  return result ?? false;
}

class _McpOptOutConfirmDialog extends StatelessWidget {
  const _McpOptOutConfirmDialog({required this.entry});

  final GlobalMcpCatalogEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final copy = mcpOptOutCopyFor(entry);

    return AlertDialog(
      key: ValueKey('mcp-optout-dialog-${entry.name}'),
      icon: Icon(
        copy.isArchive
            ? Icons.inventory_2_outlined
            : Icons.warning_amber_outlined,
        color: copy.isArchive ? scheme.primary : scheme.error,
      ),
      title: Text(copy.title),
      content: Text(copy.body),
      actions: [
        TextButton(
          key: ValueKey('mcp-optout-cancel-${entry.name}'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text(kMcpOptOutCancelLabel),
        ),
        FilledButton(
          key: ValueKey('mcp-optout-confirm-${entry.name}'),
          style: copy.isArchive
              ? null
              : FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                ),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(copy.confirmLabel),
        ),
      ],
    );
  }
}
