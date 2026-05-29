// Phone-side "Paste MCP JSON" import screen — PRD §7.2 (tracker T7).
//
// "For the user who just wants to copy-paste from their machine" (§7.2): the
// user pastes their `~/.cursor/mcp.json` (or the `mcpServers` block of
// `~/.claude.json`, or an OpenHands `*_servers` config) into the field, taps
// Preview, and sees a per-entry verdict:
//
//   ✅ portable  → "Will import"
//   ⛔ blocked   → the §4.2 reason + a "Request this MCP" affordance
//
// Parsing reuses the shared T2 parser (`parseMcpPasteJson`) and the verdict
// reuses the shared §4.2 classifier (`classifyMcpEntry`) — the SAME code path
// as the Add-MCP Paste-JSON mode (§4.1 Mode C) and the repo import (§7.3), so
// there is exactly one classification truth. No network is touched to build the
// preview; it is pure parse + classify.
//
// On "Import", the portable entries are sent through the server-authoritative
// validated add path (`McpPasteImportService` → §4.4 validate endpoint, then
// the whole-list settings re-POST). Blocked entries are never imported.
//
// Per-user isolation: the import only ever writes to the caller's own settings
// file (the service rides the active account's JWT) — AGENTS.md rule #3 / §8.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import 'mcp_block_dialog.dart';
import 'mcp_classify.dart';
import 'mcp_paste_import_service.dart';
import 'mcp_paste_parser.dart';

// ─── Preview model ────────────────────────────────────────────────

/// One row of the import preview: a parsed entry plus its §4.2 verdict.
@immutable
class McpImportPreviewEntry {
  const McpImportPreviewEntry({
    required this.name,
    required this.entry,
    required this.classification,
  });

  /// Server name parsed out of the pasted blob.
  final String name;

  /// Normalised classifier-shaped entry (`{url, headers}` or
  /// `{command, args, env}`).
  final Map<String, Object?> entry;

  /// The §4.2 portability verdict for this entry.
  final McpClassification classification;

  /// Whether this entry will be imported (portable) or blocked.
  bool get isPortable => classification.portable;
}

// ─── Controller ───────────────────────────────────────────────────

@immutable
class McpPasteImportState {
  const McpPasteImportState({
    this.previewed = const <McpImportPreviewEntry>[],
    this.parseError,
    this.hasPreviewed = false,
    this.isImporting = false,
    this.unauthorized = false,
  });

  /// Per-entry preview rows (empty until [hasPreviewed] is true, or when the
  /// paste failed to parse — see [parseError]).
  final List<McpImportPreviewEntry> previewed;

  /// Parser failure message (malformed JSON / wrong shape); null on success.
  final String? parseError;

  /// True once the user has tapped Preview at least once (drives the
  /// empty-vs-results body).
  final bool hasPreviewed;

  /// True while an import POST is in flight.
  final bool isImporting;

  /// 401/403 observed on the last import.
  final bool unauthorized;

  /// The portable subset of [previewed] — the entries that will be imported.
  List<McpImportPreviewEntry> get portable =>
      previewed.where((e) => e.isPortable).toList(growable: false);

  McpPasteImportState copyWith({
    List<McpImportPreviewEntry>? previewed,
    String? parseError,
    bool clearParseError = false,
    bool? hasPreviewed,
    bool? isImporting,
    bool? unauthorized,
  }) {
    return McpPasteImportState(
      previewed: previewed ?? this.previewed,
      parseError: clearParseError ? null : (parseError ?? this.parseError),
      hasPreviewed: hasPreviewed ?? this.hasPreviewed,
      isImporting: isImporting ?? this.isImporting,
      unauthorized: unauthorized ?? this.unauthorized,
    );
  }
}

class McpPasteImportController extends StateNotifier<McpPasteImportState> {
  McpPasteImportController({required Ref ref})
      : _ref = ref,
        super(const McpPasteImportState());

