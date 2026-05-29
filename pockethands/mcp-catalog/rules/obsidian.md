---
name: mcp-obsidian
type: knowledge
triggers: ["obsidian", "notes", "note", "vault", "ai-capture"]
agent: CodeActAgent
---

# Obsidian — Human-Curated Notes (bundled MCP rule)

This rule ships with the `obsidian` global MCP. It is attached automatically when
you opt into Obsidian and removed when you opt out, so it is only present while
the `obsidian` tools are actually available to you.

Obsidian is the user's hand-curated note vault, reached over the Obsidian Local
REST API. Use it for exact-text retrieval of named docs, curated decisions, and
notes the user wrote by hand — NOT for fuzzy "how did we do X" recall (that's
[[mcp-mempalace]]).

## At session start

When working on something that may have prior curated context, search the vault
with `obsidian_search_notes` using SHORT keywords (1–3 words) — the search is
exact-text, not semantic. If the server is unreachable, log once and proceed; do
not loop on MCP failures.

## At session end

After substantive work, if you have a curated insight (a gotcha, a decision, a
cross-project learning) write it via `obsidian_write_note` at
`Inbox/AI-Captures/pockethands-<topic>.md` with frontmatter
`tags: [ai-capture, pockethands, <topic>]`. Append to an existing note rather
than duplicating it.

## Do NOT store

Trivial single-line edits, questions answered without changes, or facts already
in the vault (search first). Treat the vault as the user's space — never delete
or rewrite their notes; append or create new ones.
