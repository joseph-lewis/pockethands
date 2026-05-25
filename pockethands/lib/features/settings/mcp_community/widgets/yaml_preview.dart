// Read-only monospace YAML viewer — selectable so the user can
// copy a submission's body. Used in both the Submit form's preview
// panel and the read-only submission detail screen.

import 'package:flutter/material.dart';

class YamlPreview extends StatelessWidget {
  const YamlPreview({
    required this.yaml,
    this.maxLines,
    super.key,
  });

  final String yaml;

  /// When non-null, cap the displayed lines and trim the rest. Use
  /// `null` (the default) for the detail screen where the user
  /// expects the full document.
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = _content(yaml, maxLines);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.all(12),
      child: SelectableText(
        content,
        style: TextStyle(
          fontFamily: 'monospace',
          fontFamilyFallback: const ['Menlo', 'Consolas', 'Courier'],
          fontSize: 12,
          height: 1.4,
          color: scheme.onSurface,
        ),
      ),
    );
  }

  static String _content(String yaml, int? maxLines) {
    final trimmed = yaml.trimRight();
    if (trimmed.isEmpty) return '# (no YAML yet)';
    if (maxLines == null) return trimmed;
    final lines = trimmed.split('\n');
    if (lines.length <= maxLines) return trimmed;
    final shown = lines.take(maxLines).join('\n');
    final hidden = lines.length - maxLines;
    return '$shown\n# … $hidden more line${hidden == 1 ? '' : 's'}';
  }
}