  final Ref _ref;

  /// Parse + classify [text] into the preview. Pure (no network): the verdict
  /// uses the shared T2 parser and §4.2 classifier so the preview matches what
  /// the server will decide.
  void preview(String text) {
    final result = parseMcpPasteJson(text);
    if (!result.ok) {
      state = state.copyWith(
        previewed: const <McpImportPreviewEntry>[],
        parseError: result.error,
        hasPreviewed: true,
      );
      return;
    }
    final rows = <McpImportPreviewEntry>[
      for (final e in result.entries)
        McpImportPreviewEntry(
          name: e.name,
          entry: e.entry,
          classification: classifyMcpEntry(e.entry),
        ),
    ];
    state = state.copyWith(
      previewed: rows,
      clearParseError: true,
      hasPreviewed: true,
    );
  }

  /// Send the portable entries through the validated add path (§4.4) and
  /// persist them. Returns the [ImportMcpResult] for the caller to surface.
  Future<ImportMcpResult> importPortable() async {
    final portable = state.portable;
    if (portable.isEmpty) {
      return const ImportMcpOk(imported: 0, skippedBlocked: 0);
    }
    state = state.copyWith(isImporting: true, unauthorized: false);
    final service = _ref.read(mcpPasteImportServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.importPortableEntries(
      baseUrl: baseUrl,
      entries: [
        for (final e in portable) (name: e.name, entry: e.entry),
      ],
    );
    if (!mounted) return r;
    state = state.copyWith(
      isImporting: false,
      unauthorized: r is ImportMcpUnauthorized,
    );
    return r;
  }
}

final mcpPasteImportControllerProvider = StateNotifierProvider.autoDispose<
    McpPasteImportController, McpPasteImportState>((ref) {
  return McpPasteImportController(ref: ref);
});

// ─── Screen ───────────────────────────────────────────────────────

/// "Import MCP servers" — phone-side paste flow (PRD §7.2 / tracker T7).
class McpPasteImportScreen extends ConsumerStatefulWidget {
  const McpPasteImportScreen({super.key});

  /// Route path — registered in `app.dart`. Reachable for deep links; a
  /// first-class entry point (a Settings tile) is a separate follow-up, matching
  /// how the sibling import screen (`agent_config_sync`) was mounted standalone.
  static const String routePath = '/settings/mcp/import';
  static const String routeName = 'mcp-paste-import';

  @override
  ConsumerState<McpPasteImportScreen> createState() =>
      _McpPasteImportScreenState();
}

class _McpPasteImportScreenState extends ConsumerState<McpPasteImportScreen> {
  late final TextEditingController _paste;

  @override
  void initState() {
    super.initState();
    _paste = TextEditingController();
  }

