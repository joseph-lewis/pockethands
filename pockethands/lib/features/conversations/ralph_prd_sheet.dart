// RalphPrdSheet — the on-demand "View PRD" markdown sheet (PRD §3.2 step 4 /
// Phase 3 tracker line "a 'View PRD' button opening a markdown sheet. Do NOT
// show the PRD unless tapped").
//
// The synthesized PRD is NEVER shown unprompted. Tapping "View PRD" (on the
// composer status strip, or right after a synthesis completes) opens this
// sheet, which lazily fetches the persisted PRD via `RalphApi.prd`
// (`GET /ralph/prd`) and renders it as scrollable markdown. A caller that
// already has the PRD text in hand (e.g. straight off `RalphApi.synthesize`)
// can pass it as [initialMarkdown] so the sheet renders instantly without a
// round-trip — the fetch is then skipped.
//
// Loading / empty / error states are all handled so a not-yet-persisted PRD
// (404) reads as a friendly "still drafting" rather than a crash.

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import '../../services/ralph_api.dart';

/// Open the "View PRD" markdown sheet for [projectId] (== the conversation
/// id). When [initialMarkdown] is supplied the sheet renders it immediately
/// (no network round-trip); otherwise it fetches `GET /ralph/prd`.
Future<void> showRalphPrdSheet(
  BuildContext context, {
  required String projectId,
  String? initialMarkdown,
  String? initialTitle,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => RalphPrdSheet(
      projectId: projectId,
      initialMarkdown: initialMarkdown,
      initialTitle: initialTitle,
    ),
  );
}

/// The body of the "View PRD" sheet. Public + keyed so widget tests can pump
/// it directly without driving `showModalBottomSheet`.
class RalphPrdSheet extends ConsumerStatefulWidget {
  const RalphPrdSheet({
    super.key,
    required this.projectId,
    this.initialMarkdown,
    this.initialTitle,
  });

  /// Stable key for the rendered sheet content (presence/absence assertions).
  static const Key sheetKey = ValueKey('ralph-prd-sheet');

  /// Key on the scrollable markdown body once the PRD has loaded.
  static const Key markdownKey = ValueKey('ralph-prd-sheet-markdown');

  final String projectId;

  /// PRD text the caller already holds (off `RalphApi.synthesize`). When
  /// non-empty the sheet skips the fetch and renders this verbatim.
  final String? initialMarkdown;
  final String? initialTitle;

  @override
  ConsumerState<RalphPrdSheet> createState() => _RalphPrdSheetState();
}

class _RalphPrdSheetState extends ConsumerState<RalphPrdSheet> {
  bool _loading = false;
  String? _markdown;
  String? _title;
  String? _error;

  @override
  void initState() {
    super.initState();
    final seed = widget.initialMarkdown;
    if (seed != null && seed.trim().isNotEmpty) {
      _markdown = seed;
      _title = widget.initialTitle;
    } else {
      _fetch();
    }
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      final doc = await api.prd(baseUrl: baseUrl, projectId: widget.projectId);
      if (!mounted) return;
      setState(() {
        _markdown = doc.prdMarkdown;
        _title = doc.prdTitle ?? widget.initialTitle;
        _loading = false;
      });
    } on RalphApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        // A 404 means the loop hasn't persisted its PRD yet (it auto-starts
        // asynchronously after synthesis). Phrase it as "still drafting"
        // rather than a hard error so a quick tap right after send is calm.
        _error = e.statusCode == 404
            ? 'The plan is still being written. Try again in a moment.'
            : 'Could not load the PRD: ${e.message}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      key: RalphPrdSheet.sheetKey,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(Icons.description_outlined,
                      size: 20, color: theme.colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _title?.trim().isNotEmpty == true
                          ? _title!.trim()
                          : 'Plan (PRD)',
                      style: theme.textTheme.titleMedium,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('ralph-prd-sheet-close'),
                    tooltip: 'Close',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
              const Divider(),
              Flexible(child: _content(theme)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _content(ThemeData theme) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 32),
        child: Center(
          child: SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              _error!,
              key: const ValueKey('ralph-prd-sheet-error'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const ValueKey('ralph-prd-sheet-retry'),
              onPressed: _fetch,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ),
      );
    }
    final md = _markdown?.trim() ?? '';
    if (md.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Text(
          'No plan text yet.',
          key: const ValueKey('ralph-prd-sheet-empty'),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium,
        ),
      );
    }
    return SingleChildScrollView(
      child: MarkdownBody(
        key: RalphPrdSheet.markdownKey,
        data: md,
        selectable: true,
      ),
    );
  }
}
