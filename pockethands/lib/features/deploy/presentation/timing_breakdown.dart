import 'package:flutter/material.dart';

/// Displays per-stage deploy timing rows parsed from [timingsMs].
///
/// Renders nothing when [timingsMs] is empty.
class TimingBreakdown extends StatelessWidget {
  const TimingBreakdown({super.key, required this.timingsMs});

  final Map<String, int> timingsMs;

  static const _stageOrder = [
    'clone',
    'detect',
    'install',
    'build',
    'publish',
  ];

  @override
  Widget build(BuildContext context) {
    if (timingsMs.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);

    final stages = _stageOrder
        .where((s) => timingsMs.containsKey(s))
        .toList();

    // Include any extra keys not in the canonical order
    for (final key in timingsMs.keys) {
      if (!stages.contains(key)) stages.add(key);
    }

    return Column(
      key: const Key('timing-breakdown'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Stage timings',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        ...stages.map((stage) {
          final ms = timingsMs[stage]!;
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 1),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  stage,
                  style: theme.textTheme.bodySmall,
                ),
                Text(
                  _formatMs(ms),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  static String _formatMs(int ms) {
    if (ms < 1000) return '${ms}ms';
    return '${(ms / 1000).toStringAsFixed(1)}s';
  }
}
