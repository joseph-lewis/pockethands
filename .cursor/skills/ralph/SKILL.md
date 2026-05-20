---
name: ralph
description: Run a Ralph Wiggum loop — a fresh-context autonomous coding loop that picks the next unchecked task from a tracker, executes it with strict guardrails (tests + lint + Sentinel), and self-corrects via a guardrails memory file. The user typically drops in a PRD/build-plan markdown file and asks to "ralph it", "kick off ralph overnight", "run ralph until done", "ralph this PRD", "build this autonomously", "/ralph", etc. The agent should then run ralph_init.sh to scaffold .ralph/ then ralph_run.sh --unlimited to start the autonomous loop. Use when the user says: "ralph", "/ralph", "ralph loop", "ralph this", "ralph it", "ralph overnight", "kick off ralph", "build this overnight", "autonomous build", "loop until done", "build this PRD until done", "set and forget", "wiggum loop", or attaches a build-plan/PRD markdown and asks to "build it". Works on ANY project — Flutter, Next.js, Node, Python, etc. — the stack is auto-detected and read from .ralph/config.json.
---

# Ralph — Fresh-Context Autonomous Build Loop

A Ralph loop runs the **same prompt repeatedly** against a fresh agent context. Each iteration:
1. Reads the PRD, tracker, and guardrails.
2. Picks the next unchecked task.
3. Implements it.
4. Runs the guardrail gates (tests, lint, Sentinel).
5. Checks the box on success, or appends to `guardrails.md` on failure.
6. Commits, exits, restarts.

Fresh context every loop → no hallucination drift. This is the whole point.

---

## When to use this skill

**Use Ralph when:**
- The user says: "ralph", "ralph loop", "overnight job", "loop until done", "/ralph", "kick off the loop", "run autonomously", "babysit this", "build the PRD".
- There's a clear PRD with acceptance criteria that can be enumerated as checkboxes.
- The work is large enough that one context window won't finish it.
- The user is going to sleep / step away.

**Do NOT use Ralph for:**
- Questions or analysis (no code change → nothing to loop on).
- Tasks under ~30 minutes of work (just do them directly).
- Tasks where acceptance criteria can't be enumerated upfront.
- Anything touching production data without sandboxing.

---

## The two modes

| Mode | When | How it runs |
|---|---|---|
| **`/ralph init`** | First call — set up `.ralph/` in the project | This skill scaffolds files from templates and a user-supplied PRD |
| **`/ralph run`** | After init — start the loop | Backgrounded runner subprocess (claude-tmux or python — see "The loop body" below), default `--unlimited` for overnight |
| **`/ralph status`** | Anytime | Reads `.ralph/state.json` and prints progress |
| **`/ralph stop`** | Anytime | Writes `.ralph/STOP` sentinel; current iter finishes, no new ones start |

The user-typed command is just a hint — this skill always handles the action via the scripts in `scripts/`.

---

## Workflow — when the user invokes Ralph

### Default behavior: act, don't interrogate

**The user has already told you what to do by typing `/ralph <PRD>`.** Pick sensible defaults silently. Only ask a question if there's a genuine ambiguity that would change the OUTCOME, not a preference question.

**Decisions you SHOULD make automatically without asking:**

| Decision | Auto-default |
|---|---|
| Which runner? | `claude-tmux` (always — full MCP, Claude Max sub, configured globally) |
| Kick off now or wait? | Kick off. The user typed `/ralph` — that means "run it". |
| Existing `.ralph/` from a prior run that's `status: completed`? | Archive to `.ralph.<prior-branch-slug>/` and scaffold fresh on a new branch |
| Existing `.ralph/` that's `status: running` or `paused`? | Resume — don't re-init. |
| Existing `.ralph/` that's `status: blocked` or `paused_oracle_failures`? | Surface why, ask the user how to proceed (real ambiguity). |
| PRD touches mostly non-code work (audits, SSH commands, docs, migrations on a remote box)? | Set `test=true` and `lint=true` (no-op gates) — the per-task exit-criteria from the PRD is the real gate |
| PRD has explicit "hard gates" / dependencies between tasks? | Bake them into `.ralph/guardrails.md` under "Project-specific rules" before kicking off — every fresh-context iter reads them |
| Stack ambiguous? | Auto-detect via file inspection. Only ask if zero signals (no pubspec, no package.json, no pyproject, no Cargo.toml, etc). |
| `--unlimited` vs `--max-iter N`? | `--unlimited` UNLESS the user explicitly asked for a cap |
| Sentinel mode? | `strict` (default in config template). Don't ask. |

