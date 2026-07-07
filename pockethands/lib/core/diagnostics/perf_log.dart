// PerfLog — lightweight console timing / analytics for the slow user paths
// (2026-06-18). Answers "what's slow and by how much?" for: opening a synced
// IDE chat, the Continue-in-GoCode handoff, loading chat transcripts, warming
// up the sandbox container, sending a message, and time-to-first-response /
// time-to-full-response.
//
// Design goals:
//   - ZERO release overhead: every emit is gated on `kDebugMode`, so release
//     builds pay nothing (the strings aren't even built — see `enabled`).
//   - One consistent, greppable tag (`[PERF]`) so you can filter the noisy
//     Android logcat down to just timings: `adb logcat | grep '\[PERF\]'`.
//   - Spans you can start anywhere and `stop()` / `mark()` from anywhere, with
//     an `ok`/`error` outcome so failures in these paths show up in the SAME
//     stream as the timings (answers the user's "are there error logs too?").
//   - No new dependencies, no DI — call the static API from any layer.
//
// Output format (single line per event):
//   [PERF] <name> <phase> +<delta>ms (total <total>ms)[ key=value ...][ ERROR: <msg>]
// e.g.
//   [PERF] ide_chat.open start
//   [PERF] ide_chat.open cache-hit +12ms (total 12ms) events=42
//   [PERF] ide_chat.open done +210ms (total 222ms) source=network
//   [PERF] sandbox.warmup ready +4310ms (total 4310ms)
//   [PERF] chat.send first-token +1830ms (total 1830ms) conv=fa09cb52
//   [PERF] chat.send done +9120ms (total 9120ms) ERROR: Connection timed out

import 'package:flutter/foundation.dart';

/// Static facade. Use [PerfLog.start] to open a [PerfSpan], then
/// [PerfSpan.mark] for intermediate checkpoints and [PerfSpan.stop] /
/// [PerfSpan.fail] to close it. For a one-shot event with no span, use
/// [PerfLog.event].
class PerfLog {
  PerfLog._();

  /// Master switch. Debug-only by default; a test or a hidden "verbose perf"
  /// developer toggle can flip it. Production release builds default to false,
  /// so every emit short-circuits (and never builds the strings).
  static bool enabled = kDebugMode;

  /// Test seam: capture emitted lines instead of printing. Null → real print.
  static void Function(String line)? debugPrintOverride;

  /// Open a new timing span named [name] (dot.namespaced, e.g.
  /// `ide_chat.open`). The span captures a monotonic start time immediately.
  /// Optional [fields] are key=value context printed on the `start` line.
  static PerfSpan start(String name, {Map<String, Object?>? fields}) {
    final span = PerfSpan._(name);
    if (enabled) {
      span._emit('start', spanDeltaMs: null, fields: fields);
    }
    return span;
  }

  /// One-shot event (no span). Use for things that are instantaneous or whose
  /// duration is measured elsewhere.
  static void event(
    String name,
    String phase, {
    Map<String, Object?>? fields,
    Object? error,
  }) {
    if (!enabled) return;
    final buf = StringBuffer('[PERF] $name $phase');
    _appendFields(buf, fields);
    if (error != null) buf.write(' ERROR: $error');
    _out(buf.toString());
  }

  static void _appendFields(StringBuffer buf, Map<String, Object?>? fields) {
    if (fields == null || fields.isEmpty) return;
    for (final e in fields.entries) {
      final v = e.value;
      if (v == null) continue;
      buf.write(' ${e.key}=$v');
    }
  }

  static void _out(String line) {
    final override = debugPrintOverride;
    if (override != null) {
      override(line);
    } else {
      debugPrint(line);
    }
  }
}

/// A single timing span. Not const — holds a [Stopwatch]. Cheap to allocate;
/// in release builds [PerfLog.enabled] is false so the marks are no-ops, but
/// the span object itself is still created (negligible) to keep call sites
/// branch-free.
class PerfSpan {
  PerfSpan._(this.name) : _sw = Stopwatch()..start();

  final String name;
  final Stopwatch _sw;

  /// Elapsed ms since the span started.
  int get elapsedMs => _sw.elapsedMilliseconds;

  /// True once [stop] or [fail] has closed this span. Guards against a stray
  /// double-close (e.g. an explicit `fail` followed by a finally-block safety
  /// net) emitting two terminal lines for one span.
  bool get isClosed => _closed;
  bool _closed = false;

  int _lastMarkMs = 0;

  /// Intermediate checkpoint. Prints the delta since the previous mark/start
  /// AND the running total. Use for sub-phases within a path (e.g. `cache-hit`,
  /// `network-start`, `first-token`).
  void mark(String phase, {Map<String, Object?>? fields}) {
    if (!PerfLog.enabled) return;
    _emit(phase, spanDeltaMs: _deltaAndAdvance(), fields: fields);
  }

  /// Close the span successfully with a `done` (or custom [phase]) line.
  /// Idempotent: a second close (or a close after [fail]) is a no-op so the
  /// `finally` safety nets at call sites can't double-emit.
  void stop({String phase = 'done', Map<String, Object?>? fields}) {
    if (_closed) return;
    _closed = true;
    if (!PerfLog.enabled) {
      _sw.stop();
      return;
    }
    _emit(phase, spanDeltaMs: _deltaAndAdvance(), fields: fields);
    _sw.stop();
  }

  /// Close the span with a failure. The [error] is appended as `ERROR: …` so
  /// it lands in the same `[PERF]` stream as the timings — this is how slow
  /// paths that ALSO error (e.g. a send that times out) surface here.
  /// Idempotent: see [stop].
  void fail(Object error, {String phase = 'failed', Map<String, Object?>? fields}) {
    if (_closed) return;
    _closed = true;
    if (!PerfLog.enabled) {
      _sw.stop();
      return;
    }
    _emit(phase, spanDeltaMs: _deltaAndAdvance(), fields: fields, error: error);
    _sw.stop();
  }

  int _deltaAndAdvance() {
    final now = _sw.elapsedMilliseconds;
    final delta = now - _lastMarkMs;
    _lastMarkMs = now;
    return delta;
  }

  void _emit(
    String phase, {
    required int? spanDeltaMs,
    Map<String, Object?>? fields,
    Object? error,
  }) {
    final buf = StringBuffer('[PERF] $name $phase');
    if (spanDeltaMs != null) {
      buf.write(' +${spanDeltaMs}ms (total ${_sw.elapsedMilliseconds}ms)');
    }
    PerfLog._appendFields(buf, fields);
    if (error != null) buf.write(' ERROR: $error');
    PerfLog._out(buf.toString());
  }
}
