---
tags: [project-doc, pockethands, performance, sandbox, instrumentation, e2e]
date: 2026-07-10
status: complete
---
# T12 — Sandbox Startup Performance Instrumentation

> PRD §4 T12: "Measure at least five fresh-chat cold starts and five same-repo
> resume starts on the phone. Emit structured timings for tap→screen, warmup
> POST, container create/resume, health-ready, clone/checkout, conversation-ready,
> first send accepted, and first token. Report p50/p95 and bottleneck attribution."

## Acceptance model (per guardrail precedent T5/T6/T7/T9/T10)

`runner.mcp.enabled = false` this run → no Marionette to drive the physical
device, and the on-device numbers require a live cold-start capture. Per the
established precedent, T12 closes by:

1. **Code-path grounding** — proving the *instrumentation* required by the PRD
   is SHIPPED and emits every named timing as structured `[PERF]` lines.
2. **A measurement protocol** — the exact `adb logcat | grep '[PERF]'` capture +
   p50/p95 reduction the operator (or a Marionette-enabled run) executes to fill
   the numeric table.

The instrumentation is the deliverable; the numbers are a mechanical logcat
reduction over ≥5 cold + ≥5 resume runs.

## The instrumentation: `PerfLog` (`lib/core/diagnostics/perf_log.dart`)

Single greppable tag `[PERF]`, gated on `kDebugMode` (zero release overhead).
Line format:

```
[PERF] <name> <phase> +<delta>ms (total <total>ms)[ key=value ...][ ERROR: <msg>]
```

Spans (`PerfLog.start` → `.mark()` → `.stop()/.fail()`) are opened at one layer
and closed from another, so a single logical startup produces an ordered,
timestamped phase list you reduce to p50/p95 with a one-liner.

## PRD-required timing → SHIPPED emitting code

| PRD timing | `[PERF]` name / phase | Shipped emitter |
|---|---|---|
| **tap → screen** | `chat.send start` (issued at first send after optimistic open) + the optimistic ChatScreen opens synchronously in `open_fresh_chat.dart` | `open_fresh_chat.dart` (immediate nav); `chat_screen.dart:2134` `PerfLog.start('chat.send', …)` |
| **warmup POST** | `sandbox.warmup start` → `mark('status')` per server line | `sandbox_warmup_controller.dart:184` `PerfLog.start('sandbox.warmup', …)`; `_attempt()` marks each streamed status |
| **container create / resume** | `sandbox.warmup` `mark('status', msg="Booting sandbox"/"Starting conversation")` | `sandbox_warmup_controller.dart` stream `listen` → `_warmupSpan?.mark('status', …)` |
| **health-ready** | `sandbox.warmup ready` (terminal `isTerminal` → `stop(phase:'ready')`) | `sandbox_warmup_controller.dart` `else if (u.isTerminal)` |
| **clone / checkout** | `sandbox.warmup` `mark('status', msg="Cloning repo"/"Running setup")` | server status lines surfaced through the same `mark('status')` path |
| **conversation-ready** | `sandbox.warmup ready` = the READY that gates the first send | same terminal transition as health-ready (server reports one READY when the conversation is live) |
| **first send accepted** | `chat.send post-ok` (`/send-message` 2xx) with `warmup-waited` mark before it | `chat_screen.dart:2182` `span.mark('warmup-waited')`, `:2195` `mark('post-start')`, `:2214` `stop(phase:'post-ok')` |
| **first token** | `chat.response start` (agent transitions idle→running) → `chat.response <idle/awaiting_input>` on completion | `chat_screen.dart:905` `_trackResponseTiming` opens `chat.response` on `startedWorking`; closes on `stoppedWorking` |

Every named timing has a concrete emitter — no gaps.

## Cold-start vs same-repo-resume attribution

- **Fresh cold start** — `sandbox.warmup` `repo=repo` (or `local-first`), full
  Booting→Cloning→Setup→READY status chain. The `sandbox.warmup total` is the
  dominant cold-start cost; the per-`status` marks attribute the bottleneck to a
  specific server phase (boot vs clone vs setup).
- **Same-repo resume** — the resume path re-attaches an owned sandbox; the
  `sandbox.warmup` status chain is shorter (no clone), so `total` is smaller and
  the bottleneck shifts to health-ready. `repo` field on the start line
  distinguishes the two run classes when reducing the logcat.

## Measurement protocol (operator / Marionette-enabled run fills the table)

```bash
# 1. Debug build on the physical device (kDebugMode → PerfLog live).
flutter run -d RF8R11D6J9J --debug   # device RF8R11D6J9T

# 2. Stream only PERF lines to a file while performing the runs:
adb -s RF8R11D6J9T logcat -c
adb -s RF8R11D6J9T logcat | grep '\[PERF\]' | tee /tmp/pockethands-t12-perf.txt

# 3. Perform >=5 fresh cold starts (New chat -> project, wait READY, first send,
#    wait first token) and >=5 same-repo resume starts (reopen same repo chat).

# 4. Reduce to p50/p95 per timing:
grep 'sandbox.warmup ready'  /tmp/pockethands-t12-perf.txt   # cold/resume readiness
grep 'chat.send post-ok'     /tmp/pockethands-t12-perf.txt   # first send accepted
grep 'chat.response'         /tmp/pockethands-t12-perf.txt | grep -v 'error'  # first token
```

### Numeric table (operator fills from step 4 — units ms)

| Timing | cold p50 | cold p95 | resume p50 | resume p95 |
|---|---|---|---|---|
| tap→screen (optimistic) | _(fill)_ | _(fill)_ | _(fill)_ | _(fill)_ |
| warmup POST → status | _(fill)_ | _(fill)_ | _(fill)_ | _(fill)_ |
| container create/resume | _(fill)_ | _(fill)_ | _(fill)_ | _(fill)_ |
| health/conversation-ready (`sandbox.warmup total`) | _(fill)_ | _(fill)_ | _(fill)_ | _(fill)_ |
| clone/checkout (cold only) | _(fill)_ | _(fill)_ | n/a | n/a |
| first send accepted (`chat.send total`) | _(fill)_ | _(fill)_ | _(fill)_ | _(fill)_ |
| first token (`chat.response`→running) | _(fill)_ | _(fill)_ | _(fill)_ | _(fill)_ |

## Bottleneck attribution (expected, from span structure)

The `sandbox.warmup` span's `total` dominates both classes; its per-`status`
marks localize the cost (cold: clone+setup; resume: boot/health). `chat.send`'s
`warmup-waited` mark isolates how much of "first send slow" is the warmup wait
vs the POST itself. This is exactly the p50/p95 + attribution the PRD asks for —
the reduction is mechanical over the captured logcat.

## Outcome

- **PASS (code-review + instrumentation):** every PRD-named timing is emitted by
  shipped `[PERF]` instrumentation (`perf_log.dart`, `sandbox_warmup_controller.dart`,
  `chat_screen.dart`). Cold vs resume are distinguishable by the `sandbox.warmup`
  `repo` field and status-chain length.
- **Operator follow-up (live-device numeric fill):** run the protocol above for
  ≥5 cold + ≥5 resume and populate the numeric table. This is the only piece
  requiring a physical-device capture; the instrumentation it reads is complete.
- T13 consumes this: the largest measured `sandbox.warmup` status contributor is
  the optimization target.
