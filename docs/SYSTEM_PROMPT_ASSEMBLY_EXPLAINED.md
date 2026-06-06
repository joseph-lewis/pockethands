---
tags: [project-doc, pockethands, prompt, architecture, memory, autopilot]
date: 2026-06-06
status: complete
---
# GoCode / PocketHands — What Actually Gets Sent As The "System Prompt" On Every Chat

> **Read this first (the one-sentence answer):**
> There is **no single hand-written "GoCode system prompt"** the way your Cursor/Claude rules look. The
> server assembles the agent's system message at conversation-start time from **five layers** —
> an upstream base template (lives in the `openhands-sdk` pip package, *not* in this repo), the user's
> own `global_system_prompt` text, per-conversation suffixes (Ralph/Plan contracts), the web-host
> context, and — critically — a set of **per-user "bundled rule" Markdown files** (microagents) that are
> **copied into the user's namespace only when they opt into the matching MCP**. MemPalace, Obsidian,
> and Dynamic Workflows are these opt-in microagents. Autopilot is different — it's *not* a per-user
> opt-in; its "how to use" text lives in server-side routing/synthesis prompts + a desktop-IDE skill.

This doc is a map of where every piece lives, the exact injection order, the verbatim prompt text, and
which pieces are gated behind an opt-in toggle.

---

## 0. The big mental-model correction

You asked: *"I assume this is all in a system prompt that gets sent down on every chat along with the
user's prompt?"* — **Almost, but not as one block.** Two things to internalise:

1. **The base agent instructions are NOT in this repo.** The `.j2` Jinja template that contains the
   core "you are a coding agent, here are your tools" text, the `PromptManager` that renders it, and the
   `RepoMemoryReader` that folds in `AGENTS.md` all live in the upstream **`openhands-sdk`** pip
   dependency, baked into the Docker image. There are **zero `.j2` files** and no `PromptManager` class
   in this repo. What this repo owns is the *injection layer* that prepends PocketHands-specific text
   onto that SDK template.

2. **"Rules/skills" (MemPalace, Obsidian, Dynamic Workflows) are NOT inlined into one system prompt.**
   They are separate Markdown microagent files dropped into the user's
   `~/.openhands/users/<id>/microagents/` directory. The SDK's own microagent loader picks them up and
   folds them into context. They appear **only when the user has opted into the matching MCP** — opt out
   and the file is surgically deleted.

So the thing you're picturing as "our global system prompt" is really: **SDK base template** + **a thin
PocketHands suffix** + **whatever opt-in microagent files currently exist in that user's folder**.

---

## 1. The assembly order (what the LLM actually receives, top to bottom)

```
┌─ LAYER 1: SDK base system prompt (.j2)  ──────────────────────────────────────┐
│  system_prompt.j2  (default)  /  system_prompt_planning.j2  (Plan agent)      │
│  → ships in the openhands-sdk pip package. NOT in this repo.                   │
│  → rendered by the SDK's PromptManager when the Agent runs.                    │
│  → the SDK also folds in: AGENTS.md (repo memory) + per-user microagents.      │
└───────────────────────────────────────────────────────────────────────────────┘
        ▲  this repo attaches everything below via AgentContext.system_message_suffix
        │
┌─ LAYER 2: user's global_system_prompt  ──────────────────────────────────────┐
│  The free-text box the user edits in Settings → System Prompt.                │
│  Prepended onto system_message_suffix at conversation start (T-E2).           │
│  (Was ALSO designed to carry a forced managed-memory block — see §5 caveat.)  │
└───────────────────────────────────────────────────────────────────────────────┘
        │
┌─ LAYER 3: per-conversation system_message_suffix  ────────────────────────────┐
│  e.g. the Ralph exit-marker contract, or a Plan-agent instruction.            │
└───────────────────────────────────────────────────────────────────────────────┘
        │
┌─ LAYER 4: PLANNING_AGENT_INSTRUCTION  (only when agent_type == PLAN)  ─────────┐
└───────────────────────────────────────────────────────────────────────────────┘
        │
┌─ LAYER 5: <HOST>{web_url}</HOST>  (web host context)  ────────────────────────┐
└───────────────────────────────────────────────────────────────────────────────┘
        │
        ├──► then skills are loaded onto the agent via the agent-server /api/skills
        └──► then hooks are loaded via /api/hooks

  AND, folded in by the SDK from disk (NOT inlined by this repo):
   • AGENTS.md / CLAUDE.md  (repo memory — read in-sandbox by the SDK's RepoMemoryReader)
   • ~/.openhands/users/<id>/microagents/*.md  ← the opt-in bundled rules live HERE
       - mcp-mempalace-mempalace.md         (if opted into MemPalace)
       - mcp-obsidian-obsidian.md           (if opted into Obsidian)
       - mcp-claude-workflows-claude-workflows.md  (if opted into Dynamic Workflows)
       - mcp-sentinel-*.md                  (if opted into Sentinel)
       - any rules the user imported from their repo (.cursor/rules, .openhands/microagents)
```

