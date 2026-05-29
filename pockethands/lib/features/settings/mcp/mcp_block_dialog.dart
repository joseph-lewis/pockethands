// Non-portable MCP block dialog — PRD §4.2 ("the 'block non-portable' gate")
// + §6.1 (the "Request this MCP" CTA that pre-fills from the rejected entry).
//
// When a user tries to add a stdio MCP that `classifyMcpEntry` (mcp_classify.dart)
// rules NON-PORTABLE — a local-binary launcher, a host path, a localhost ref —
// the Add-MCP flow refuses to persist it and instead shows this dialog. The
// dialog explains *why* (the §4.2 standard copy + the specific classifier
// reason) and offers a single forward path: "Request this MCP", which carries a
// pre-filled [McpRequestPrefill] back to the caller so the §6 request form (T14)
// can open already populated with the rejected entry.
//
// This file is deliberately UI-only and decoupled from the request form / its
// backend (T11–T14): it just surfaces the block + returns the prefill. The
// caller decides where the prefill goes, so the same dialog is reusable from the
// Add-MCP editor (Mode B/C) and the phone-side paste import (§7.2) without
// dragging the request flow into either.

import 'dart:convert';

import 'package:flutter/material.dart';

import 'mcp_classify.dart';

/// The §4.2 standard copy shown verbatim in the block dialog. Kept as a public
/// const so a widget test can assert on it without hard-coding the prose twice.
const String kMcpNonPortableBlockCopy =
    'This looks like a tool that runs on your own machine. PocketHands runs '
    "each user's tools in an isolated container on the server, so local tools "
    "can't be added directly. If there's a server-side version (e.g. Playwright "
    'and Marionette are available under Recommended MCPs), enable it there. '
    "Otherwise, tap Request this MCP and we'll look at adding it for everyone.";

/// Pre-filled payload handed to the "Request a global MCP" form (T14 / PRD §6.1)
/// when the user taps "Request this MCP" from the block dialog. Field names line
/// up with the §6.2 `mcp_requests` columns the request endpoint (T11) will fill.
class McpRequestPrefill {
  const McpRequestPrefill({
    required this.mcpName,
    required this.transportHint,
    required this.rawEntryJson,
    this.reason,
  });

  /// The name the user gave the rejected entry → `mcp_requests.mcp_name`.
  final String mcpName;

  /// Detected transport as a `mcp_requests.transport_hint` value:
  /// `remote` / `stdio` / `unknown` (PRD §6.2).
  final String transportHint;

  /// The rejected entry, JSON-encoded → `mcp_requests.raw_entry_json` (§6.2).
  /// Stored so the admin can see exactly what the user tried to add.
  final String rawEntryJson;

  /// The classifier's block reason, surfaced in the dialog body and useful as a
  /// starting point for the request form's "why" field. `null` if unknown.
  final String? reason;

  @override
  String toString() =>
      'McpRequestPrefill(mcpName: $mcpName, transportHint: $transportHint, '
      'rawEntryJson: $rawEntryJson, reason: $reason)';

  @override
  bool operator ==(Object other) =>
      other is McpRequestPrefill &&
      other.mcpName == mcpName &&
      other.transportHint == transportHint &&
      other.rawEntryJson == rawEntryJson &&
      other.reason == reason;

  @override
  int get hashCode =>
      Object.hash(mcpName, transportHint, rawEntryJson, reason);
}

/// Map a [McpTransport] to the `mcp_requests.transport_hint` string (§6.2).
String mcpTransportHint(McpTransport transport) {
  switch (transport) {
    case McpTransport.remote:
      return 'remote';
    case McpTransport.stdio:
      return 'stdio';
    case McpTransport.unknown:
      return 'unknown';
  }
}

/// Build the request prefill for a rejected [entry] (PRD §6.1 — pre-fill from
/// the entry the user tried to add). Exposed for callers that want the prefill
/// without showing the dialog (e.g. the paste-import "Request" affordance, T7).
McpRequestPrefill mcpRequestPrefillFor({
  required String name,
  required Map<String, Object?> entry,
  required McpClassification classification,
}) {
  return McpRequestPrefill(
    mcpName: name,
    transportHint: mcpTransportHint(classification.transport),
    rawEntryJson: jsonEncode(entry),
    reason: classification.reason,
  );
}

/// Show the §4.2 non-portable block dialog for a rejected [entry].
///
/// Resolves to a [McpRequestPrefill] (pre-filled from the entry) when the user
/// taps "Request this MCP", or `null` when they dismiss it. The caller routes
/// the prefill to the request form (T14) — this helper owns no navigation.
Future<McpRequestPrefill?> showMcpNonPortableBlockDialog(
  BuildContext context, {
  required String name,
  required Map<String, Object?> entry,
  required McpClassification classification,
}) {
  final prefill = mcpRequestPrefillFor(
    name: name,
    entry: entry,
    classification: classification,
  );
  return showDialog<McpRequestPrefill>(
    context: context,
    builder: (_) => McpNonPortableBlockDialog(prefill: prefill),
  );
}

/// The block dialog itself. Pops the surrounding [Navigator] with the
/// [prefill] on "Request this MCP", or `null` on "Not now".
class McpNonPortableBlockDialog extends StatelessWidget {
  const McpNonPortableBlockDialog({super.key, required this.prefill});

  /// The pre-filled request payload returned when the CTA is tapped.
  final McpRequestPrefill prefill;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      key: const ValueKey('mcp-block-dialog'),
      icon: const Icon(Icons.block),
      title: const Text("Can't add this MCP"),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            kMcpNonPortableBlockCopy,
            style: theme.textTheme.bodyMedium,
          ),
          if (prefill.reason != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                prefill.reason!,
                key: const ValueKey('mcp-block-reason'),
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('mcp-block-dismiss'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Not now'),
        ),
        FilledButton.icon(
          key: const ValueKey('mcp-block-request-cta'),
          onPressed: () => Navigator.of(context).pop(prefill),
          icon: const Icon(Icons.send_outlined),
          label: const Text('Request this MCP'),
        ),
      ],
    );
  }
}
