# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Picker shows **BYO-key (free options) at the top**, grouped, with Free badges + honest caveat copy; Groq/Cerebras/NVIDIA-NIM/OpenCode-Zen added alongside the existing Gemini/OpenRouter; Anthropic/OpenAI grouped as premium; any OpenAI-compatible/local endpoint clearly available.
- [x] A "get a free key in ~60s" wizard per free provider: deep-link → paste → validate → save with a sensible default model pre-filled.
- [x] OpenAI-compatible **local-network `http://`** endpoint supported behind an explicit insecure-ack; key optional.
- [x] Fresh install has **no blank LLM wall** — free options + on-device-model framing; the step stays skippable; skip lands on Home with a useful nudge.
- [x] **Zero operator-funded keys** anywhere in the codebase.
- [x] **No server changes**; saved payload is the existing `{model, base_url, api_key}` triple; keys never logged.
- [ ] Saved defaults (active/Autopilot/Sentinel) are preserved.
- [ ] (If shipped) opt-in fallback rotation works and is off by default.
- [ ] `flutter analyze` clean; unit/widget tests green; Sentinel pass; iOS+Android builds (debug+release) succeed.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