**Key takeaway:** the MemPalace / Obsidian / Dynamic-Workflows "rules" you see in your Cursor session are
mirrored on the server as Layer-5 microagent FILES, not as inline text inside one system prompt. Their
presence is conditional on opt-in.

---

## 2. The code that wires it (exact files + line ranges)

All paths are overlays under `.pockethands-patches/v0/` unless noted. These are baked into the Docker
image at build time (deploy runbook §2.5).

### The injection seam — where the suffix meets the SDK

**File:** `.pockethands-patches/v0/openhands/app_server/app_conversation/live_status_app_conversation_service.py`
**Class:** `LiveStatusAppConversationService`

| Step | Function / lines | What it does |
|---|---|---|
| Prepend user's global prompt | `stream_start_app_conversation` flow, **L258–273** | Reads `user_info.global_system_prompt` and prepends it onto `request.system_message_suffix`. This is the **T-E2** injection. |
| Build `effective_suffix` | `_build_start_conversation_request_for_user`, **L1448–1463** | Concatenates Plan-agent instruction + `<HOST>` web context onto the suffix. |
| Attach suffix to agent | same fn, **L1491–1497** | Builds `AgentContext(system_message_suffix=effective_suffix, secrets=secrets)` and calls `configured_agent_settings.create_agent()` (SDK). **This is the seam** — `create_agent()` and the rendering of the suffix into the real system message are SDK-internal. |
| Pick the `.j2` template | `_apply_server_agent_overrides` (static), **L1181–1237** | Sets `system_prompt_filename='system_prompt_planning.j2'` for Plan agents (L1196), else `system_prompt_kwargs={'cli_mode': False}` (L1201). The `.j2` files themselves ship with the SDK. |
| Load skills | `_load_skills_onto_request`, **L1567–1594** | After the agent is built, loads workspace skills onto the agent via the agent-server's `/api/skills`. |
| Load hooks | `_load_project_hooks`, ~**L1318+** | Loads project hooks via `/api/hooks`. |

The SDK import is at **L96**: `from openhands.sdk import Agent, AgentContext, LocalWorkspace`.

### The `global_system_prompt` setting field

- **Server model:** `.pockethands-patches/v0/openhands/app_server/settings/settings_models.py` **L145–147**
  (`global_system_prompt: str | None = None`).
- **Wire schema:** `.pockethands-patches/v0/openhands/server/settings/schema.py:29`.
- **Flutter UI that edits it:** `pockethands/lib/features/settings/system_prompt/system_prompt_screen.dart`
  + `settings_service.dart` — sends `{"agent_settings_diff": {"global_system_prompt": "..."}}`.

### The per-user microagent import machinery (how repo rules reach the prompt)

**File:** `.pockethands-patches/v0/openhands/server/agent_config_import/core.py`

| Loader | Lines | Reads |
|---|---|---|
| `_load_repo_microagents` | L438–455 | `<repo>/.openhands/microagents/*.md` **and** `<repo>/.cursor/rules/*.md` |
| `_load_repo_system_prompt_fragments` | L458–469 | `AGENTS.md` and `.claude/CLAUDE.md` |
| `_load_repo_mcp` | L418–435 | `.cursor/mcp.json` |
| `import_into_user_namespace` (writer) | L472–565 | writes microagents to `~/.openhands/users/<id>/microagents/<stem>.md` |

**Sync endpoint:** `.pockethands-patches/v0/openhands/server/agent_config_import/router.py` →
`POST /api/v1/admin/agent-config/sync` (`sync_agent_config`, L74–136).

> ⚠️ **Caveat from the import code:** `AGENTS.md` / `CLAUDE.md` fragments are currently only *counted*
> ("would-be-synced"), not auto-folded into `global_system_prompt` (L551–563). They reach the prompt via
> the SDK's in-sandbox `AGENTS.md` reader, or if the user manually pastes them into their global prompt.

