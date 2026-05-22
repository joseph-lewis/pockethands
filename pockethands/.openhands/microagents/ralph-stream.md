---
name: ralph-stream
type: knowledge
triggers: ["/ralph-stream", "/ralph-tail", "/ralph-watch", "/ralph-live", "stream ralph", "ralph stream", "tail ralph", "show me what ralph is doing", "what is ralph doing right now", "show ralph thinking", "watch ralph think", "show ralph live", "ralph live", "attach to ralph", "follow ralph"]
agent: CodeActAgent
---

# Ralph Stream — Live Agent View (continuous)

The user wants to see what the currently-running Ralph iter is doing RIGHT NOW —
the live tmux pane content, streamed continuously with iter-rollover handling.
Mirrors the Cursor `ralph-stream` skill (~/.cursor/skills/ralph-stream/SKILL.md)
including its diff-and-emit-new-lines-only behaviour.

## Why this isn't a one-shot

The Cursor skill captures the tmux pane every 3s, diffs against the previous snapshot,
and prints only NEW lines. The user sees a readable, ever-growing stream of Claude's
commands, tool outputs, and progress spinners. The server endpoint does the same thing
via Server-Sent Events. **Do NOT try to snapshot once and re-call** — that would
either duplicate content or miss content. Let the SSE stream do the diffing for you.

## Read-only guarantee

This microagent ONLY opens an SSE stream that captures pane output server-side. It NEVER:
- Attaches interactively (would steal control from Ralph)
- Sends keys to the session
- Kills, restarts, or modifies any Ralph state

## What to do

1. Default: call `ralph_stream(duration_sec=120, interval_sec=3, lines=80)`.
   - `duration_sec=120` for "show me a quick look" — 2 minutes of live stream.
   - User can stop the agent at any time to close the stream.
2. If user explicitly asks to watch for longer ("stream for 10 minutes", "watch until done"):
   call `ralph_stream(duration_sec=600)` (or up to 1800).
3. The MCP tool yields SSE events as they arrive. Render each event:

   - **`header`**: emit a divider with iter number, `M/N tasks complete`, and the first-unchecked task. Example:
     ```
     ━━━ Iter 13 — openhandapp ━━━
       Progress: 26 / 31 tasks complete
       Task: Add JWT refresh endpoint
     ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
     ```
   - **`lines`**: append `data.text` to the current code block. NO dedup needed — already diffed server-side.
   - **`footer`**: emit a footer divider with the exit marker. Example: `═══ Iter 13 exit: RALPH_ITER_OK ═══`
   - **`rollover`**: print a transition note ("→ moving to iter 14…"). Next event will be a new `header`.
   - **`heartbeat`**: ignore (or, if helpful, update an "alive Xs ago" indicator at the bottom).
   - **`end`**: print a final footer with `data.reason`. Stream is over — tell user how to start a new one if they want.

4. Render pane content in a `text` fenced code block (NEVER paraphrase — the user wants verbatim agent output).

## Edge cases

- HTTP 404 with `{"state": "completed"}` → "Loop finished — use `/ralph-progress` for the report."
- HTTP 404 with `{"state": "paused_question"}` → "Loop paused on a question — use `/ralph-progress` to see it."
- HTTP 404 with `{"state": "stopped"}` → "Loop is stopped — start a new one with `/ralph` if needed."
- HTTP 429 → "Another stream is already active for this project — close it first or wait for it to end."
- `end` event with `reason: "no_session_5min"` → "Stream ended — no live iter for 5 minutes. The loop may have completed or been paused."

## Anti-patterns (never do these)

- Do NOT call `ralph_stream` repeatedly in a tight loop — open ONE SSE connection and let it run.
- Do NOT request `duration_sec > 1800` unprompted — that ties up the server connection.
- Do NOT use this to debug Ralph itself — use `/ralph-progress` for state.
- Do NOT paraphrase the pane content — render it verbatim in a code block.
- Do NOT dedup `lines` events client-side — the server already diffed them; deduping again would drop legitimately-repeated lines (e.g. a progress spinner the agent printed twice).
