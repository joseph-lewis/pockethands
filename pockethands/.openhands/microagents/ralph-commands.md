---
name: ralph-commands
type: knowledge
triggers: ["/ralph", "/ralph-status", "/ralph-stop", "/ralph-answer", "ralph this", "ralph loop", "kick off ralph", "ralph overnight", "start a ralph loop"]
agent: CodeActAgent
---

# Ralph Slash Commands

The user has invoked Ralph — a long-running autonomous build loop that runs on this
server (NOT on the user's Mac). The user is likely on their phone via Pockethands.

## What each command does

| Command | What you do |
|---|---|
| `/ralph <text>` + optional PRD attachment | Call `ralph_start(prd_markdown=..., branch_suffix=...)` MCP tool. If no PRD attached, ask the user to either attach one OR tell you to draft one from their description. |
| `/ralph-status` | Call `ralph_status()` MCP tool. Return a one-line summary + tracker progress bar. Cheap, use this for "is it still going?". |
| `/ralph-stop` | Confirm with user, then call `ralph_stop(graceful=true)`. |
| `/ralph-answer <question_id> <answer>` | Call `ralph_answer(question_id, answer_markdown)`. |

For `/ralph-progress` (rich morning report) → the `ralph-progress` microagent handles it.
For `/ralph-stream` (live pane) → the `ralph-stream` microagent handles it.

## Drafting a PRD when the user gives a freeform description

If the user says `/ralph build the auth refactor` without a PRD file, ask:
"What's the goal? I'll draft a PRD with acceptance criteria you can review before
kicking off Ralph."

Then draft a PRD with:
- 1-paragraph goal statement
- Flat checkbox list of 5-30 independently-testable acceptance criteria
- "Out of scope" section to prevent Ralph from wandering
- Suggested test cmd + lint cmd (based on detected stack)

Get the user's approval, then call `ralph_start` with the drafted PRD.

## When NOT to use Ralph

- Single-file edits ("fix the typo on line 42")
- Questions / analysis (no code to commit)
- Anything destructive without a sandbox

## Where Ralph runs

Ralph runs on the SERVER (this WSL instance), using `claude` CLI in tmux. It has
access to the same MCPs you do: sentinel, obsidian, mempalace, dbmcp, playwright.
The user's Mac is NOT involved — they can lock their phone and walk away.