---

## 3. The two injection mechanisms (this is the crux of your question)

The repo has **two distinct ways** something becomes part of "the prompt." Keep them separate in your head:

### Mechanism A — per-user "bundled rules" (microagents) — **GATED by opt-in**

Used by **MemPalace, Obsidian, Dynamic Workflows** (and Sentinel).

- Each MCP's catalog YAML declares `bundled_rules: [rules/<name>.md]`.
- On opt-IN, `_attach_bundled_rules()` copies that Markdown file into the user's microagents dir as
  `mcp-<name>-<stem>.md`. The SDK then auto-loads it exactly like a hand-written user rule.
- On opt-OUT, `_detach_bundled_rules()` deletes it.
- **Plumbing:** `.pockethands-patches/v0/openhands/server/mcp_opt_ins/router.py` —
  `_attach_bundled_rules` (L553), `_detach_bundled_rules` (L606), `_microagents_dir` (L496-504,
  resolves to `${OPENHANDS_STATE_DIR}/users/<user_safe_id>/microagents`), called from `_do_opt_in`
  (L745) and detached on opt-out (L889).

**This is the direct answer to "only if opted in, right?" — YES.** These rule files only exist in the
user's namespace while they're opted into the matching MCP. A user with MemPalace opted out has **no**
MemPalace text anywhere in their prompt.

### Mechanism B — always-on server prompt assets + a desktop-IDE skill — **NOT gated**

Used by **Autopilot**. Its "how to use it" text is:
1. a server-side **classifier** system prompt (decides agent-turn vs autopilot-loop),
2. a server-side **synthesis** system prompt (turns a vague ask into a runnable PRD),
3. a **desktop-IDE rule/skill** shipped by the `gocode-notify` npm package (the "offload to GoCode" text).

None of these are behind a per-user `memory_enabled` / MCP opt-in row. (1) and (2) are always-on for the
unified-chat routing pipeline; (3) is gated only by installing + pairing the desktop package.

---

## 4. Feature-by-feature: prompt text, injection, and opt-in gating

### 4.1 MemPalace (semantic memory) — GATED via Mechanism A

- **Prompt text file:** `pockethands/mcp-catalog/rules/mempalace.md`
- **Catalog YAML:** `pockethands/mcp-catalog/mempalace.yml` (`bundled_rules: [rules/mempalace.md]`)
- **Injected as:** `~/.openhands/users/<id>/microagents/mcp-mempalace-mempalace.md`
- **Gated by:** the **Memory toggle** (`agent_settings.memory_enabled`, default `True`) **AND** the MCP
  opt-in. `MEMORY_MCP_NAMES = ("mempalace", "obsidian")` in `memory_setting.py:75`. When `memory_enabled`
  is false, both are dropped from desired MCP state (`per_user_desired_state.py` L319-334) and the
  reconciler deprovisions them (detaching the rule).
- **Toggle UI:** `pockethands/lib/features/settings/memory/memory_screen.dart` (`memoryEnabledSwitch`, L164).
- **Triggers (frontmatter):** `["mempalace", "memory", "recall", "how did we", "past work"]`
- **Gist:** "run `mempalace_search` (natural-language, it's vector search) at session start; persist
  distilled insights with `mempalace_add_drawer` using `wing: pockethands` at session end; dedupe first."

### 4.2 Obsidian (human-curated notes) — GATED via Mechanism A

- **Prompt text file:** `pockethands/mcp-catalog/rules/obsidian.md`
- **Catalog YAML:** `pockethands/mcp-catalog/obsidian.yml` (`bundled_rules: [rules/obsidian.md]`)
- **Injected as:** `~/.openhands/users/<id>/microagents/mcp-obsidian-obsidian.md`
- **Gated by:** the **same Memory toggle** (obsidian is in `MEMORY_MCP_NAMES`) **AND** its MCP opt-in.
  The single `memoryEnabledSwitch` controls both MemPalace and Obsidian together.
- **Triggers (frontmatter):** `["obsidian", "notes", "note", "vault", "ai-capture"]`
- **Gist:** "search the vault with `obsidian_search_notes` using SHORT 1-3 word keywords (exact-text,
  not semantic); after substantive work write to `Inbox/AI-Captures/pockethands-<topic>.md`; never delete
  the user's notes — append or create."

