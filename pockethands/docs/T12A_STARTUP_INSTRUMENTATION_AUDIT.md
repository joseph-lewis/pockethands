---
tags: [project-doc, pockethands, performance, diagnostics]
date: 2026-07-11
status: complete
---
# T12a — Startup Instrumentation Code-Path Audit

## Summary
Loop-verifiable subset of T12 (Sandbox startup performance instrumentation).
Audits that the app emits the structured timing stages T12 requires, and adds
a pure percentile/bottleneck aggregation layer (`PerfStats`) so a human running
T12b's live 5×cold/5×resume measurement can turn raw `[PERF]` log lines into a
p50/p95 + bottleneck report. Does NOT run a live device — that is T12b.

## Stage → code site mapping

| T12 required stage | Emitted by | Code site |
|---|---|---|
| tap→screen (new-chat optimistic open) | `PerfLog.start('sandbox.warmup', ...)` | `sandbox_warmup_controller.dart:184` — opened the instant `warmUp()` fires, which is called from the optimistic new-chat tap handler |
| warmup POST | `_warmupSpan?.mark('status', ...)` (SSE status updates during the POST/stream) | `sandbox_warmup_controller.dart:242` |
| container create/resume | `_warmupSpan?.mark('retry', ...)` on transient retries during container boot | `sandbox_warmup_controller.dart:299` |
| health-ready | `_warmupSpan?.stop(phase: 'ready')` | `sandbox_warmup_controller.dart:257` — closes the warmup span when the sandbox reports READY |
| clone/checkout | `span.mark('repo-resolved', ...)` (IDE-chat continue handoff resolves the repo before clone) | `external_ide_chat_screen.dart:308` |
| conversation-ready | `span.stop(phase: 'done', ...)` | `external_ide_chat_screen.dart:139` / `chat_screen.dart` cache-hit/miss load paths |
| first send accepted | `span.mark('post-start')` → `span.stop(phase: 'post-ok')` | `chat_screen.dart:2206`, `chat_screen.dart:2225` (`chat.send` span) |
| first token / first response | `PerfLog.start('chat.response', ...)` opened on `AgentStatus.running` transition, closed on the next status change | `chat_screen.dart:916`, `chat_screen.dart:925` (`_trackResponseTiming`) |

All of the above run through `PerfLog`/`PerfSpan` (`lib/core/diagnostics/perf_log.dart`),
which timestamps every `start`/`mark`/`stop`/`fail` with a monotonic
`Stopwatch`-backed clock (see `perf_log.dart` — `_stopwatch..start()`), gated on
`kDebugMode` so release builds pay zero cost. Output is a single greppable
`[PERF] <name> <phase> +<delta>ms (total <total>ms) [fields] [ERROR]` line per
event, filterable via `adb logcat | grep '\[PERF\]'`.

## What was added this task
`PerfLog` already covers per-run stage emission (audited above, pre-existing).
What T12's acceptance additionally requires — "Report p50/p95 and bottleneck
attribution" across ≥5 runs — did not exist as a coded aggregation step. Added:

- `lib/core/diagnostics/perf_stats.dart` — `PerfStats.percentile`/`p50`/`p95`
  (nearest-rank method) and `PerfStats.summarize(Map<String, List<int>>)` →
  `PerfSummary` with per-stage `PerfStageSummary(sampleCount, p50Ms, p95Ms)`
  plus `bottleneckStage` (stage with the largest p50 across all stages).
- `test/core/diagnostics/perf_stats_test.dart` — unit tests for percentile
  edge cases (single sample, empty, out-of-range, order-independence) and
  `summarize` (multi-stage bottleneck attribution, stages with zero samples
  skipped, all-empty throws).

## How T12b (human/live) should use this
Run ≥5 cold starts + ≥5 resumes through GoCode on `RF8R11D6J9T`, capture the
`[PERF]` lines (`adb logcat | grep '\[PERF\]'`), extract each stage's
per-run `+<delta>ms`, group into `Map<String, List<int>>` keyed by stage name,
and call `PerfStats.summarize(...)` (or compute by hand using the same
nearest-rank method) to get the p50/p95 + bottleneck report T12 asks for.

## Testing / Verification
- `flutter analyze` — clean (see gate run this iter).
- `flutter test test/core/diagnostics/perf_stats_test.dart test/core/diagnostics/perf_log_test.dart` — scoped, green.