**Questions that ARE legitimately worth asking (rare):**
- The PRD is ambiguous about what "done" means and you genuinely can't enumerate tracker boxes.
- An existing `.ralph/` is in `blocked` state and you need to know whether to debug or scrap.
- The user said "ralph this" but pointed at a file that isn't a PRD (e.g. they pasted code).

**Anti-pattern: the "interview loop"**

If you find yourself asking 3+ questions before running `ralph_init.sh`, STOP. Pick the most likely answer for each, state your assumptions in one sentence each, and proceed. The user can interrupt if they disagree. Forcing a 5-question dialogue before every `/ralph` invocation defeats the "set and forget" promise of the skill.

### Phase A: Init (only if `.ralph/` doesn't exist OR existing is `completed`)

1. **Find the PRD.** In order of precedence:
   - File the user attached/named (e.g. `@PROJECT_BUILD_PLAN.md`)
   - Any `*BUILD_PLAN*.md`, `*PRD*.md`, `*REQUIREMENTS*.md`, `*ROADMAP*.md` in repo root or `docs/`
   - If none → ask the user to point at one OR draft one with them (this IS a legitimate question)
2. **Detect the stack.** Inspect repo silently. Auto-detect order: `pubspec.yaml` → Flutter, `next.config.*` → Next, `package.json` → Node, `pyproject.toml`/`requirements.txt` → Python, else `generic`. Do **not** ask the user unless detection fails entirely.
3. **Detect "non-code" PRDs.** If the PRD is dominated by remote ops (SSH, curl, docker, manual config, audits) and barely touches local source files, set `test=true` and `lint=true` (no-op gates). Don't ask — note the inference in your one-line summary.
4. **Extract the tracker** by pulling acceptance criteria from the PRD as a flat checkbox list. Long plans → group by milestone but keep checkboxes flat and **independently testable**.
5. **Default guardrail commands** per stack (only if non-code detection above didn't trigger):
   | Stack | test cmd | lint cmd |
   |---|---|---|
   | Flutter | `flutter test` | `flutter analyze` |
   | Next.js | `pnpm test --run` or `npm test -- --run` | `pnpm lint` or `npm run lint` |
   | Node TS | `npm test` | `npm run lint && tsc --noEmit` |
   | Python | `pytest` | `ruff check .` |
   | generic / non-code | `true` | `true` |
6. **Handle existing `.ralph/`** (CRITICAL — common case for multi-PRD projects):
   - Read `.ralph/state.json`.
   - If `status == completed`: archive `.ralph/` → `.ralph.<branch-slug-or-timestamp>/` and proceed with fresh init. Don't ask.
   - If `status == running` AND pid is alive: tell the user the loop is already running, show `/ralph-progress`, exit.
   - If `status == running` but pid is dead: crashed. Tell the user, suggest archive-and-restart, get a yes/no.
   - If `status == blocked` / `paused_*`: surface the failure reason from `runner.log` and ASK how to proceed (this is real ambiguity).
7. **Bake PRD hard-gates into `guardrails.md`** silently (after init script runs, append to `.ralph/guardrails.md` under a `### Project-specific rules` heading). Don't ask.
8. **Run `scripts/ralph_init.sh`** with the PRD path. Creates `.ralph/`, writes `config.json`, stages initial commit on `ralph/<timestamp>` branch.
9. **Show the user the tracker** (3-line summary: "N tasks, M milestones, branch X") and **kick off immediately** unless the user said "wait" or "let me review". Eyeballing the tracker is the user's job — show it to them as a header in your "kicking off" message, not as a question.

### Phase B: Run

1. Run `scripts/ralph_run.sh --unlimited` — backgrounded. Returns immediately with a log path.
2. Tell the user — as a **status report, not a question** — log path, status command (`/ralph-progress`), stop command, expected pace from `state.json` timing (or "~2-5 min per iter typical").
3. **Do not ask "kick off now or wait?"** — they typed `/ralph`, that's the kick-off command.

### Phase C: Status / Stop

- `scripts/ralph_status.sh` — prints state.json + last 50 lines of current iter log.
- `scripts/ralph_stop.sh` — touches `.ralph/STOP`; loop driver detects between iterations.

---

## The loop body (what each iteration actually does)

Each iteration spawns a **fresh runner subprocess** fed `prompts/loop_body.md` verbatim. There are TWO runner backends, selected per-project via `.ralph/config.json` → `runner.kind`:

### Runner 1: `claude-tmux` (default — full MCP, Claude Max sub)

**This is the default for new projects** and is what you want for any real overnight job.

- Spawns a fresh **tmux session** per iteration.
- Inside that tmux, launches `claude --permission-mode bypassPermissions` interactively.
- Injects the loop prompt via `tmux send-keys`.
- Polls the pane every 10s for exit markers (`RALPH_ITER_OK`, etc.).
- Watchdog kills the iter if pane goes idle for `claude_idle_timeout_sec` (default 5 min) or total runtime exceeds `claude_total_timeout_sec` (default 30 min).
- **Has access to all your registered Claude MCPs**: `sentinel.*`, `obsidian.*`, `mempalace.*`, plus anything else you add via `claude mcp add`.
- Uses your **Claude Max subscription directly** via the `claude` CLI — no API credit billing, no per-token charges. (Critical: do NOT confuse this with `claude -p`, which IS moving to credit billing.)

**Requirements** (one-time, all handled by the skill scripts):
- `tmux` installed (`brew install tmux`)
- `claude` CLI installed and logged into Claude Max (`npm i -g @anthropic-ai/claude-code` then `claude` once interactively)
- MCPs registered at user scope via `claude mcp add` (Sentinel, Obsidian, MemPalace done globally)
- `~/.claude/settings.json` allow-list for all `mcp__*__*` patterns + Bash/Read/Write/etc.

**Important constraint:** the Mac must stay awake (use `caffeinate -d` for overnight). Claude CLI doesn't run on a remote server in this setup — it runs locally inside tmux on YOUR Mac.

### Runner 2: `python` (legacy — fast endpoint, no MCPs)

The original runner. Use when:
- You don't have / can't use a Claude Max subscription
- You want to point at an OpenAI-compatible endpoint (your 9router, AI2, OpenAI, OpenRouter, etc.)
- You don't need MCPs (no Sentinel review, no Obsidian/MemPalace memory in the loop)

- Spawns `python3 ralph_runner.py` (~600 lines, stdlib-only).
- Tool calls: `read_file`, `write_file`, `edit_file`, `run_shell`, `list_dir`, `done`.
- Reads `RALPH_API_KEY` env (or whatever `runner.api_key_env` configures).
- **No MCP access.** Sentinel-gated reviews can only be skipped or escalated as questions.

### How to choose runner

Set `.ralph/config.json` → `runner.kind`:
```json
{
  "runner": {
    "kind": "claude-tmux"   // or "python"
  }
}
```

The default in `templates/config.json.tmpl` is `claude-tmux`. To convert an existing project to claude-tmux:
```bash
python3 -c "
import json, sys
p='.ralph/config.json'
c=json.load(open(p))
c['runner']['kind']='claude-tmux'
c['runner'].setdefault('mcps', {'required':['sentinel'], 'optional':['obsidian','mempalace']})
json.dump(c, open(p,'w'), indent=2)
"
```

### Endpoint presets (only relevant when `runner.kind == "python"`)

| Preset name | Endpoint | Model | Notes |
|---|---|---|---|
| `ai2` (default) | `https://ai2.jeltechsolutions.com/v1` | `cp/claude-opus-4-7` | Linux Claude-PTY bridge. Internet-accessible. Recommended for overnight python-runner jobs — independent of Mac uptime. |
| `9router-local` | `https://localhost:20128/v1` | `cc/claude-opus-4-7` | Mac-local 9router. Only works while Mac is awake. |
| `9router-tunnel` | `https://ai.jeltechsolutions.com/v1` | `cc/claude-opus-4-7` | 9router via Cloudflare tunnel. Requires a tunnel-specific API key from the 9router dashboard (not the local key). |

Switch endpoints per-project (python runner only):
```bash
bash ~/.cursor/skills/ralph/scripts/ralph_endpoint.sh                       # show current + presets
bash ~/.cursor/skills/ralph/scripts/ralph_endpoint.sh --use ai2             # switch
bash ~/.cursor/skills/ralph/scripts/ralph_endpoint.sh --use ai2 --test      # switch + smoke-test
```

### MCP preflight (claude-tmux only)

When `runner.kind == "claude-tmux"`, `ralph_run.sh` runs `ralph_mcp_preflight.sh` at startup. It reads `runner.mcps.required` and `runner.mcps.optional`, runs `claude mcp list`, and **refuses to start the loop if any required MCP is unreachable**. Optional MCPs warn but don't block.

This means you'll never wake up to find an overnight loop wasted 50 iterations because Sentinel was down.

Each iteration's prompt instructs the agent to: That prompt instructs the agent to:

```
Task Progress (the agent re-renders this each iter):
- [ ] 1. Read .ralph/prd.md
- [ ] 2. Read .ralph/guardrails.md  ← lessons from prior failures
- [ ] 3. Read .ralph/questions/answered/  ← prior decisions made by the oracle
- [ ] 4. Read .ralph/tracker.md, pick the FIRST unchecked task
- [ ] 5. Implement it
- [ ] 6. Run test cmd from config.json → must pass
- [ ] 7. Run lint cmd from config.json → must pass
- [ ] 8. Call sentinel.review (if significant change) → no Critical findings
- [ ] 9. Check the box in tracker.md
- [ ] 10. Commit with descriptive message
- [ ] 11. Exit (loop driver restarts a fresh context)

If ANY guardrail fails:
- Do NOT check the box.
- Append a SHORT lesson to .ralph/guardrails.md (root cause + fix).
- Revert the failing changes (keep working tree clean).
- Exit (next iter will retry with the new guardrail in context).

If you hit ambiguity (would normally ask a question):
- DO NOT call AskQuestion. DO NOT print "Should I...?" or "Which option...?".
- Write the question to .ralph/questions/pending/Q-<ts>.md with your default guess.
- Exit RALPH_QUESTION.
- The driver spawns an ORACLE (fresh-context agent, possibly different model) which
  reads PRD + tracker + guardrails + journal, writes an answer to
  .ralph/questions/answered/, and the NEXT iter uses it.
```

The agent cannot "see" prior iterations — only the tracker, guardrails, and prior question answers. This is the anti-hallucination guarantee combined with the autonomy guarantee.

## The self-answer mechanism (oracle)

Autonomous overnight loops MUST NOT block on questions. Two layers protect this:

1. **Loop body prompt forbids AskQuestion** and instructs the agent to write to `.ralph/questions/pending/` instead.
2. **Hang watchdog** in `_loop_inner.sh` kills any iter that produces no log growth for `hang_stall_seconds` (default 3 min) or runs longer than `hang_timeout_seconds` (default 10 min), and synthesizes a question file describing the hang.

When `RALPH_QUESTION` exits an iter, the driver calls `ralph_answer_question.sh` which spawns a fresh `cursor-agent` with `prompts/oracle.md`. The oracle:

- Reads PRD, tracker, guardrails, journal, AND prior answers (dedupes).
- May invoke Sentinel for a second opinion on high-stakes decisions.
- Writes a definitive answer with reasoning + a `confidence` field to `.ralph/questions/answered/`.
- Moves the original question to `.ralph/questions/resolved/`.
- The NEXT loop iter reads `.ralph/questions/answered/` as part of step 3 and proceeds.

**Configurable model split:** set `config.json` → `loop.oracle_model` to a DIFFERENT model from `loop.default_model`. Different model on the oracle = catches blind spots of the worker model.

Review the next morning:
```bash
bash ~/.cursor/skills/ralph/scripts/ralph_questions.sh --project-root <proj>
bash ~/.cursor/skills/ralph/scripts/ralph_questions.sh --show <basename-or-substring>
```

Every Q + A is preserved with full reasoning and Sentinel verdict for human audit.

---

## Scripts

All in `scripts/`. Run with `bash scripts/<name>.sh` (Python runner is invoked by them, not directly by you).

**Required env var (only for `runner.kind=python`):** `RALPH_API_KEY` — your 9router API key (or whatever the `runner.api_key_env` in `config.json` points to). Get it from the 9router dashboard at `https://localhost:20128/dashboard` (admin password lives at `~/.config/openhandapp/ai2_admin`, chmod 600 on the Mac — paste from `cat ~/.config/openhandapp/ai2_admin | pbcopy`, never echo to shell). The claude-tmux runner does NOT need an API key — it uses your Claude Max subscription via the `claude` CLI.


- **`ralph_runner.py`** — the per-iteration **Python** agent (stdlib-only, OpenAI-compatible). Used when `runner.kind == "python"`. Not invoked directly.
- **`ralph_runner_claude.sh`** — the per-iteration **Claude-in-tmux** runner. Used when `runner.kind == "claude-tmux"` (default). Drives `claude` interactively in a fresh tmux session per iter, scrapes the pane for exit markers. Has full MCP access. Not invoked directly.
- **`ralph_mcp_preflight.sh [--project-root P]`** — checks that all required MCPs (from `runner.mcps.required`) are reachable via `claude mcp list`. Called automatically by `ralph_run.sh` when runner.kind=claude-tmux. Exits non-zero if a required MCP is down so the loop never starts in a broken state.
- **`ralph_init.sh <prd-path> [--stack ...]`** — initializes `.ralph/` in `$PWD`. Extracts checkboxes from PRD into `tracker.md`. Creates a `ralph/<timestamp>` git branch. Default `runner.kind` = `claude-tmux`.
- **`ralph_endpoint.sh [--use <preset>] [--test]`** — show/switch the LLM endpoint for the project (only relevant for `runner.kind=python`). Presets: `ai2`, `9router-local`, `9router-tunnel`. Or `--custom <url> --model <name>` for anything else.
- **`ralph_run.sh [--max-iter N | --unlimited] [--model M] [--attended] [--foreground] [--dry-run]`** — runs the loop. Backgrounded by default. **For overnight/until-done runs use `--unlimited` (effectively no cap).** Per-runner preflight: python = checks `RALPH_API_KEY`; claude-tmux = checks tmux + claude CLI + required MCPs.
- **`ralph_status.sh`** — prints progress + last iter log tail.
- **`ralph_stop.sh [--force]`** — graceful stop via `.ralph/STOP` sentinel.
- **`ralph_answer_question.sh [--question F] [--oracle-model M]`** — manually invoke the oracle on a pending question. Called automatically by the driver on `RALPH_QUESTION`.
- **`ralph_questions.sh [--show ID] [--pending|--resolved|--all]`** — review the Q&A audit log overnight or in the morning.

See [reference.md](reference.md) for script flags, prompt internals, and troubleshooting.

---

## Critical safety rules

1. **Prefer `--unlimited` for overnight / "until done" runs.** This sets MAX_ITER to 10,000 (effectively infinite — the loop will stop when the tracker is fully checked, NOT when it hits a count). The REAL safety is `loop.max_consecutive_failures` (default 5) which pauses the loop if it's just thrashing.
   - Only use `--max-iter N` if the user explicitly asks for a fixed cap (rare).
   - **Never silently lower the user's requested cap.** If the user says "overnight, until done", pass `--unlimited`. If you're tempted to cap at 500 "for safety", you misread the rule — the consecutive-failure pause is the real safety net.
2. **Always run on a branch.** `ralph_init.sh` creates `ralph/<timestamp>`. Never run on `main`/`master`.
3. **Confirm with the user before run** unless they said "go" / "kick it off" / "yolo" / "overnight" / "until done".
4. **Read existing `.ralph/guardrails.md`** in init mode — if it has entries from a prior run, surface them. They're hard-won lessons.
5. **Sentinel guardrail is non-negotiable for "strict" mode** (the default). If Sentinel is unreachable, the loop pauses and notifies the user rather than skipping.
6. **The stop hook is GLOBAL** — `~/.cursor/hooks.json` has a `stop` entry that lets the loop self-restart in attended mode. The CLI mode does not depend on it.

---

## What to tell the user when kicking off

```
Ralph is starting on <project> with:
  PRD:        .ralph/prd.md (N tasks)
  Stack:      <stack>
  Tests:      <test cmd>
  Lint:       <lint cmd>
  Model:      <model>
  Max iters:  <N>
  Branch:     ralph/<timestamp>
  Log dir:    .ralph/iterations/

To check progress:   bash ~/.cursor/skills/ralph/scripts/ralph_status.sh
To stop gracefully:  bash ~/.cursor/skills/ralph/scripts/ralph_stop.sh
Expected wake time:  ~<N × 3 min> from now
```

---

## Anti-patterns

- ❌ Running Ralph without a tracker (it'll wander forever).
- ❌ Tracker items that aren't independently verifiable.
- ❌ Skipping the guardrails (turns Ralph into a hallucination amplifier).
- ❌ Running on `main`. Always a branch.
- ❌ Silently capping at 500 "for safety" when the user said "overnight" or "until done". Use `--unlimited`. The thrash-detector (5 consecutive failures) is the real safety.
- ❌ Forgetting to read `.ralph/guardrails.md` at start of each iter.

---

## Additional resources

- For loop body prompt details, debugging hung loops, and CI integration → see [reference.md](reference.md).
- For the prompt fed to each iteration → see [prompts/loop_body.md](prompts/loop_body.md).
