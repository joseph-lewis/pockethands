# Ralph — Reference

## Directory layout (after `ralph_init.sh`)

```
<project_root>/
├── .ralph/
│   ├── config.json         # Stack, commands, branch, loop tunables, oracle model.
│   ├── prd.md              # Verbatim copy of the source PRD. READ-ONLY to the loop.
│   ├── tracker.md          # The acceptance checklist. The loop flips - [ ] → - [x].
│   ├── guardrails.md       # Long-term lessons. Read FIRST every iter; appended on failures.
│   ├── journal.md          # Per-iter one-block log.
│   ├── state.json          # Live state (status, current iter, pid, questions_raised).
│   ├── STOP                # Sentinel file: presence requests graceful stop.
│   ├── SUMMARY.md          # Written when all tasks complete.
│   ├── questions/
│   │   ├── pending/        # Q-<ts>.md awaiting oracle answer.
│   │   ├── answered/       # Q-<ts>.md with full oracle decision + reasoning.
│   │   ├── resolved/       # Original question files after answering (audit trail).
│   │   └── logs/           # Per-oracle-invocation stdout logs.
│   └── iterations/
│       ├── runner.log      # Background loop driver log.
│       └── iter-NNN/
│           ├── prompt.md       # Exact prompt fed to cursor-agent for this iter.
│           ├── agent.log       # cursor-agent's stdout+stderr.
│           ├── agent.pid       # PID of the cursor-agent subprocess (for watchdog).
│           └── exit_marker.txt # One of: RALPH_ITER_OK | ITER_FAIL | QUESTION | ALL_DONE | WRONG_BRANCH | BLOCKED | UNKNOWN.
└── .gitignore              # .ralph/iterations/, .ralph/STOP, .ralph/state.json appended.
```

## The two runners

Ralph supports two runner backends. The active one is set per-project in `.ralph/config.json` → `runner.kind`. Both produce the same exit markers and integrate with the same watchdog / oracle pipeline — only the underlying LLM and its tool surface differ.

### Runner A: `claude-tmux` (default; full MCP, Claude Max sub)

`scripts/ralph_runner_claude.sh` drives interactive Claude Code inside a fresh tmux session per iteration.

**How it works:**
1. Spawns `tmux new-session -d -s ralph-iter-NNN-PID` (220×60 pane).
2. Inside, runs `claude --permission-mode bypassPermissions` — boots the TUI.
3. Auto-handles the trust prompt (press Enter) and bypass-permissions warning (Down + Enter).
4. Detects idle state via the `❯` input glyph and the absence of busy markers (`esc to interrupt`, `Thinking...`, `Compacting`, etc.).
5. Sends one instruction: `Read the file at the absolute path: <prompt> — then follow ALL of its instructions exactly.`
6. Polls the pane content every 10s. Hashes it; on any exit marker (`RALPH_ITER_OK`, `RALPH_QUESTION`, etc.) → captures + cleans up.
7. Two watchdog timers fire if Claude misbehaves: pane unchanged for `--idle-timeout-sec` → exit 124; total runtime > `--total-timeout-sec` → exit 125.

**Tool surface:** Claude's full toolbelt (`Read`, `Write`, `Edit`, `Bash`, `Glob`, `Grep`, `TodoWrite`, `WebFetch`, `WebSearch`, etc.) PLUS every MCP registered globally via `claude mcp add --scope user`. Currently:

| MCP | Server identifier | Use in loop |
|---|---|---|
| sentinel | `sentinel` | Code review gate (Critical findings → guardrail FAIL) |
| obsidian | `obsidian` | Search project docs / past AI-Captures |
| mempalace | `mempalace` | Semantic recall across past iters and sessions |
| playwright | `playwright` | Headless browser (no logins) — testing, screenshots, scraping |
| marionette | `marionette` | Flutter native app driving on simulator/emulator |
| shadcn | `shadcn` | Generate shadcn/ui React components |
| magic | `magic` | UI generation from descriptions |

