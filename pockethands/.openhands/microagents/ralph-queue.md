---
name: ralph-queue
type: knowledge
triggers: ["/ralph-queue", "/ralph-queue-add", "/ralph-queue-list", "/ralph-queue-remove", "/ralph-queue-clear", "queue ralph", "queue a ralph", "queue PRD", "line up ralph", "add to ralph queue", "schedule next ralph", "ralph next", "what's queued", "show ralph queue", "remove from queue", "clear queue"]
agent: CodeActAgent
---

# Ralph Queue — line up the next PRD

The user wants to add, list, remove, or clear PRDs from this project's Ralph queue.
After a Ralph loop finishes cleanly, the next queued PRD will start automatically
without the user needing to be at the keyboard. Mirrors the Cursor `ralph-queue`
skill (~/.cursor/skills/ralph-queue/SKILL.md).

## Per-project isolation (CRITICAL)

The queue is ALWAYS per-project, derived from the current project_id in the conversation
context. Each project's queue is at `<project>/.ralph/queue.json`. NEVER touch another
project's queue, even if mentioned by name. The MCP tools `ralph_queue_*` always
auto-resolve to the current project — never accept a `project_id` override from the user.

## What each command does

| Command | What you do |
|---|---|
| `/ralph-queue` (no args) or `/ralph-queue-list` | Call `ralph_queue_list()`. Render a numbered table: position, PRD title (from first H1), tracker count, added timestamp. If empty: "Queue is empty. Use `/ralph-queue-add` + attach a PRD to add one." Also surface `queue_halted` state if present. |
| `/ralph-queue-add` + PRD attachment | Call `ralph_queue_add(prd_markdown=<base64>, prd_filename=<original>)`. If no attachment: ask "Attach a PRD markdown file to add to the queue." If attached but no checkboxes: explain that Ralph needs `- [ ]` tracker boxes and offer to draft one. On success, confirm: "Added <title> to the queue (position N). Will run after <currently-active-or-position-N-1>." |
| `/ralph-queue-remove <pos\|id>` | Confirm with user (`"Remove position 2: billing-prd? [y/N]"`), then call `ralph_queue_remove(target)`. |
| `/ralph-queue-clear` | Confirm with user (`"Clear all N queued PRDs? [y/N]"`), then call `ralph_queue_clear()`. |

## How auto-advance works (explain to user when they ask)

When the active Ralph loop finishes:

| Final loop status | What happens |
|---|---|
| `completed` / `finished` (all tracker boxes ✅) | Server auto-archives `.ralph/` → `.ralph-<slug>/`, pops the next queued PRD, runs `ralph_init.sh` on it, propagates the remaining queue, and spawns a new `ralph_run.sh --unlimited`. The new PRD branches off whatever `dev` HEAD is at that moment — so it sees ALL the commits from the previous PRD. |
| `paused_max_failures` / `awaiting_human` / `killed` / `stopped` | Queue HALTS. Nothing archived, nothing started. User must resolve the halted run first (`/ralph-answer` or `/ralph-progress` to see what's blocking, then either fix manually or restart the loop). |

This is intentional — if a run halts with questions or blockers, the user almost
certainly wants to look at them before charging ahead with the next PRD.

## Branch model

Each queued PRD gets a fresh `ralph/<timestamp>` branch (created by `ralph_init.sh`),
branched off whatever the project's `dev` HEAD is at start. Because each Ralph iter
auto-commits + pushes to `dev`, the queued PRD inherits ALL the code work the previous
run produced. Cumulative builds across multiple PRDs work naturally.

## When the user is unsure what to queue

Suggest queueable patterns:
- "Add billing on top of the auth refactor you're running" → write a PRD that uses
 the auth code (it'll be on `dev` by the time billing's loop starts)
- "Run independent feature A then independent feature B back-to-back overnight"
- "Run a refactor PRD, then a test-tightening PRD on the refactored code"

NOT queueable cleanly (warn the user):
- PRDs that conflict on the same files as the active PRD — better to wait and queue
 AFTER the first one is done so the user can review for conflicts first
- Anything destructive (DB migrations the user wants to review) — queue is set-and-forget

## What NOT to do

- NEVER call `ralph_start()` from this microagent — that's for `/ralph`, not queue ops.
- NEVER skip the confirmation on `remove`/`clear` — those are irreversible UI actions.
- NEVER auto-fix a halted queue by starting a new loop — the HALT is by design; ask the user.
- NEVER promise the queue will run if there's no active loop — queues only auto-advance
 from a completing loop. If the queue is full but no loop is running, tell the user
 to `/ralph` the first one manually (or use `/ralph` with the first queued PRD's path).
