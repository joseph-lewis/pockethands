---
name: mcp-mempalace
type: knowledge
triggers: ["mempalace", "memory", "recall", "how did we", "past work"]
agent: CodeActAgent
---

# MemPalace — Semantic Memory (bundled MCP rule)

This rule ships with the `mempalace` global MCP. It is attached automatically when
you opt into MemPalace and removed when you opt out, so it is only present while
the `mempalace` tools are actually available to you.

MemPalace is an auto-ingested semantic memory over past code and conversations.
Use it for natural-language recall — "how did we do X last time?", "what was the
reasoning behind Y?". For exact-text lookup of named, hand-curated docs use
[[mcp-obsidian]] instead.

## At session start

When the task may have been worked on before, run `mempalace_search` with a
natural-language query (full sentences are fine — it is vector search, not
keyword match). If the server is unreachable, log once and proceed; do not loop
on MCP failures.

## At session end

If you produced a distilled insight that wouldn't survive auto-mining (a
non-obvious decision, a gotcha, a cross-session learning), persist it with
`mempalace_add_drawer` using `wing: "pockethands"`. Check for an existing entry
with `mempalace_check_duplicate` first — never duplicate.

## Do NOT store

Trivial single-line edits, facts already stored (search first), or anything the
repo already records (code structure, git history). Store the reasoning, not the
diff.