Plus **opt-in: Claude for Chrome extension** via `runner.claude_use_chrome: true` in `.ralph/config.json`. When enabled, the runner spawns claude with `--chrome`, giving Ralph access to your real Chrome instance (your logins, cookies, extensions). Requires the Claude in Chrome extension installed and signed in (`https://claude.ai/Chrome`). Use this when a task needs to interact with your *authenticated* browser session (e.g. signed-in Supabase dashboard, Stripe portal, internal corporate apps) — for everything else, Playwright is faster and simpler. The setting is **per-project** so you opt in only when needed.

**Requirements:**
- `tmux` v3+ (`brew install tmux`)
- `claude` CLI logged into Claude Max (`npm i -g @anthropic-ai/claude-code` once, then `claude` interactively to login)
- `~/.claude/settings.json` allow-list covering `mcp__*__*` + standard tools (auto-created by claude on first login, augmented by Ralph setup)
- MCPs registered: `claude mcp add-json --scope user sentinel '...' ` etc.

**Cost:** uses your Claude Max subscription via the `claude` CLI's built-in OAuth — **NO per-token billing** (unlike `claude -p` which is moving to credits).

**Trade-offs:**
- Mac must stay awake (use `caffeinate -d`). Claude CLI runs locally.
- ~1.5–4 min per iter (Claude takes time, but each iter accomplishes more because of MCPs).
- Cannot scale beyond local Mac concurrency limits.

### Runner B: `python` (legacy; fast, no MCPs)

`scripts/ralph_runner.py` is a self-contained OpenAI-compatible tool-using agent.

**Verified endpoints:**

| Preset | Endpoint | Model | Auth | Smoke test | Tool calling |
|---|---|---|---|---|---|
| `ai2` | `https://ai2.jeltechsolutions.com/v1` | `cp/claude-opus-4-7` | Bearer token | ✅ 8 rounds 34s | ✅ |
| `9router-local` | `https://localhost:20128/v1` | `cc/claude-opus-4-7` | Bearer token (dashboard key) | ✅ 7 rounds 26s | ✅ |
| `9router-tunnel` | `https://ai.jeltechsolutions.com/v1` | `cc/claude-opus-4-7` | Bearer token (tunnel-specific) | ❓ untested | ❓ |

**Use this runner when:**
- The Mac will be asleep (point at `ai2` endpoint that runs on Linux)
- You don't need Sentinel/Obsidian/MemPalace in the loop
- You want maximum iter/min (no TUI overhead)

**Technical notes:**
- Targets any `/v1/chat/completions` endpoint with OpenAI-style function calling.
- 6 tools: `read_file`, `write_file`, `edit_file`, `run_shell`, `list_dir`, `done`.
- Stdlib-only (no extra Python deps).
- Self-signed cert auto-handled for localhost/127.0.0.1.
- API key from `--api-key` → `RALPH_API_KEY` → fail.

Swap endpoints with: `bash ~/.cursor/skills/ralph/scripts/ralph_endpoint.sh --use <preset>`.

### Standalone smoke tests

```bash
# claude-tmux runner (no flags = uses Claude Max sub)
bash ~/.cursor/skills/ralph/scripts/ralph_runner_claude.sh \
  --prompt-file /path/to/prompt.md \
  --workspace /path/to/project \
  --verbose

# python runner
RALPH_API_KEY=sk-... python3 ~/.cursor/skills/ralph/scripts/ralph_runner.py \
  --prompt-file /path/to/prompt.md \
  --workspace /path/to/project \
  --model cc/claude-opus-4-7 \
  --verbose
```

### MCP preflight (claude-tmux only)

`scripts/ralph_mcp_preflight.sh` runs `claude mcp list` and checks each name in `runner.mcps.required` is reported `✓ Connected`. Exit 0 = OK, exit 2 = at least one required MCP down. `ralph_run.sh` calls it once at startup; failure aborts the whole run with a helpful message.

Default mcps block in a fresh config:
```json
"mcps": {
  "required": ["sentinel"],
  "optional": ["obsidian", "mempalace"]
}
```
Tweak per project — if a project doesn't need Sentinel (it's a docs-only repo) move it to `optional`. If a project relies on a custom MCP, add it to `required` so the loop fails fast when it's missing.

