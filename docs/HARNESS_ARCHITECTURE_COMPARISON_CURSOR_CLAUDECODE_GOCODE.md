---
tags: [project-doc, pockethands, gocode, architecture, harness, comparison, cursor, claude-code, retrieval]
date: 2026-06-08
status: complete
---
# Harness Architecture: Cursor vs Claude Code vs GoCode/OpenHands — Are They All The Same?

> **One-sentence answer:** No — and that's the most important thing to understand.
> The viral interview clip describes **one specific archetype** (the *Cursor IDE‑RAG*
> model), and then implies it's "how you build an AI coding assistant." It is not the
> only way, and it is **not** how Claude Code works, and it is **not** how our
> GoCode/OpenHands harness works. There are **two fundamentally different families** of
> coding assistant, and we are squarely (and deliberately) in the *other* one from Cursor.

This doc fact-checks the video, lays out the two architecture families, maps where
Cursor, the leaked Claude Code harness, and our own GoCode/OpenHands stack each sit,
and answers the real question: **are we missing anything we actually need?**

---

## 0. TL;DR for the impatient

| | **Cursor** | **Claude Code (leaked)** | **GoCode / OpenHands (us)** |
|---|---|---|---|
| **Family** | IDE + RAG retrieval | Agentic shell-tool harness | Agentic shell-tool harness |
| **Finds code via** | tree-sitter chunk → embed → vector DB → **rerank** | the model **runs `grep`/`glob`/`read`** itself | the model **runs `grep`/`find`/`read`** itself (SDK prompt literally says so) |
| **Keeps index fresh** | Merkle tree of file hashes, re-embed deltas | n/a — no index to keep fresh | n/a — no index to keep fresh |
| **Applies edits via** | **speculative-decode "Fast Apply"** (full‑file rewrite, file = draft tokens) | direct `str_replace` / `Edit` tool | direct `str_replace` (server) / staged `edit_file` (mobile) |
| **Model split** | planner + **apply model** + **reranker model** | one frontier model + spawned sub-agents | one user-chosen model + (optional) Dynamic-Workflows fan-out |
| **Context mgmt** | priority-ordered RAG packing | dynamic prompt assembly + **microcompact** condenser | suffix assembly + **LLMSummarizingCondenser** |
| **Lives in** | the editor (knows open files/cursor) | the terminal | a server sandbox (Docker, per-user JWT-isolated) |

**The punchline:** almost everything the video lists — tree-sitter chunking, vector DB,
reranker, speculative edits, the apply model — are **Cursor‑family techniques that exist
to compensate for the model NOT being able to freely run tools against your files.**
Claude Code and we **threw that whole pipeline out** and instead give the model a
sandbox + shell tools and let it `grep`/`read`/`edit` like a human engineer. That's the
post-2025 "agentic" paradigm, and it's the one Anthropic, OpenHands, Codex CLI, and we
all converged on.

So the honest answer to *"does our app follow the same algorithm, since we're effectively
an IDE?"* is: **we are NOT an IDE — we are an agent harness, like Claude Code.** We
shouldn't follow Cursor's algorithm, and the things we're "missing" from the video are
mostly things we **intentionally don't need.** There are a couple of genuine gaps, called
out in §6.

---

## 1. The video, fact-checked claim-by-claim

Every technical claim in the clip is **accurate for Cursor.** It's a genuinely good
summary of the *Cursor* pipeline. The error is only in the implied universality.

