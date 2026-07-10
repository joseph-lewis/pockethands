import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/diagnostics/perf_stats.dart';

void main() {
  group('PerfStats.percentile', () {
    test('p50 of a single value is that value', () {
      expect(PerfStats.p50([42]), 42.0);
    });

    test('p50/p95 of 5 sorted samples uses nearest-rank', () {
      // ceil(50/100*5)=3 -> 3rd smallest; ceil(95/100*5)=5 -> largest.
      final samples = [100, 200, 300, 400, 500];
      expect(PerfStats.p50(samples), 300.0);
      expect(PerfStats.p95(samples), 500.0);
    });

    test('percentile is order-independent (sorts internally)', () {
      final samples = [500, 100, 400, 200, 300];
      expect(PerfStats.p50(samples), 300.0);
    });

    test('throws on empty input', () {
      expect(() => PerfStats.percentile(<int>[], 50), throwsArgumentError);
    });

    test('throws on out-of-range p', () {
      expect(() => PerfStats.percentile([1, 2, 3], 150), throwsArgumentError);
      expect(() => PerfStats.percentile([1, 2, 3], -1), throwsArgumentError);
    });
  });

  group('PerfStats.summarize', () {
    test('computes per-stage p50/p95 and attributes the bottleneck', () {
      final samples = {
        'tap-to-screen': [10, 12, 11, 13, 9],
        'warmup-post': [200, 210, 190, 220, 205],
        'container-ready': [3000, 3200, 2900, 3100, 3050],
        'health-ready': [500, 520, 480, 510, 505],
        'first-token': [1500, 1600, 1400, 1550, 1520],
      };
      final summary = PerfStats.summarize(samples);

      expect(summary.stages.keys, containsAll(samples.keys));
      expect(summary.stages['tap-to-screen']!.sampleCount, 5);
      expect(summary.stages['container-ready']!.p50Ms, 3050.0);

      // container-ready has by far the largest p50 -> it's the bottleneck.
      expect(summary.bottleneckStage, 'container-ready');
    });

    test('skips stages with no samples and still summarizes the rest', () {
      final summary = PerfStats.summarize({
        'observed': [100, 100, 100],
        'never-reached': <int>[],
      });
      expect(summary.stages.containsKey('never-reached'), isFalse);
      expect(summary.bottleneckStage, 'observed');
    });

    test('throws if every stage is empty', () {
      expect(
        () => PerfStats.summarize({'a': <int>[], 'b': <int>[]}),
        throwsArgumentError,
      );
    });

    test('throws on an empty stage map', () {
      expect(() => PerfStats.summarize(<String, List<int>>{}), throwsArgumentError);
    });
  });
}
