import 'package:flutter/material.dart';

/// Ordered deploy/build stage keys that match the server's `timingsMs` map.
const _kStageOrder = ['clone', 'detect', 'install', 'build', 'publish'];

/// Shows per-stage timing rows parsed from a `Map<String, int>` (milliseconds).
/// Renders nothing when [timingsMs] is null or empty.
class TimingBreakdown extends StatelessWidget {
  const TimingBreakdown({super.key, required this.timingsMs});

  final Map<String, int>? timingsMs;

  @override
  Widget build(BuildContext context) {
    final map = timingsMs;
    if (map == null || map.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final text = theme.textTheme;

    // Show stages in canonical order; unknown keys appended at the end.
    final known = _kStageOrder.where(map.containsKey).toList();
    final extra = map.keys.where((k) => !_kStageOrder.contains(k)).toList()..sort();
    final stages = [...known, ...extra];

    return Column(
      key: const ValueKey('timing-breakdown'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Stage timings',
          style: text.labelSmall?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 4),
        for (final stage in stages)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              key: ValueKey('timing-row-$stage'),
              children: [
                Expanded(
                  child: Text(
                    _label(stage),
                    style: text.bodySmall,
                  ),
                ),
                Text(
                  _format(map[stage]!),
                  style: text.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  String _label(String stage) =>
      stage[0].toUpperCase() + stage.substring(1);

  String _format(int ms) {
    if (ms < 1000) return '${ms}ms';
    return '${(ms / 1000).toStringAsFixed(1)}s';
  }
}