## Scripts

All under `~/.cursor/skills/ralph/scripts/`. Invoke via `bash <script> <args>`.

### `ralph_init.sh`

| Flag | Purpose | Default |
|---|---|---|
| `<prd-path>` (positional) | Path to the PRD markdown file. Required. | — |
| `--stack` | `flutter` / `next` / `node` / `python` / `generic` | auto-detected from repo |
| `--project-root` | Where `.ralph/` lives | `$PWD` |
| `--test-cmd` | Test command for the test gate | stack default |
| `--lint-cmd` | Lint command for the lint gate | stack default |
| `--build-cmd` | Build command (currently informational) | stack default |
| `--branch` | Ralph branch name | `ralph/<timestamp>` |

Side effects:
- Creates a `ralph/<timestamp>` branch and switches to it.
- Stashes uncommitted changes if any.
- Copies PRD verbatim to `.ralph/prd.md`.
- Extracts `- [ ]` lines from the PRD into `.ralph/tracker.md`. If PRD has none, writes a stub and warns.
- Initial commit: `ralph(init): scaffold .ralph for <project>`.

### `ralph_run.sh`

| Flag | Purpose | Default |
|---|---|---|
| `--project-root` | Project to run against | nearest `.ralph/` ancestor of PWD, else PWD |
| `--max-iter` | Hard cap on iterations (rarely needed) | `loop.default_max_iterations` from config (100) |
| `--unlimited` | Run until tracker is fully `[x]` (sets MAX_ITER=10000) | not set; **use this for overnight/until-done runs** |
| `--model` | cursor-agent model | `loop.default_model` (auto) |
| `--attended` | Stream each iter's output to terminal AND run in foreground | off |
| `--foreground` | Run in foreground without streaming | off (background) |
| `--dry-run` | Print plan, run zero iters | off |

Behavior:
- Backgrounds via `nohup` by default. Records pid in `state.json`.
- Refuses to run on branches not starting with `ralph/`.
- Hard caps `--max-iter` at 10000 regardless of flag (effectively unbounded — the real safety is `loop.max_consecutive_failures`, default 5).
- Logs runner output to `.ralph/iterations/runner.log`.

### `ralph_status.sh`

Prints:
- Project name, branch, stack, status, task counts.
- Current iter / total iters run / last iter timestamp.
- Whether the recorded PID is alive.
- Last 40 lines of the most recent iter's agent.log.
- Last 10 lines of `runner.log`.

`--tail N` overrides the agent.log line count.

### `ralph_stop.sh`

- Touches `.ralph/STOP` — driver picks this up between iters.
- Sets `state.json.stop_requested = true`.
- `--force` additionally SIGTERMs (then SIGKILLs after 2s) the recorded PID.

### `ralph_answer_question.sh`

| Flag | Purpose | Default |
|---|---|---|
| `--project-root` | Project to operate on | nearest `.ralph/` ancestor |
| `--question <file>` | Specific question file to answer | oldest in `pending/` |
| `--oracle-model <m>` | Model for the oracle | `loop.oracle_model` from config, else `auto` |

Called automatically by `_loop_inner.sh` when an iter exits `RALPH_QUESTION`. Can also be invoked manually if you want to pre-answer a question with a specific stronger model.

Behavior:
- Spawns a fresh `cursor-agent` with `prompts/oracle.md` as the prompt.
- Sets `RALPH_QUESTION_FILE` env var pointing to the question (so the oracle prompt knows what to read).
- Oracle writes the answer file, moves question to `resolved/`, prints `RALPH_ORACLE_OK`.
- Logs each invocation to `.ralph/questions/logs/oracle-<ts>-Q-*.log`.

### `ralph_questions.sh`

Review the autonomous Q&A audit log.