| Video claim | True for Cursor? | Notes |
|---|---|---|
| "Don't chunk by token count — use tree-sitter (a parser), split at functions/classes" | ✅ Yes | Cursor parses to an AST/CST and chunks at semantic boundaries. Confirmed by multiple write-ups. |
| "Embed those, vector DB, RAG pipeline" | ✅ Yes | Embeddings stored in **Turbopuffer** (serverless vector DB on S3). File paths obfuscated client-side; raw code not stored. |
| "Keep file hashes, only reindex what changed" | ✅ Yes | **Merkle tree** of hashes syncs with the server ~every few min; only changed branches re-embed (~90% fewer uploads). |
| "Run a re-ranker scoring every retrieved chunk" | ✅ Yes | A fine-tuned ~7B reranker (CodeLlama-class) scores up to ~500k tokens/query, cheapened ~20× by blob-storage KV caching. |
| "Priority context: open files, recent edits, then retrieved chunks" | ✅ Yes | Cursor *is the editor*, so it knows your open tabs, cursor position, recent diffs, and packs them ahead of RAG hits. |
| "Edits = full-file rewrite, not diffs (line numbers wrong ~40%)" | ✅ Yes | Cursor found diff/line-number application unreliable, so the model emits the whole file with edits applied. |
| "Original file acts as draft tokens; model only generates changed lines" | ✅ Yes | This is **speculative edits** — a code-specific variant of speculative decoding. The unchanged file is the "draft." |
| "Fast apply model hits ~1000 tok/s" | ✅ Yes | The **Fast Apply** model (a fine-tuned Llama-3-70B, "llama-70b-ft-spec") on Fireworks AI ≈1000 tok/s. |
| "Frontier model plans, smaller model applies, another scores chunks" | ✅ Yes | Three specialised models: planner (frontier), apply model, reranker. |
| "Streaming with parallel tool calls" | ✅ Yes (and universal) | This one **is** shared across all three families. |

**Verdict on the video:** technically correct, *narratively misleading.* It teaches "how
to build **Cursor**," then calls the result "an AI coding assistant" as if that's the only
shape. The 2025→2026 industry actually split into two shapes (next section).

---

## 2. The two families (this is the whole insight)

### Family A — "Retrieval-augmented IDE" (Cursor, Windsurf, Copilot-classic)

The model is treated as a **stateless oracle** that you must *feed* the right context to,
because it can't go get context itself. So you build a heavy machine around it:

1. **Index** the repo (tree-sitter → embed → vector DB).
2. Keep the index **fresh** (Merkle hashes, delta re-embed).
3. On each query, **retrieve + rerank** the most relevant chunks.
4. **Pack** a priority-ordered context window (open files first, then RAG).
5. Have a separate **apply model** rewrite files fast (speculative edits) because the
   planner model is too slow/expensive to emit whole files.

Everything in the video is a *symptom of this family.* The reranker exists because
retrieval is noisy. Speculative edits exist because full-file rewrites are slow. The
Merkle tree exists because you must maintain an index. **Remove the index and most of
the machine disappears.**

### Family B — "Agentic shell-tool harness" (Claude Code, OpenHands/GoCode, Codex CLI)

The model is treated as an **agent with hands.** Instead of pre-feeding it context, you
give it a sandbox and **tools** (`bash`, `grep`, `glob`, `read_file`, `str_replace`,
`edit_file`) and let it **explore the repo itself, the way a human engineer would.**

- **No embeddings. No vector DB. No reranker. No Merkle tree.** The model just runs
  `grep -rn "FooService" .` and reads the hits. Freshness is automatic (it reads live
  files every turn).
- **Edits are direct** — `str_replace`/`Edit` tools apply a targeted change; no separate
  apply model, no speculative decoding.
- The hard engineering moves **out of retrieval and into the harness**: the agentic loop,
  permission gating, error recovery, context **condensation/compaction**, sub-agent
  orchestration, and prompt assembly.

This is the family our entire product lives in. The OpenHands SDK base system prompt
(vendored at `vendor-reference/openhands-sdk-1.22.1/sdk/agent/prompts/system_prompt.j2`)
**literally instructs the model**: *"use efficient tools like find, grep, and git… use sed
and grep to edit/view multiple files."* That is Family B by design.

> **Why does Family B win for us?** Because we run **server-side, per-user, in a Docker
> sandbox over Tailscale on a phone client.** We have no editor, no open-tabs signal, no
> local CPU to spend on embedding, and a hard multi-user isolation requirement (AGENTS.md
> rule 3). A per-user vector index would be a privacy/iso liability *and* an ops cost we
> don't want. Letting the sandboxed agent `grep` its own checkout is simpler, fresher, and
> isolation-safe. We made the right call — it's the same call Anthropic made.