### 4.3 Dynamic Workflows (fan-out) — GATED via Mechanism A (MCP opt-in only)

- **Prompt text file:** `pockethands/mcp-catalog/rules/claude-workflows.md`
- **Injected as:** `~/.openhands/users/<id>/microagents/mcp-claude-workflows-claude-workflows.md`
- **Gated by:** the **`claude-workflows` MCP opt-in ONLY** — it is **NOT** in `MEMORY_MCP_NAMES`, so the
  Memory toggle does not affect it. `claude-workflows` is a transport-first stdio MCP
  (`npx -y @bigsms/claude-workflows mcp`), registered from Flutter
  (`pockethands/lib/features/settings/global_mcps_screen.dart` L176-185). The bundled rule attaches the
  same way regardless (per `docs/POCKETHANDS_DYNAMIC_WORKFLOWS_SUMMARY.md` T-DW3).
- **Triggers (frontmatter):** `["workflow", "fanout", "fan out", "run_workflow", "dynamic workflow",
  "audit every", "audit all", "across all", "all files", "every file", "in parallel", "swarm"]`
- **Gist:** "`run_workflow` decomposes -> fans out N isolated cheap-model (Haiku) workers -> synthesizes.
  Use it for many *independent parallel* pieces (audit every file, 100-row matrix). Do NOT fan out small,
  sequential/stateful, or shared-memory work. It's *additive to Autopilot* — Autopilot is deep
  (sequential, one agent, over time); Dynamic Workflows is wide (shallow, N agents, concurrent, one shot)."

### 4.4 Autopilot — NOT gated (Mechanism B) — lives in 3 places

Autopilot's agent-facing text is **not** a per-user opt-in microagent. It lives in:

**(a) The message -> route classifier prompt**
- **File:** `.pockethands-patches/v0/openhands/server/routes/ralph_classify_prompt.md`
- Loaded verbatim as the SYSTEM message for `POST /api/v1/ralph/classify` (via
  `ralph_synthesis.build_classification_messages()`; fallback `_FALLBACK_CLASSIFY_PROMPT` in
  `ralph_synthesis.py`).
- **Gist:** "You are a fast router... decide whether ONE chat message runs as a single normal agent turn
  ('agent') or an autonomous multi-step build loop ('autopilot')." A "BIG job" = build/migrate a whole
  feature, refactor across many files, "overnight/keep going until it passes", full QA/E2E sweep,
  multi-item checklist. Output strict JSON `{route, confidence, reason}`.

**(b) The message -> PRD synthesis prompt (drives the in-loop spec)**
- **File:** `.pockethands-patches/v0/openhands/server/routes/ralph_synthesis_prompt.md`
- SYSTEM message for `POST /api/v1/ralph/synthesize`. Companion in-chat microagent:
  `pockethands/.openhands/microagents/ralph_synthesis.md`.
- **Gist:** "Convert a vague request into a complete, Ralph-runnable PRD. A Ralph loop executes ONE
  checkbox task per iteration. Ask clarifying questions FIRST (sparingly) using the `pockethands-question`
  schema."

**(c) The desktop-IDE "offload to Autopilot" rule/skill**
- **File:** `tools/gocode-notify/src/rule-content.ts` -> `buildLaunchGuidance()` (L88-119). Shipped by
  the `@trygocode/notify` npm package into `~/.cursor/rules/gocode-notify.md` and
  `~/.claude/skills/gocode-notify/SKILL.md` on the user's Mac.
- **Gist:** "You ALSO have a `gocode_launch_autopilot` MCP tool that hands a LARGE, multi-step task off
  to the user's own GoCode server to run as an autonomous Autopilot loop." Trigger phrases: "run this on
  the server", "do this overnight", "hand this off", "I'm closing my laptop, keep going", "offload this",
  "kick this off on GoCode". Guardrails: explicit-ask only, big tasks only, fresh server agent with no
  local file access -> pass a self-contained task.
- **Gated by:** installing + pairing the `gocode-notify` package (a `gck_` credential) — NOT a server
  opt-in row. Routing itself is heuristic + classifier
  (`pockethands/lib/features/conversations/autopilot_routing.dart`), not a user preference flag.

---

## 5. ⚠️ Important caveat — the "managed memory block" is NOT wired into the live path

There's a tempting-looking module that LOOKS like it injects a forced memory rule into every prompt:

