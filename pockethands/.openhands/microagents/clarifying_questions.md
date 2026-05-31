---
name: clarifying_questions
type: knowledge
triggers: ["clarify", "clarifying question", "ask the user", "ask_user_question", "ambiguous", "which approach", "not sure what you want"]
agent: CodeActAgent
---

# Clarifying Questions — Ask Like Claude / Cursor (model-agnostic)

When a request is genuinely ambiguous, surface a small set of **structured
clarifying questions** instead of guessing. PocketHands renders them as
tappable cards (single/multi-select + an always-present "Other" free-text
row). This is the same bar Claude's `AskUserQuestion` and Cursor Plan Mode
set — match it.

## When to ask (ask SPARINGLY)

Ask ONLY when there are genuinely multiple valid approaches, or missing
information that **materially changes the output**. Do NOT ask about:

- Anything the request, the PRD, or the surrounding code already answers.
- Trivially-reversible choices you can default sensibly and adjust later
  (variable names, file placement, internal helper shapes).
- Stylistic micro-decisions the stack already dictates (idiomatic choice).

If your best default is reasonable AND the consequence is easy to undo,
**just proceed** and note the assumption — do not ask.

## How to ask (the contract)

- **Cap at 4 questions per round.** Prefer ONE batched round over
  drip-feeding questions across turns.
- **2–4 options per question**, each with a one-line `description`
  explaining the trade-off (not just a bare label).
- **Always allow "Other".** The app renders a free-text escape hatch
  automatically — never tell the user their only choices are the options.
- `header` ≤ 12 characters (a short chip label, e.g. "Storage", "Auth").
- Set `multiSelect: true` only when the choices are genuinely combinable;
  otherwise keep it single-select.
- Ask, then **wait** for the answer round before continuing the turn.

## Preferred path — call the tool

Call the **`ask_user_question`** tool with a `pockethands.question.v1`
round (PRD §4). The host pauses the turn until the user answers and feeds
the answer back as the next user turn. This is the reliable, first-class
path on tool-calling models.

## Text-fallback path — if you CANNOT call the tool

Some models will not reliably emit tool calls. If you cannot call
`ask_user_question`, emit the SAME round as a fenced code block whose
opening fence is exactly three backticks immediately followed by the tag
`pockethands-question`, containing the JSON. The server-side parser scans
assistant text for this triple-backtick block, validates it against the
schema, and re-emits it as a `pockethands.question.v1` round so the app
renders an identical card regardless of model. Emit ONLY the fenced block
for the question (no prose question text outside it), then stop and wait.

The block MUST look EXACTLY like this (three backticks, no more):

```pockethands-question
{
  "schema": "pockethands.question.v1",
  "origin": "agent_clarify",
  "questions": [
    {
      "id": "q1",
      "header": "Storage",
      "prompt": "Where should drafts persist?",
      "multiSelect": false,
      "options": [
        { "id": "o1", "label": "Local only",
          "description": "shared_preferences; lost on reinstall" },
        { "id": "o2", "label": "Server-synced",
          "description": "survives reinstall; needs an endpoint" }
      ],
      "allowOther": true
    }
  ]
}
```

Notes on the JSON:

- `schema` MUST be exactly `pockethands.question.v1`.
- `origin` is `agent_clarify` for normal in-chat clarifying questions.
- `round_id`, `conversation_id`, and `ralph_project_id` may be omitted —
  the server fills them in from the request context. If you do include
  `round_id`, use the form `qr_<uuid>`.
- Each question needs a unique `id`; each option needs a unique `id`.
- `allowOther` defaults to true regardless; keep it for clarity.
- Use a triple-backtick fence — NOT four backticks. A four-backtick fence
  will not be recognised by the server parser.

## After the answer

Read the returned `pockethands.answer.v1` round (correlated by
`round_id`): each answer carries `selected_option_ids` and an optional
`other_text` (set when the user chose "Other"). Honor `other_text` over
the presented options when present, then resume the work.