---

## 3. Where Claude Code actually sits (from the leak)

The leaked Claude Code harness confirms it's **pure Family B**, and reveals the parts that
*do* matter when you ditch retrieval:

- **`queryLoop()` — an `async` `while(true)` agentic loop.** Each iteration = one API
  round-trip: assemble context → infer → permission-gate tool calls → execute → fold
  results back → compact if needed. Carries a single mutable `State` across iterations.
- **No indexer.** It finds code by *running tools* (Bash/Grep/Glob/Read). 60+
  permission-gated tools; Anthropic reportedly spent more time on tools than the prompt.
- **Modular prompt assembly** (`buildEffectiveSystemPrompt()`): 12 static + 6 dynamic
  sections, split by a `__SYSTEM_PROMPT_DYNAMIC_BOUNDARY__` cache marker so stable
  instructions are cached and per-session bits (memory, env, MCP) are appended.
- **Microcompact / "Function Result Clearing"** — old tool results are purged/summarised
  to fit the window. This is their **context condensation**, the Family-B equivalent of
  Cursor's "priority context packing."
- **Multi-agent orchestration via prompt** — an orchestrator can spawn restricted-tool
  worker sub-agents and consolidate results. No LangGraph/CrewAI.
- **Plan mode, Coordinator mode, Simple mode** — feature-flagged prompt/tool-set swaps.

**Every one of those Claude-Code traits has a direct analogue in our stack** (next
section). The two things Claude Code has that the video's Cursor list does NOT: a
condenser and sub-agents. The two things Cursor has that Claude Code does NOT: an
embedding index and a Fast-Apply model. **They are genuinely different machines.**

---

## 4. Where GoCode / OpenHands sits — feature-by-feature vs the video's checklist

The video's "to build Cursor" checklist: *AST chunking, vector DB, reranker, priority
context window, speculative edits, streaming + parallel tool calls.* Here's our honest
status against each — and crucially, **whether we even should have it.**