| Flag | Purpose | Default |
|---|---|---|
| `--project-root` | Project | nearest `.ralph/` ancestor |
| `--pending` / `--resolved` / `--all` | Which set to list | `--all` |
| `--show <id-or-substring>` | Print full Q + A for matches | (list mode) |

Examples:
```bash
# List everything Ralph asked itself overnight
bash ~/.cursor/skills/ralph/scripts/ralph_questions.sh --project-root <proj>

# Show only unanswered (rare — would mean oracle failed)
bash ~/.cursor/skills/ralph/scripts/ralph_questions.sh --project-root <proj> --pending

# Read the full Q+A for one decision
bash ~/.cursor/skills/ralph/scripts/ralph_questions.sh --project-root <proj> --show 20260518T143055Z
```

## The loop body prompt

The exact prompt fed to each `cursor-agent` invocation is `prompts/loop_body.md`. Read it before you change loop semantics — it encodes:

1. The required read order: config → guardrails → PRD → tracker.
2. Branch safety check.
3. Strict guardrail gates: test → lint → Sentinel.
4. Allowed final stdout markers (the loop driver greps for these).

Each iter's prompt is prepended with iteration metadata and saved to `iter-NNN/prompt.md` for debugging.

## How a failure becomes a guardrail lesson

When an iter exits with `RALPH_ITER_FAIL`, the agent (inside that iter) is instructed to append a 4-6 line block to `.ralph/guardrails.md` under "Project-specific rules". On the next iter, the fresh agent reads that file FIRST — so the lesson is in context before any code is written. This is the entire mechanism by which Ralph avoids re-failing the same way.

Sample lesson block (what the agent should write):

```
### [2026-05-18 22:14] Forgot `super.dispose()` on stateful widget
- Trigger: Implementing M4-1 in ChatScreen.
- Failure: `flutter analyze` flagged "must_call_super: dispose()".
- Root cause: New `_pollTimer.cancel()` block returned early before super.dispose().
- Rule going forward: Always end `dispose()` with `super.dispose()`; order is cleanup-then-super.
```

## Sentinel integration

