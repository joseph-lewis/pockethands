// Import results summary UI — PRD §7.4 (tracker T9).
//
// "Both modes return the existing `ImportResult` shape (synced rules/skills/mcp,
//  skipped duplicate, skipped non-portable, warnings). Show a summary:
//    'Imported 7 rules, 3 MCP servers. Skipped 2 (already present). 3 local
//     tools can't run on the server — [enable Recommended MCPs] or [Request
//     them].'"  — PRD §7.4
//
// Both the phone-side paste import (§7.2) and the repo sync (§7.3) produce the
// same server-side `ImportResult` (`agent_config_import.core.ImportResult.
// to_dict()`):
//
//   {
//     "synced":  { "rules": N, "skills": N, "mcp_servers": N },
//     "skipped": { "duplicate": N, "non_portable": N },
//     "errors": [ ... ],
//     "portability_warnings": [ ... ],   // the "warnings" of §7.4
//     "timestamp": "<iso8601>"
//   }
//
// [ImportResult] is the Dart mirror of that shape and [ImportResultSummary] is
// the one reusable widget that renders it — so paste (§7.2) and repo (§7.3,
// tracker T21) share a single summary surface rather than each reinventing the
// counts UI. (`agent_config_sync`'s older `AgentConfigSyncResult` predates this
// and omits `portability_warnings`; this is the §7.4/§7.5 successor that carries
// the warnings the spec calls for.)
//
// This widget is pure presentation — it touches no network and reads no
// providers, so it is per-user-isolation-neutral by construction (PRD §8): it
// only renders counts already scoped to the caller by whichever service
// produced them.

import 'package:flutter/material.dart';

// ─── Model ────────────────────────────────────────────────────────

/// Dart mirror of the server's `ImportResult.to_dict()` shape (PRD §7.4/§7.5).
///
/// Tolerant by construction: any missing / wrong-typed field folds to its
/// zero/empty default so a malformed payload renders an empty summary rather
/// than throwing.
@immutable
class ImportResult {
  const ImportResult({
    this.syncedRules = 0,
    this.syncedSkills = 0,
    this.syncedMcpServers = 0,
    this.skippedDuplicate = 0,
    this.skippedNonPortable = 0,
    this.warnings = const <String>[],
    this.errors = const <String>[],
    this.timestampIso,
  });

  final int syncedRules;
  final int syncedSkills;
  final int syncedMcpServers;
  final int skippedDuplicate;
  final int skippedNonPortable;

  /// The §7.4 "warnings" — server `portability_warnings`.
  final List<String> warnings;
  final List<String> errors;
  final String? timestampIso;

  int get totalSynced => syncedRules + syncedSkills + syncedMcpServers;
  int get totalSkipped => skippedDuplicate + skippedNonPortable;
  bool get hasWarnings => warnings.isNotEmpty;
  bool get hasErrors => errors.isNotEmpty;

  /// True when there is literally nothing to report (a no-op import).
  bool get isEmpty =>
      totalSynced == 0 &&
      totalSkipped == 0 &&
      warnings.isEmpty &&
      errors.isEmpty;

  /// Parse the server `to_dict()` shape. Unknown / wrong-typed nodes are
  /// ignored — see the tolerance note above.
  factory ImportResult.fromJson(Map<dynamic, dynamic> json) {
    int intOr(Object? v) => v is int ? v : 0;
    List<String> strList(Object? v) {
      if (v is! List) return const <String>[];
      return List<String>.unmodifiable(
        v.whereType<String>().where((s) => s.trim().isNotEmpty),
      );
    }

    final synced = json['synced'] is Map ? json['synced'] as Map : const {};
    final skipped = json['skipped'] is Map ? json['skipped'] as Map : const {};
    return ImportResult(
      syncedRules: intOr(synced['rules']),
      syncedSkills: intOr(synced['skills']),
      syncedMcpServers: intOr(synced['mcp_servers']),
      skippedDuplicate: intOr(skipped['duplicate']),
      skippedNonPortable: intOr(skipped['non_portable']),
      warnings: strList(json['portability_warnings']),
      errors: strList(json['errors']),
      timestampIso:
          json['timestamp'] is String ? json['timestamp'] as String : null,
    );
  }
}

// ─── Widget ───────────────────────────────────────────────────────

/// Renders the §7.4 import-results summary for an [ImportResult].
///
/// Layout (each piece omitted when its count is zero):
///   1. headline — "Imported N rules, N MCP servers." (skips zero terms)
///   2. skipped  — "Skipped N (already present)."
///   3. non-portable callout — "N local tools can't run on the server" + the
///      optional [onEnableRecommended] / [onRequest] CTAs (rendered only when a
///      callback is supplied, so the buttons are never a dead tap).
///   4. warnings / errors — collapsible detail lists.
class ImportResultSummary extends StatelessWidget {
  const ImportResultSummary({
    super.key,
    required this.result,
    this.onEnableRecommended,
    this.onRequest,
  });

