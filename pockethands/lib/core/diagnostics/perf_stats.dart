// PerfStats — percentile aggregation + bottleneck attribution over samples
// collected from [PerfLog] spans (T12a, sandbox startup instrumentation
// audit, 2026-07-11).
//
// [PerfLog]/[PerfSpan] (see `perf_log.dart`) already emit per-stage
// timestamped deltas for a SINGLE run (`[PERF] <name> <phase> +<delta>ms
// (total <total>ms)`). What was missing for T12 ("measure ≥5 cold starts and
// ≥5 resume starts... report p50/p95 and bottleneck attribution") is an
// aggregation step across MULTIPLE runs. This file adds that pure-function
// layer: given a set of per-run stage→duration-ms samples, compute the p50 /
// p95 per stage and identify the single largest-median stage (the
// "bottleneck").
//
// Deliberately has ZERO coupling to PerfLog's live emission — it operates on
// plain `Map<String, int>` samples so it can be unit-tested without a real
// timing run, and so a human collecting T12b's live 5×cold/5×resume numbers
// (by grepping `adb logcat | grep '\[PERF\]'` output) can just parse the
// deltas into this shape and call [PerfStats.summarize].
class PerfStats {
  PerfStats._();

  /// Computes the p50 (median) of [values]. Uses the nearest-rank method on
  /// a sorted copy (no interpolation) — for the small run counts (≥5) this
  /// task specifies, nearest-rank is standard and avoids ambiguity over
  /// interpolation choice. Throws [ArgumentError] on an empty list.
  static double percentile(List<int> values, double p) {
    if (values.isEmpty) {
      throw ArgumentError('percentile() requires at least one sample');
    }
    if (p < 0 || p > 100) {
      throw ArgumentError('p must be in [0, 100], got $p');
    }
    final sorted = List<int>.of(values)..sort();
    if (sorted.length == 1) return sorted.first.toDouble();
    // Nearest-rank: rank = ceil(p/100 * N), 1-indexed, clamped to [1, N].
    final rank = (p / 100 * sorted.length).ceil().clamp(1, sorted.length);
    return sorted[rank - 1].toDouble();
  }

  static double p50(List<int> values) => percentile(values, 50);
  static double p95(List<int> values) => percentile(values, 95);

  /// Summarizes per-stage samples across N runs. [samplesByStage] maps a
  /// stage name (e.g. `warmup-post`, `container-ready`, `first-token`) to
  /// the list of per-run duration-ms deltas for that stage (one entry per
  /// run that reached it). Returns a [PerfStageSummary] per stage plus the
  /// single [PerfSummary.bottleneckStage] — the stage with the largest p50
  /// (the dominant contributor to end-to-end latency).
  static PerfSummary summarize(Map<String, List<int>> samplesByStage) {
    if (samplesByStage.isEmpty) {
      throw ArgumentError('summarize() requires at least one stage');
    }
    final stages = <String, PerfStageSummary>{};
    String? bottleneck;
    double bottleneckP50 = -1;
    for (final entry in samplesByStage.entries) {
      if (entry.value.isEmpty) continue; // stage never observed; skip.
      final stageP50 = p50(entry.value);
      final stageP95 = p95(entry.value);
      stages[entry.key] = PerfStageSummary(
        stage: entry.key,
        sampleCount: entry.value.length,
        p50Ms: stageP50,
        p95Ms: stageP95,
      );
      if (stageP50 > bottleneckP50) {
        bottleneckP50 = stageP50;
        bottleneck = entry.key;
      }
    }
    if (stages.isEmpty) {
      throw ArgumentError('summarize() requires at least one non-empty stage');
    }
    return PerfSummary(stages: stages, bottleneckStage: bottleneck!);
  }
}

/// p50/p95 for a single named stage across N runs.
class PerfStageSummary {
  const PerfStageSummary({
    required this.stage,
    required this.sampleCount,
    required this.p50Ms,
    required this.p95Ms,
  });

  final String stage;
  final int sampleCount;
  final double p50Ms;
  final double p95Ms;

  @override
  String toString() =>
      'PerfStageSummary($stage: n=$sampleCount p50=${p50Ms}ms p95=${p95Ms}ms)';
}

/// Full multi-stage summary with bottleneck attribution.
class PerfSummary {
  const PerfSummary({required this.stages, required this.bottleneckStage});

  /// Stage name → its [PerfStageSummary].
  final Map<String, PerfStageSummary> stages;

  /// The stage with the largest p50 across all stages — the dominant
  /// contributor to end-to-end latency for this batch of runs.
  final String bottleneckStage;
}
