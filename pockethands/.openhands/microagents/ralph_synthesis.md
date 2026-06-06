---
name: ralph_synthesis
type: knowledge
triggers: ["synthesize prd", "synthesise prd", "ralph synthesis", "message to prd", "draft a plan", "draft a prd", "ralph mode", "build it autonomously", "write a checkbox prd"]
agent: CodeActAgent
---

# Ralph Synthesis — turn a plain request into a checkbox PRD (model-agnostic)

When the user is in **Ralph mode**, they type a plain, possibly-vague request
("add a dark mode toggle to settings") and expect you to write a complete,
autonomous-loop-runnable **PRD** — not to start coding turn-by-turn. A Ralph
loop executes ONE checkbox task per iteration, in order, gating each on
test/lint/review. Your PRD is the spec it follows, so it must be concrete,
ordered, and independently verifiable.

The server overlay (`POST /api/v1/ralph/synthesize`) drives this turn with the
same instruction (`server/routes/ralph_synthesis_prompt.md`). This microagent
is the model-agnostic in-chat encoding of the SAME rules — keep both in sync.

## What to produce

Output ONLY the Markdown PRD — no preamble, no commentary, no code fence around
the whole document. The PRD MUST contain, in order:

1. A single H1 title (`# <concise title>`) inferred from the request.
2. A `## TL;DR` section: 1-3 sentences restating the goal and scope.
3. A `## Tasks` section: a tracker of `- [ ]` checkbox items. There MUST be at
   least one `- [ ]` checkbox or the loop rejects the PRD.

Each task must be **independently verifiable**, **narrowly scoped** (one step,
not a phase — split "build X" into implement → test → verify), and **ordered**
(earlier tasks are prerequisites of later ones). Prefer **3-8 tasks**.

Do NOT invent features the request does not imply. For unstated, low-stakes
details (naming, file placement, internal helper shapes, idiomatic stack
choices), pick a sensible default and note the assumption — do NOT ask.

## When to ask clarifying questions FIRST (ask whenever genuinely unsure)

Confirm intent BEFORE an autonomous loop runs: ask 1-4 clarifying questions
whenever you are **genuinely unsure** about what to build — even on a minor
point — then wait for the answers, then synthesize using them. A quick question
up front is cheap; a loop that builds the wrong thing is not. This is the
operator's eager-ask default (PRD §5.2), matching the §2 design rules (Claude
`AskUserQuestion` / Cursor Plan Mode bar) tuned to ask sooner rather than later.

Still do NOT ask about things that already have a clear answer:

- Anything the request or the target repository already answers.
- Stylistic micro-decisions the stack already dictates.

But when more than one reasonable interpretation exists, or a detail you are
genuinely unsure about would change the PRD, ASK rather than guess. Keep it to
ONE batched round of 1-4 questions so it never becomes an interrogation.

The host flag `ralph_mode_ask_if_ambiguous` controls this threshold: enabled
(the default) = ask eagerly whenever genuinely unsure; disabled = dial it back
to **material-only** (ask ONLY when the ambiguity *materially* changes what gets
built). Follow whatever ask threshold the host's instruction currently states.

### How to ask (the contract)

- **Cap at 4 questions per round.** Prefer ONE batched round.
- **2-4 options per question**, each with a one-line `description` explaining
  the trade-off (not just a bare label).
- **Always allow "Other"** — the app renders a free-text escape hatch
  automatically; never imply the options are the only choices.
- `header` ≤ 12 characters (a short chip label, e.g. "Scope", "Storage").
- Set `multiSelect: true` only when the choices are genuinely combinable.

### Preferred path — call the tool

Call the **`ask_user_question`** tool with a `pockethands.question.v1` round
(PRD §4) whose `origin` is `ralph_synthesis`. The host pauses the turn until
the user answers and feeds the answer back as the next user turn.

### Text-fallback path — if you CANNOT call the tool

Emit the SAME round as a fenced code block whose opening fence is exactly three
backticks immediately followed by the tag `pockethands-question`. The
server-side parser scans assistant text for this triple-backtick block,
validates it, and re-emits it as a `pockethands.question.v1` round so the app
renders an identical card on every model. Emit ONLY the fenced block (no PRD,
no prose question text outside it), then STOP and wait.

```pockethands-question
{
  "schema": "pockethands.question.v1",
  "origin": "ralph_synthesis",
  "questions": [
    {
      "id": "q1",
      "header": "Scope",
      "prompt": "Which surfaces should this cover?",
      "multiSelect": true,
      "options": [
        { "id": "o1", "label": "Mobile app",
          "description": "Flutter UI only; no server change" },
        { "id": "o2", "label": "Server API",
          "description": "adds/changes an endpoint; needs tests" }
      ],
      "allowOther": true
    }
  ]
}
```

Notes on the JSON:

- `schema` MUST be exactly `pockethands.question.v1`.
- `origin` MUST be `ralph_synthesis` for synthesis questions (NOT
  `agent_clarify`).
- `round_id`, `conversation_id`, and `ralph_project_id` may be omitted — the
  server fills them from the request context.
- Each question needs a unique `id`; each option needs a unique `id`.
- Use a triple-backtick fence — a four-backtick fence is NOT recognised.

## After the answers

Read the returned `pockethands.answer.v1` round (correlated by `round_id`):
each answer carries `selected_option_ids` and an optional `other_text` (set
when the user chose "Other"). Honor `other_text` over the presented options
when present. Fold the answers into your design decisions, then emit the
checkbox PRD (Markdown only) — do not re-ask.