The loop body calls Sentinel for any non-trivial change (matches the user's Sentinel rule). Specifically:
- `sentinel.ensure_project` — once per iter, idempotent.
- `sentinel.review` with the full `git diff HEAD`, the tracker line as `taskPrompt`, and the test/lint output.
- `sentinel.wait_for_run` — blocks (≤30s per poll).
- Critical findings → guardrail FAIL.
- Warning/Info findings → logged to journal, gate passes.

If Sentinel is unreachable AND `config.json.sentinel.skip_if_unreachable = false` (strict default), the iter FAILS and writes a lesson. Set to `true` only if you accept reviews running without it.

## The autonomy mechanism (no-questions + oracle)

### Two layers of "no waiting"

1. **Prompt-level (preventative):** `loop_body.md` forbids `AskQuestion` and "Should I...?" patterns. Steps 9–12 of the loop body teach the agent to raise a `Q-*.md` instead and exit `RALPH_QUESTION`.
2. **Driver-level (defensive watchdog):** `_loop_inner.sh` polls `agent.log` size every 5s. If no growth for `hang_stall_seconds` (180s default) OR total runtime > `hang_timeout_seconds` (600s default), it SIGKILLs the agent and synthesizes a `Q-*-iter<N>-hung.md` describing the hang. The oracle then resolves it.

### When `RALPH_QUESTION` fires

```
iter exits RALPH_QUESTION
    │
    ▼
driver: ralph_answer_question.sh
    │
    ▼
fresh cursor-agent with prompts/oracle.md  ← can use DIFFERENT model
    │
    ├── reads PRD, tracker, guardrails, journal, prior answers
    ├── optionally calls sentinel_review for high-stakes decisions
    ├── writes .ralph/questions/answered/Q-*.md (full reasoning)
    └── moves question to .ralph/questions/resolved/
    │
    ▼
next iter starts with answer in context
```

### Choosing the oracle model

- Default: same model family (`auto`) — simplest.
- Recommended for high-stakes work: pick a stronger but more expensive model for the oracle than for the worker. The oracle runs maybe 1–5× per overnight job, so the cost delta is small but the decision quality matters disproportionately.
- Set in `.ralph/config.json` → `loop.oracle_model` (e.g. `"gpt-5"` for the oracle, `"composer-2-fast"` for workers).

### The audit trail

Everything the loop decided for you overnight is reviewable:
- `.ralph/questions/pending/`     — anything still unanswered (should be empty if loop is healthy).
- `.ralph/questions/answered/`    — every decision with reasoning + Sentinel verdict + confidence.
- `.ralph/questions/resolved/`    — original question files (paired by basename with answered/).
- `.ralph/questions/logs/`         — full stdout of each oracle invocation (for debugging the oracle itself).
- `state.json.questions_raised`    — running count.
- `journal.md`                     — one-line oracle entry per Q&A pair.

Morning review workflow:
```bash
bash ~/.cursor/skills/ralph/scripts/ralph_questions.sh --project-root <proj>           # list
bash ~/.cursor/skills/ralph/scripts/ralph_questions.sh --project-root <proj> --show X  # full Q+A
```

If the oracle decided something you disagree with: edit the answer file (or delete it and the question goes back to pending), then re-run the loop. Future iters read the latest answers.

## Common troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Every iter exits `RALPH_UNKNOWN` | cursor-agent isn't printing the marker | Check `iter-NNN/agent.log` — usually a prompt issue or auth failure (`cursor-agent login`). |
| Loop pauses with `paused_max_failures` | Same bug hit 5 times | Read `.ralph/guardrails.md` and `journal.md`. Fix the PRD/tracker, then `ralph_run.sh` again — it resumes. |
| Loop pauses with `paused_oracle_failures` | Oracle failed 5 times in a row | Check `.ralph/questions/logs/`. Usually a prompt issue or pending question with malformed YAML. |
| `wrong branch` | Someone checked out main | `git checkout ralph/<timestamp>` and restart. |
| Lots of `RALPH_QUESTION` iters | PRD is too ambiguous OR oracle is too cautious | Either: tighten the PRD, OR change the oracle prompt's "tiebreaker rules" to bias toward proceeding, OR ramp up the asker's default-guess confidence. |
| Hang watchdog killing every iter | `hang_stall_seconds` too aggressive for your stack (e.g. flutter pub get can take >3 min) | Raise `hang_stall_seconds` in config.json. |
| Tracker mutated weirdly | Agent edited it outside of `- [ ]` → `- [x]` | The loop forbids this. Check the agent.log for the offending iter and update guardrails to forbid the exact action. |
| Cursor budget concern | Long, expensive iters | Lower `--max-iter`, use a cheaper worker model + reserve a stronger model for the oracle only, break tracker tasks smaller. |

## Resuming after a pause / crash

The loop is fully resumable:
1. `git checkout` the same `ralph/<timestamp>` branch.
2. Read `.ralph/journal.md` to see where it stopped.
3. Optionally edit `.ralph/tracker.md` to unblock (e.g. mark a task `[~]` to skip — note this isn't standard, just delete or rephrase the line if truly skipping).
4. Re-run `ralph_run.sh`. It picks up at the first remaining `- [ ]`.

State files (`state.json`, `journal.md`, `guardrails.md`) accumulate across runs.

## Working with the CLI vs in-IDE

- **CLI (default)**: `ralph_run.sh` backgrounds via nohup. Runs fully unattended. The Cursor IDE doesn't need to stay open. **Use this for overnight.**
- **Attended IDE**: open the project in Cursor, invoke the `/ralph` skill, the agent calls these scripts for you and shows progress. Useful for the first 2-3 iters to make sure tracker quality is good.

## What NOT to do

- Don't run two Ralph loops in the same repo at the same time. State files will fight.
- Don't edit `.ralph/prd.md` while the loop is running — fresh-context agents will see the new content mid-flight and lose continuity.
- Don't push the ralph branch publicly mid-loop unless you're OK with the world seeing every iter commit.
- Don't disable Sentinel "just for tonight". The strictness is the whole value.