  @override
  void dispose() {
    _paste.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final state = ref.watch(mcpPasteImportControllerProvider);
    final ctrl = ref.read(mcpPasteImportControllerProvider.notifier);
    final portableCount = state.portable.length;

    return Scaffold(
      appBar: AppBar(title: const Text('Import MCP servers')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Paste your Cursor `~/.cursor/mcp.json`, the `mcpServers` block '
              'of your Claude `~/.claude.json`, or an OpenHands `*_servers` '
              "config. We'll show which servers can run on PocketHands and "
              'import the portable ones into your account.',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('mcp-paste-import-field'),
              controller: _paste,
              minLines: 6,
              maxLines: 16,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              decoration: const InputDecoration(
                labelText: 'MCP JSON',
                hintText: '{\n  "mcpServers": {\n    "fetch": { … }\n  }\n}',
                border: OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
              style: const TextStyle(
                fontFamily: 'monospace',
                fontFamilyFallback: <String>['Menlo', 'Consolas', 'Courier'],
              ),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                key: const ValueKey('mcp-paste-import-preview'),
                onPressed: () => ctrl.preview(_paste.text),
                icon: const Icon(Icons.preview_outlined),
                label: const Text('Preview'),
              ),
            ),
            const SizedBox(height: 16),
            if (state.hasPreviewed) ...[
              if (state.parseError != null)
                _ParseError(message: state.parseError!)
              else if (state.previewed.isEmpty)
                _NoEntries(scheme: scheme, text: theme.textTheme)
              else
                ...[
                  for (final e in state.previewed)
                    _PreviewTile(
                      entry: e,
                      onRequest: () => _onRequest(context, e),
                    ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    key: const ValueKey('mcp-paste-import-commit'),
                    onPressed: (portableCount == 0 || state.isImporting)
                        ? null
                        : () => _onImport(context, ctrl),
                    icon: state.isImporting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child:
                                CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download_done_outlined),
                    label: Text(
                      portableCount == 0
                          ? 'Nothing to import'
                          : 'Import $portableCount '
                              'server${portableCount == 1 ? '' : 's'}',
                    ),
                  ),
                ],
            ],
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  /// Open the §4.2 block dialog for a blocked entry's "Request this MCP" CTA.
  /// The request form (T14) is not built yet, so a confirmed prefill surfaces a
  /// placeholder snackbar — matching the Add-MCP editor's behaviour so the CTA
  /// is never a dead tap.
  Future<void> _onRequest(
    BuildContext context,
    McpImportPreviewEntry e,
  ) async {
    final prefill = await showMcpNonPortableBlockDialog(
      context,
      name: e.name,
      entry: e.entry,
      classification: e.classification,
    );
    if (!context.mounted || prefill == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Request flow for "${prefill.mcpName}" is coming soon.'),
      ),
    );
  }

  Future<void> _onImport(
    BuildContext context,
    McpPasteImportController ctrl,
  ) async {
    final r = await ctrl.importPortable();
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    switch (r) {
      case ImportMcpOk(:final imported, :final skippedBlocked):
        final buf = StringBuffer(
          'Imported $imported server${imported == 1 ? '' : 's'}.',
        );
        if (skippedBlocked > 0) {
          buf.write(
            " Skipped $skippedBlocked the server couldn't accept.",
          );
        }
        messenger.showSnackBar(SnackBar(content: Text(buf.toString())));
      case ImportMcpUnauthorized():
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case ImportMcpError(:final message):
        messenger.showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

// ─── Preview tile ─────────────────────────────────────────────────

class _PreviewTile extends StatelessWidget {
  const _PreviewTile({required this.entry, required this.onRequest});

  final McpImportPreviewEntry entry;
  final VoidCallback onRequest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final portable = entry.isPortable;
    return Card(
      key: ValueKey('mcp-paste-import-row-${entry.name}'),
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  portable ? Icons.check_circle : Icons.block,
                  color: portable ? Colors.green : scheme.error,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(entry.name, style: theme.textTheme.titleSmall),
                      Text(
                        portable ? 'Will import' : 'Blocked',
                        key: ValueKey(
                          'mcp-paste-import-status-${entry.name}',
                        ),
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: portable ? Colors.green : scheme.error,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (!portable && entry.classification.reason != null) ...[
              const SizedBox(height: 8),
              Text(
                entry.classification.reason!,
                key: ValueKey('mcp-paste-import-reason-${entry.name}'),
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: ValueKey('mcp-paste-import-request-${entry.name}'),
                  onPressed: onRequest,
                  icon: const Icon(Icons.send_outlined, size: 18),
                  label: const Text('Request this MCP'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ParseError extends StatelessWidget {
  const _ParseError({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('mcp-paste-import-error'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, size: 18, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _NoEntries extends StatelessWidget {
  const _NoEntries({required this.scheme, required this.text});
  final ColorScheme scheme;
  final TextTheme text;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('mcp-paste-import-empty'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        'That JSON parsed, but contained no MCP servers to import.',
        style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
    );
  }
}
