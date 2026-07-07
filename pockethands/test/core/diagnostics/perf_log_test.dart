import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/diagnostics/perf_log.dart';

void main() {
  final lines = <String>[];

  setUp(() {
    lines.clear();
    PerfLog.enabled = true;
    PerfLog.debugPrintOverride = lines.add;
  });

  tearDown(() {
    PerfLog.enabled = false;
    PerfLog.debugPrintOverride = null;
  });

  test('start emits a [PERF] start line with fields', () {
    PerfLog.start('ide_chat.open', fields: {'chat': 'abc123'});
    expect(lines, hasLength(1));
    expect(lines.single, '[PERF] ide_chat.open start chat=abc123');
  });

  test('mark emits delta + running total', () {
    final span = PerfLog.start('chat.send');
    span.mark('post-start');
    // 2 lines: start, then the mark.
    expect(lines, hasLength(2));
    expect(lines[0], '[PERF] chat.send start');
    expect(
      lines[1],
      matches(RegExp(r'^\[PERF\] chat\.send post-start \+\d+ms \(total \d+ms\)$')),
    );
  });

  test('stop emits a done line with fields', () {
    final span = PerfLog.start('ide_chat.open');
    span.stop(phase: 'done', fields: {'source': 'network', 'messages': 42});
    expect(
      lines.last,
      matches(RegExp(
        r'^\[PERF\] ide_chat\.open done \+\d+ms \(total \d+ms\) '
        r'source=network messages=42$',
      )),
    );
  });

  test('fail appends the error to the same [PERF] stream', () {
    final span = PerfLog.start('chat.send');
    span.fail('Connection timed out', phase: 'post-failed');
    expect(
      lines.last,
      matches(RegExp(
        r'^\[PERF\] chat\.send post-failed \+\d+ms \(total \d+ms\) '
        r'ERROR: Connection timed out$',
      )),
    );
  });

  test('null field values are omitted', () {
    PerfLog.event('x.y', 'phase', fields: {'a': null, 'b': 1});
    expect(lines.single, '[PERF] x.y phase b=1');
  });

  test('disabled → no emit (and no string building side effects)', () {
    PerfLog.enabled = false;
    final span = PerfLog.start('chat.send');
    span.mark('m');
    span.stop();
    span.fail('boom');
    expect(lines, isEmpty);
  });

  test('event with error emits ERROR suffix', () {
    PerfLog.event('ide_chat.open', 'failed', error: 'not found');
    expect(lines.single, '[PERF] ide_chat.open failed ERROR: not found');
  });

  test('stop/fail are idempotent — a second close is a no-op', () {
    // Guards the finally/catch safety nets at call sites (e.g. _sendImmediate's
    // catch calls span.fail after a branch already called span.stop/fail). The
    // span must not emit a second terminal line for one span.
    final span = PerfLog.start('chat.send');
    span.stop(phase: 'post-ok');
    expect(span.isClosed, isTrue);

    // A redundant fail (e.g. from an outer catch) must NOT add another line.
    span.fail('late error', phase: 'threw');
    span.stop(phase: 'second-done');

    // 2 lines total: the start + the single terminal 'post-ok'. No 'threw',
    // no 'second-done'.
    expect(lines, hasLength(2));
    expect(lines[0], '[PERF] chat.send start');
    expect(
      lines[1],
      matches(RegExp(r'^\[PERF\] chat\.send post-ok \+\d+ms \(total \d+ms\)$')),
    );
  });

  test('fail-then-stop only emits the fail line', () {
    final span = PerfLog.start('chat.send');
    span.fail('boom', phase: 'threw');
    span.stop(phase: 'post-ok'); // must be ignored
    expect(lines, hasLength(2));
    expect(
      lines[1],
      matches(RegExp(
        r'^\[PERF\] chat\.send threw \+\d+ms \(total \d+ms\) ERROR: boom$',
      )),
    );
  });
}
