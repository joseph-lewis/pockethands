// Tokens usage section widget for Ralph dashboard / roof banner (PRD §7.2).
//
// Displays per-model/role token consumption in a headline + expandable table.
// Handles subscription models (null tokens) gracefully.

import 'package:flutter/material.dart';

import '../services/ralph_api.dart';

/// A collapsible tokens-usage widget showing headline + per-model/role table.
///
/// When [usage] is null or has no rows, returns SizedBox.shrink() (hides the
/// section). The headline shows: total tokens (or "n/a — subscription") +
/// call count + the top-consuming model name. Tapping the headline expands
/// a scrollable table of per-model/role rows.
///
/// Keyed `ralph-tokens-section-collapsed` (headline) and
/// `ralph-tokens-section-expanded` (table).
class RalphTokensSection extends StatefulWidget {
  const RalphTokensSection({
    required this.usage,
    this.onDetails,
    super.key,
  });

  /// The token usage data, or null if not available (subscription models
  /// or no data). When null or empty, the widget renders nothing.
  final RalphTokenUsage? usage;

  /// Optional callback when the user taps "See details" or the headline.
  /// Can be used to navigate to a full tokens dashboard page.
  final VoidCallback? onDetails;

  @override
  State<RalphTokensSection> createState() => _RalphTokensSectionState();
}

class _RalphTokensSectionState extends State<RalphTokensSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final usage = widget.usage;
    // Hide the section if no data.
    if (usage == null || usage.byModelRole.isEmpty) {
      return SizedBox.shrink();
    }

    // Find the model with the most calls.
    String? topModel;
    int maxCalls = 0;
    for (final row in usage.byModelRole) {
      if (row.calls > maxCalls) {
        maxCalls = row.calls;
        topModel = row.model;
      }
    }

    // Headline text: tokens or "n/a".
    final headlineTokens = usage.overall.tokens != null
        ? _formatTokens(usage.overall.tokens!)
        : 'n/a — subscription';

    final headline = _expanded
        ? null
        : _TokensHeadline(
            tokens: headlineTokens,
            calls: usage.overall.calls,
            topModel: topModel ?? 'unknown',
            onTap: () => setState(() => _expanded = true),
          );

    final table = _expanded
        ? _TokensTable(
            rows: usage.byModelRole,
            overallWalltime: usage.overall.walltimeSeconds,
            onClose: () => setState(() => _expanded = false),
            onDetails: widget.onDetails,
          )
        : null;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 16.0),
      child: headline ?? table,
    );
  }

  /// Format a token count with K/M suffix.
  static String _formatTokens(int tokens) {
    if (tokens == 0) {
      return '0 tokens';
    } else if (tokens >= 1000000) {
      return '${(tokens / 1000000).toStringAsFixed(1)}M tokens';
    } else if (tokens >= 1000) {
      return '${(tokens / 1000).toStringAsFixed(1)}K tokens';
    } else {
      return '$tokens tokens';
    }
  }
}

/// Collapsed headline: tokens + calls + top model + tap to expand.
class _TokensHeadline extends StatelessWidget {
  const _TokensHeadline({
    required this.tokens,
    required this.calls,
    required this.topModel,
    required this.onTap,
  });

  final String tokens;
  final int calls;
  final String topModel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Material(
      color: colors.surface,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12.0, horizontal: 12.0),
          key: const Key('ralph-tokens-section-collapsed'),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      tokens,
                      style: textTheme.titleMedium,
                    ),
                    const SizedBox(height: 4.0),
                    Text(
                      '$calls calls · top: $topModel',
                      style: textTheme.labelSmall,
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: colors.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

/// Expanded table: per-model/role rows + close button.
class _TokensTable extends StatelessWidget {
  const _TokensTable({
    required this.rows,
    required this.overallWalltime,
    required this.onClose,
    this.onDetails,
  });

  final List<RalphTokenRow> rows;
  final int overallWalltime;
  final VoidCallback onClose;
  final VoidCallback? onDetails;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Text(
                'Token Usage',
                style: textTheme.titleSmall,
              ),
              IconButton(
                icon: const Icon(Icons.close),
                onPressed: onClose,
                iconSize: 20.0,
              ),
            ],
          ),
        ),
        const Divider(height: 1.0),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            key: const Key('ralph-tokens-section-expanded'),
            columnSpacing: 16.0,
            horizontalMargin: 12.0,
            headingRowHeight: 40.0,
            dataRowMinHeight: 48.0,
            dataRowMaxHeight: 48.0,
            columns: <DataColumn>[
              DataColumn(
                label: Text(
                  'Model',
                  style: textTheme.labelSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              DataColumn(
                label: Text(
                  'Role',
                  style: textTheme.labelSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              DataColumn(
                label: Text(
                  'Calls',
                  style: textTheme.labelSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                numeric: true,
              ),
              DataColumn(
                label: Text(
                  'Tokens',
                  style: textTheme.labelSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                numeric: true,
              ),
              DataColumn(
                label: Text(
                  'Time (s)',
                  style: textTheme.labelSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                numeric: true,
              ),
            ],
            rows: rows.map((row) {
              final tokensDisplay = row.tokensUnknown
                  ? 'n/a'
                  : _formatTokenShort(row.tokens ?? 0);
              return DataRow(
                cells: <DataCell>[
                  DataCell(Text(
                    row.model,
                    style: textTheme.bodySmall,
                  )),
                  DataCell(Text(
                    row.role,
                    style: textTheme.labelSmall,
                  )),
                  DataCell(Text(
                    '${row.calls}',
                    style: textTheme.bodySmall,
                  )),
                  DataCell(Text(
                    tokensDisplay,
                    style: textTheme.bodySmall
                        ?.copyWith(
                          color: row.tokensUnknown
                              ? colors.onSurfaceVariant
                              : null,
                        ),
                  )),
                  DataCell(Text(
                    '${row.walltimeSeconds}',
                    style: textTheme.bodySmall,
                  )),
                ],
              );
            }).toList(growable: false),
          ),
        ),
        if (onDetails != null) ...<Widget>[
          const Divider(height: 1.0),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
            child: TextButton(
              onPressed: onDetails,
              child: const Text('Full report'),
            ),
          ),
        ],
      ],
    );
  }

  static String _formatTokenShort(int tokens) {
    if (tokens >= 1000000) {
      return '${(tokens / 1000000).toStringAsFixed(1)}M';
    } else if (tokens >= 1000) {
      return '${(tokens / 1000).toStringAsFixed(1)}K';
    } else {
      return '$tokens';
    }
  }
}