  final ImportResult result;

  /// "[enable Recommended MCPs]" CTA (§7.4). Rendered only when non-null AND
  /// some entries were skipped as non-portable.
  final VoidCallback? onEnableRecommended;

  /// "[Request them]" CTA (§7.4). Rendered only when non-null AND some entries
  /// were skipped as non-portable.
  final VoidCallback? onRequest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (result.isEmpty) {
      return Text(
        'Nothing to import.',
        key: const ValueKey('import-summary-empty'),
        style: theme.textTheme.bodyMedium
            ?.copyWith(color: scheme.onSurfaceVariant),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (result.totalSynced > 0)
          Text(
            _syncedHeadline(),
            key: const ValueKey('import-summary-synced'),
            style: theme.textTheme.titleSmall,
          ),
        if (result.skippedDuplicate > 0) ...[
          const SizedBox(height: 4),
          Text(
            'Skipped ${result.skippedDuplicate} '
            '(already present).',
            key: const ValueKey('import-summary-skipped-duplicate'),
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
        if (result.skippedNonPortable > 0) ...[
          const SizedBox(height: 8),
          _NonPortableCallout(
            count: result.skippedNonPortable,
            onEnableRecommended: onEnableRecommended,
            onRequest: onRequest,
          ),
        ],
        if (result.hasWarnings) ...[
          const SizedBox(height: 8),
          _DetailList(
            keyValue: 'import-summary-warnings',
            title: 'Warnings: ${result.warnings.length}',
            items: result.warnings,
            icon: Icons.warning_amber_outlined,
            color: scheme.tertiary,
          ),
        ],
        if (result.hasErrors) ...[
          const SizedBox(height: 8),
          _DetailList(
            keyValue: 'import-summary-errors',
            title: 'Errors: ${result.errors.length}',
            items: result.errors,
            icon: Icons.error_outline,
            color: scheme.error,
          ),
        ],
      ],
    );
  }

  /// "Imported 7 rules, 3 MCP servers." — drops any zero-count term and uses
  /// correct pluralisation (PRD §7.4 example copy).
  String _syncedHeadline() {
    final parts = <String>[];
    void add(int n, String singular, String plural) {
      if (n > 0) parts.add('$n ${n == 1 ? singular : plural}');
    }

    add(result.syncedRules, 'rule', 'rules');
    add(result.syncedSkills, 'skill', 'skills');
    add(result.syncedMcpServers, 'MCP server', 'MCP servers');
    return 'Imported ${parts.join(', ')}.';
  }
}

/// "N local tools can't run on the server — [enable Recommended MCPs] or
/// [Request them]." (PRD §7.4). The CTAs render only when their callback is
/// wired, so an un-built destination is never offered as a dead tap.
class _NonPortableCallout extends StatelessWidget {
  const _NonPortableCallout({
    required this.count,
    this.onEnableRecommended,
    this.onRequest,
  });

  final int count;
  final VoidCallback? onEnableRecommended;
  final VoidCallback? onRequest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      key: const ValueKey('import-summary-non-portable'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "$count local tool${count == 1 ? '' : 's'} can't run on "
            'the server.',
            key: const ValueKey('import-summary-non-portable-text'),
            style: theme.textTheme.bodyMedium,
          ),
          if (onEnableRecommended != null || onRequest != null) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              children: [
                if (onEnableRecommended != null)
                  TextButton.icon(
                    key: const ValueKey('import-summary-enable-recommended'),
                    onPressed: onEnableRecommended,
                    icon: const Icon(Icons.recommend_outlined, size: 18),
                    label: const Text('Enable Recommended MCPs'),
                  ),
                if (onRequest != null)
                  TextButton.icon(
                    key: const ValueKey('import-summary-request'),
                    onPressed: onRequest,
                    icon: const Icon(Icons.send_outlined, size: 18),
                    label: const Text('Request them'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// A collapsible list of detail strings (warnings or errors), titled with its
/// count so the count is visible even while collapsed.
class _DetailList extends StatelessWidget {
  const _DetailList({
    required this.keyValue,
    required this.title,
    required this.items,
    required this.icon,
    required this.color,
  });

  final String keyValue;
  final String title;
  final List<String> items;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ExpansionTile(
      key: ValueKey(keyValue),
      tilePadding: EdgeInsets.zero,
      title: Text(
        title,
        style: theme.textTheme.bodyMedium?.copyWith(color: color),
      ),
      children: [
        for (final item in items)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(icon, color: color, size: 18),
            title: Text(item, style: theme.textTheme.bodySmall),
          ),
      ],
    );
  }
}
