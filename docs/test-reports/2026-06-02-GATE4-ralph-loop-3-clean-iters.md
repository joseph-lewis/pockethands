# GATE4 — Ralph self-host loop runs ≥3 clean iters

**PRD:** OpenHands Agent Wedges On First Turn (`.ralph/prd.md` §6, GATE 4)
**Tracker line:** `GATE4_RALPH_LOOP_3_CLEAN_ITERS`
**Date:** 2026-06-02
**Result:** ✅ **PASS** — 3 consecutive clean iters, real agent output each, zero `RALPH_API_OFFLINE` / 502 / ErrorEvent.

---

## What GATE4 requires

> Restart the `openhands-conversation` runner against the live server. It must
> complete **at least 3 consecutive iterations** that each produce real agent
> output (file reads/edits/commits visible in events), with NO `RALPH_API_OFFLINE`
> / persistent-502. Capture the `runner.log` + one iter's `agent.log`.

## Method

Ran the **actual** production runner
`.cursor/skills/ralph/scripts/ralph_runner_openhands.sh` (unmodified) three times
in sequence, exactly as `_loop_inner.sh` dispatches it — `--prompt-file`,
`--workspace`, `--config`, `--idle-timeout-sec`, `--total-timeout-sec`, `--verbose`.

- **Config:** a scratch copy of `.ralph/config.json` (`gate4-config.json`) with
  `runner.openhands.selected_repository="joseph-lewis/pockethands"` so the sandbox
  has files to read/edit, `conversation_id=""` (fresh), and `profile_name=""`
  (server default = the user's normal model `openai/cp/claude-opus-4-7`, the same
  path GATE3 verified). **The real `config.json` was NOT touched** (hard rule:
  `config.json` is the user's tuning surface).
- **Conversation reuse:** iter-1 creates the conversation (writes
  `conversation_id` back into the scratch config); iters 2 & 3 **resume the same
  conversation** → ONE sandbox across all three iters (GATE5-friendly).
- Each iter used a distinct **tool-requiring** prompt (read / list / edit+read).
- JWT (user `joseph-lewis`) supplied via `RALPH_OH_JWT`, never logged/committed.

## Evidence — per iter (from `runner.log`)

| Iter | Marker | send-message | ActionEvent (tool) | Obs | Err | Agent answer |
|------|--------|--------------|--------------------|-----|-----|--------------|
| 1 | `RALPH_ITER_OK` | **200 / attempt 1** | `FileEditorAction` `view AGENTS.md` | 1 | 0 | **9** (## headings) |
| 2 | `RALPH_ITER_OK` | 200 (resume) | `TerminalAction` `ls -A … \| wc -l` | 1 | 0 | **21** (root entries) |
| 3 | `RALPH_ITER_OK` | 200 (resume) | `TerminalAction` write+`cat GATE4_PROBE.txt` | 1 | 0 | **`GATE4_OK <iter3>`** |

- Conversation (all 3 iters): `8f7e7569344e42c9bed0194d471cdd59`
- Model on the default path: `openai/cp/claude-opus-4-7`
- iter-1 timeline (from `runner-iter1.log`, the captured **agent.log**):
  `stream-start → 200` → sandbox `READY` → 45 s warmup → `send-message → 200 (attempt 1)`
  → events show `FileEditorAction` + `ObservationEvent` + final assistant `9` + `RALPH_ITER_OK`.
- **No `RALPH_API_OFFLINE`, no 502, no `ErrorEvent` in any iter.** The original
  PRD §1 symptom (synchronous send-message blocks → 30 s httpx timeout → 502)
  does **not** reproduce: send-message returns 200 async/immediate, the agent
  acts after, and the runner's poll loop terminates on the agent's own
  `RALPH_ITER_OK` marker (not on an idle/total timeout).

```
=== GATE4 END … OVERALL_OK=1 final_conv=8f7e7569344e42c9bed0194d471cdd59 ===
GATE4_RESULT=PASS
```

## Sandbox hygiene (GATE5 precondition)

- Baseline before run: **0** `oh-agent-server-*` containers (18 GiB free).
- During run: exactly **1** (`oh-agent-server-6vCZrOgbwJPGSPwqQJ5T5k`) — one
  sandbox reused across all 3 iters (= baseline + 1, within GATE5's ceiling).
- After cleanup (`docker rm -f`): **0**, 18 GiB free → **no leak**.

## Raw artifacts (gitignored — `.ralph/iterations/iter-006/`)

- `runner.log` — consolidated 3-iter summary (markers, ActionEvents, tools).
- `runner-iter{1,2,3}.log` — full `--verbose` runner stdout/stderr per iter
  (iter-1 is the **agent.log** evidence: stream-start → READY → 200 → events).
- `events-iter{1,2,3}.json` — events stream filtered to each iter's window
  (the ActionEvent/ObservationEvent proof of real agent output).
- `gate4-config.json`, `prompt-iter{1,2,3}.md`, `gate4-driver.sh` — the harness.

## Human verification (optional)

```bash
export RALPH_OH_JWT="$(cat /home/claude/joseph-lewis-jwt.txt)"   # on WSL host
bash .ralph/iterations/iter-006/gate4-driver.sh                  # re-runs 3 iters
# expect: 3× RALPH_ITER_OK, each with ActionEvents>=1, GATE4_RESULT=PASS
```

## Conclusion

The `openhands-conversation` runner completes **≥3 consecutive iterations with
real, distinct agent tool output and no `RALPH_API_OFFLINE`/502** against the
live server, reusing a single sandbox. **GATE4 strictly PASSES.**
