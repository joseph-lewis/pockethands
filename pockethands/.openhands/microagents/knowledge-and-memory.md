---
name: knowledge-and-memory
type: knowledge
triggers: []
agent: CodeActAgent
---

# Knowledge — Two Stores, One Protocol

Two cross-session knowledge systems are available. Search BOTH at the start of non-trivial work; write to the one that fits the content.

| Store | MCP server (inside OpenHands sandbox) | Purpose | Retrieval | Best for |
|---|---|---|---|---|
| MemPalace | `mempalace` | Auto-ingested code + past conversations | Semantic vector search | "How did we do X last time?", "What was the reasoning behind Y?" |
| Obsidian | `obsidian` | Human-curated notes, project docs | Exact text match | Named docs, curated decisions, AI-Captures written by hand |

**At session start** (when working on something that might have been worked on before): run `mempalace_search` and `obsidian_global_search` in parallel. MemPalace accepts natural-language queries; Obsidian needs short keywords (1-3 words). If either is unreachable, log once and proceed — do not loop on MCP failures.

**At session end** (after substantive work): if you have a curated insight (gotcha, decision, cross-project learning), write it to Obsidian via `obsidian_update_note` at `Inbox/AI-Captures/pockethands-<topic>.md` with frontmatter `tags: [ai-capture, pockethands, <topic>]`. If you have a distilled paragraph that wouldn't survive auto-mining, write it to MemPalace via `mempalace_add_drawer` with `wing: "pockethands"`.

**Do NOT store**: trivial single-line edits, questions answered without changes, facts already stored (search first).

**MCP server names inside the OpenHands sandbox**: bare `mempalace` and `obsidian` (NOT `user-mempalace` — that's a Cursor-side prefix that doesn't apply here). If the server isn't reachable, see §F (pre-installed MCP docker-compose) in the agent provisioning plan.