| Video / Cursor feature | Do we have it? | Should we? | What we have instead |
|---|---|---|---|
| **AST / tree-sitter chunking** | ❌ No | ❌ No (Family B) | Agent runs `grep`/`glob`/`read_file` against the live checkout. |
| **Embeddings + vector DB (codebase RAG)** | ❌ No (for code) | ❌ No (iso/privacy cost) | Live tool search. *We DO have vector search — but for **memory**, not code: MemPalace.* |
| **Merkle-tree incremental reindex** | ❌ No | ❌ No | Nothing to keep fresh — every turn reads live files. |
| **Reranker model** | ❌ No (for code) | ⚠️ Optional | MemPalace already does hybrid (vector + BM25 + boosts) reranking for *memory* recall. |
| **Priority-ordered context window** | ⚠️ Partial | ✅ Yes | 5-layer suffix assembly (see `SYSTEM_PROMPT_ASSEMBLY_EXPLAINED.md`) + SDK condenser. No editor "open files" signal because we have no editor. |
| **Speculative edits / Fast-Apply model** | ❌ No | ⚠️ Maybe (mobile) | Server: direct `str_replace`. Mobile: staged full-file `write_file`/`edit_file` → per-hunk diff review + undo (`local_edit_agent.dart`). |
| **Multi-model split (planner/apply/rerank)** | ⚠️ Different | ✅ (have it) | Dynamic Workflows fans out cheap-model (Haiku) workers; Autopilot routes via a small classifier model; user picks the main model per LlmProfile. |
| **Streaming + parallel tool calls** | ✅ Yes | ✅ Yes | SDK streams; agent issues parallel tool calls; live-status conversation service streams to Flutter. |
| **Context condensation/compaction** | ✅ Yes | ✅ Yes | SDK `LLMSummarizingCondenser` (`summarizing_prompt.j2`) — our microcompact equivalent. |
| **Sub-agent orchestration** | ✅ Yes | ✅ Yes | Dynamic Workflows (wide/parallel) + Autopilot/Ralph loop (deep/sequential). |
| **Repo memory / project rules** | ✅ Yes | ✅ Yes | `AGENTS.md`/`CLAUDE.md` via SDK `RepoMemoryReader` + per-user microagents (opt-in MCP rules). |
| **Persistent cross-session memory** | ✅ Yes (we're ahead) | ✅ Yes | MemPalace (semantic) + Obsidian (curated). Claude Code only just shipped `MEMORY.md`; Cursor has none of this natively. |

**Read this table the right way:** the ❌s in the top rows are **not gaps** — they're the
defining choice of Family B. We are not "missing the index"; we *rejected* the index. The
rows that matter for us are the ✅/⚠️ ones lower down, where the real Family-B engineering
lives, and we have most of it.

---

## 5. "But we're effectively an IDE, aren't we?" — no, and that matters

This is the load-bearing misconception in the question. **GoCode is not an IDE.** An IDE
(Cursor) has three things that *force* the Family-A design:

1. **An open editor buffer** — it knows your open tabs, cursor, selection, unsaved edits.
   That signal is what "priority context: open files, recent edits" is built on. We have
   no editor surface, so that part of the video is N/A to us.
2. **Local files on the user's CPU** — Cursor can spend the user's machine indexing in the
   background. Our agent runs in a **remote Docker sandbox**; the "user's machine" is a
   phone. Indexing there is a non-starter.
3. **A single-user trust boundary** — Cursor indexes one person's repo on one person's
   box. We are **explicitly multi-user with hard isolation** (AGENTS.md rule 3). A shared
   server-side code index is exactly the kind of cross-user leak vector we forbid.

GoCode is a **phone client → server-managed agent harness.** The correct mental model is
"a Claude Code / OpenHands instance you drive from your phone," **not** "a Cursor in your
pocket." Once you hold that model, the video's checklist stops being a to-do list and
becomes "things the *other* family does."

The mobile **local-edit path** (`local_edit_agent.dart` + `edit_tools.dart`) is the one
place we look IDE-ish — it's an on-device bounded tool loop that reads with
`read_file/grep/list_dir/glob` and stages writes with `write_file/edit_file/...` for
per-hunk diff review. Even there, it's Family B (tool loop), not Family A (RAG). The only
Family-A idea that could *help* it is speculative apply (see §6).

---

## 6. So what — if anything — are we actually missing?

Stripping out the "features we intentionally don't need," here are the **real** items
worth considering, ranked. None are emergencies; the harness is sound.

### 6.1 Genuine gaps worth a PRD

1. **Fast on-device "apply" for the mobile local-edit agent.** *(Medium value, mobile-only.)*
   On a phone, a local GGUF model regenerating a whole file is slow and battery-hungry.
   The Cursor *speculative-edit* idea (treat the original file as draft tokens, only emit
   changed spans) is the one Family-A trick that maps cleanly onto our mobile editor. We
   already stage diffs; a "search/replace block" apply format (à la Aider) would cut tokens
   massively without a separate apply model. **Recommend:** adopt an Aider-style
   `SEARCH/REPLACE` edit format for `edit_file` instead of full-file `write_file` where
   possible. Cheapest win on the list.

2. **A `codebase_search` semantic tool — optional, opt-in, per-user-scoped.** *(Low/again-careful.)*
   For very large repos, pure `grep` can miss conceptually-related code that shares no
   keywords ("where do we *handle auth*" when the code says `verifyToken`). A *narrow*,
   opt-in, per-user-namespaced semantic code search (built on the MemPalace infra we
   already run) could augment — not replace — grep. **Hard constraint:** it must obey
   AGENTS.md rule 3 (one user's index never visible to another). Treat as additive, behind
   an explicit toggle, only if users hit grep's ceiling on big repos. **Do not build
   speculatively.**

3. **Editor-signal parity for the desktop-IDE bridge.** *(Low.)* When a user drives us from
   a desktop IDE (the `gocode-notify` link), we *could* forward "currently open file /
   selection" as a context hint the way Cursor does. Minor UX polish, not core.

### 6.2 Things to verify (not necessarily gaps)

- **Is the SDK condenser actually enabled on our agent config?** The SDK *ships*
  `LLMSummarizingCondenser`, but confirm our `create_agent()` path wires it on (otherwise
  long Autopilot loops will hit raw truncation instead of smart compaction). Trace
  `live_status_app_conversation_service.py` → `create_agent()` → condenser default.
- **Parallel-tool-call cap.** Confirm we don't serialize tool calls that the SDK could run
  in parallel (latency win on multi-file reads).
- **Prompt-caching boundary.** Claude Code's cache marker saves real money. Confirm our
  Anthropic/compatible calls actually set cache breakpoints on the stable suffix layers
  (the 5-layer assembly is cache-friendly *if* the breakpoints are set).

### 6.3 Things we are deliberately NOT doing (and shouldn't)

- ❌ tree-sitter chunking of user code
- ❌ a server-side code embedding index / vector DB for code
- ❌ Merkle-tree incremental reindexing
- ❌ a dedicated Fast-Apply model on the server (direct `str_replace` is fine there)
- ❌ becoming an IDE

These are not omissions. They are the cost of *not* being Cursor, and we get freshness,
isolation, and simplicity in return.

---

## 7. Final answers to the exact questions asked

> **"Are they all the same?"**
> No. There are two families. **Cursor = retrieval-augmented IDE (Family A).
> Claude Code = agentic shell-tool harness (Family B). We = Family B, same as Claude
> Code.** The video describes Family A and implies it's universal; it isn't.

> **"Does our OpenHands/GoCode app follow the same algorithm with our harness, since
> we're effectively an IDE?"**
> We follow the **Claude Code algorithm, not the Cursor algorithm** — and we are **not**
> an IDE, we're a server-side agent harness with a phone client. Following Cursor's
> algorithm would be a *mistake* for our deployment shape (remote sandbox, multi-user
> isolation, phone client).

> **"Make sure ours has all these features — anything missing?"**
> Most of the video's list (index, vector DB, reranker, speculative edits, apply model)
> are **Family-A features we intentionally don't have and don't need.** The Family-B
> features that DO matter — agentic tool loop, streaming + parallel tool calls, context
> condensation, repo memory, sub-agent orchestration, persistent cross-session memory —
> **we have, and on memory we're ahead of both Cursor and Claude Code.** The only genuine
> improvements worth a PRD are: (1) Aider-style SEARCH/REPLACE apply format for the mobile
> editor, (2) an optional/opt-in per-user `codebase_search` for very large repos, and
> (3) verifying the condenser + prompt-caching are actually wired on. See §6.

---

## 8. Source pointers

- **Our harness internals:** `docs/SYSTEM_PROMPT_ASSEMBLY_EXPLAINED.md` (5-layer assembly),
  `.pockethands-patches/v0/openhands/app_server/app_conversation/live_status_app_conversation_service.py`
  (the `create_agent()` seam).
- **Our base prompt (Family-B proof):**
  `vendor-reference/openhands-sdk-1.22.1/sdk/agent/prompts/system_prompt.j2` (the
  "use find, grep, git / sed + grep to edit" instructions) and
  `.../context/condenser/prompts/summarizing_prompt.j2` (the condenser).
- **Our mobile editor:** `pockethands/lib/features/local_edit/local_edit_agent.dart`,
  `pockethands/lib/features/local_edit/edit_tools.dart` (read+write tool registry, staged
  diffs).
- **Cursor pipeline write-ups:** "How Cursor Actually Works" (theaiengineer.substack.com),
  Cursor RAG/Merkle/Turbopuffer + Fast-Apply (Fireworks AI) deep-dives.
- **Claude Code leak write-ups:** Sid Bharath "Anatomy of Claude Code"
  (`buildEffectiveSystemPrompt`, `queryLoop`), `pankaj28843/understanding-claude-code`,
  `claude-code-explain.helmcode.com` (system-prompt boundary + microcompact).