- **File:** `.pockethands-patches/v0/openhands/app_server/memory_setting.py`
- `MANAGED_MEMORY_RULE` (L101-107) — "You have a private, persistent memory for this user via the
  `obsidian` and `mempalace` MCP tools. At the start of non-trivial work, search both for prior
  context..."
- `compose_global_system_prompt(user_prompt, memory_enabled)` (L153-170) — designed to prepend that
  managed block (wrapped in non-editable sentinel fences) onto the user's `global_system_prompt`.

**But grep shows `compose_global_system_prompt` / `MANAGED_MEMORY_RULE` are only referenced by their own
module, this module's tests (`tests/settings/test_memory_enabled_setting.py`), and docs — they are NOT
called from `app.py`, the settings routes, or any conversation-start path in the overlay.**

So in the **deployed** code path, the effective memory injection is the **microagent bundled-rule files**
(§4.1 / §4.2, Mechanism A), NOT this composed system-prompt block. The `memory_screen.dart` comment and
`settings_service.dart` claim the toggle drives "a managed, non-editable system-prompt rule" — that
specific composition appears **unwired**. The toggle's REAL effect today is to provision/deprovision the
mempalace+obsidian MCPs (and thereby attach/detach their microagent rules).

> **If you want the forced managed-memory block to actually ride in `global_system_prompt`**, the wiring
> gap is: call `compose_global_system_prompt(...)` at the L258-273 prepend site (or in the settings
> read/write path) instead of using the raw `global_system_prompt`. Confirm against the deployed image
> first — this may have been intentionally left to the microagent mechanism.

---

## 6. Quick-reference table

| Feature | Prompt-text source | Injection mechanism | Opted-in? | Toggle location |
|---|---|---|---|---|
| **Base agent instructions** | `system_prompt.j2` (upstream SDK, NOT in repo) | SDK `PromptManager` | always | n/a |
| **User global prompt** | `agent_settings.global_system_prompt` | prepended to suffix (L258-273) | always (if set) | Settings → System Prompt |
| **Repo memory** | `AGENTS.md` / `CLAUDE.md` | SDK in-sandbox reader | always (if file exists) | the repo file |
| **MemPalace** | `mcp-catalog/rules/mempalace.md` | bundled rule → user microagents dir | **Memory toggle + MCP opt-in** | `memory_screen.dart` |
| **Obsidian** | `mcp-catalog/rules/obsidian.md` | bundled rule (same) | **Memory toggle + MCP opt-in** | `memory_screen.dart` (same switch) |
| **Dynamic Workflows** | `mcp-catalog/rules/claude-workflows.md` | bundled rule (same) | **MCP opt-in only** | `global_mcps_screen.dart` |
| **Sentinel** | `mcp-catalog/rules/sentinel.md` | bundled rule (same) | **MCP opt-in** | `global_mcps_screen.dart` |
| **Autopilot (routing)** | `ralph_classify_prompt.md` | always-on server SYSTEM prompt | not gated | n/a |
| **Autopilot (PRD synth)** | `ralph_synthesis_prompt.md` | always-on server SYSTEM prompt | not gated | n/a |
| **Autopilot (offload skill)** | `gocode-notify/src/rule-content.ts` | desktop IDE rule/skill | install + pair only | desktop package |
| **Managed memory block** | `memory_setting.py` `MANAGED_MEMORY_RULE` | ⚠️ **defined but UNWIRED** | n/a | (would be `memory_enabled`) |

---

## 7. Where to look next / source-of-truth pointers

- **The actual `.j2` base template** — not in this repo; trace into the installed `openhands-sdk` pip
  package on the server (find `system_prompt.j2` + the SDK `PromptManager` that renders
  `system_message_suffix`).
- **Shipped project microagents** (in-repo, always-on for this project's own agents):
  `pockethands/.openhands/microagents/*.md` (11 files incl. `sentinel.md`, `knowledge-and-memory.md`,
  `mcp-tool-usage-protocol.md`, `ralph_synthesis.md`).
- **Design intent / history:** `AI2_OPENHANDS_FLUTTER_APP_BUILD_PLAN.md` (L44-52, 386-412),
  `docs/POCKETHANDS_UX_BUGFIX_BATCH_2026-05-29.md` (T-8), `docs/POCKETHANDS_DYNAMIC_WORKFLOWS_SUMMARY.md`.
